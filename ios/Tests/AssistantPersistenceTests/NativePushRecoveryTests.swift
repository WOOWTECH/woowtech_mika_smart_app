import Foundation
import XCTest
@testable import AssistantPersistence

private final class PushLedgerFixture: NativePushLedgerStorage {
    enum Failure: Error { case write }
    var records: [UUID: Data] = [:]
    var failWrites = false
    func read(profileID: UUID) throws -> Data? { records[profileID] }
    func write(_ data: Data, profileID: UUID) throws {
        if failWrites { throw Failure.write }
        records[profileID] = data
    }
}

final class NativePushRecoveryTests: XCTestCase {
    func testOversizedLedgerFailsClosedAndOversizedWritePreservesCleanupMarker() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let profile = UUID(), storage = NativePushFileLedger(directory: directory)
        XCTAssertNil(try storage.read(profileID: profile))
        var state = try NativePushRecovery(profileID: profile, storage: storage)
        state.setTransportAvailable(true)
        try state.setOptedIn(true)
        state.setAuthorization(.allowed)
        state.setTokenRevision(UUID())
        _ = try XCTUnwrap(state.beginNextOperation())
        let saved = try XCTUnwrap(storage.read(profileID: profile))
        XCTAssertThrowsError(try storage.write(Data(repeating: 0x20, count: 4097), profileID: profile))
        XCTAssertEqual(try storage.read(profileID: profile), saved)
        XCTAssertTrue(try NativePushRecovery(profileID: profile, storage: storage).lifecycle.mayExistOnServer)

        // A valid prefix must not make an oversized on-disk record acceptable.
        let path = directory.appendingPathComponent(profile.uuidString.lowercased() + ".json")
        let oversized = saved + Data(repeating: 0x20, count: 4097 - saved.count)
        try oversized.write(to: path)
        XCTAssertThrowsError(try NativePushRecovery(profileID: profile, storage: storage))
        XCTAssertEqual(try Data(contentsOf: path), oversized, "Failure must not delete evidence or clear the marker")
    }

    func testFileLedgerRestoresOnlyConsentAndPossibleCleanup() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let profile = UUID(), storage = NativePushFileLedger(directory: directory)
        var first = try NativePushRecovery(profileID: profile, storage: storage)
        first.setTransportAvailable(true)
        XCTAssertFalse(first.lifecycle.optedIn)
        XCTAssertNil(try first.beginNextOperation())
        try first.setOptedIn(true)
        first.setAuthorization(.allowed)
        first.setTokenRevision(UUID())
        let request = try XCTUnwrap(first.beginNextOperation())
        guard case .register = request else { return XCTFail("expected register intent") }
        // Simulate termination before the effect or its response.
        var restored = try NativePushRecovery(profileID: profile, storage: storage)
        XCTAssertTrue(restored.lifecycle.optedIn)
        XCTAssertTrue(restored.lifecycle.mayExistOnServer)
        XCTAssertEqual(restored.lifecycle.authorization, .unknown)
        XCTAssertNil(restored.lifecycle.tokenRevision)
        XCTAssertNil(restored.lifecycle.confirmedRevision)
        XCTAssertFalse(restored.lifecycle.transportAvailable)
        XCTAssertNil(try restored.beginNextOperation())
        restored.setTransportAvailable(true)
        guard case .revoke = try XCTUnwrap(restored.beginNextOperation()) else { return XCTFail("expected cleanup intent") }
        let data = try XCTUnwrap(storage.read(profileID: profile))
        let fields = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), Set(["version", "profileID", "optedIn", "mayExistOnServer"]))
    }

    func testFailedWritesCannotPermitAnUnrecordedRegistrationOrDiscardCleanup() throws {
        let storage = PushLedgerFixture(), profile = UUID()
        var state = try NativePushRecovery(profileID: profile, storage: storage)
        state.setTransportAvailable(true)
        try state.setOptedIn(true)
        state.setAuthorization(.allowed)
        state.setTokenRevision(UUID())
        storage.failWrites = true
        XCTAssertThrowsError(try state.beginNextOperation())
        XCTAssertFalse(state.lifecycle.mayExistOnServer)
        XCTAssertNil(state.lifecycle.inFlight)
        storage.failWrites = false
        let request = try XCTUnwrap(state.beginNextOperation())
        try state.finish(request, confirmed: false)
        let revoke = try XCTUnwrap(state.beginNextOperation())
        storage.failWrites = true
        XCTAssertThrowsError(try state.finish(revoke, confirmed: true))
        XCTAssertTrue(state.lifecycle.mayExistOnServer)
        XCTAssertEqual(state.lifecycle.inFlight, revoke)
        storage.failWrites = false
        try state.finish(revoke, confirmed: true)
        XCTAssertFalse(state.lifecycle.mayExistOnServer)
    }

    func testCorruptOrWrongIdentityFailsClosedAndProfilesStayIsolated() throws {
        let storage = PushLedgerFixture(), first = UUID(), second = UUID()
        var state = try NativePushRecovery(profileID: first, storage: storage)
        try state.setOptedIn(true)
        XCTAssertFalse(try NativePushRecovery(profileID: second, storage: storage).lifecycle.optedIn)
        storage.records[second] = storage.records[first]
        XCTAssertThrowsError(try NativePushRecovery(profileID: second, storage: storage))
        storage.records[first] = try JSONSerialization.data(withJSONObject: ["version": 2,
            "profileID": first.uuidString, "optedIn": false, "mayExistOnServer": false])
        XCTAssertThrowsError(try NativePushRecovery(profileID: first, storage: storage))
        storage.records[first] = Data("{broken".utf8)
        XCTAssertThrowsError(try NativePushRecovery(profileID: first, storage: storage))
    }

    func testOptOutPersistsAndDoesNotPretendRemoval() throws {
        let storage = PushLedgerFixture(), profile = UUID()
        var state = try NativePushRecovery(profileID: profile, storage: storage)
        state.setTransportAvailable(true)
        try state.setOptedIn(true)
        state.setAuthorization(.allowed)
        state.setTokenRevision(UUID())
        let request = try XCTUnwrap(state.beginNextOperation())
        try state.finish(request, confirmed: true)
        try state.setOptedIn(false)
        var restored = try NativePushRecovery(profileID: profile, storage: storage)
        XCTAssertFalse(restored.lifecycle.optedIn)
        XCTAssertTrue(restored.lifecycle.mayExistOnServer)
        XCTAssertNil(restored.lifecycle.confirmedRevision)
        XCTAssertNil(try restored.beginNextOperation())
        restored.setTransportAvailable(true)
        guard case .revoke = try XCTUnwrap(restored.beginNextOperation()) else { return XCTFail("expected cleanup intent") }
    }

    func testFailedOptOutStillRevokesEligibilityInMemory() throws {
        let storage = PushLedgerFixture(), profile = UUID()
        var state = try NativePushRecovery(profileID: profile, storage: storage)
        state.setTransportAvailable(true)
        try state.setOptedIn(true)
        state.setAuthorization(.allowed)
        state.setTokenRevision(UUID())
        let request = try XCTUnwrap(state.beginNextOperation())
        try state.finish(request, confirmed: true)
        storage.failWrites = true
        XCTAssertThrowsError(try state.setOptedIn(false))
        XCTAssertFalse(state.lifecycle.optedIn)
        XCTAssertNil(state.lifecycle.confirmedRevision)
        XCTAssertTrue(state.lifecycle.mayExistOnServer)
        // The failed write is not claimed durable and must be retried.
        XCTAssertTrue(try NativePushRecovery(profileID: profile, storage: storage).lifecycle.optedIn)
        storage.failWrites = false
        try state.setOptedIn(false)
        XCTAssertFalse(try NativePushRecovery(profileID: profile, storage: storage).lifecycle.optedIn)
    }
}

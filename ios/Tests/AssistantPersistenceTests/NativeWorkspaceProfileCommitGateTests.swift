#if canImport(Darwin)
import CryptoKit
import Darwin
import Foundation
import XCTest
@testable import AssistantPersistence

/// Synthetic signatures and a test-only flock/atomic-file provider. This does
/// not claim device Keychain behavior, OS rollback resistance or crash durability.
final class NativeWorkspaceProfileCommitGateTests: XCTestCase {
    private let origin = "https://fixture.example.invalid"
    private let connection = UUID(uuidString: "4490C22D-3B22-46CE-B1CB-1A60576D17D0")!
    private let sessionBinding = UUID(uuidString: "3E1FBB61-96E9-490C-BBBE-A35D9969E674")!
    private var root: URL!
    private var signer: Curve25519.Signing.PrivateKey!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("profile-commit-test-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        signer = Curve25519.Signing.PrivateKey()
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func binding(environment: String = "synthetic-env", generation: UInt64 = 0,
                         connectionID: UUID? = nil) throws -> NativeWorkspaceProfileBinding {
        try NativeWorkspaceProfileBinding(connectionID: connectionID ?? connection, environmentUTF8: Data(environment.utf8),
                                          origin: origin, sessionBinding: sessionBinding, generation: generation)
    }
    private var pinned: [String: Data] {
        // RFC 8410 Ed25519 SubjectPublicKeyInfo prefix.
        ["synthetic-key": Data([0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x21,0x00]) + signer.publicKey.rawRepresentation]
    }
    private func input(_ binding: NativeWorkspaceProfileBinding, counter: Int = 5, expires: Int = 1_000,
                       sessionEnvironment: String? = nil, badSignature: Bool = false) throws -> NativeWorkspaceProfileCommitInput {
        let assets = ["bootstrap.mjs": Data("bootstrap".utf8), "file-fetch.mjs": Data("file".utf8),
                      "renderer-client.mjs": Data("renderer".utf8)]
        let hashes = assets.mapValues { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }
        let manifest: [String: Any] = ["manifestVersion": 1, "releaseCounter": counter, "expiresAtMs": expires,
            "routePolicy": NativeWorkspaceProtocolProfile.core, "serverBundleSHA256": String(repeating: "a", count: 64),
            "assets": hashes, "fullWorkspace": false, "operations": []]
        let payload = try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
        var signature = try signer.signature(for: payload)
        if badSignature { signature[0] ^= 1 }
        let environment = try XCTUnwrap(String(data: binding.environmentUTF8, encoding: .utf8))
        let document: [String: Any] = ["environmentId": environment, "signed": ["v": 1, "algorithm": "Ed25519",
            "keyId": "synthetic-key", "payloadBase64": payload.base64EncodedString(), "signatureBase64": signature.base64EncodedString()]]
        let session = NativeWorkspaceSignedProfile.Session(kind: "session", via: "bearer", scopes: ["client"],
            environmentID: sessionEnvironment ?? environment, origin: binding.origin)
        return NativeWorkspaceProfileCommitInput(binding: binding, session: session,
            documentBytes: try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys]),
            assets: assets, bootstrapBytes: nil)
    }
    private func gate(_ store: any NativeWorkspaceProfileTransactionalStore, _ owner: TestProfileBindingOwner,
                      _ clock: TestProfileClock, minimum: Int64 = 1) -> NativeWorkspaceProfileCommitGate {
        NativeWorkspaceProfileCommitGate(store: store, authority: owner, clock: clock, pinnedKeys: pinned,
                                         mode: .sourceModules, appMinimum: minimum)
    }
    private func assertFailure(_ expected: NativeWorkspaceProfileCommitError,
                               _ action: () throws -> Void, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try action(), file: file, line: line) {
            XCTAssertEqual($0 as? NativeWorkspaceProfileCommitError, expected, file: file, line: line)
        }
    }

    func testUnconfiguredGateFailsClosed() throws {
        let b = try binding(); let i = try input(b)
        assertFailure(.unavailable) { _ = try NativeWorkspaceProfileCommitGate().verifyAndCommit(input: i) }
    }
    func testRealSignaturePersistsCounterAndTimeAcrossProviderRecreation() throws {
        let b = try binding(); let owner = TestProfileBindingOwner(b); let first = TestProfileFileStore(root: root)
        let receipt = try gate(first, owner, TestProfileClock([100, 101, 101])).verifyAndCommit(input: input(b, counter: 7))
        XCTAssertEqual(receipt.releaseCounter, 7); XCTAssertEqual(receipt.operations, [])
        XCTAssertFalse(receipt.fullWorkspace); XCTAssertFalse(receipt.runtimeAttestation)
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.stateURL.path))
        let reopened = TestProfileFileStore(root: root)
        let saved = try reopened.readState()
        XCTAssertEqual(saved.floors[b.scopeKey], 7); XCTAssertEqual(saved.clockHighWater, 101)
        assertFailure(.unverified) { _ = try gate(reopened, owner, TestProfileClock([102, 103])).verifyAndCommit(input: input(b, counter: 6)) }
        XCTAssertEqual(try reopened.readState().floors[b.scopeKey], 7)
    }
    func testEqualCounterAcceptedAndAppMinimumEnforced() throws {
        let b = try binding(); let owner = TestProfileBindingOwner(b); let store = TestProfileFileStore(root: root)
        _ = try gate(store, owner, TestProfileClock([10, 11, 11]), minimum: 5).verifyAndCommit(input: input(b, counter: 5))
        _ = try gate(store, owner, TestProfileClock([12, 13, 13]), minimum: 5).verifyAndCommit(input: input(b, counter: 5))
        assertFailure(.unverified) { _ = try gate(store, owner, TestProfileClock([14, 15]), minimum: 8).verifyAndCommit(input: input(b, counter: 7)) }
        XCTAssertEqual(try store.readState().floors[b.scopeKey], 5)
    }
    func testExactEnvironmentBytesAndConnectionAreSeparateScopes() throws {
        let composed = try binding(environment: "\u{00e9}"); let decomposed = try binding(environment: "e\u{0301}")
        let other = try binding(environment: "\u{00e9}", connectionID: UUID())
        XCTAssertNotEqual(composed.scopeKey, decomposed.scopeKey); XCTAssertNotEqual(composed.scopeKey, other.scopeKey)
        let owner = TestProfileBindingOwner(composed); let store = TestProfileFileStore(root: root)
        _ = try gate(store, owner, TestProfileClock([10, 10, 10])).verifyAndCommit(input: input(composed, counter: 9))
        owner.set(decomposed)
        _ = try gate(store, owner, TestProfileClock([11, 11, 11])).verifyAndCommit(input: input(decomposed, counter: 2))
        owner.set(other)
        _ = try gate(store, owner, TestProfileClock([12, 12, 12])).verifyAndCommit(input: input(other, counter: 3))
        let saved = try store.readState()
        XCTAssertEqual(saved.floors[composed.scopeKey], 9); XCTAssertEqual(saved.floors[decomposed.scopeKey], 2)
        XCTAssertEqual(saved.floors[other.scopeKey], 3)
    }
    func testRollbackAfterProviderRecreationRejectedWithoutChangingBytes() throws {
        let b = try binding(); let owner = TestProfileBindingOwner(b); let store = TestProfileFileStore(root: root)
        _ = try gate(store, owner, TestProfileClock([500, 501, 501])).verifyAndCommit(input: input(b))
        let before = try Data(contentsOf: store.stateURL)
        assertFailure(.clockRollback) { _ = try gate(TestProfileFileStore(root: root), owner, TestProfileClock([500])).verifyAndCommit(input: input(b)) }
        XCTAssertEqual(try Data(contentsOf: store.stateURL), before)
    }
    func testInvalidSignaturePersistsTimeButNeverCounter() throws {
        let b = try binding(); let owner = TestProfileBindingOwner(b); let store = TestProfileFileStore(root: root)
        assertFailure(.unverified) { _ = try gate(store, owner, TestProfileClock([100, 120])).verifyAndCommit(input: input(b, badSignature: true)) }
        let saved = try store.readState(); XCTAssertEqual(saved.clockHighWater, 120); XCTAssertNil(saved.floors[b.scopeKey])
    }
    func testGenerationChangesDuringVerificationCannotWriteTimeOrCounter() throws {
        let b = try binding(); let replacement = try binding(generation: 1)
        let owner = TestProfileBindingOwner(b); let store = TestProfileFileStore(root: root)
        let clock = TestProfileClock([100, 101]); clock.onRead = { if $0 == 2 { owner.set(replacement) } }
        assertFailure(.bindingChanged) { _ = try gate(store, owner, clock).verifyAndCommit(input: input(b)) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.stateURL.path))
    }
    func testDifferentNativeSessionEnvironmentCannotCommit() throws {
        let b = try binding(); let owner = TestProfileBindingOwner(b); let store = TestProfileFileStore(root: root)
        assertFailure(.bindingChanged) { _ = try gate(store, owner, TestProfileClock([100, 101])).verifyAndCommit(input: input(b, sessionEnvironment: "other")) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.stateURL.path))
    }
    func testNonClientSessionCannotWriteEvenTime() throws {
        let b = try binding(); let owner = TestProfileBindingOwner(b); let store = TestProfileFileStore(root: root)
        let signed = try input(b)
        let session = NativeWorkspaceSignedProfile.Session(kind: "session", via: "bearer", scopes: ["read"],
            environmentID: signed.session.environmentID, origin: signed.session.origin)
        let changed = NativeWorkspaceProfileCommitInput(binding: b, session: session, documentBytes: signed.documentBytes,
                                                         assets: signed.assets, bootstrapBytes: nil)
        assertFailure(.bindingChanged) { _ = try gate(store, owner, TestProfileClock([100, 101])).verifyAndCommit(input: changed) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.stateURL.path))
    }
    func testStorageWriteFailureCannotProduceReceipt() throws {
        let b = try binding(); let owner = TestProfileBindingOwner(b); let store = TestProfileFileStore(root: root)
        store.failWrites = true
        assertFailure(.storageUnavailable) { _ = try gate(store, owner, TestProfileClock([100, 101])).verifyAndCommit(input: input(b)) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.stateURL.path))
    }
    func testExpiryCrossedDuringRealVerificationDoesNotAdvanceCounter() throws {
        let b = try binding(); let owner = TestProfileBindingOwner(b); let store = TestProfileFileStore(root: root)
        assertFailure(.expired) { _ = try gate(store, owner, TestProfileClock([100, 105])).verifyAndCommit(input: input(b, expires: 105)) }
        let saved = try store.readState(); XCTAssertEqual(saved.clockHighWater, 105); XCTAssertNil(saved.floors[b.scopeKey])
    }
    func testExpiryDuringPersistenceRejectsReceiptWithoutUndoingFloor() throws {
        let b = try binding(); let owner = TestProfileBindingOwner(b)
        let store = TestProfileTypedStore(state: NativeWorkspaceProfileCommitState())
        let clock = TestProfileClock([100, 101, 105])
        clock.onRead = { if $0 == 3 { XCTAssertEqual(store.commits, 1) } }
        var receipt: NativeWorkspaceProfileCommittedReceipt?
        assertFailure(.expired) {
            receipt = try gate(store, owner, clock).verifyAndCommit(input: input(b, expires: 105))
        }
        XCTAssertNil(receipt); XCTAssertEqual(clock.readCount, 3)
        XCTAssertEqual(store.state.floors[b.scopeKey], 5)
        XCTAssertEqual(store.commits, 2)
        XCTAssertEqual(store.state.clockHighWater, 105)
        assertFailure(.clockRollback) {
            _ = try gate(store, owner, TestProfileClock([102, 103, 103])).verifyAndCommit(input: input(b, expires: 105))
        }
        XCTAssertEqual(store.state.clockHighWater, 105)
        XCTAssertEqual(store.commits, 2, "An expired profile must not revive on an older clock")
    }
    func testPostPersistenceUnavailableOrRolledBackClockCannotReturnReceipt() throws {
        let b = try binding(); let owner = TestProfileBindingOwner(b)
        for (values, failure) in [([Int64(100), 101], NativeWorkspaceProfileCommitError.clockUnavailable),
                                  ([100, 101, 99], .clockRollback)] {
            let store = TestProfileTypedStore(state: NativeWorkspaceProfileCommitState())
            var receipt: NativeWorkspaceProfileCommittedReceipt?
            assertFailure(failure) {
                receipt = try gate(store, owner, TestProfileClock(values)).verifyAndCommit(input: input(b))
            }
            XCTAssertNil(receipt); XCTAssertEqual(store.commits, 1)
            XCTAssertEqual(store.state.floors[b.scopeKey], 5)
        }
    }
    func testConnectionSessionGenerationAndLogoutDuringPersistenceRejectReceipt() throws {
        let b = try binding()
        let sessionChanged = try NativeWorkspaceProfileBinding(connectionID: b.connectionID,
            environmentUTF8: b.environmentUTF8, origin: b.origin, sessionBinding: UUID(), generation: b.generation)
        let replacements: [NativeWorkspaceProfileBinding?] = [try binding(connectionID: UUID()),
            sessionChanged, try binding(generation: 1), nil]
        for replacement in replacements {
            let owner = TestProfileBindingOwner(b)
            let store = TestProfileTypedStore(state: NativeWorkspaceProfileCommitState())
            store.onCommit = { owner.set(replacement) }
            var receipt: NativeWorkspaceProfileCommittedReceipt?
            assertFailure(.bindingChanged) {
                receipt = try gate(store, owner, TestProfileClock([100, 101])).verifyAndCommit(input: input(b))
            }
            XCTAssertNil(receipt); XCTAssertEqual(store.commits, 1)
            XCTAssertEqual(store.state.floors[b.scopeKey], 5)
        }
    }
    func testInvalidationDuringPostPersistenceClockReadRejectsReceipt() throws {
        let b = try binding(); let owner = TestProfileBindingOwner(b)
        let store = TestProfileTypedStore(state: NativeWorkspaceProfileCommitState())
        let clock = TestProfileClock([100, 101, 102])
        clock.onRead = { if $0 == 3 { owner.set(nil) } }
        assertFailure(.bindingChanged) { _ = try gate(store, owner, clock).verifyAndCommit(input: input(b)) }
        XCTAssertEqual(store.commits, 1)
    }
    func testPostPersistenceClockObservationWriteFailureCannotReturnReceipt() throws {
        let b = try binding(); let owner = TestProfileBindingOwner(b); let store = TestProfileFileStore(root: root)
        let clock = TestProfileClock([100, 101, 102])
        clock.onRead = { if $0 == 3 { store.failWrites = true } }
        assertFailure(.storageUnavailable) { _ = try gate(store, owner, clock).verifyAndCommit(input: input(b)) }
        XCTAssertEqual(try store.readState().floors[b.scopeKey], 5)
        XCTAssertEqual(try store.readState().clockHighWater, 101)
    }
    func testNewerFloorBetweenPersistenceAndTimeCheckpointRefusesOlderReceipt() throws {
        let b = try binding(); let owner = TestProfileBindingOwner(b); let store = TestProfileFileStore(root: root)
        let concurrent = TestProfileFileStore(root: root)
        let clock = TestProfileClock([100, 101, 103])
        clock.onRead = { if $0 == 3 {
            do {
                try concurrent.transaction { state in
                    state.floors[b.scopeKey] = 6; state.clockHighWater = 102
                }
            } catch { XCTFail("Synthetic concurrent commit failed") }
        } }
        assertFailure(.counterRollback) { _ = try gate(store, owner, clock).verifyAndCommit(input: input(b, counter: 5)) }
        XCTAssertEqual(try store.readState().floors[b.scopeKey], 6)
        XCTAssertEqual(try store.readState().clockHighWater, 103)
    }
    func testInvalidationDuringSecondPersistenceRejectsReceiptAndRetainsFloorAndTime() throws {
        let b = try binding(); let owner = TestProfileBindingOwner(b)
        let store = TestProfileTypedStore(state: NativeWorkspaceProfileCommitState())
        let clock = TestProfileClock([100, 101, 102])
        store.onCommit = {
            if store.commits == 2 {
                XCTAssertEqual(clock.readCount, 3)
                owner.set(nil)
            }
        }
        defer { store.onCommit = nil }
        var receipt: NativeWorkspaceProfileCommittedReceipt?
        assertFailure(.bindingChanged) {
            receipt = try gate(store, owner, clock).verifyAndCommit(input: input(b))
        }
        XCTAssertNil(receipt); XCTAssertEqual(store.commits, 2)
        XCTAssertEqual(clock.readCount, 3)
        XCTAssertEqual(store.state.floors, [b.scopeKey: 5])
        XCTAssertEqual(store.state.clockHighWater, 102)
    }
    func testNewerClockHighWaterBeforeFinalCheckpointRejectsReceiptAndPreservesTime() throws {
        let b = try binding(); let owner = TestProfileBindingOwner(b)
        let store = TestProfileFileStore(root: root), concurrent = TestProfileFileStore(root: root)
        let clock = TestProfileClock([100, 101, 103])
        var advanced = false
        clock.onRead = { if $0 == 3 {
            do {
                try concurrent.transaction { state in
                    XCTAssertEqual(state.floors[b.scopeKey], 5)
                    XCTAssertEqual(state.clockHighWater, 101)
                    state.clockHighWater = 104
                }
                advanced = true
            } catch { XCTFail("Synthetic concurrent time checkpoint failed") }
        } }
        var receipt: NativeWorkspaceProfileCommittedReceipt?
        assertFailure(.clockRollback) {
            receipt = try gate(store, owner, clock).verifyAndCommit(input: input(b))
        }
        XCTAssertTrue(advanced); XCTAssertNil(receipt)
        XCTAssertEqual(clock.readCount, 3)
        let saved = try TestProfileFileStore(root: root).readState()
        XCTAssertEqual(saved.floors, [b.scopeKey: 5])
        XCTAssertEqual(saved.clockHighWater, 104)
    }
    func testFullFloorTableRejectsNewScopeButPreservesTimeAndExistingScope() throws {
        let existing = try binding(environment: "capacity-existing")
        let new = try binding(environment: "capacity-new")
        var seeded = NativeWorkspaceProfileCommitState()
        seeded.clockHighWater = 99
        seeded.floors[existing.scopeKey] = 4
        for index in 0..<4095 {
            let occupied = try binding(environment: "capacity-\(index)")
            seeded.floors[occupied.scopeKey] = 1
        }
        XCTAssertEqual(seeded.floors.count, 4096)
        XCTAssertTrue(seeded.isValid()); XCTAssertNil(seeded.floors[new.scopeKey])
        let store = TestProfileFileStore(root: root)
        try store.transaction { $0 = seeded }
        let owner = TestProfileBindingOwner(new), clock = TestProfileClock([100, 101])
        var receipt: NativeWorkspaceProfileCommittedReceipt?
        assertFailure(.storageUnavailable) {
            receipt = try gate(store, owner, clock).verifyAndCommit(input: input(new))
        }
        XCTAssertNil(receipt); XCTAssertEqual(clock.readCount, 2)
        let reopened = TestProfileFileStore(root: root)
        let refused = try reopened.readState()
        XCTAssertEqual(refused.floors, seeded.floors)
        XCTAssertNil(refused.floors[new.scopeKey])
        XCTAssertEqual(refused.clockHighWater, 101)

        owner.set(existing)
        let accepted = try gate(reopened, owner, TestProfileClock([102, 103, 104]))
            .verifyAndCommit(input: input(existing, counter: 5))
        XCTAssertEqual(accepted.releaseCounter, 5)
        var expectedFloors = seeded.floors
        expectedFloors[existing.scopeKey] = 5
        let saved = try TestProfileFileStore(root: root).readState()
        XCTAssertEqual(saved.floors, expectedFloors)
        XCTAssertEqual(saved.floors.count, 4096); XCTAssertNil(saved.floors[new.scopeKey])
        XCTAssertEqual(saved.clockHighWater, 104)
    }
    func testClockFallsDuringVerificationPersistsFirstObservationOnly() throws {
        let b = try binding(); let owner = TestProfileBindingOwner(b); let store = TestProfileFileStore(root: root)
        assertFailure(.clockRollback) { _ = try gate(store, owner, TestProfileClock([100, 99])).verifyAndCommit(input: input(b)) }
        let saved = try store.readState(); XCTAssertEqual(saved.clockHighWater, 100); XCTAssertNil(saved.floors[b.scopeKey])
    }
    func testMalformedPersistedDataFailsClosedInsteadOfReset() throws {
        let b = try binding(); let owner = TestProfileBindingOwner(b); let store = TestProfileFileStore(root: root)
        try Data("not-json".utf8).write(to: store.stateURL)
        assertFailure(.storageUnavailable) { _ = try gate(store, owner, TestProfileClock([100, 101])).verifyAndCommit(input: input(b)) }
        XCTAssertEqual(try Data(contentsOf: store.stateURL), Data("not-json".utf8))
    }
    func testStaleBindingBeforeVerificationWritesNothing() throws {
        let b = try binding(); let owner = TestProfileBindingOwner(try binding(generation: 1)); let store = TestProfileFileStore(root: root)
        assertFailure(.bindingChanged) { _ = try gate(store, owner, TestProfileClock([100, 101])).verifyAndCommit(input: input(b)) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.stateURL.path))
    }
    func testLogoutAndNewSessionPreserveOriginalConnectionFloor() throws {
        let b = try binding(); let owner = TestProfileBindingOwner(b); let store = TestProfileFileStore(root: root)
        _ = try gate(store, owner, TestProfileClock([10, 11, 11])).verifyAndCommit(input: input(b, counter: 9))
        owner.set(nil)
        assertFailure(.bindingChanged) { _ = try gate(store, owner, TestProfileClock([12, 13])).verifyAndCommit(input: input(b)) }
        let freshSession = try NativeWorkspaceProfileBinding(connectionID: b.connectionID, environmentUTF8: b.environmentUTF8,
            origin: b.origin, sessionBinding: UUID(), generation: 1)
        owner.set(freshSession)
        let reopened = TestProfileFileStore(root: root)
        assertFailure(.unverified) { _ = try gate(reopened, owner, TestProfileClock([14, 15])).verifyAndCommit(input: input(freshSession, counter: 8)) }
        XCTAssertEqual(try reopened.readState().floors[b.scopeKey], 9)
    }
    func testClockBecomesUnavailablePersistsInitialTrustedObservationOnly() throws {
        let b = try binding(); let owner = TestProfileBindingOwner(b); let store = TestProfileFileStore(root: root)
        assertFailure(.clockUnavailable) { _ = try gate(store, owner, TestProfileClock([100])).verifyAndCommit(input: input(b)) }
        let state = try store.readState(); XCTAssertEqual(state.clockHighWater, 100); XCTAssertNil(state.floors[b.scopeKey])
        assertFailure(.clockRollback) { _ = try gate(store, owner, TestProfileClock([99])).verifyAndCommit(input: input(b)) }
    }
    func testChangedAssetCannotProduceVerifiedReceipt() throws {
        let b = try binding(); let owner = TestProfileBindingOwner(b); let store = TestProfileFileStore(root: root)
        let signed = try input(b)
        var modified = signed.assets; modified["bootstrap.mjs"] = Data("changed".utf8)
        let tampered = NativeWorkspaceProfileCommitInput(binding: signed.binding, session: signed.session,
            documentBytes: signed.documentBytes, assets: modified, bootstrapBytes: signed.bootstrapBytes)
        assertFailure(.unverified) { _ = try gate(store, owner, TestProfileClock([100, 101])).verifyAndCommit(input: tampered) }
        XCTAssertNil(try store.readState().floors[b.scopeKey])
    }
    func testMissingPersistedTimeCannotBecomeFreshState() throws {
        let b = try binding(); let owner = TestProfileBindingOwner(b); let store = TestProfileFileStore(root: root)
        let invalid = Data("{\"version\":1,\"floors\":{}}".utf8)
        try invalid.write(to: store.stateURL)
        assertFailure(.storageUnavailable) { _ = try gate(store, owner, TestProfileClock([100, 101])).verifyAndCommit(input: input(b)) }
        XCTAssertEqual(try Data(contentsOf: store.stateURL), invalid)
    }
    func testClassicRealSignatureReceiptExposesOnlyArtifactDigest() throws {
        let b = try binding(); let owner = TestProfileBindingOwner(b); let store = TestProfileFileStore(root: root)
        let assets = ["bootstrap.mjs": Data("source bootstrap".utf8), "file-fetch.mjs": Data("source file".utf8),
                      "renderer-client.mjs": Data("source renderer".utf8)]
        func digest(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
        let source = "globalThis.syntheticClassic = true;"
        var bytes = Data(source.utf8)
        let manifest: [String: Any] = ["manifestVersion": 2, "releaseCounter": 3, "expiresAtMs": 1_000,
            "routePolicy": NativeWorkspaceProtocolProfile.core, "serverBundleSHA256": String(repeating: "a", count: 64),
            "assets": assets.mapValues(digest), "fullWorkspace": false, "operations": [],
            "bootstrap": ["format": "classic-iife", "name": "bootstrap-iife.js", "bytes": bytes.count,
                          "sha256": digest(bytes), "globalName": "WorkspaceBootstrapCandidate",
                          "sourceAssets": ["bootstrap.mjs", "file-fetch.mjs", "renderer-client.mjs"]]]
        let payload = try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
        let document: [String: Any] = ["environmentId": "synthetic-env", "signed": ["v": 1, "algorithm": "Ed25519",
            "keyId": "synthetic-key", "payloadBase64": payload.base64EncodedString(),
            "signatureBase64": try signer.signature(for: payload).base64EncodedString()]]
        let session = NativeWorkspaceSignedProfile.Session(kind: "session", via: "bearer", scopes: ["client"],
                                                             environmentID: "synthetic-env", origin: origin)
        let input = NativeWorkspaceProfileCommitInput(binding: b, session: session,
            documentBytes: try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys]),
            assets: assets, bootstrapBytes: bytes)
        let classic = NativeWorkspaceProfileCommitGate(store: store, authority: owner, clock: TestProfileClock([100, 101, 101]),
            pinnedKeys: pinned, mode: .classicIIFE, appMinimum: 1)
        let receipt = try classic.verifyAndCommit(input: input)
        bytes[0] ^= 1
        XCTAssertEqual(receipt.bootstrapSHA256, digest(Data(source.utf8)))
        XCTAssertEqual(receipt.operations, []); XCTAssertFalse(receipt.fullWorkspace); XCTAssertFalse(receipt.runtimeAttestation)
    }
    func testTypedStateWithFloorButNoClockFailsWithoutCommit() throws {
        let b = try binding(); let owner = TestProfileBindingOwner(b)
        var state = NativeWorkspaceProfileCommitState()
        XCTAssertTrue(state.isValid(), "A fresh state may have no trusted-time observation")
        state.floors[b.scopeKey] = 8
        XCTAssertFalse(state.isValid(), "A persisted floor cannot exist without a time high-water")
        let store = TestProfileTypedStore(state: state)
        let clock = TestProfileClock([100, 101])
        var receipt: NativeWorkspaceProfileCommittedReceipt?
        assertFailure(.storageUnavailable) {
            receipt = try gate(store, owner, clock).verifyAndCommit(input: input(b))
        }
        XCTAssertEqual(clock.readCount, 0, "The gate must reject corrupt typed state before consulting time")
        XCTAssertEqual(store.commits, 0)
        XCTAssertEqual(store.state, state)
        XCTAssertNil(receipt)
    }
    func testConcurrentOlderCommitSeesLatestFloorAcrossProviderInstances() throws {
        let b = try binding()
        // Both bindings are immutable in this test. Separate owner locks isolate
        // the shared file lock; production selection changes still require one
        // common authority, as required by the gate's binding contract.
        let newerOwner = TestProfileBindingOwner(b), olderOwner = TestProfileBindingOwner(b)
        let first = TestProfileFileStore(root: root), second = TestProfileFileStore(root: root)
        let newer = try input(b, counter: 11), older = try input(b, counter: 10)
        let entered = DispatchSemaphore(value: 0), contended = DispatchSemaphore(value: 0)
        let group = DispatchGroup(), results = TestProfileConcurrentResults()
        second.onContended = { contended.signal() }
        let clock = TestProfileClock([100, 100, 100]); clock.onRead = { n in
            if n == 1 {
                entered.signal()
                results.setContended(contended.wait(timeout: .now() + 5) == .success)
            }
        }
        group.enter(); DispatchQueue.global().async {
            defer { group.leave() }
            do { _ = try self.gate(first, newerOwner, clock).verifyAndCommit(input: newer); results.setNewSuccess() }
            catch { results.setNewFailure() }
        }
        XCTAssertEqual(entered.wait(timeout: .now() + 5), .success)
        group.enter(); DispatchQueue.global().async {
            defer { group.leave() }
            do { _ = try self.gate(second, olderOwner, TestProfileClock([100, 100, 100])).verifyAndCommit(input: older); results.setOldSuccess() }
            catch { results.setOldError(error as? NativeWorkspaceProfileCommitError) }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 10), .success)
        XCTAssertTrue(results.sawContention, "Older transaction must encounter the held OS flock")
        XCTAssertTrue(results.newSucceeded); XCTAssertFalse(results.oldSucceeded); XCTAssertEqual(results.oldError, .unverified)
        XCTAssertEqual(try second.readState().floors[b.scopeKey], 11)
    }
}

private final class TestProfileBindingOwner: NativeWorkspaceProfileBindingAuthority {
    private let lock = NSRecursiveLock()
    private var binding: NativeWorkspaceProfileBinding?
    init(_ binding: NativeWorkspaceProfileBinding) { self.binding = binding }
    func set(_ value: NativeWorkspaceProfileBinding?) { lock.lock(); defer { lock.unlock() }; binding = value }
    func withLockedBinding<T>(_ body: (_ current: () -> NativeWorkspaceProfileBinding?) throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        return try body { self.binding }
    }
}
private final class TestProfileClock: NativeWorkspaceProfileTrustedClock {
    private let lock = NSLock(); private let values: [Int64]; private var index = 0
    var onRead: ((Int) -> Void)?
    init(_ values: [Int64]) { self.values = values }
    var readCount: Int { lock.lock(); defer { lock.unlock() }; return index }
    func nowMilliseconds() throws -> Int64 {
        lock.lock(); let i = index; index += 1; let hook = onRead; lock.unlock()
        guard i < values.count else { throw NSError(domain: "synthetic", code: 1) }
        hook?(i + 1); return values[i]
    }
}
private final class TestProfileConcurrentResults {
    private let lock = NSLock(); private var newer = false, older = false, contended = false
    private var oldFailure: NativeWorkspaceProfileCommitError?
    func setContended(_ value: Bool) { lock.lock(); defer { lock.unlock() }; contended = value }
    var sawContention: Bool { lock.lock(); defer { lock.unlock() }; return contended }
    func setNewSuccess() { lock.lock(); defer { lock.unlock() }; newer = true }
    func setNewFailure() { lock.lock(); defer { lock.unlock() }; newer = false }
    func setOldSuccess() { lock.lock(); defer { lock.unlock() }; older = true }
    func setOldError(_ e: NativeWorkspaceProfileCommitError?) { lock.lock(); defer { lock.unlock() }; oldFailure = e }
    var newSucceeded: Bool { lock.lock(); defer { lock.unlock() }; return newer }
    var oldSucceeded: Bool { lock.lock(); defer { lock.unlock() }; return older }
    var oldError: NativeWorkspaceProfileCommitError? { lock.lock(); defer { lock.unlock() }; return oldFailure }
}

/// Deliberately returns a typed corrupt state rather than relying on JSON or
/// the file fixture to detect corruption before the gate validates it.
private final class TestProfileTypedStore: NativeWorkspaceProfileTransactionalStore {
    private(set) var state: NativeWorkspaceProfileCommitState
    private(set) var commits = 0
    var onCommit: (() -> Void)?
    init(state: NativeWorkspaceProfileCommitState) { self.state = state }
    func transaction<T>(_ operation: (inout NativeWorkspaceProfileCommitState) throws -> T) throws -> T {
        var candidate = state
        let result = try operation(&candidate)
        state = candidate; commits += 1
        onCommit?()
        return result
    }
}

/// Test evidence only. A single stable lock file serializes all test instances;
/// the state file is replaced atomically. This is not a trusted production store
/// and does not claim crash durability, reinstall protection or OS rollback proof.
private final class TestProfileFileStore: NativeWorkspaceProfileTransactionalStore {
    let stateURL: URL; private let lockURL: URL
    var failWrites = false
    var onContended: (() -> Void)?
    init(root: URL) { stateURL = root.appendingPathComponent("profile-test-state.json"); lockURL = root.appendingPathComponent("profile-test.lock") }
    func transaction<T>(_ operation: (inout NativeWorkspaceProfileCommitState) throws -> T) throws -> T {
        let fd = open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600))
        guard fd >= 0 else { throw NSError(domain: "synthetic", code: 1) }
        defer { close(fd) }
        if let onContended {
            if flock(fd, LOCK_EX | LOCK_NB) != 0 {
                guard errno == EWOULDBLOCK || errno == EAGAIN else { throw NSError(domain: "synthetic", code: 2) }
                onContended()
                guard flock(fd, LOCK_EX) == 0 else { throw NSError(domain: "synthetic", code: 2) }
            }
        } else {
            guard flock(fd, LOCK_EX) == 0 else { throw NSError(domain: "synthetic", code: 2) }
        }
        defer { _ = flock(fd, LOCK_UN) }
        var state: NativeWorkspaceProfileCommitState
        if FileManager.default.fileExists(atPath: stateURL.path) {
            let data = try Data(contentsOf: stateURL)
            guard data.count <= 1_000_000 else { throw NSError(domain: "synthetic", code: 3) }
            state = try JSONDecoder().decode(NativeWorkspaceProfileCommitState.self, from: data)
            guard state.clockHighWater != nil else { throw NSError(domain: "synthetic", code: 5) }
        } else { state = NativeWorkspaceProfileCommitState() }
        let result = try operation(&state)
        guard state.isValid(), !failWrites else { throw NSError(domain: "synthetic", code: 4) }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(state).write(to: stateURL, options: .atomic)
        return result
    }
    func readState() throws -> NativeWorkspaceProfileCommitState {
        try JSONDecoder().decode(NativeWorkspaceProfileCommitState.self, from: Data(contentsOf: stateURL))
    }
}
#endif

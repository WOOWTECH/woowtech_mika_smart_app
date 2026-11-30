import Foundation
import XCTest
@testable import AssistantPersistence

final class NativePushLifecycleTests: XCTestCase {
    private func ready(_ model: inout NativePushLifecycle, revision: UUID) {
        model.setTransportAvailable(true)
        model.setOptedIn(true)
        model.setAuthorization(.allowed)
        model.setTokenRevision(revision)
    }

    func testOptInAndPermissionAreRequiredAndRegistrationIsNotDelivery() throws {
        var model = NativePushLifecycle()
        model.setTransportAvailable(true)
        let revision = UUID()
        model.setTokenRevision(revision)
        model.setAuthorization(.allowed)
        XCTAssertNil(model.beginNextOperation())
        model.setOptedIn(true)
        let operation = try XCTUnwrap(model.beginNextOperation())
        XCTAssertTrue(model.mayExistOnServer) // Must be persisted before dispatch.
        XCTAssertNil(model.confirmedRevision)
        XCTAssertNil(model.beginNextOperation())
        model.finish(operation, confirmed: true)
        XCTAssertEqual(model.confirmedRevision, revision)
        XCTAssertNil(model.beginNextOperation())
    }

    func testDisableDuringRegisterRequiresCleanupEvenAfterLateSuccess() throws {
        var model = NativePushLifecycle()
        ready(&model, revision: UUID())
        let register = try XCTUnwrap(model.beginNextOperation())
        model.setOptedIn(false)
        model.setOptedIn(true)
        model.finish(register, confirmed: true)
        XCTAssertNil(model.confirmedRevision)
        guard case .revoke = try XCTUnwrap(model.beginNextOperation()) else { return XCTFail("expected cleanup") }
    }

    func testRotationAndPermissionLossRequireConfirmedRevocationBeforeNewRegister() throws {
        var model = NativePushLifecycle()
        let first = UUID(), second = UUID()
        ready(&model, revision: first)
        let registration = try XCTUnwrap(model.beginNextOperation())
        model.finish(registration, confirmed: true)
        model.setTokenRevision(second)
        let revoke = try XCTUnwrap(model.beginNextOperation())
        guard case .revoke = revoke else { return XCTFail("expected revoke") }
        model.finish(revoke, confirmed: false)
        XCTAssertTrue(model.mayExistOnServer)
        let retry = try XCTUnwrap(model.beginNextOperation())
        model.finish(revoke, confirmed: true) // stale response cannot finish retry
        XCTAssertEqual(model.inFlight, retry)
        model.finish(retry, confirmed: true)
        let replacement = try XCTUnwrap(model.beginNextOperation())
        guard case .register(_, let revision) = replacement else { return XCTFail("expected replacement") }
        XCTAssertEqual(revision, second)
        model.setAuthorization(.denied)
        model.finish(replacement, confirmed: true)
        XCTAssertNil(model.confirmedRevision)
        guard case .revoke = try XCTUnwrap(model.beginNextOperation()) else { return XCTFail("expected revoke") }
    }

    func testAmbiguousRegistrationAndRestartRemainCleanupPending() throws {
        var model = NativePushLifecycle()
        ready(&model, revision: UUID())
        let registration = try XCTUnwrap(model.beginNextOperation())
        model.finish(registration, confirmed: false)
        XCTAssertTrue(model.mayExistOnServer)
        var restored = NativePushLifecycle(mayExistOnServer: model.mayExistOnServer)
        XCTAssertFalse(restored.optedIn)
        XCTAssertNil(restored.beginNextOperation())
        restored.setTransportAvailable(true)
        let revoke = try XCTUnwrap(restored.beginNextOperation())
        restored.finish(revoke, confirmed: false)
        XCTAssertTrue(restored.mayExistOnServer)
        let retry = try XCTUnwrap(restored.beginNextOperation())
        restored.finish(retry, confirmed: true)
        XCTAssertFalse(restored.mayExistOnServer)
        XCTAssertNil(restored.beginNextOperation())
    }

    func testRotationDuringRegisterAndSeparateServiceIsolation() throws {
        var first = NativePushLifecycle(), second = NativePushLifecycle()
        let old = UUID(), new = UUID(), other = UUID()
        ready(&first, revision: old)
        ready(&second, revision: other)
        let oldRequest = try XCTUnwrap(first.beginNextOperation())
        let otherRequest = try XCTUnwrap(second.beginNextOperation())
        first.setTokenRevision(new)
        first.finish(oldRequest, confirmed: true)
        second.finish(otherRequest, confirmed: true)
        XCTAssertNil(first.confirmedRevision)
        XCTAssertEqual(second.confirmedRevision, other)
        guard case .revoke = try XCTUnwrap(first.beginNextOperation()) else { return XCTFail("expected cleanup") }
        XCTAssertNil(second.beginNextOperation())
    }

    func testCapabilityLossBlocksDispatchAndInvalidatesLateRegistration() throws {
        var model = NativePushLifecycle()
        ready(&model, revision: UUID())
        let register = try XCTUnwrap(model.beginNextOperation())
        model.setTransportAvailable(false)
        model.finish(register, confirmed: true)
        XCTAssertNil(model.confirmedRevision)
        XCTAssertTrue(model.mayExistOnServer)
        XCTAssertNil(model.beginNextOperation())
        model.setTransportAvailable(true)
        guard case .revoke = try XCTUnwrap(model.beginNextOperation()) else { return XCTFail("expected cleanup") }
    }

    func testConsentAndPermissionCannotOpenTransportGate() throws {
        var model = NativePushLifecycle()
        model.setOptedIn(true)
        model.setAuthorization(.allowed)
        model.setTokenRevision(UUID())
        XCTAssertNil(model.beginNextOperation())
        XCTAssertFalse(model.mayExistOnServer)
        model.setTransportAvailable(true)
        guard case .register = try XCTUnwrap(model.beginNextOperation()) else { return XCTFail("expected registration") }
    }

    func testReopenedGateCannotValidateAnEarlierRegistration() throws {
        var model = NativePushLifecycle()
        ready(&model, revision: UUID())
        let registration = try XCTUnwrap(model.beginNextOperation())
        model.setTransportAvailable(false)
        model.setTransportAvailable(true)
        model.finish(registration, confirmed: true)
        XCTAssertNil(model.confirmedRevision)
        guard case .revoke = try XCTUnwrap(model.beginNextOperation()) else { return XCTFail("expected cleanup") }
    }
}

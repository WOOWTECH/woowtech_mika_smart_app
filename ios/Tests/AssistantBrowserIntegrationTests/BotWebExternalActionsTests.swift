#if DEBUG && targetEnvironment(simulator) && canImport(WoowAssistant)
import Foundation
import XCTest
@testable import WoowAssistant

/// Synthetic authority/clock tests, without WebKit, OS opening or networking.
@MainActor final class BotWebExternalActionsTests: XCTestCase {
    func testConfirmationAndHandoffAreEachSingleUse() throws {
        let f = Fixture()
        let pending = try f.offer(.open)
        let taken = try XCTUnwrap(f.gate.take(pending.id, kind: .open, binding: f.binding, selected: true))
        XCTAssertNil(f.gate.pending, "Consume before any synchronous side effect/reentry")
        XCTAssertNil(f.gate.take(pending.id, kind: .open, binding: f.binding, selected: true))
        XCTAssertTrue(f.gate.finish(taken, binding: f.binding, selected: true))
        XCTAssertFalse(f.gate.finish(taken, binding: f.binding, selected: true))
    }

    func testReplacementAndStaleCancelCannotAuthorizeOrRemoveNewAction() throws {
        let f = Fixture()
        let old = try f.offer(.open)
        let newer = try f.offer(.download) // deliberately the SAME destination
        f.gate.cancel(old.id)
        XCTAssertNil(f.gate.take(old.id, kind: .open, binding: f.binding, selected: true))
        XCTAssertEqual(f.gate.pending?.id, newer.id)
        let ticket = try XCTUnwrap(f.gate.take(newer.id, kind: .download, binding: f.binding, selected: true))
        XCTAssertTrue(f.gate.finish(ticket, binding: f.binding, selected: true))
    }

    func testReplacementRevokesPreviouslyTakenHandoffEvenForSameURL() throws {
        let f = Fixture()
        let old = try f.takeDownload()
        let next = try f.offer(.download)
        XCTAssertFalse(f.gate.finish(old, binding: f.binding, selected: true))
        XCTAssertEqual(f.gate.pending?.id, next.id)
    }

    func testCancelAndWrongKindCannotBeReconfirmed() throws {
        let f = Fixture()
        let cancelled = try f.offer(.open)
        f.gate.cancel(cancelled.id)
        XCTAssertNil(f.gate.take(cancelled.id, kind: .open, binding: f.binding, selected: true))
        let wrong = try f.offer(.download)
        XCTAssertNil(f.gate.take(wrong.id, kind: .open, binding: f.binding, selected: true))
        XCTAssertNil(f.gate.take(wrong.id, kind: .download, binding: f.binding, selected: true))
    }

    func testNavigationUsesEpochNotURLAndRejectsOldCommit() throws {
        let f = Fixture()
        let old = try f.takeDownload(), context = f.gate.context
        f.gate.navigationStarted()
        f.gate.navigationCommitted(context.document)
        XCTAssertFalse(f.gate.ready)
        XCTAssertNil(f.gate.offer(.open, url: f.url, source: context, trustedMainFrame: true, selected: true))
        f.gate.navigationCommitted(f.gate.document)
        XCTAssertTrue(f.gate.ready)
        XCTAssertFalse(f.gate.finish(old, binding: f.binding, selected: true))
        XCTAssertNil(f.gate.offer(.open, url: f.url, source: context, trustedMainFrame: true, selected: true))
        XCTAssertNotEqual(try f.offer(.download).context.document, context.document)
    }

    func testPolicyDecisionRevokesImmediatelyAndRedirectCanCommitCurrentGeneration() throws {
        let f = Fixture()
        let pending = try f.offer(.open)
        f.gate.navigationPermitted()
        XCTAssertFalse(f.gate.ready)
        XCTAssertNil(f.gate.take(pending.id, kind: .open, binding: f.binding, selected: true))
        f.gate.navigationStarted()
        let generation = f.gate.document
        f.gate.navigationPermitted() // redirect policy, no additional didStart
        XCTAssertEqual(f.gate.document, generation)
        f.gate.navigationCommitted(generation)
        XCTAssertTrue(f.gate.ready)
        XCTAssertNotNil(try f.offer(.open))
    }

    func testInactiveBackgroundAndLeaveRevokeWithoutRevivingOnReturn() throws {
        for leave in [false, true] {
            let f = Fixture()
            let old = try f.takeDownload()
            if leave { f.gate.setVisible(false) } else { f.gate.setActive(false) }
            XCTAssertNil(f.gate.offer(.open, url: f.url, source: f.gate.context, trustedMainFrame: true, selected: true))
            f.gate.setVisible(true); f.gate.setActive(true)
            XCTAssertTrue(f.gate.ready)
            XCTAssertFalse(f.gate.finish(old, binding: f.binding, selected: true))
            XCTAssertNotNil(try f.offer(.open))
        }
    }

    func testSelectionMustStillMatchAtTakeAndAtHandoff() throws {
        let f = Fixture()
        let action = try f.offer(.open)
        XCTAssertNil(f.gate.take(action.id, kind: .open, binding: f.binding, selected: false))
        XCTAssertNil(f.gate.take(action.id, kind: .open, binding: f.binding, selected: true))
        let ticket = try f.takeDownload()
        XCTAssertFalse(f.gate.finish(ticket, binding: f.binding, selected: false))
        XCTAssertFalse(f.gate.finish(ticket, binding: f.binding, selected: true))
    }

    func testServiceProfileAndWebViewBindingsAreIndependent() throws {
        let f = Fixture(), otherView = NSObject()
        let others: [BotWebExternalActions.Binding] = [
            .init(service: UUID(), profile: f.binding.profile, webView: f.binding.webView),
            .init(service: f.binding.service, profile: UUID(), webView: f.binding.webView),
            .init(service: f.binding.service, profile: f.binding.profile, webView: ObjectIdentifier(otherView))
        ]
        for other in others {
            let action = try f.offer(.open)
            XCTAssertNil(f.gate.take(action.id, kind: .open, binding: other, selected: true))
            let ticket = try f.takeDownload()
            XCTAssertFalse(f.gate.finish(ticket, binding: other, selected: true))
        }
    }

    func testDeadlineAppliesToConfirmationAndLateHandoff() throws {
        let f = Fixture()
        let pending = try f.offer(.open)
        f.clock.value += BotWebExternalActions.lifetime
        XCTAssertNil(f.gate.take(pending.id, kind: .open, binding: f.binding, selected: true))
        let download = try f.takeDownload()
        f.clock.value += BotWebExternalActions.lifetime
        XCTAssertFalse(f.gate.finish(download, binding: f.binding, selected: true))
        let fresh = try f.takeDownload()
        f.clock.value += BotWebExternalActions.lifetime - 1
        XCTAssertTrue(f.gate.finish(fresh, binding: f.binding, selected: true))
    }

    func testEndIsPermanentAndRejectsOutstandingHandoff() throws {
        let f = Fixture()
        let ticket = try f.takeDownload()
        f.gate.end(); f.gate.setVisible(true); f.gate.setActive(true)
        f.gate.navigationCommitted(f.gate.document)
        XCTAssertFalse(f.gate.ready)
        XCTAssertFalse(f.gate.finish(ticket, binding: f.binding, selected: true))
        XCTAssertNil(f.gate.offer(.open, url: f.url, source: f.gate.context, trustedMainFrame: true, selected: true))
    }

    func testOfferRequiresTrustedMainFrameSelectedCommittedAndHTTPS() throws {
        let f = Fixture()
        XCTAssertNil(f.gate.offer(.open, url: f.url, source: f.gate.context, trustedMainFrame: false, selected: true))
        XCTAssertNil(f.gate.offer(.open, url: f.url, source: f.gate.context, trustedMainFrame: true, selected: false))
        let invalid = ["http://files.example.invalid/f", "https://user:pass@files.example.invalid/f",
                       "data:text/plain,fake", "https://files.example.invalid/" + String(repeating: "x", count: 2048)]
        for text in invalid {
            XCTAssertNil(f.gate.offer(.open, url: try XCTUnwrap(URL(string: text)), source: f.gate.context,
                                     trustedMainFrame: true, selected: true))
        }
        f.gate.navigationStarted()
        XCTAssertNil(f.gate.offer(.open, url: f.url, source: f.gate.context, trustedMainFrame: true, selected: true))
    }

    @MainActor private final class Clock { var value: TimeInterval = 1_000 }
    @MainActor private final class Fixture {
        let view = NSObject(), clock = Clock()
        let binding: BotWebExternalActions.Binding
        let gate: BotWebExternalActions
        let url = URL(string: "https://files.example.invalid/synthetic.csv")!
        init() {
            binding = .init(service: UUID(), profile: UUID(), webView: ObjectIdentifier(view))
            let clock = clock
            gate = BotWebExternalActions(binding: binding, now: { clock.value })
            gate.setActive(true); gate.setVisible(true); gate.navigationCommitted(gate.document)
        }
        func offer(_ kind: BotWebExternalActions.Kind) throws -> BotWebExternalActions.Action {
            try XCTUnwrap(gate.offer(kind, url: url, source: gate.context, trustedMainFrame: true, selected: true))
        }
        func takeDownload() throws -> BotWebExternalActions.Action {
            let action = try offer(.download)
            return try XCTUnwrap(gate.take(action.id, kind: .download, binding: binding, selected: true))
        }
    }
}
#endif

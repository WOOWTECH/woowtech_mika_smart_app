#if os(iOS) && canImport(WebKit)
import AssistantPersistence
import Foundation
import UIKit
import WebKit
import XCTest
@testable import WoowAssistant

/// Hosted, local real WK callbacks; no URLSession, server, TLS exception, cookie,
/// Keychain, renderer asset or production profile is used. The synthetic native
/// verifier/receiver below is NOT evidence of a deployed server or a dispatcher.
@MainActor final class NativeWorkspaceWebKitAdapterTests: XCTestCase {
    private typealias Adapter = NativeWorkspaceWebKitAdapter
    private enum FixtureError: Error { case deadline, missingNavigation, nativeState(String) }

    func testPreparedCandidateRequiresUserActionForAllMedia() throws {
        let host = try Host(preload: true); defer { host.close() }
        XCTAssertEqual(host.webView.configuration.mediaTypesRequiringUserActionForPlayback, .all)
        XCTAssertNil(host.webView.url)
        XCTAssertEqual(host.gate.helloCalls, 0)
        XCTAssertEqual(host.gate.operationCalls, 0)
    }

    func testDocumentStartHelloWaitsForExactCommitWhileStillLoading() async throws {
        let host = try Host(preload: true); defer { host.close() }
        do {
            host.checkpoint = "initial load"
            try host.startPreload()
            host.checkpoint = "commit/subframe/hello admission"
            try await host.waitForQueuedDocumentStartHello()
            host.checkpoint = "precommit documentStart assertions"
            XCTAssertEqual(host.gate.helloCalls, 0)
            XCTAssertEqual(host.gate.operationCalls, 0)
            try await assertJavaScript(host, "window.fixtureStartState", equals: "loading")
            try await assertJavaScript(host, "String(window.fixtureStartBeforeBody)", equals: "true")
            try await assertJavaScript(host, "String(window.fixtureBootstrapSawTransport)", equals: "true")
            try await assertJavaScript(host, "String(window.fixtureReplies.length)", equals: "0")
            try await assertJavaScript(host, "String(window.fixtureAppStarted)", equals: "false")
            try await assertJavaScript(host, "String(window.fixtureChildReady)", equals: "false")
            host.checkpoint = "release matching native commit"
            try host.releaseCommit()
            host.checkpoint = "committed hello reply while loading"
            try await assertReply(host, key: "kind", equals: "ok")
            XCTAssertEqual(host.gate.helloCalls, 1)
            XCTAssertEqual(host.helloWasLoading, true)
            XCTAssertEqual(host.helloBeforeDidFinish, true)
            XCTAssertTrue(host.webView.isLoading)
            XCTAssertFalse(host.loadFinished)
            try await assertJavaScript(host, "String(window.fixtureAppStarted)", equals: "true")
            let reply = try await host.result()
            let value = try XCTUnwrap(reply["value"] as? [String: Any])
            XCTAssertEqual(value["operations"] as? [String], [])
            XCTAssertEqual(value["capabilities"] as? [String], [])
            XCTAssertEqual(host.adapter?.pendingCount, 0)
            host.checkpoint = "release held subframe policy and didFinish"
            try host.releaseSubframe()
            try await host.wait { host.loadFinished && !host.webView.isLoading }
            try await assertJavaScript(host, "String(window.fixtureChildReady)", equals: "true")
            try await assertJavaScript(host, "String(window.fixtureChildLoads)", equals: "1")
            XCTAssertEqual(host.subframePolicyRequests, 1)
            XCTAssertEqual(host.subframePolicyResolutions, 1)
            XCTAssertEqual(host.subframePolicyCancellations, 0)
            XCTAssertFalse(host.hasHeldSubframe)
            host.checkpoint = "positive assertions completed"
        } catch {
            // Preserve the primary error BEFORE window/WebView teardown can
            // replace XCTest's associated Swift error with a Gestures deinit error.
            host.recordPrimaryFailure(error)
            throw error
        }
    }

    func testPrecommitSecondHelloAndIframeCannotDispatch() async throws {
        let host = try Host(preload: true); defer { host.close() }
        try host.startPreload()
        try await host.waitForQueuedDocumentStartHello()
        let name = try XCTUnwrap(host.adapter).handlerName
        // Finish only the child so it has a real WK script-message endpoint.
        // The main document's native commit barrier and queued hello stay held.
        try host.releaseSubframe()
        try await host.wait { host.loadFinished && !host.webView.isLoading }
        try await assertJavaScript(host, "String(window.fixtureChildReady)", equals: "true")
        XCTAssertEqual(host.adapter?.pendingCount, 1)
        XCTAssertEqual(host.gate.helloCalls, 0)
        try await host.post(["isMainFrame": true], name: name, inSubframe: true)
        try await assertReply(host, key: "error", equals: NativeWorkspaceError.untrustedFrame.rawValue)
        try await host.post(hello(), name: name)
        try await assertReply(host, key: "error", equals: NativeWorkspaceError.busy.rawValue)
        try await host.post(request(context: UUID().uuidString), name: name)
        try await assertReply(host, key: "error", equals: NativeWorkspaceError.busy.rawValue)
        XCTAssertEqual(host.adapter?.pendingCount, 1)
        XCTAssertEqual(host.gate.helloCalls, 0)
        XCTAssertEqual(host.gate.operationCalls, 0)
        try host.releaseCommit()
        try await host.wait { host.gate.helloCalls == 1 }
        // The denied request's reply remains first; the original documentStart
        // hello adds exactly one success to this same document's reply array.
        try await host.waitForJavaScript("window.fixtureReplies.length === 2")
        try await assertJavaScript(host, "window.fixtureReplies[1].kind", equals: "ok")
        XCTAssertEqual(host.gate.operationCalls, 0)
    }

    func testPrecommitNonHelloDoesNotOccupyTheHandshakeSlot() async throws {
        let host = try Host(preload: true); defer { host.close() }
        try host.startPreload(initialEnvelope: request(context: UUID().uuidString))
        try await host.waitForHeldCommit()
        try await assertReply(host, key: "error", equals: NativeWorkspaceError.staleContext.rawValue)
        XCTAssertEqual(host.adapter?.pendingCount, 0)
        XCTAssertEqual(host.gate.helloCalls, 0)
        XCTAssertEqual(host.gate.operationCalls, 0)
        try await host.post(hello(), name: try XCTUnwrap(host.adapter).handlerName)
        try await host.wait { host.adapter?.pendingCount == 1 }
        try host.releaseCommit()
        try await assertReply(host, key: "kind", equals: "ok")
        XCTAssertEqual(host.gate.helloCalls, 1)
        XCTAssertEqual(host.gate.operationCalls, 0)
    }

    func testPrecommitNativeSelectionChangesRejectQueuedHello() async throws {
        for change in 0..<5 {
            let host = try Host(preload: true); defer { host.close() }
            do {
                host.checkpoint = "selection[\(change)] initial load"
                try host.startPreload()
                host.checkpoint = "selection[\(change)] queued documentStart hello"
                try await host.waitForQueuedDocumentStartHello()
                host.checkpoint = "selection[\(change)] change native selection"
                switch change {
                case 0: host.selected = nil
                case 1: host.selected?.profileID = UUID()
                case 2: host.selected?.enabled = false
                case 3: host.selected?.nativeVerified = false
                default:
                    var other = try BotServiceRecord(name: "Other synthetic service", address: "https://workspace.example.invalid")
                    other.nativePairing = true; other.nativeVerified = true; host.selected = other
                }
                host.checkpoint = "selection[\(change)] release matching commit"
                try host.releaseCommit()
                host.checkpoint = "selection[\(change)] wait SESSION_ENDED reply"
                try await assertReply(host, key: "error", equals: NativeWorkspaceError.sessionEnded.rawValue)
                host.checkpoint = "selection[\(change)] no-dispatch assertions"
                XCTAssertEqual(host.gate.helloCalls, 0)
                XCTAssertEqual(host.gate.operationCalls, 0)
                XCTAssertEqual(host.gate.cancellations, 0, "The receiver was never dispatched")
                XCTAssertEqual(host.adapter?.pendingCount, 0)
                XCTAssertFalse(try XCTUnwrap(host.adapter).isRegistered)
                host.checkpoint = "selection[\(change)] completed"
            } catch {
                // Capture this iteration's stage before the outer defer tears down WK.
                host.recordPrimaryFailure(error)
                throw error
            }
        }
    }

    func testPrecommitWrongNavigationAndReplacementEndQueuedReplyOnce() async throws {
        for wrongNavigation in [true, false] {
            let host = try Host(preload: true); defer { host.close() }
            try host.startPreload()
            try await host.waitForQueuedDocumentStartHello()
            let old = try XCTUnwrap(host.adapter)
            // Replacement retires the old view BEFORE constructing/loading the
            // new one. The other branch deliberately supplies a foreign hook.
            if !wrongNavigation { old.willStartNavigation(in: host.webView) }
            let replacement = try Host(preload: true); defer { replacement.close() }
            let otherNavigation = try replacement.startPreload()
            XCTAssertFalse(host.webView === replacement.webView)
            // A foreign WebView hook is ignored, even with its real WKNavigation.
            old.didCommit(in: replacement.webView, navigation: otherNavigation)
            XCTAssertEqual(old.pendingCount, wrongNavigation ? 1 : 0)
            if wrongNavigation {
                // Deliberately misforward a real navigation from another view.
                old.didCommit(in: host.webView, navigation: otherNavigation)
            }
            try await assertReply(host, key: "error", equals: NativeWorkspaceError.staleContext.rawValue)
            try host.releaseCommit() // late native commit cannot resurrect the old instance
            old.close()
            XCTAssertEqual(old.generation, 1)
            XCTAssertFalse(old.isRegistered)
            XCTAssertEqual(old.pendingCount, 0)
            XCTAssertEqual(host.gate.helloCalls, 0)
            try await assertJavaScript(host, "String(window.fixtureReplies.length)", equals: "1")
            try await replacement.waitForQueuedDocumentStartHello()
            try replacement.releaseCommit()
            try await assertReply(replacement, key: "kind", equals: "ok")
        }
    }

    func testPrecommitWaitCountsTowardHelloReceiverDeadline() async throws {
        let host = try Host(preload: true); defer { host.close() }
        host.gate.deferHello = true
        try host.startPreload()
        try await host.waitForQueuedDocumentStartHello()
        let queuedAt = ProcessInfo.processInfo.systemUptime
        // Real time in the precommit queue must consume the SAME 30-second
        // deadline. A reset on commit would need another 30 seconds and fail.
        try await Task.sleep(nanoseconds: 10_000_000_000)
        XCTAssertEqual(host.gate.helloCalls, 0)
        let cancelled = expectation(description: "One total hello deadline")
        host.gate.onCancel = { cancelled.fulfill() }
        try host.releaseCommit()
        XCTAssertEqual(host.gate.helloCalls, 1)
        guard await XCTWaiter.fulfillment(of: [cancelled], timeout: 25) == .completed else {
            XCTFail("Commit restarted the deadline or failed to cancel the receiver")
            throw FixtureError.deadline
        }
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - queuedAt, 36)
        try await assertReply(host, key: "error", equals: NativeWorkspaceError.networkFailure.rawValue)
        XCTAssertFalse(try XCTUnwrap(host.adapter).isRegistered)
        XCTAssertEqual(host.adapter?.pendingCount, 0)
        XCTAssertEqual(host.gate.cancellations, 1)
        host.gate.completions[0](.success(["fixture": "late hello"]))
        try host.releaseCommit()
        try await assertJavaScript(host, "String(window.fixtureReplies.length)", equals: "1")
    }

    func testPreloadRequiresNativeProfileAndRefusesASecondDocumentInSameView() async throws {
        XCTAssertNil(try Adapter.prepare(configuration: WKWebViewConfiguration(), verifiedServerProfile: nil,
            selectedService: { nil }))
        let host = try Host(preload: true); defer { host.close() }
        try host.startPreload()
        try await host.waitForQueuedDocumentStartHello()
        let adapter = try XCTUnwrap(host.adapter)
        var loadedAgain = false
        XCTAssertThrowsError(try adapter.beginInitialNavigation(to: host.url) {
            loadedAgain = true; return host.webView.reload()
        }) { XCTAssertEqual($0 as? NativeWorkspaceError, .staleContext) }
        XCTAssertFalse(loadedAgain)
        try await assertReply(host, key: "error", equals: NativeWorkspaceError.staleContext.rawValue)
        XCTAssertFalse(adapter.isRegistered)
        XCTAssertEqual(adapter.pendingCount, 0)
        XCTAssertEqual(host.gate.helloCalls, 0)
    }

    func testForwardedPreloadRedirectEndsQueuedHelloWithoutDispatch() async throws {
        let host = try Host(preload: true); defer { host.close() }
        try host.startPreload()
        try await host.waitForQueuedDocumentStartHello()
        // Synthetic delegate notification, not a live HTTP redirect experiment.
        host.adapter?.didReceiveServerRedirect(in: host.webView)
        try await assertReply(host, key: "error", equals: NativeWorkspaceError.redirectRefused.rawValue)
        try host.releaseCommit()
        XCTAssertEqual(host.gate.helloCalls, 0)
        XCTAssertFalse(try XCTUnwrap(host.adapter).isRegistered)
        try await assertJavaScript(host, "String(window.fixtureReplies.length)", equals: "1")
    }

    func testNoHandlerWithoutIndependentNativeServerProfile() async throws {
        let host = try Host(); defer { host.close() }
        try await host.load()
        XCTAssertNil(try Adapter(webView: host.webView, verifiedServerProfile: nil,
            selectedService: { host.selected }))
        try await assertJavaScript(host, "String(Object.keys(window.webkit?.messageHandlers ?? {}).filter(k => k.startsWith('woowNativeWorkspaceCandidate_')).length)", equals: "0")
        let record = try XCTUnwrap(host.selected)
        let wrong = Adapter.VerifiedServerProfile(serviceID: record.id, profileID: record.profileID,
            origin: record.policy, identifier: "renderer-claimed-profile")
        XCTAssertThrowsError(try Adapter(webView: host.webView, verifiedServerProfile: wrong,
            selectedService: { host.selected })) {
            XCTAssertEqual($0 as? NativeWorkspaceError, .unsupportedRoutePolicy)
        }
        host.selected?.nativeVerified = nil
        XCTAssertThrowsError(try host.install()) {
            XCTAssertEqual($0 as? NativeWorkspaceError, .sessionEnded)
        }
    }

    func testActualMainFrameHelloHasNoRequestOrCancelCapabilities() async throws {
        let host = try Host(); defer { host.close() }
        try await host.load(); try host.install()
        let name = try XCTUnwrap(host.adapter).handlerName
        try await host.post(hello(), name: name)
        let value = try await host.result()
        XCTAssertEqual(value["kind"] as? String, "ok")
        let payload = try XCTUnwrap(value["value"] as? [String: Any])
        XCTAssertNotNil(UUID(uuidString: try XCTUnwrap(payload["context"] as? String)))
        XCTAssertEqual(payload["operations"] as? [String], [])
        XCTAssertEqual(payload["capabilities"] as? [String], [])
        XCTAssertEqual(host.gate.helloCalls, 1)

        // The fixture receiver also explicitly refuses undispatched operations.
        host.gate.deferOperations = false
        try await host.post(request(context: try XCTUnwrap(payload["context"] as? String)), name: name)
        try await assertReply(host, key: "error", equals: NativeWorkspaceError.unsupportedOperation.rawValue)
        XCTAssertEqual(host.adapter?.pendingCount, 0)
    }

    func testActualSameOriginIframeCannotClaimMainFrameOrReadBodyAsHello() async throws {
        let host = try Host(); defer { host.close() }
        try await host.load(); try host.install()
        let name = try XCTUnwrap(host.adapter).handlerName
        // Intentionally malformed as an envelope: source rejection must precede
        // parsing, even when JS claims the correct service/profile/main-frame.
        let body: [String: Any] = ["isMainFrame": true, "origin": host.url.absoluteString,
            "serviceID": host.selected!.id.uuidString, "profileID": host.selected!.profileID.uuidString]
        try await host.post(body, name: name, inSubframe: true)
        try await assertReply(host, key: "error", equals: NativeWorkspaceError.untrustedFrame.rawValue)
        XCTAssertEqual(host.gate.helloCalls, 0)
        XCTAssertEqual(host.gate.operationCalls, 0)
        XCTAssertTrue(try XCTUnwrap(host.adapter).isRegistered)
        try await host.post(hello(), name: name)
        try await assertReply(host, key: "kind", equals: "ok")
    }

    func testSharedControllerCannotConfuseAnotherActualWKWebViewWithTheBoundOne() async throws {
        let first = try Host(); defer { first.close() }
        try await first.load(); try first.install()
        let second = try Host(controller: first.webView.configuration.userContentController)
        defer { second.close() }
        try await second.load()
        try await second.post(hello(), name: try XCTUnwrap(first.adapter).handlerName)
        try await assertReply(second, key: "error", equals: NativeWorkspaceError.untrustedFrame.rawValue)
        XCTAssertEqual(first.gate.helloCalls, 0)
        try await first.post(hello(), name: try XCTUnwrap(first.adapter).handlerName)
        try await assertReply(first, key: "kind", equals: "ok")
    }

    func testActualSecurityOriginRejectsWrongHostPortHTTPAndOpaqueDocument() async throws {
        for address in ["https://other.example.invalid/page", "https://workspace.example.invalid:444/page",
                        "http://workspace.example.invalid/page", "about:blank"] {
            let host = try Host(); defer { host.close() }
            try await host.load(); try host.install()
            let name = try XCTUnwrap(host.adapter).handlerName
            // Deliberately omit the lifecycle hooks in this adversarial fixture:
            // the real callback's origin must still deny access on the same WKView.
            host.forwardLifecycle = false
            try await host.load(url: try XCTUnwrap(URL(string: address)))
            try await host.post(["origin": host.url.absoluteString, "isMainFrame": true], name: name)
            try await assertReply(host, key: "error", equals: NativeWorkspaceError.untrustedFrame.rawValue)
            XCTAssertEqual(host.gate.helloCalls, 0)
            XCTAssertEqual(host.gate.operationCalls, 0)
        }
    }

    func testNativeSelectionProfileDisableAndVerificationWithdrawalEndPendingReply() async throws {
        for change in 0..<5 {
            let host = try Host(); defer { host.close() }
            try await host.load(); try host.install()
            let context = try await host.handshake()
            try await host.post(request(context: context), name: try XCTUnwrap(host.adapter).handlerName)
            try await host.wait { host.gate.completions.count == 1 }
            let completion = host.gate.completions[0]
            // Exercise the completion-time recheck, even if an owner omitted its
            // required willChangeSelectedService hook.
            switch change {
            case 0:
                var other = try BotServiceRecord(name: "Other synthetic service", address: "https://workspace.example.invalid")
                other.nativePairing = true; other.nativeVerified = true; host.selected = other
            case 1: host.selected = nil
            case 2: host.selected?.profileID = UUID()
            case 3: host.selected?.enabled = false
            default: host.selected?.nativeVerified = false
            }
            completion(.success(["fixture": "late"]))
            try await assertReply(host, key: "error", equals: NativeWorkspaceError.sessionEnded.rawValue)
            XCTAssertEqual(host.adapter?.pendingCount, 0)
            XCTAssertEqual(host.gate.cancellations, 1)
            XCTAssertFalse(try XCTUnwrap(host.adapter).isRegistered)
            completion(.success(["fixture": "later"]))
            host.adapter?.close()
            XCTAssertEqual(host.gate.cancellations, 1)
        }
    }

    func testServiceChangeInvalidatesBeforeCancellationAndIgnoresLateCompletion() async throws {
        let host = try Host(); defer { host.close() }
        try await host.load(); try host.install()
        let context = try await host.handshake()
        try await host.post(request(context: context), name: try XCTUnwrap(host.adapter).handlerName)
        try await host.wait { host.gate.completions.count == 1 }
        var pendingAtCancel: Int?
        host.gate.onCancel = { [weak host] in
            pendingAtCancel = host?.adapter?.pendingCount
            host?.gate.completions[0](.success(["fixture": "reentrant completion"]))
        }
        host.adapter?.willChangeSelectedService()
        host.selected = nil
        XCTAssertEqual(pendingAtCancel, 0)
        try await assertReply(host, key: "error", equals: NativeWorkspaceError.sessionEnded.rawValue)
        host.adapter?.willChangeSelectedService(); host.adapter?.close()
        host.gate.completions[0](.success(["fixture": "duplicate"]))
        XCTAssertEqual(host.gate.cancellations, 1)
        try await assertJavaScript(host, "String(window.fixtureReplies.length)", equals: "1")
    }

    func testActualNavigationActionEndsGenerationBeforePolicyAllowsNewDocument() async throws {
        let host = try Host(); defer { host.close() }
        try await host.load(); try host.install()
        let old = try XCTUnwrap(host.adapter)
        let context = try await host.handshake()
        try await host.post(request(context: context), name: old.handlerName)
        try await host.wait { host.gate.completions.count == 1 }
        // about:blank is local. This goes through the real WKNavigationAction,
        // unlike calling the adapter's lifecycle method directly from this test.
        _ = try await host.js("location.href='about:blank'; 'started'")
        try await host.wait { host.endedBeforeAllow && host.webView.url?.absoluteString == "about:blank" && !host.webView.isLoading }
        XCTAssertEqual(old.generation, 1)
        XCTAssertEqual(old.pendingCount, 0)
        XCTAssertEqual(host.gate.cancellations, 1)
        XCTAssertFalse(old.isRegistered)
        host.gate.completions[0](.success(["fixture": "late navigation result"]))
        try await host.load()
        try await assertJavaScript(host, "typeof window.webkit?.messageHandlers?.['\(old.handlerName)']", equals: "undefined")
        try host.install()
        let replacement = try XCTUnwrap(host.adapter)
        XCTAssertNotEqual(replacement.handlerName, old.handlerName)
        let newContext = try await host.handshake()
        XCTAssertNotEqual(context, newContext)
        try await host.post(request(context: context), name: replacement.handlerName)
        try await assertReply(host, key: "error", equals: NativeWorkspaceError.staleContext.rawValue)
    }

    func testActualSameOriginNavigationEndsPendingReplyBeforeLocalDocumentReplacement() async throws {
        let host = try Host(); defer { host.close() }
        try await host.load(); try host.install()
        let old = try XCTUnwrap(host.adapter)
        let context = try await host.handshake()
        try await host.post(request(context: context), name: old.handlerName)
        try await host.wait { host.gate.completions.count == 1 }
        let late = host.gate.completions[0]
        let next = try XCTUnwrap(URL(string: "https://workspace.example.invalid/next-document"))
        host.holdNavigationTo = next
        // A real JS-initiated, same-origin main-frame WKNavigationAction. Hold
        // policy while checking the actual old-document Promise rejection.
        _ = try await host.js("location.href='/next-document'; 'started'")
        try await host.wait { host.heldNavigationPolicy != nil }
        XCTAssertEqual(host.heldNavigationURL, next)
        XCTAssertEqual(host.heldSourceHost, host.url.host)
        XCTAssertTrue(host.endedBeforeAllow)
        XCTAssertEqual(old.generation, 1)
        XCTAssertEqual(old.pendingCount, 0)
        XCTAssertFalse(old.isRegistered)
        try await assertReply(host, key: "error", equals: NativeWorkspaceError.staleContext.rawValue)
        late(.success(["fixture": "old document result"]))
        XCTAssertEqual(host.gate.cancellations, 1)
        try await assertJavaScript(host, "String(window.fixtureReplies.length)", equals: "1")
        try await assertJavaScript(host, "typeof window.webkit?.messageHandlers?.['\(old.handlerName)']", equals: "undefined")

        // Never fetch HTTPS or relax TLS for this fixture. Cancel the held
        // request, then commit local HTML at the same origin/new document URL.
        // This is not coverage of a deployed server's HTTPS navigation.
        host.cancelHeldNavigation()
        try await host.load(url: next)
        XCTAssertEqual(host.webView.url, next)
        try host.install()
        let replacement = try XCTUnwrap(host.adapter)
        XCTAssertNotEqual(replacement.handlerName, old.handlerName)
        let newContext = try await host.handshake()
        XCTAssertNotEqual(newContext, context)
        try await host.post(request(context: context), name: replacement.handlerName)
        try await assertReply(host, key: "error", equals: NativeWorkspaceError.staleContext.rawValue)
        try await host.post(request(context: newContext), name: replacement.handlerName)
        try await host.wait { host.gate.completions.count == 2 }
        late(.success(["fixture": "must not complete the replacement request"]))
        XCTAssertEqual(replacement.pendingCount, 1)
        try await assertJavaScript(host, "String(window.fixtureReplies.length)", equals: "0")
        host.gate.completions[1](.success(["fixture": "new document result"]))
        try await assertReply(host, key: "kind", equals: "ok")
        XCTAssertEqual(replacement.pendingCount, 0)
        XCTAssertEqual(host.gate.cancellations, 1)
        try await assertJavaScript(host, "String(window.fixtureReplies.length)", equals: "1")
    }

    func testHelloReceiverFailureEndsHandlerAndAllowsFreshNativeAdapter() async throws {
        let host = try Host(); defer { host.close() }
        try await host.load(); try host.install()
        let old = try XCTUnwrap(host.adapter)
        host.gate.helloFailure = .networkFailure
        try await host.post(hello(), name: old.handlerName)
        try await assertReply(host, key: "error", equals: NativeWorkspaceError.networkFailure.rawValue)
        XCTAssertFalse(old.isRegistered)
        XCTAssertEqual(old.generation, 1)
        XCTAssertEqual(old.pendingCount, 0)
        XCTAssertEqual(host.gate.cancellations, 1)
        let late = try XCTUnwrap(host.gate.completions.first)
        late(.success(["fixture": "late hello"]))
        old.close()
        XCTAssertEqual(host.gate.cancellations, 1)
        try await assertJavaScript(host, "String(window.fixtureReplies.length)", equals: "1")
        try await assertJavaScript(host, "typeof window.webkit?.messageHandlers?.['\(old.handlerName)']", equals: "undefined")
        host.gate.helloFailure = nil
        try host.install()
        XCTAssertNotEqual(host.adapter?.handlerName, old.handlerName)
        _ = try await host.handshake()
        late(.failure(.networkFailure))
        XCTAssertTrue(try XCTUnwrap(host.adapter).isRegistered)
        XCTAssertEqual(host.gate.helloCalls, 2)
        try await assertJavaScript(host, "String(window.fixtureReplies.length)", equals: "1")
    }

    func testHelloDeadlineEndsHandlerAndAllowsFreshNativeAdapter() async throws {
        let host = try Host(); defer { host.close() }
        try await host.load(); try host.install()
        let old = try XCTUnwrap(host.adapter)
        host.gate.deferHello = true
        let deadlineReached = expectation(description: "Actual hello deadline cancelled its receiver")
        host.gate.onCancel = { deadlineReached.fulfill() }
        try await host.post(hello(), name: old.handlerName)
        try await host.wait { host.gate.completions.count == 1 }
        // The same production 30-second deadline, now before hello succeeds.
        guard await XCTWaiter.fulfillment(of: [deadlineReached], timeout: 40) == .completed else {
            XCTFail("Native hello deadline did not cancel pending work")
            throw FixtureError.deadline
        }
        try await assertReply(host, key: "error", equals: NativeWorkspaceError.networkFailure.rawValue)
        XCTAssertFalse(old.isRegistered)
        XCTAssertEqual(old.generation, 1)
        XCTAssertEqual(old.pendingCount, 0)
        XCTAssertEqual(host.gate.cancellations, 1)
        let late = host.gate.completions[0]
        late(.success(["fixture": "after hello timeout"]))
        old.close()
        XCTAssertEqual(host.gate.cancellations, 1)
        try await assertJavaScript(host, "String(window.fixtureReplies.length)", equals: "1")
        try await assertJavaScript(host, "typeof window.webkit?.messageHandlers?.['\(old.handlerName)']", equals: "undefined")
        host.gate.deferHello = false; host.gate.onCancel = nil
        try host.install()
        XCTAssertNotEqual(host.adapter?.handlerName, old.handlerName)
        _ = try await host.handshake()
        late(.failure(.networkFailure))
        XCTAssertTrue(try XCTUnwrap(host.adapter).isRegistered)
        XCTAssertEqual(host.gate.helloCalls, 2)
        try await assertJavaScript(host, "String(window.fixtureReplies.length)", equals: "1")
    }

    func testPendingReplyDeadlineReturnsNetworkFailureAndCancelsOnce() async throws {
        let host = try Host(); defer { host.close() }
        try await host.load(); try host.install()
        let context = try await host.handshake()
        let deadlineReached = expectation(description: "Native pending reply deadline cancelled its work")
        host.gate.onCancel = { deadlineReached.fulfill() }
        try await host.post(request(context: context), name: try XCTUnwrap(host.adapter).handlerName)
        try await host.wait { host.gate.completions.count == 1 }
        // Exercise the production 30-second timer with an actual WK reply,
        // without a shortened/injected clock or a fabricated WKScriptMessage.
        guard await XCTWaiter.fulfillment(of: [deadlineReached], timeout: 40) == .completed else {
            XCTFail("Native reply deadline did not cancel pending work")
            throw FixtureError.deadline
        }
        let result = try await host.result()
        XCTAssertEqual(result["error"] as? String, NativeWorkspaceError.networkFailure.rawValue)
        XCTAssertEqual(host.adapter?.pendingCount, 0)
        XCTAssertEqual(host.gate.cancellations, 1)
        host.gate.completions[0](.success(["fixture": "after timeout"]))
        host.adapter?.close()
        XCTAssertEqual(host.gate.cancellations, 1)
        try await assertJavaScript(host, "String(window.fixtureReplies.length)", equals: "1")
    }

    func testForwardedProcessDeathAndCloseResolveRealPendingCallbackOnce() async throws {
        let host = try Host(); defer { host.close() }
        try await host.load(); try host.install()
        let context = try await host.handshake()
        try await host.post(request(context: context), name: try XCTUnwrap(host.adapter).handlerName)
        try await host.wait { host.gate.completions.count == 1 }
        // Synthetic notification against a REAL outstanding WK reply. This does
        // not kill WebContent and cannot prove OS process-death callback delivery.
        host.webViewWebContentProcessDidTerminate(host.webView)
        host.webViewWebContentProcessDidTerminate(host.webView); host.adapter?.close()
        host.gate.completions[0](.success(["fixture": "late"]))
        try await assertReply(host, key: "error", equals: NativeWorkspaceError.sessionEnded.rawValue)
        XCTAssertEqual(host.gate.cancellations, 1)
        XCTAssertEqual(host.adapter?.pendingCount, 0)
        try await assertJavaScript(host, "String(window.fixtureReplies.length)", equals: "1")
    }

    private func assertReply(_ host: Host, key: String, equals expected: String,
                             file: StaticString = #filePath, line: UInt = #line) async throws {
        let result = try await host.result()
        XCTAssertEqual(result[key] as? String, expected, file: file, line: line)
    }

    private func assertJavaScript(_ host: Host, _ script: String, equals expected: String,
                                  file: StaticString = #filePath, line: UInt = #line) async throws {
        let result = try await host.js(script, file: file, line: line)
        XCTAssertEqual(result, expected, file: file, line: line)
    }

    private func hello() -> [String: Any] {
        ["v": 1, "id": "hello", "op": "hello", "args": ["rendererProtocol": 1,
            "routePolicy": NativeWorkspaceProtocolProfile.core]]
    }
    private func request(context: String) -> [String: Any] {
        ["v": 1, "id": "pending", "context": context, "op": "fixture.pending", "args": [:]]
    }

    @MainActor private final class Gate {
        var helloCalls = 0, operationCalls = 0, cancellations = 0
        var deferOperations = true
        var deferHello = false
        var helloFailure: NativeWorkspaceError?
        var onHello: (() -> Void)?
        var completions: [Adapter.Completion] = []
        var onCancel: (() -> Void)?
        func receive(_ message: Adapter.Message, reply: @escaping Adapter.Completion) -> Adapter.Cancellation? {
            if let hello = message.hello {
                helloCalls += 1
                onHello?()
                if let helloFailure {
                    completions.append(reply)
                    reply(.failure(helloFailure))
                    return cancellation()
                }
                if !deferHello {
                    // Fixture encoding only; not the shared renderer's wire encoder.
                    reply(.success(["context": hello.context.uuidString, "operations": hello.operations,
                                    "capabilities": hello.capabilities]))
                    return nil
                }
            } else {
                operationCalls += 1
                guard deferOperations else { reply(.failure(.unsupportedOperation)); return nil }
            }
            completions.append(reply)
            return cancellation()
        }
        private func cancellation() -> Adapter.Cancellation {
            return { [weak self] in self?.cancellations += 1; self?.onCancel?() }
        }
    }

    @MainActor private final class Selection {
        var value: BotServiceRecord?
        init(_ value: BotServiceRecord) { self.value = value }
    }

    @MainActor private final class Host: NSObject, WKNavigationDelegate {
        let url = URL(string: "https://workspace.example.invalid/page")!
        let webView: WKWebView
        let window: UIWindow
        let previousKeyWindow: UIWindow?
        let gate: Gate
        private let selection: Selection
        private let preloadMode: Bool
        var selected: BotServiceRecord? {
            get { selection.value }
            set { selection.value = newValue }
        }
        var adapter: Adapter?
        var forwardLifecycle = true
        var endedBeforeAllow = false
        var holdNavigationTo: URL?
        private(set) var heldNavigationPolicy: ((WKNavigationActionPolicy) -> Void)?
        private(set) var heldNavigationURL: URL?
        private(set) var heldSourceHost: String?
        private(set) var loadFinished = false
        private(set) var helloWasLoading: Bool?
        private(set) var helloBeforeDidFinish: Bool?
        private var holdCommit = false
        private var committedNavigation: WKNavigation?
        private var loadError: Error?
        private var localLoadPending = false
        private var expectedLoad: WKNavigation?
        var checkpoint = "setup"
        private var javaScriptEvaluations = 0
        private var recordedPrimaryFailure = false
        private var closed = false
        private var heldSubframePolicy: ((WKNavigationActionPolicy) -> Void)?
        private(set) var subframePolicyRequests = 0, subframePolicyResolutions = 0, subframePolicyCancellations = 0
        var hasHeldSubframe: Bool { heldSubframePolicy != nil }
        private var initialPolicyMatches = false
        private var initialStartMatches = false

        init(controller: WKUserContentController? = nil, preload: Bool = false) throws {
            var record = try BotServiceRecord(name: "Synthetic callback service", address: "https://workspace.example.invalid")
            record.nativePairing = true; record.nativeVerified = true
            let selection = Selection(record), gate = Gate()
            self.selection = selection; self.gate = gate; preloadMode = preload
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            // A permissive caller cannot make the prepared candidate autoplay.
            configuration.mediaTypesRequiringUserActionForPlayback = []
            if let controller { configuration.userContentController = controller }
            if preload {
                let candidate = try Adapter.prepare(configuration: configuration,
                    verifiedServerProfile: .init(serviceID: record.id, profileID: record.profileID,
                        origin: record.policy, identifier: NativeWorkspaceProtocolProfile.core),
                    selectedService: { [weak selection] in selection?.value },
                    receiver: { [weak gate] message, reply in
                        guard let gate else { reply(.failure(.sessionEnded)); return nil }
                        return gate.receive(message, reply: reply)
                    })
                let prepared = try XCTUnwrap(candidate)
                webView = prepared.webView; adapter = prepared.adapter
            } else { webView = WKWebView(frame: .zero, configuration: configuration) }
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            previousKeyWindow = scene.windows.first(where: \.isKeyWindow)
            window = UIWindow(windowScene: scene)
            super.init()
            let viewController = UIViewController()
            window.rootViewController = viewController
            webView.frame = window.bounds; webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            viewController.view.addSubview(webView)
            webView.navigationDelegate = self
            window.makeKeyAndVisible()
            gate.onHello = { [weak self] in
                guard let self else { return }
                self.helloWasLoading = self.webView.isLoading
                self.helloBeforeDidFinish = !self.loadFinished
            }
        }

        @discardableResult
        func startPreload(initialEnvelope: [String: Any]? = nil) throws -> WKNavigation {
            let adapter = try XCTUnwrap(adapter)
            XCTAssertTrue(preloadMode)
            holdCommit = true; loadFinished = false; loadError = nil; localLoadPending = true
            let envelope: [String: Any] = initialEnvelope ?? ["v": 1, "id": "hello", "op": "hello", "args": [
                "rendererProtocol": 1, "routePolicy": NativeWorkspaceProtocolProfile.core]]
            let json = String(decoding: try JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys]), as: UTF8.self)
            let source = """
            window.fixtureReplies=[]; window.fixtureAppStarted=false;
            window.fixtureChildReady=false; window.fixtureChildLoads=0;
            window.fixtureStartState=document.readyState;
            window.fixtureStartBeforeBody=document.body===null;
            window.fixtureHandshake=window.webkit.messageHandlers['\(adapter.handlerName)'].postMessage(\(json));
            window.fixtureHandshake.then(value=>window.fixtureReplies.push({kind:'ok',value}),
                error=>window.fixtureReplies.push({kind:'error',error:String(error.message)}));
            """
            webView.configuration.userContentController.addUserScript(WKUserScript(source: source,
                injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
            // The inline bootstrap runs after documentStart, sees the pending
            // transport, and awaits it before marking the synthetic app started.
            // No HA asset or deployed server is part of this lifecycle fixture.
            // Hold the real srcdoc navigation policy to delay parent completion.
            // Unlike an initial empty about:blank load (whose policy response
            // WebKit may ignore), srcdoc supplies a nonempty substitute document.
            // Only inline/local content is used; no scheme handler or TLS bypass.
            let html = """
            <!doctype html><html><head><meta http-equiv="Content-Security-Policy"
            content="default-src 'none'; script-src 'unsafe-inline'; frame-src 'self' about:">
            <script>window.fixtureBootstrapSawTransport=!!window.fixtureHandshake;
            window.fixtureHandshake.then(()=>window.fixtureAppStarted=true,()=>{});</script></head>
            <body><iframe id="child" onload="window.fixtureChildLoads+=1"
            srcdoc="<!doctype html><html><body><script>parent.fixtureChildReady=true;</script><p>Local child</p></body></html>"></iframe>
            Local preload fixture</body></html>
            """
            let navigation = try adapter.beginInitialNavigation(to: url) { webView.loadHTMLString(html, baseURL: url) }
            expectedLoad = navigation
            return navigation
        }

        func waitForQueuedDocumentStartHello() async throws {
            try await waitForHeldCommit()
            try await wait("documentStart hello queued") {
                self.adapter?.pendingCount == 1 || self.adapter?.isRegistered != true
            }
            guard adapter?.pendingCount == 1 else {
                throw FixtureError.nativeState("documentStart hello rejected: \(nativeState)")
            }
        }

        func waitForHeldCommit() async throws {
            try await wait("matching didCommit") { self.committedNavigation != nil || self.loadError != nil }
            if let loadError { throw loadError }
            try await wait("srcdoc subframe policy") { self.hasHeldSubframe || self.loadFinished || self.loadError != nil }
            if let loadError { throw loadError }
            guard hasHeldSubframe else {
                throw FixtureError.nativeState("srcdoc subframe policy not held: \(nativeState)")
            }
            XCTAssertEqual(subframePolicyRequests, 1)
            XCTAssertEqual(subframePolicyResolutions, 0)
            XCTAssertTrue(webView.isLoading, "The real subframe must hold loading; no timing-only positive")
            XCTAssertFalse(loadFinished)
        }

        func releaseSubframe() throws {
            guard hasHeldSubframe else {
                throw FixtureError.nativeState("No held subframe policy to release: \(nativeState)")
            }
            finishSubframePolicy(.allow)
        }

        private func finishSubframePolicy(_ policy: WKNavigationActionPolicy) {
            guard let decision = heldSubframePolicy else { return }
            // Detach before calling WebKit; release and teardown resolve once.
            heldSubframePolicy = nil
            subframePolicyResolutions += 1
            if policy == .cancel { subframePolicyCancellations += 1 }
            decision(policy)
        }

        func releaseCommit() throws {
            let navigation = try XCTUnwrap(committedNavigation)
            holdCommit = false
            adapter?.didCommit(in: webView, navigation: navigation)
        }

        func waitForJavaScript(_ condition: String) async throws {
            let deadline = ProcessInfo.processInfo.systemUptime + 15
            while try await js("String(\(condition))") != "true" {
                guard ProcessInfo.processInfo.systemUptime < deadline else { throw FixtureError.deadline }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
        }

        func install() throws {
            let record = try XCTUnwrap(selected)
            // Let expected constructor rejection propagate to XCTAssertThrowsError
            // without XCTUnwrap recording an additional failure first.
            let candidate = try Adapter(webView: webView,
                verifiedServerProfile: .init(serviceID: record.id, profileID: record.profileID,
                    origin: record.policy, identifier: NativeWorkspaceProtocolProfile.core),
                selectedService: { [weak self] in self?.selected },
                receiver: { [weak gate] message, reply in
                    guard let gate else { reply(.failure(.sessionEnded)); return nil }
                    return gate.receive(message, reply: reply)
                })
            adapter = try XCTUnwrap(candidate)
        }

        func load(url: URL? = nil) async throws {
            if forwardLifecycle { adapter?.willStartNavigation(in: webView) }
            loadFinished = false; loadError = nil; localLoadPending = true
            // No resource URLs or fetches. CSP denies network and permits only
            // local inline test script and the inherited same-origin srcdoc frame.
            let html = """
            <!doctype html><html><head><meta http-equiv="Content-Security-Policy"
            content="default-src 'none'; script-src 'unsafe-inline'; frame-src 'self' about:"></head>
            <body>WK callback fixture<iframe id="child" srcdoc="<!doctype html><p>Local child</p>"></iframe></body></html>
            """
            // A cancelled prior policy must not satisfy/fail this new local load.
            guard let navigation = webView.loadHTMLString(html, baseURL: url ?? self.url) else {
                throw FixtureError.missingNavigation
            }
            expectedLoad = navigation
            defer { expectedLoad = nil }
            try await wait { self.loadFinished || self.loadError != nil }
            if let loadError { throw loadError }
        }

        func handshake() async throws -> String {
            let envelope: [String: Any] = ["v": 1, "id": "hello", "op": "hello", "args": [
                "rendererProtocol": 1, "routePolicy": NativeWorkspaceProtocolProfile.core]]
            try await post(envelope, name: try XCTUnwrap(adapter).handlerName)
            let reply = try await result()
            return try XCTUnwrap((reply["value"] as? [String: Any])?["context"] as? String)
        }

        func post(_ body: [String: Any], name: String, inSubframe: Bool = false) async throws {
            let data = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
            let json = String(decoding: data, as: UTF8.self)
            let target = inSubframe ? "document.getElementById('child').contentWindow" : "window"
            _ = try await js("""
            window.fixtureReplies = [];
            \(target).webkit.messageHandlers['\(name)'].postMessage(\(json)).then(
                value => window.fixtureReplies.push({kind:'ok', value}),
                error => window.fixtureReplies.push({kind:'error', error:String(error.message)}));
            'started';
            """)
        }

        func result() async throws -> [String: Any] {
            let deadline = Date().addingTimeInterval(15)
            repeat {
                let text = try await js("JSON.stringify(window.fixtureReplies?.[0] ?? null)")
                if text != "null", let data = text.data(using: .utf8),
                   let result = try JSONSerialization.jsonObject(with: data) as? [String: Any] { return result }
                try await Task.sleep(nanoseconds: 50_000_000)
            } while Date() < deadline
            XCTFail("No real WK reply arrived before the fixture deadline")
            throw FixtureError.deadline
        }

        func js(_ source: String, file: StaticString = #filePath, line: UInt = #line) async throws -> String {
            javaScriptEvaluations += 1
            let completed = XCTestExpectation(description: "Local WK JavaScript callback")
            var result: Result<Any?, Error>?
            webView.evaluateJavaScript(source) { value, error in
                if let error { result = .failure(error) }
                else { result = .success(value) }
                completed.fulfill()
            }
            guard await XCTWaiter.fulfillment(of: [completed], timeout: 15) == .completed else {
                XCTFail("WK JavaScript callback exceeded the fixture deadline")
                throw FixtureError.deadline
            }
            let outcome = try XCTUnwrap(result)
            if case .failure(let error) = outcome {
                recordPrimaryFailure(error, file: file, line: line)
            }
            let value = try outcome.get()
            return value as? String ?? String(describing: value)
        }

        func recordPrimaryFailure(_ error: Error, file: StaticString = #filePath, line: UInt = #line) {
            guard !recordedPrimaryFailure else { return }
            recordedPrimaryFailure = true
            let detail: String
            if let fixture = error as? FixtureError { detail = String(describing: fixture) }
            else if let native = error as? NativeWorkspaceError { detail = native.rawValue }
            else {
                // Do not log arbitrary NSError userInfo, JavaScript source or body.
                let nsError = error as NSError
                detail = "domain=\(nsError.domain), code=\(nsError.code)"
            }
            XCTFail("WK fixture primary failure before cleanup: checkpoint=\(checkpoint), "
                + "jsEvaluations=\(javaScriptEvaluations), error=\(detail); \(nativeState)", file: file, line: line)
        }

        private var nativeState: String {
            // Fixed fixture flags/counters only; no source URL, body or credential.
            "policyMatches=\(initialPolicyMatches), startMatches=\(initialStartMatches), "
                + "commit=\(committedNavigation != nil), subframeRequests=\(subframePolicyRequests), "
                + "subframeResolutions=\(subframePolicyResolutions), subframeHeld=\(hasHeldSubframe), "
                + "subframeCancellations=\(subframePolicyCancellations), "
                + "loading=\(webView.isLoading), finished=\(loadFinished), "
                + "loadFailed=\(loadError != nil), registered=\(adapter?.isRegistered == true), "
                + "generation=\(adapter?.generation ?? 0), pending=\(adapter?.pendingCount ?? 0)"
        }

        func wait(_ stage: String = "native state", _ condition: () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(30)
            while !condition() {
                if Date() >= deadline {
                    // Throw one diagnostic failure, rather than first recording
                    // XCTFail and then masking that stage with a second error.
                    throw FixtureError.nativeState("Timed out waiting for \(stage): \(nativeState)")
                }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if preloadMode, localLoadPending, action.targetFrame?.isMainFrame == true {
                initialPolicyMatches = action.request.url == url
            }
            if forwardLifecycle {
                let hadPending = (adapter?.pendingCount ?? 0) > 0
                adapter?.willAllowNavigation(in: webView, action: action)
                if hadPending, action.targetFrame?.isMainFrame == true {
                    endedBeforeAllow = adapter?.pendingCount == 0 && adapter?.isRegistered == false
                }
            }
            if preloadMode, webView === self.webView, action.targetFrame?.isMainFrame == false,
               action.request.url?.absoluteString == "about:srcdoc" {
                subframePolicyRequests += 1
                guard subframePolicyRequests == 1, heldSubframePolicy == nil else {
                    decisionHandler(.cancel); return
                }
                heldSubframePolicy = decisionHandler
                return
            }
            if action.targetFrame?.isMainFrame == true, let holdNavigationTo,
               action.request.url == holdNavigationTo, heldNavigationPolicy == nil {
                heldNavigationURL = action.request.url
                heldSourceHost = action.sourceFrame.securityOrigin.host
                heldNavigationPolicy = decisionHandler
                return
            }
            // Permit loadHTMLString's initial document and local about/srcdoc
            // only. No redirect, HTTPS request or resource fetch is authorized.
            if action.targetFrame?.isMainFrame != false, localLoadPending {
                localLoadPending = false; decisionHandler(.allow); return
            }
            decisionHandler(action.request.url?.scheme == "about" ? .allow : .cancel)
        }
        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            if preloadMode { initialStartMatches = expectedLoad != nil && navigation === expectedLoad }
            if forwardLifecycle {
                if preloadMode { adapter?.didStartProvisionalNavigation(in: webView, navigation: navigation) }
                else { adapter?.didStartProvisionalNavigation(in: webView) }
            }
        }
        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            guard preloadMode, let expectedLoad, navigation === expectedLoad else { return }
            committedNavigation = navigation
            if !holdCommit { adapter?.didCommit(in: webView, navigation: navigation) }
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if let expectedLoad, navigation === expectedLoad { loadFinished = true }
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if preloadMode { adapter?.didFailNavigation(in: webView, navigation: navigation) }
            if let expectedLoad, navigation === expectedLoad { loadError = error }
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if preloadMode { adapter?.didFailNavigation(in: webView, navigation: navigation) }
            if let expectedLoad, navigation === expectedLoad { loadError = error }
        }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { adapter?.webContentProcessDidTerminate(in: webView) }

        func cancelHeldNavigation() {
            let decision = heldNavigationPolicy
            heldNavigationPolicy = nil; holdNavigationTo = nil
            decision?(.cancel)
        }

        func close() {
            guard !closed else { return }
            closed = true
            adapter?.close(); adapter = nil
            cancelHeldNavigation()
            finishSubframePolicy(.cancel)
            webView.stopLoading(); webView.navigationDelegate = nil
            webView.removeFromSuperview(); window.isHidden = true; window.rootViewController = nil
            previousKeyWindow?.makeKeyAndVisible()
        }
    }
}
#endif

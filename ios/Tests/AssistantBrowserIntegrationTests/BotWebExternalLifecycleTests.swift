#if DEBUG && targetEnvironment(simulator) && canImport(WoowAssistant)
import AssistantBrowser
import AssistantPersistence
import SwiftUI
import UIKit
import WebKit
import XCTest
@testable import WoowAssistant

/// Local HTML and real WKFrameInfo with manual policy callbacks and synthetic
/// open/download completions. No OS external open, actual file transfer or TLS.
@MainActor final class BotWebExternalLifecycleTests: XCTestCase {
    func testTrustedMainFrameOpenConsumesBeforeEffectAndIgnoresDoubleTap() async throws {
        let h = try Host.make(); defer { h.close() }
        try await h.load()
        let action = try h.offer(.open)
        var calls = 0
        h.session.confirmExternalOpen(action.id) { url, completion in
            calls += 1; XCTAssertEqual(url, Host.destination)
            XCTAssertNil(h.session.externalAction)
            h.session.confirmExternalOpen(action.id) { _, _ in calls += 1 }
            completion(false)
        }
        h.session.confirmExternalOpen(action.id) { _, _ in calls += 1 }
        // Play: a link the system would not open says 無法載入服務 (bot_services_load_failed), not the blocked-link line.
        try await h.wait { h.session.externalOpenFailed }
        XCTAssertFalse(h.session.linkBlocked)
        XCTAssertEqual(calls, 1)
    }

    func testReplacementAndCancelUseIDsNotSameDestinationURL() async throws {
        let h = try Host.make(); defer { h.close() }
        try await h.load()
        let first = try h.offer(.open), second = try h.offer(.download)
        h.session.cancelExternalAction(first.id)
        var opens = 0, starts = 0
        h.session.confirmExternalOpen(first.id) { _, _ in opens += 1 }
        XCTAssertEqual(h.session.externalAction?.id, second.id)
        h.session.externalDownloadStartForTesting = { _ in starts += 1 }
        h.session.cancelExternalAction(second.id)
        h.session.downloadExternal(second.id)
        XCTAssertNil(h.session.externalAction)
        XCTAssertEqual(opens, 0); XCTAssertEqual(starts, 0)
    }

    func testDownloadPositiveHandoffAndDuplicateCallback() async throws {
        let h = try Host.make(); defer { h.close() }
        try await h.load()
        let ticket = try h.startDownload()
        var accepted = 0, cancelled = 0
        h.session.finishExternalDownload(ticket, accept: { accepted += 1 }, cancel: { cancelled += 1 })
        h.session.finishExternalDownload(ticket, accept: { accepted += 1 }, cancel: { cancelled += 1 })
        XCTAssertEqual(accepted, 1); XCTAssertEqual(cancelled, 1)
        XCTAssertTrue(h.session.downloads.items.isEmpty, "Synthetic callbacks do not transfer a file")
    }

    func testLateDownloadAfterReplacementBackgroundLeaveAndInvalidationIsCancelled() async throws {
        let h = try Host.make(); defer { h.close() }
        try await h.load()
        var accepted = 0, cancelled = 0
        let replaced = try h.startDownload()
        let next = try h.offer(.open)
        h.session.finishExternalDownload(replaced, accept: { accepted += 1 }, cancel: { cancelled += 1 })
        XCTAssertEqual(h.session.externalAction?.id, next.id)
        for phase in [ScenePhase.inactive, .background] {
            let ticket = try h.startDownload()
            h.session.mediaSceneChanged(phase)
            XCTAssertNil(h.session.externalAction)
            h.session.mediaSceneChanged(.active)
            h.session.finishExternalDownload(ticket, accept: { accepted += 1 }, cancel: { cancelled += 1 })
        }
        let left = try h.startDownload()
        h.session.leaveMediaScreen(); h.session.enterMediaScreen()
        h.session.finishExternalDownload(left, accept: { accepted += 1 }, cancel: { cancelled += 1 })
        let ended = try h.startDownload()
        h.session.invalidate()
        h.session.finishExternalDownload(ended, accept: { accepted += 1 }, cancel: { cancelled += 1 })
        XCTAssertEqual(accepted, 0); XCTAssertEqual(cancelled, 5)
    }

    func testPendingActionsAreClearedOnSceneLeaveAndProcessTermination() async throws {
        let h = try Host.make(); defer { h.close() }
        try await h.load()
        for phase in [ScenePhase.inactive, .background] {
            let action = try h.offer(.open)
            h.session.mediaSceneChanged(phase)
            XCTAssertNil(h.session.externalAction)
            h.session.mediaSceneChanged(.active)
            h.session.confirmExternalOpen(action.id) { _, _ in XCTFail("Stale scene confirmation") }
        }
        let left = try h.offer(.open)
        h.session.leaveMediaScreen(); h.session.enterMediaScreen()
        XCTAssertNil(h.session.externalAction)
        h.session.confirmExternalOpen(left.id) { _, _ in XCTFail("Stale screen confirmation") }
        let ended = try h.offer(.open)
        h.session.webViewWebContentProcessDidTerminate(h.session.webView)
        XCTAssertNil(h.session.externalAction)
        XCTAssertFalse(h.session.externalReadyForTesting)
        h.session.confirmExternalOpen(ended.id) { _, _ in XCTFail("Dead document confirmation") }
    }

    func testSameURLNavigationRevokesPendingAndLateHandoff() async throws {
        let h = try Host.make(); defer { h.close() }
        try await h.load()
        let url = h.session.webView.url
        let ticket = try h.startDownload()
        try await h.load() // a NEW committed document at the exact SAME URL
        XCTAssertEqual(h.session.webView.url, url)
        var cancelled = 0
        h.session.finishExternalDownload(ticket, accept: { XCTFail("Old document handoff") }, cancel: { cancelled += 1 })
        let pending = try h.offer(.open)
        // Exercise admission before didStart, without initiating any network.
        let own = try Action.make(frame: XCTUnwrap(h.mainFrame), destination: XCTUnwrap(url))
        var policy: WKNavigationActionPolicy?
        h.session.webView(h.session.webView, decidePolicyFor: own) { policy = $0 }
        XCTAssertEqual(policy, .allow); XCTAssertNil(h.session.externalAction)
        XCTAssertFalse(h.session.externalReadyForTesting)
        h.session.confirmExternalOpen(pending.id) { _, _ in XCTFail("Confirmation before same-URL didStart") }
        XCTAssertEqual(cancelled, 1)
    }

    func testSelectionAndSameOriginOtherProfileCannotAuthorizeOldActions() async throws {
        let h = try Host.make(); defer { h.close() }
        try await h.load()
        let pending = try h.offer(.open)
        h.selection.selected = false
        h.session.confirmExternalOpen(pending.id) { _, _ in XCTFail("Deselected profile opened") }
        h.selection.selected = true
        let ticket = try h.startDownload()
        h.selection.selected = false
        var cancelled = 0
        h.session.finishExternalDownload(ticket, accept: { XCTFail("Deselected profile download") }, cancel: { cancelled += 1 })
        h.selection.selected = true
        h.session.finishExternalDownload(ticket, accept: { XCTFail("Old ticket revived") }, cancel: { cancelled += 1 })
        let other = try Host.make(); defer { other.close() }
        try await other.load()
        XCTAssertEqual(h.session.service.origin, other.session.service.origin)
        XCTAssertNotEqual(h.session.service.profileID, other.session.service.profileID)
        XCTAssertFalse(h.session.offerExternalAction(.open, url: Host.destination,
            source: try XCTUnwrap(other.mainFrame), in: other.session.webView))
        XCTAssertFalse(h.session.offerExternalAction(.open, url: Host.destination,
            source: try XCTUnwrap(other.mainFrame), in: h.session.webView), "A matching origin is not frame ownership")
        XCTAssertEqual(cancelled, 2)
    }

    func testChildFrameAndResponseOnlyFileNeverCreateExternalConfirmation() async throws {
        let h = try Host.make(); defer { h.close() }
        try await h.load()
        let frame = try await h.child()
        XCTAssertFalse(frame.isMainFrame)
        for kind in [BotWebExternalActions.Kind.open, .download] {
            XCTAssertFalse(h.session.offerExternalAction(kind, url: Host.destination, source: frame, in: h.session.webView))
        }
        h.session.touchedAt = Date()
        let childDownload = try Action.make(frame: frame, destination: Host.destination, download: true)
        var actionPolicy: WKNavigationActionPolicy?
        h.session.webView(h.session.webView, decidePolicyFor: childDownload) { actionPolicy = $0 }
        XCTAssertEqual(actionPolicy, .cancel); XCTAssertNil(h.session.externalAction)
        // Same destination and a recent tap cannot bind a response to its source.
        for main in [false, true] {
            let response = try XCTUnwrap(HTTPURLResponse(url: Host.destination, statusCode: 200,
                httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/csv", "Content-Disposition": "attachment"]))
            var policy: WKNavigationResponsePolicy?
            h.session.decideResponsePolicy(in: h.session.webView, response: response,
                isForMainFrame: main, canShowMIMEType: false) { policy = $0 }
            XCTAssertEqual(policy, .cancel); XCTAssertNil(h.session.externalAction)
        }
        XCTAssertTrue(h.session.downloads.items.isEmpty)
    }

    func testLateOpenFailureCannotMutateReplacementDocument() async throws {
        let h = try Host.make(); defer { h.close() }
        try await h.load()
        let pending = try h.offer(.open)
        var complete: ((Bool) -> Void)?
        h.session.confirmExternalOpen(pending.id) { _, callback in complete = callback }
        try await h.load()
        h.session.linkBlocked = false
        var settled = Set<UUID>()
        h.session.externalOpenCompletionForTesting = { settled.insert($0) }
        let completion = try XCTUnwrap(complete)
        completion(false)
        // Observe completion AFTER the real MainActor admission check, rather
        // than assuming a sleep or Task.yield means the callback was processed.
        try await h.wait { settled.contains(pending.id) }
        XCTAssertFalse(h.session.linkBlocked)
        XCTAssertFalse(h.session.externalOpenFailed)
        let positive = try h.offer(.open)
        h.session.confirmExternalOpen(positive.id) { _, callback in callback(false) }
        try await h.wait { h.session.externalOpenFailed }
    }

    func testActualAnchorNavigationPreservesDraftAndRecoversOnlyAfterExplicitNewCommit() async throws {
        try await checkActualFragmentRecovery(anchor: true)
    }

    func testActualLocationHashPreservesDraftAndRecoversOnlyAfterExplicitNewCommit() async throws {
        try await checkActualFragmentRecovery(anchor: false)
    }

    private func checkActualFragmentRecovery(anchor: Bool) async throws {
        let h = try Host.make(); defer { h.close() }
        try await h.load()
        let title = h.session.webView.title
        let old = try h.startDownload()
        let pending = try h.offer(.open)
        _ = try await h.session.webView.evaluateJavaScript(anchor
            ? "(() => { const a=document.createElement('a'); a.href='#section'; document.body.append(a); a.click(); return true; })()"
            : "(() => { location.hash='section'; return true; })()")
        try await h.wait { h.session.webView.url?.fragment == "section" }
        XCTAssertEqual(h.session.webView.title, title, "A real within-document navigation must retain this DOM")
        let draft = try await h.session.webView.evaluateJavaScript("document.querySelector('textarea').value")
        XCTAssertEqual(draft as? String, "FAKE UNSENT DRAFT")
        XCTAssertNil(h.session.externalAction)
        XCTAssertFalse(h.session.externalReadyForTesting)
        h.session.confirmExternalOpen(pending.id) { _, _ in XCTFail("Old fragment confirmation") }
        var cancelled = 0
        h.session.finishExternalDownload(old, accept: { XCTFail("Old fragment download") }, cancel: { cancelled += 1 })
        XCTAssertEqual(cancelled, 1)
        try await h.refreshFrame()
        XCTAssertFalse(h.session.offerExternalAction(.open, url: Host.destination,
            source: try XCTUnwrap(h.mainFrame), in: h.session.webView))
        let recovery = try XCTUnwrap(h.session.externalRecovery?.id)
        h.session.dismissExternalRecovery(recovery)
        XCTAssertNil(h.session.externalRecovery?.id)
        h.session.reloadForExternalActions(recovery)
        XCTAssertEqual(h.session.webView.title, title, "Dismissing recovery cannot discard the unsent draft")
        XCTAssertFalse(h.session.offerExternalAction(.open, url: Host.destination,
            source: try XCTUnwrap(h.mainFrame), in: h.session.webView))
        try await h.recover()
        var opens = 0
        let fresh = try h.offer(.open)
        h.session.confirmExternalOpen(fresh.id) { _, completion in opens += 1; completion(true) }
        h.session.confirmExternalOpen(fresh.id) { _, _ in opens += 1 }
        let download = try h.startDownload()
        var accepted = 0
        h.session.finishExternalDownload(download, accept: { accepted += 1 }, cancel: { XCTFail("Fresh handoff") })
        XCTAssertEqual(opens, 1); XCTAssertEqual(accepted, 1)
    }

    func testAllowedNavigationWithoutStartOrTerminalNeverAutomaticallyRecovers() async throws {
        let h = try Host.make(); defer { h.close() }
        try await h.load()
        for error in [nil, NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled),
                      NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)] as [NSError?] {
            let own = try Action.make(frame: XCTUnwrap(h.mainFrame), destination: h.session.service.policy.url)
            var policy: WKNavigationActionPolicy?
            h.session.webView(h.session.webView, decidePolicyFor: own) { policy = $0 }
            XCTAssertEqual(policy, .allow)
            if let error { h.session.webView(h.session.webView, didFailProvisionalNavigation: nil, withError: error) }
            h.session.webView(h.session.webView, didFinish: nil)
            h.session.mediaSceneChanged(.inactive); h.session.mediaSceneChanged(.active)
            XCTAssertFalse(h.session.externalReadyForTesting, "No terminal/Cancelled/finish/active is document proof")
            XCTAssertFalse(h.session.offerExternalAction(.open, url: Host.destination,
                source: try XCTUnwrap(h.mainFrame), in: h.session.webView))
            try await h.recover()
            XCTAssertNotNil(try h.offer(.open))
        }
    }

    func testRecoveryFromOldEpochOrDeselectedProfileCannotStartLoad() async throws {
        let h = try Host.make(); defer { h.close() }
        try await h.load()
        let own = try Action.make(frame: XCTUnwrap(h.mainFrame), destination: h.session.service.policy.url)
        h.session.webView(h.session.webView, decidePolicyFor: own) { XCTAssertEqual($0, .allow) }
        XCTAssertFalse(h.session.offerExternalAction(.open, url: Host.destination,
            source: try XCTUnwrap(h.mainFrame), in: h.session.webView))
        let recovery = try XCTUnwrap(h.session.externalRecovery?.id)
        var loads = 0
        h.session.externalRecoveryLoadForTesting = { _ in loads += 1 }
        h.selection.selected = false
        h.session.reloadForExternalActions(recovery)
        XCTAssertEqual(loads, 0)
        h.selection.selected = true
        try await h.load()
        h.session.reloadForExternalActions(recovery)
        XCTAssertEqual(loads, 0)
        XCTAssertTrue(h.session.externalReadyForTesting)
    }

    func testDismissedRecoveryCannotReviveWhenAnotherPromptUsesSameDocument() async throws {
        let h = try Host.make(); defer { h.close() }
        try await h.load()
        let own = try Action.make(frame: XCTUnwrap(h.mainFrame), destination: h.session.service.policy.url)
        h.session.webView(h.session.webView, decidePolicyFor: own) { XCTAssertEqual($0, .allow) }
        let frame = try XCTUnwrap(h.mainFrame)
        XCTAssertFalse(h.session.offerExternalAction(.open, url: Host.destination, source: frame, in: h.session.webView))
        let old = try XCTUnwrap(h.session.externalRecovery)
        h.session.dismissExternalRecovery(old.id)
        XCTAssertFalse(h.session.offerExternalAction(.open, url: Host.destination, source: frame, in: h.session.webView))
        let fresh = try XCTUnwrap(h.session.externalRecovery)
        XCTAssertEqual(old.document, fresh.document)
        XCTAssertNotEqual(old.id, fresh.id)
        var loads = 0
        h.session.externalRecoveryLoadForTesting = { _ in loads += 1 }
        h.session.reloadForExternalActions(old.id)
        h.session.dismissExternalRecovery(old.id)
        XCTAssertEqual(loads, 0)
        XCTAssertEqual(h.session.externalRecovery, fresh)
        // The fresh prompt remains useful and is consumed before any callback.
        h.session.reloadForExternalActions(fresh.id)
        h.session.reloadForExternalActions(fresh.id)
        XCTAssertEqual(loads, 1)
        XCTAssertNil(h.session.externalRecovery)
        XCTAssertFalse(h.session.externalReadyForTesting)
    }

    // Public WK objects supply the frame; only the navigation envelope/response
    // is synthetic. No private API or URL-based fabricated source identity.
    @MainActor private final class Action: WKNavigationAction {
        let frame: WKFrameInfo, destination: URL
        let download: Bool
        static func make(frame: WKFrameInfo, destination: URL, download: Bool = false) throws -> Action {
            Action(frame: frame, destination: destination, download: download)
        }
        private init(frame: WKFrameInfo, destination: URL, download: Bool) {
            self.frame = frame; self.destination = destination; self.download = download; super.init()
        }
        override var sourceFrame: WKFrameInfo { frame }
        override var targetFrame: WKFrameInfo? { frame }
        override var request: URLRequest { URLRequest(url: destination) }
        override var navigationType: WKNavigationType { .linkActivated }
        override var shouldPerformDownload: Bool { download }
    }
    @MainActor private final class Selection { var selected = true }
    @MainActor private final class Host: NSObject, WKScriptMessageHandler {
        static let destination = URL(string: "https://files.example.invalid/synthetic.csv")!
        let selection: Selection, session: BotWebSession, window: UIWindow
        let controller = UIViewController()
        let previous: UIWindow?
        var mainFrame: WKFrameInfo?, childFrame: WKFrameInfo?
        var loaded = false, closed = false
        static func make() throws -> Host {
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            return try Host(scene: scene)
        }
        private init(scene: UIWindowScene) throws {
            previous = scene.windows.first(where: \.isKeyWindow)
            window = UIWindow(windowScene: scene)
            let selected = Selection(); selection = selected
            var service = try BotServiceRecord(name: "External action fixture", address: "https://workspace.example.invalid")
            service.webProfileSelected = true
            session = BotWebSession(service: service, dataStore: .nonPersistent(), isSelected: { _ in selected.selected })
            super.init()
            session.webView.configuration.userContentController.add(self, name: "externalFixture")
            controller.view = session.webView
            window.rootViewController = controller; window.makeKeyAndVisible()
            session.enterMediaScreen(); session.mediaSceneChanged(.active)
        }
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.frameInfo.isMainFrame { mainFrame = message.frameInfo } else { childFrame = message.frameInfo }
        }
        func load() async throws {
            mainFrame = nil; childFrame = nil
            let title = UUID().uuidString
            _ = try XCTUnwrap(session.webView.loadHTMLString("<!doctype html><title>\(title)</title><textarea>FAKE UNSENT DRAFT</textarea>",
                                                            baseURL: session.service.policy.url))
            try await wait(timeout: loaded ? 20 : 75) {
                self.session.webView.title == title && !self.session.loading && self.session.externalReadyForTesting
            }
            try await refreshFrame(); loaded = true
        }
        func refreshFrame() async throws {
            mainFrame = nil
            let posted = try await session.webView.evaluateJavaScript("(() => { webkit.messageHandlers.externalFixture.postMessage('main'); return true; })()")
            XCTAssertEqual(posted as? Bool, true)
            try await wait { self.mainFrame != nil }
        }
        func recover() async throws {
            let recovery = try XCTUnwrap(session.externalRecovery?.id)
            let title = "RECOVERED_" + UUID().uuidString
            var loads = 0
            session.externalRecoveryLoadForTesting = { [weak session] destination in
                guard let session else { return }
                loads += 1
                // WebKit canonicalizes an empty root path to "/" after a real
                // load. Compare the complete URL with only that normalization;
                // a query, fragment, credentials or another path still fails.
                guard var observed = URLComponents(url: destination, resolvingAgainstBaseURL: false),
                      var expected = URLComponents(url: session.service.policy.url, resolvingAgainstBaseURL: false) else {
                    XCTFail("Recovery must have a valid root URL"); return
                }
                if observed.path.isEmpty { observed.path = "/" }
                if expected.path.isEmpty { expected.path = "/" }
                XCTAssertEqual(observed, expected, "Never replay a query or pairing fragment")
                XCTAssertNil(observed.query); XCTAssertNil(observed.fragment)
                session.webView.loadHTMLString("<!doctype html><title>\(title)</title><textarea>NEW DOCUMENT</textarea>", baseURL: destination)
            }
            session.reloadForExternalActions(recovery)
            session.reloadForExternalActions(recovery)
            XCTAssertEqual(loads, 1); XCTAssertFalse(session.externalReadyForTesting)
            try await wait(timeout: 20) { self.session.webView.title == title && !self.session.loading && self.session.externalReadyForTesting }
            session.externalRecoveryLoadForTesting = nil
            XCTAssertNil(session.externalRecovery?.id)
            try await refreshFrame()
        }
        func child() async throws -> WKFrameInfo {
            let posted = try await session.webView.evaluateJavaScript("""
            (() => { const f=document.createElement('iframe'); document.body.appendChild(f);
            f.contentWindow.eval("webkit.messageHandlers.externalFixture.postMessage('child')"); return true; })()
            """)
            XCTAssertEqual(posted as? Bool, true)
            try await wait { self.childFrame != nil }
            return try XCTUnwrap(childFrame)
        }
        func offer(_ kind: BotWebExternalActions.Kind) throws -> BotWebExternalActions.Action {
            session.touchedAt = Date()
            let action = try Action.make(frame: XCTUnwrap(mainFrame), destination: Self.destination, download: kind == .download)
            var policy: WKNavigationActionPolicy?
            session.webView(session.webView, decidePolicyFor: action) { policy = $0 }
            XCTAssertEqual(policy, .cancel)
            let pending = try XCTUnwrap(session.externalAction)
            XCTAssertEqual(pending.kind, kind)
            return pending
        }
        func startDownload() throws -> BotWebExternalActions.Action {
            let action = try offer(.download)
            var started: [BotWebExternalActions.Action] = []
            session.externalDownloadStartForTesting = { started.append($0) }
            session.downloadExternal(action.id); session.downloadExternal(action.id)
            session.externalDownloadStartForTesting = nil
            session.externalRecoveryLoadForTesting = nil
            XCTAssertEqual(started.count, 1); XCTAssertNil(session.externalAction)
            return try XCTUnwrap(started.first)
        }
        func wait(timeout: TimeInterval = 5, _ predicate: () -> Bool) async throws {
            let deadline = ProcessInfo.processInfo.systemUptime + timeout
            while !predicate(), ProcessInfo.processInfo.systemUptime < deadline { try await Task.sleep(for: .milliseconds(20)) }
            guard predicate() else { throw Failure.deadline }
        }
        func close() {
            guard !closed else { return }; closed = true
            session.externalDownloadStartForTesting = nil
            session.externalOpenCompletionForTesting = nil
            session.invalidate()
            session.webView.configuration.userContentController.removeScriptMessageHandler(forName: "externalFixture")
            controller.view = UIView(); window.isHidden = true; window.rootViewController = nil; previous?.makeKey()
            let folder = PendingFileFolder.live("BotDownloads/" + session.service.profileID.uuidString).root
            do { if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) } }
            catch { XCTFail("Cannot remove synthetic download folder") }
        }
    }
    private enum Failure: Error { case deadline }
}
#endif

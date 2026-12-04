#if DEBUG && targetEnvironment(simulator) && canImport(WoowAssistant)
import AssistantBrowser
import AssistantPersistence
import UIKit
import WebKit
import XCTest
@testable import WoowAssistant

/// KVC shims exercise nullable Objective-C object boundaries; they do not
/// reproduce the iOS 17 device crash. Separate real WK navigation and documents
/// exercise product policy without a server, TLS exception or system prompt.
@MainActor final class BotWebRequestCompatibilityTests: XCTestCase {
    func testPublicGettersHandleNilAndValidObjects() async throws {
        let h = try Host.make(); defer { h.close() }
        try await h.loadHTML()
        let frame = try XCTUnwrap(h.frame)
        var request = URLRequest(url: h.root)
        request.httpMethod = "POST"
        request.httpBody = Data("SYNTHETIC_REQUEST".utf8)
        let valid = Action(source: frame, target: frame, request: request)
        XCTAssertTrue(BotWebRequestAccess.sourceFrame(of: valid) === frame)
        XCTAssertEqual(BotWebRequestAccess.request(of: valid), request)
        try Self.assertSameRootURL(BotWebRequestAccess.url(of: frame), h.root)
        XCTAssertNil(BotWebRequestAccess.url(of: nil))

        let noSource = Action(source: nil, target: frame, request: request)
        XCTAssertNil(BotWebRequestAccess.sourceFrame(of: noSource))
        XCTAssertEqual(BotWebRequestAccess.request(of: noSource), request)
        let noFrameRequest = MissingRequestFrame(frame: frame, view: h.session.webView, root: h.root)
        XCTAssertNil(BotWebRequestAccess.url(of: noFrameRequest))
        let noActionRequest = Action(source: frame, target: frame, request: nil)
        XCTAssertTrue(BotWebRequestAccess.sourceFrame(of: noActionRequest) === frame)
        XCTAssertNil(BotWebRequestAccess.request(of: noActionRequest))
        XCTAssertEqual(try h.policy(noActionRequest), .cancel)
        XCTAssertNil(h.session.externalAction)
        XCTAssertNil(h.session.presentationAction)
        try await h.assertDocumentRetained()
    }

    func testFirstProgrammaticLoadAllowsOwnRootWithoutSourceRequest() async throws {
        let h = try Host.make(); defer { h.close() }
        XCTAssertNil(h.session.webView.url)
        XCTAssertFalse(h.session.started)
        let probe = InitialNavigationProbe(session: h.session)
        h.session.webView.navigationDelegate = probe
        h.session.open(h.root)
        try await h.wait { !probe.policies.isEmpty }
        XCTAssertEqual(probe.policies, [.allow])
        XCTAssertEqual(probe.urls.count, 1)
        try Self.assertSameRootURL(probe.urls.first ?? nil, h.root)
        XCTAssertEqual(probe.types, [.other])
        // The probe cancels transport AFTER obtaining the product's answer.
        // Completing local HTML is a separate real load, not an HTTPS receipt.
        h.session.webView.navigationDelegate = h.session
        try await h.loadHTML()
        let frame = try XCTUnwrap(h.frame)
        let missingRequest = MissingRequestFrame(frame: frame, view: h.session.webView, root: h.root)
        let missingSources: [WKFrameInfo?] = [nil, missingRequest]
        for source in missingSources {
            XCTAssertEqual(try h.policy(Action(source: source, target: frame,
                                              request: URLRequest(url: h.root), type: .other)), .allow)
        }
        XCTAssertEqual(probe.policies.count, 1)
        XCTAssertFalse(h.session.failed)
        try await h.assertDocumentRetained()
    }

    func testMissingSourceDeniesSensitiveRoutes() async throws {
        let h = try Host.make(); defer { h.close() }
        try await h.loadHTML()
        let frame = try XCTUnwrap(h.frame)
        let missingRequest = MissingRequestFrame(frame: frame, view: h.session.webView, root: h.root)
        XCTAssertTrue(missingRequest.webView === h.session.webView)
        XCTAssertTrue(missingRequest.isMainFrame)
        let missingSources: [WKFrameInfo?] = [nil, missingRequest]
        for source in missingSources {
            for download in [false, true] {
                h.session.touchedAt = Date()
                XCTAssertEqual(try h.policy(Action(source: source, target: frame,
                    request: URLRequest(url: Host.external), download: download)), .cancel)
                XCTAssertNil(h.session.externalAction, "A tap/current own-origin URL cannot replace missing provenance")
            }
            for url in h.pageFiles {
                h.session.touchedAt = Date()
                XCTAssertEqual(try h.policy(Action(source: source, target: frame,
                    request: URLRequest(url: url), download: true)), .cancel)
            }
            XCTAssertEqual(try h.policy(Action(source: source, target: frame,
                request: URLRequest(url: Host.nativeServices))), .cancel)
            XCTAssertNil(h.session.presentationAction)
        }
        var authorizationCalls = 0
        h.session.mediaAuthorizationForTesting = { _ in authorizationCalls += 1; return true }
        var answers: [WKPermissionDecision] = []
        h.session.webView(h.session.webView, requestMediaCapturePermissionFor: frame.securityOrigin,
            initiatedByFrame: missingRequest, type: .microphone) { answers.append($0) }
        XCTAssertEqual(answers, [.deny])
        XCTAssertNil(h.session.mediaConsent)
        XCTAssertEqual(authorizationCalls, 0)
        XCTAssertTrue(h.session.downloads.items.isEmpty)
        try await h.assertDocumentRetained()
    }

    func testTrustedSourcePreservesSensitiveRouteAdmission() async throws {
        let h = try Host.make(); defer { h.close() }
        try await h.loadHTML()
        let frame = try XCTUnwrap(h.frame)
        try Self.assertSameRootURL(BotWebRequestAccess.url(of: frame), h.root)
        for download in [false, true] {
            h.session.touchedAt = Date()
            XCTAssertEqual(try h.policy(Action(source: frame, target: frame,
                request: URLRequest(url: Host.external), download: download)), .cancel)
            let pending = try XCTUnwrap(h.session.externalAction)
            XCTAssertEqual(pending.kind, download ? .download : .open)
            XCTAssertEqual(pending.url, Host.external)
            h.session.cancelExternalAction(pending.id)
        }
        for url in h.pageFiles {
            h.session.touchedAt = Date()
            XCTAssertEqual(try h.policy(Action(source: frame, target: frame,
                request: URLRequest(url: url), download: true)), .download)
        }
        XCTAssertEqual(try h.policy(Action(source: frame, target: frame,
            request: URLRequest(url: Host.nativeServices))), .cancel)
        XCTAssertEqual(h.session.presentationAction, .services)
        h.session.presentationAction = nil
        var authorizationCalls = 0
        h.session.mediaAuthorizationForTesting = { _ in authorizationCalls += 1; return true }
        var answers: [WKPermissionDecision] = []
        h.session.webView(h.session.webView, requestMediaCapturePermissionFor: frame.securityOrigin,
            initiatedByFrame: frame, type: .microphone) { answers.append($0) }
        XCTAssertTrue(answers.isEmpty)
        XCTAssertEqual(authorizationCalls, 0, "Valid provenance still requires explicit consent")
        let consent = try XCTUnwrap(h.session.mediaConsent)
        h.session.decideMediaConsent(consent.id, allow: true)
        try await h.wait { !answers.isEmpty }
        XCTAssertEqual(answers, [.grant])
        XCTAssertEqual(authorizationCalls, 1)
        XCTAssertTrue(h.session.downloads.items.isEmpty, "Policy admission does not transfer a file")
        try await h.assertDocumentRetained()
    }

    /// WK may append a root slash. Preserve every other URL component and the
    /// original request input; only an empty path is equivalent to "/" here.
    private static func assertSameRootURL(_ actual: URL?, _ expected: URL,
                                          file: StaticString = #filePath, line: UInt = #line) throws {
        var observed = try XCTUnwrap(actual.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) },
                                     file: file, line: line)
        var wanted = try XCTUnwrap(URLComponents(url: expected, resolvingAgainstBaseURL: false), file: file, line: line)
        if observed.path.isEmpty { observed.path = "/" }
        if wanted.path.isEmpty { wanted.path = "/" }
        XCTAssertEqual(observed, wanted, file: file, line: line)
    }

    /// Only the public KVC object reads are synthetic. Typed getters fail the
    /// test if policy regresses to bridging a declared-nonoptional request.
    @MainActor private final class Action: WKNavigationAction {
        let source: WKFrameInfo?, target: WKFrameInfo
        let objectRequest: NSURLRequest?
        let type: WKNavigationType, download: Bool
        init(source: WKFrameInfo?, target: WKFrameInfo, request: URLRequest?,
             type: WKNavigationType = .linkActivated, download: Bool = false) {
            self.source = source; self.target = target
            objectRequest = request.map { $0 as NSURLRequest }
            self.type = type; self.download = download; super.init()
        }
        nonisolated override func value(forKey key: String) -> Any? {
            if key == #keyPath(WKNavigationAction.sourceFrame) {
                let object: WKFrameInfo? = MainActor.assumeIsolated { source }
                return object
            }
            if key == #keyPath(WKNavigationAction.request) {
                let object: NSURLRequest? = MainActor.assumeIsolated { objectRequest }
                return object
            }
            return super.value(forKey: key)
        }
        override var sourceFrame: WKFrameInfo {
            XCTFail("Use the nullable public KVC source-frame object")
            return target
        }
        override var request: URLRequest {
            XCTFail("Use the nullable public KVC request object before bridging")
            return URLRequest(url: Host.external)
        }
        override var targetFrame: WKFrameInfo? { target }
        override var navigationType: WKNavigationType { type }
        override var shouldPerformDownload: Bool { download }
    }

    /// Keep genuine native frame/view/origin metadata while removing ONLY the
    /// frame request. This prevents unrelated provenance failures hiding a bug.
    @MainActor private final class MissingRequestFrame: WKFrameInfo {
        let frame: WKFrameInfo, view: WKWebView, root: URL
        init(frame: WKFrameInfo, view: WKWebView, root: URL) {
            self.frame = frame; self.view = view; self.root = root; super.init()
        }
        nonisolated override func value(forKey key: String) -> Any? {
            if key == #keyPath(WKFrameInfo.request) { return nil }
            return super.value(forKey: key)
        }
        override var request: URLRequest {
            XCTFail("Use the nullable public KVC frame request object")
            return URLRequest(url: root)
        }
        override var isMainFrame: Bool { frame.isMainFrame }
        override var securityOrigin: WKSecurityOrigin { frame.securityOrigin }
        override var webView: WKWebView? { view }
    }

    @MainActor private final class InitialNavigationProbe: NSObject, WKNavigationDelegate {
        let session: BotWebSession
        var policies: [WKNavigationActionPolicy] = []
        var urls: [URL?] = []
        var types: [WKNavigationType] = []
        init(session: BotWebSession) { self.session = session }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            urls.append(BotWebRequestAccess.request(of: action)?.url)
            types.append(action.navigationType)
            session.webView(webView, decidePolicyFor: action) { policy in
                self.policies.append(policy)
                decisionHandler(.cancel)
            }
        }
    }

    @MainActor private final class Host: NSObject, WKScriptMessageHandler {
        static let external = URL(string: "https://external.example.invalid/synthetic.txt")!
        static let nativeServices = URL(string: "woowtech-ui://services")!
        let session: BotWebSession, window: UIWindow, root: URL
        let controller = UIViewController()
        let previous: UIWindow?
        let title = UUID().uuidString
        var frame: WKFrameInfo?
        var closed = false
        var pageFiles: [URL] {
            [URL(string: "blob:" + root.absoluteString + UUID().uuidString)!,
             URL(string: "data:text/plain,SYNTHETIC_FILE")!]
        }
        static func make() throws -> Host {
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            return try Host(scene: scene)
        }
        private init(scene: UIWindowScene) throws {
            previous = scene.windows.first(where: \.isKeyWindow)
            window = UIWindow(windowScene: scene)
            var service = try BotServiceRecord(name: "Request compatibility fixture",
                address: "https://request-\(UUID().uuidString.lowercased()).example.invalid/")
            service.webProfileSelected = true
            root = service.policy.url
            session = BotWebSession(service: service, dataStore: .nonPersistent(), isSelected: { _ in true })
            super.init()
            session.webView.configuration.userContentController.add(self, name: "requestFixture")
            controller.view = session.webView
            window.rootViewController = controller; window.makeKeyAndVisible()
            session.enterMediaScreen(); session.mediaSceneChanged(.active)
        }
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.frameInfo.isMainFrame { frame = message.frameInfo }
        }
        func loadHTML() async throws {
            let html = """
            <!doctype html><meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'">
            <title>\(title)</title><textarea id="draft">SYNTHETIC_UNSENT_DRAFT</textarea>
            <script>window.originalDraft=document.getElementById('draft');</script>
            """
            _ = try XCTUnwrap(session.webView.loadHTMLString(html, baseURL: root))
            try await wait(timeout: 75) {
                self.session.webView.title == self.title && !self.session.loading
                    && self.session.externalReadyForTesting && self.session.mediaReadyForTesting
            }
            try BotWebRequestCompatibilityTests.assertSameRootURL(session.webView.url, root)
            XCTAssertFalse(session.failed)
            let posted = try await session.webView.evaluateJavaScript("(() => { webkit.messageHandlers.requestFixture.postMessage('main'); return true; })()")
            XCTAssertEqual(posted as? Bool, true)
            try await wait { self.frame != nil }
        }
        func policy(_ action: WKNavigationAction) throws -> WKNavigationActionPolicy {
            var answers: [WKNavigationActionPolicy] = []
            session.webView(session.webView, decidePolicyFor: action) { answers.append($0) }
            XCTAssertEqual(answers.count, 1, "Policy must complete exactly once")
            return try XCTUnwrap(answers.first)
        }
        func assertDocumentRetained() async throws {
            let retained = try await session.webView.evaluateJavaScript("document.title === '\(title)' && document.getElementById('draft') === window.originalDraft && window.originalDraft.value === 'SYNTHETIC_UNSENT_DRAFT'")
            XCTAssertEqual(retained as? Bool, true)
        }
        func wait(timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
            let deadline = ProcessInfo.processInfo.systemUptime + timeout
            while !condition(), ProcessInfo.processInfo.systemUptime < deadline {
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            guard condition() else { throw Failure.deadline }
        }
        func close() {
            guard !closed else { return }; closed = true
            session.mediaAuthorizationForTesting = nil
            session.webView.navigationDelegate = session
            session.invalidate()
            session.webView.configuration.userContentController.removeScriptMessageHandler(forName: "requestFixture")
            controller.view = UIView(); window.isHidden = true; window.rootViewController = nil; previous?.makeKey()
            let folder = PendingFileFolder.live("BotDownloads/" + session.service.profileID.uuidString).root
            do {
                if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
            } catch { XCTFail("Cannot remove this fixture's download folder") }
        }
    }
    private enum Failure: Error { case deadline }
}
#endif

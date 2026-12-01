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
    private enum FixtureError: Error { case deadline, missingNavigation }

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
        let result = try await host.js(script)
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
        var completions: [Adapter.Completion] = []
        var onCancel: (() -> Void)?
        func receive(_ message: Adapter.Message, reply: @escaping Adapter.Completion) -> Adapter.Cancellation? {
            if let hello = message.hello {
                helloCalls += 1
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

    @MainActor private final class Host: NSObject, WKNavigationDelegate {
        let url = URL(string: "https://workspace.example.invalid/page")!
        let webView: WKWebView
        let window: UIWindow
        let previousKeyWindow: UIWindow?
        let gate = Gate()
        var selected: BotServiceRecord?
        var adapter: Adapter?
        var forwardLifecycle = true
        var endedBeforeAllow = false
        var holdNavigationTo: URL?
        private(set) var heldNavigationPolicy: ((WKNavigationActionPolicy) -> Void)?
        private(set) var heldNavigationURL: URL?
        private(set) var heldSourceHost: String?
        private var loadFinished = false
        private var loadError: Error?
        private var localLoadPending = false
        private var expectedLoad: WKNavigation?

        init(controller: WKUserContentController? = nil) throws {
            var record = try BotServiceRecord(name: "Synthetic callback service", address: "https://workspace.example.invalid")
            record.nativePairing = true; record.nativeVerified = true; selected = record
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            if let controller { configuration.userContentController = controller }
            webView = WKWebView(frame: .zero, configuration: configuration)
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

        func js(_ source: String) async throws -> String {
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
            let value = try XCTUnwrap(result).get()
            return value as? String ?? String(describing: value)
        }

        func wait(_ condition: () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(30)
            while !condition() {
                if Date() >= deadline {
                    XCTFail("Native WK fixture state did not arrive before the deadline")
                    throw FixtureError.deadline
                }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if forwardLifecycle {
                let hadPending = (adapter?.pendingCount ?? 0) > 0
                adapter?.willAllowNavigation(in: webView, action: action)
                if hadPending, action.targetFrame?.isMainFrame == true {
                    endedBeforeAllow = adapter?.pendingCount == 0 && adapter?.isRegistered == false
                }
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
            if forwardLifecycle { adapter?.didStartProvisionalNavigation(in: webView) }
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if let expectedLoad, navigation === expectedLoad { loadFinished = true }
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if let expectedLoad, navigation === expectedLoad { loadError = error }
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if let expectedLoad, navigation === expectedLoad { loadError = error }
        }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { adapter?.webContentProcessDidTerminate(in: webView) }

        func cancelHeldNavigation() {
            let decision = heldNavigationPolicy
            heldNavigationPolicy = nil; holdNavigationTo = nil
            decision?(.cancel)
        }

        func close() {
            adapter?.close(); adapter = nil
            cancelHeldNavigation()
            webView.stopLoading(); webView.navigationDelegate = nil
            webView.removeFromSuperview(); window.isHidden = true; window.rootViewController = nil
            previousKeyWindow?.makeKeyAndVisible()
        }
    }
}
#endif

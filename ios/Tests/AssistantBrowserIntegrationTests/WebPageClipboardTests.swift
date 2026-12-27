#if DEBUG && targetEnvironment(simulator) && canImport(WoowAssistant)
import UIKit
import WebKit
import XCTest
@testable import WoowAssistant

/// G7 for the browser and the chat's web-task tabs (Play e1606772 UserBrowser.kt and WebStack.kt on WebTab.kt: a
/// plain Android WebView with no clipboard policy, so its defaults): a page may write the clipboard but every reading
/// path is refused without a prompt, as on the woowtechbot service page (BotWebClipboardTests). Real WK documents in
/// the production sessions, real page script, top document only (subframes get the same every-frame script). Writing
/// needs a real tap and is covered by BrowserClipboardUITests; nothing here touches the pasteboard.
@MainActor final class WebPageClipboardTests: XCTestCase {
    // The synthetic origin BrowserSessionNavigationTests loads in a bare BrowserSession; nothing is fetched.
    private let origin = URL(string: "https://research.example.invalid/clipboard-test")!

    func testBrowserAndWebTaskPagesCarryTheReadDenialOnceInEveryFrame() {
        let source = WebClipboardScripts.readDenialSource
        let browser = BrowserSession(dataStore: .nonPersistent())
        let task = ChatWebTaskTab(dataStore: .nonPersistent())
        for controller in [browser.webView.configuration.userContentController, task.webView.configuration.userContentController] {
            let scripts = controller.userScripts.filter { $0.source == source }
            XCTAssertEqual(scripts.count, 1)
            XCTAssertEqual(scripts.first?.injectionTime, .atDocumentStart)
            XCTAssertEqual(scripts.first?.isForMainFrameOnly, false)
        }
        // A page the browser lends to a task keeps the browser's one copy.
        let lent = ChatWebTaskTab(borrowing: browser.webView)
        XCTAssertEqual(lent.webView.configuration.userContentController.userScripts.filter { $0.source == source }.count, 1)
        // A popup shares its opener's controller: installing again adds nothing.
        let shared = WKUserContentController()
        WebClipboardScripts.installReadDenial(in: shared)
        WebClipboardScripts.installReadDenial(in: shared)
        XCTAssertEqual(shared.userScripts.filter { $0.source == source }.count, 1)
    }

    func testBrowserPageCannotReadTheClipboardLikeAndroidWebView() async throws {
        let browser = BrowserSession(dataStore: .nonPersistent())
        let host = try Host(browser.webView); defer { browser.cancel(); host.close() }
        try await host.load(origin)
        try await assertReadsRefused(browser.webView)
    }

    func testWebTaskPageCannotReadTheClipboardLikeAndroidWebView() async throws {
        // The fixture origin lets the task tab's own policy open the synthetic page; nothing is fetched.
        let task = ChatWebTaskTab(dataStore: .nonPersistent(), fixtureOrigin: origin)
        let host = try Host(task.webView); defer { host.close() }
        try await host.load(origin)
        try await assertReadsRefused(task.webView)
    }

    private func assertReadsRefused(_ view: WKWebView, file: StaticString = #filePath, line: UInt = #line) async throws {
        let result = try await view.callAsyncJavaScript("""
            async function outcome(call) {
              try { await call(); return 'resolved'; } catch (e) { return e.name + ':' + e.message; }
            }
            var clip = navigator.clipboard;
            var readText = await outcome(function () { return clip.readText(); });
            var read = await outcome(function () { return clip.read(); });
            // A page cannot put the native readers back.
            try { Object.defineProperty(Object.getPrototypeOf(clip), 'readText', { value: function () { return 'x'; } }); } catch (e) {}
            try { clip.readText = function () { return 'x'; }; } catch (e) {}
            var again = await outcome(function () { return clip.readText(); });
            var paste = document.execCommand('paste');
            var pasteUpper = document.execCommand('PASTE');
            var writeNative = /\\[native code\\]/.test(Function.prototype.toString.call(clip.writeText));
            var selectAll = document.execCommand('selectAll');
            return [readText, read, again, String(paste), String(pasteUpper), String(writeNative), String(selectAll)].join('|');
            """, arguments: [:], in: nil, contentWorld: .page) as? String
        let refused = "NotAllowedError:Read permission denied."
        XCTAssertEqual(result, [refused, refused, refused, "false", "false", "true", "true"].joined(separator: "|"),
                       "Reads refused with Chromium's error, execCommand('paste') false, other commands untouched",
                       file: file, line: line)
    }

    /// The page on screen in a window, as the browser and a task tab shown to the person are.
    @MainActor private final class Host {
        let view: WKWebView
        let window: UIWindow
        let controller = UIViewController()
        let previous: UIWindow?
        var closed = false
        init(_ view: WKWebView) throws {
            self.view = view
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            previous = scene.windows.first(where: \.isKeyWindow)
            window = UIWindow(windowScene: scene)
            controller.view = view
            window.rootViewController = controller; window.makeKeyAndVisible()
        }
        func load(_ origin: URL) async throws {
            let marker = UUID().uuidString
            _ = try XCTUnwrap(view.loadHTMLString("<!doctype html><title>\(marker)</title><body contenteditable>x</body>",
                                                  baseURL: origin))
            let deadline = ProcessInfo.processInfo.systemUptime + 75
            while view.title != marker || view.isLoading, ProcessInfo.processInfo.systemUptime < deadline {
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            XCTAssertEqual(view.title, marker)
        }
        func close() {
            guard !closed else { return }; closed = true
            controller.view = UIView(); window.isHidden = true; window.rootViewController = nil; previous?.makeKey()
        }
    }
}
#endif

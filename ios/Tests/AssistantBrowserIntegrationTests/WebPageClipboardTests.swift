#if DEBUG && targetEnvironment(simulator) && canImport(WoowAssistant)
import UIKit
import WebKit
import XCTest
@testable import WoowAssistant

/// G7 for the browser and the chat's web-task tabs (Play e1606772 UserBrowser.kt and WebStack.kt on WebTab.kt: a
/// plain Android WebView with no clipboard policy, so its defaults): a page may write the clipboard but every reading
/// path is refused without a prompt, as on the woowtechbot service page (BotWebClipboardTests). Real WK documents in
/// the production sessions, real page script, top document first; blank frames and windows the page opens itself
/// (WebFrameGuard) at the end. Writing needs a real tap and is covered by BrowserClipboardUITests; nothing here
/// touches the pasteboard.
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

    // MARK: Blank frames and windows the page opens itself (WebFrameGuard, G7, F5)

    /// WebKit runs no user script in a frame's initial empty document, so these reach the readers only through the
    /// guard in the page's own script. A missed path shows WebKit's own answer (another message, or a Paste callout
    /// that never settles: "pending") instead of Chromium's "Read permission denied.".
    func testBlankSubframesInTheBrowserCannotReadTheClipboardOrTheLocation() async throws {
        let browser = BrowserSession(dataStore: .nonPersistent())
        let host = try Host(browser.webView); defer { browser.cancel(); host.close() }
        try await host.load(origin)
        let result = try await browser.webView.callAsyncJavaScript(Self.settleHelpers + """
            var blank = document.createElement('iframe');
            document.body.appendChild(blank);
            var viaWindow = await settle(blank.contentWindow.navigator.clipboard.readText());
            var viaIndex = await settle(frames[0].navigator.clipboard.read());
            var viaDocument = await settle(blank.contentDocument.defaultView.navigator.clipboard.readText());
            var paste = String(frames[0].document.execCommand('paste'));
            var location = await located(frames[0].navigator.geolocation);
            var holder = document.createElement('div');
            document.body.appendChild(holder);
            holder.innerHTML = '<iframe></iframe>';
            var viaMarkup = await settle(holder.firstChild.contentWindow.navigator.clipboard.readText());
            var inner = blank.contentDocument.createElement('iframe');
            blank.contentDocument.body.appendChild(inner);
            var nested = await settle(inner.contentWindow.navigator.clipboard.readText());
            return [viaWindow, viaIndex, viaDocument, paste, location, viaMarkup, nested].join('|');
            """, arguments: [:], in: nil, contentWorld: .page) as? String
        let refused = "NotAllowedError:Read permission denied."
        XCTAssertEqual(result, [refused, refused, refused, "false", "error:1", refused, refused].joined(separator: "|"))
    }

    /// The same two scripts on a bare view that lets every load through and opens popups with the shared
    /// configuration, as a popup is opened: `window.open('')`, an explicit about:blank and a srcdoc frame whose own
    /// inline script reads at once. The popup row checks the guard; the srcdoc row checks that WebKit runs the user
    /// scripts in a srcdoc document before its own inline script (WebFrameGuard's known gap); the about:blank row
    /// passes through either path (WebKit's own copy, or the guard's re-patch on load, which runs before the page's).
    func testOpenedWindowsAndLoadedBlankFramesCannotReadTheClipboard() async throws {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        WebGeolocationScripts.installDenial(in: configuration.userContentController)
        WebClipboardScripts.installReadDenial(in: configuration.userContentController)
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 480), configuration: configuration)
        let popups = PopupOpener()
        view.uiDelegate = popups
        let host = try Host(view); defer { host.close() }
        try await host.load(origin)
        let result = try await view.callAsyncJavaScript(Self.settleHelpers + """
            var opened = window.open('');
            var popup = opened ? await settle(opened.navigator.clipboard.readText()) : 'no popup';
            var popupLocation = opened ? await located(opened.navigator.geolocation) : 'no popup';
            function framed(setup) {
              return new Promise(function (resolve) {
                var id = String(Math.random());
                setTimeout(function () { resolve('pending'); }, 5000);
                window.addEventListener('message', function (e) { if (e.data && e.data.id === id) resolve(e.data.result); });
                var f = document.createElement('iframe');
                setup(f, id);
                document.body.appendChild(f);
              });
            }
            var reader = "navigator.clipboard.readText().then(function () { return 'resolved'; }, " +
              "function (e) { return e.name + ':' + e.message; }).then(function (r) { parent.postMessage({ id: ID, result: r }, '*'); });";
            var srcdoc = await framed(function (f, id) {
              f.srcdoc = '<script>' + reader.replace('ID', JSON.stringify(id)) + '</' + 'script>';
            });
            var aboutBlank = await framed(function (f, id) {
              f.src = 'about:blank';
              f.addEventListener('load', function () {
                var w = f.contentWindow;
                w.eval(reader.replace('ID', JSON.stringify(id)));
              });
            });
            return [popup, popupLocation, srcdoc, aboutBlank].join('|');
            """, arguments: [:], in: nil, contentWorld: .page) as? String
        let refused = "NotAllowedError:Read permission denied."
        XCTAssertEqual(result, [refused, "error:1", refused, refused].joined(separator: "|"))
        XCTAssertEqual(popups.opened.count, 1, "window.open('') opened one popup with the shared configuration")
    }

    private static let settleHelpers = """
        function settle(p) {
          return Promise.race([
            Promise.resolve(p).then(function () { return 'resolved'; }, function (e) { return e.name + ':' + e.message; }),
            new Promise(function (resolve) { setTimeout(function () { resolve('pending'); }, 3000); })]);
        }
        function located(geo) {
          return new Promise(function (resolve) {
            setTimeout(function () { resolve('pending'); }, 3000);
            geo.getCurrentPosition(function () { resolve('ok'); }, function (e) { resolve('error:' + e.code); });
          });
        }

        """

    /// Opens a popup with the configuration WebKit passes, as a popup sharing its opener's controller is.
    @MainActor private final class PopupOpener: NSObject, WKUIDelegate {
        var opened: [WKWebView] = []
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            let popup = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 480), configuration: configuration)
            opened.append(popup)
            return popup
        }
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

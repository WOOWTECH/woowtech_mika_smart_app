#if DEBUG && targetEnvironment(simulator) && canImport(WoowAssistant)
import AssistantBrowser
import AssistantPersistence
import UIKit
import WebKit
import XCTest
@testable import WoowAssistant

/// G7 (Play e1606772 BotServiceActivity.kt: no clipboard policy, so Android WebView's defaults): a woowtechbot
/// service page may write the clipboard but every reading path is refused without a prompt. Real WK document, real
/// page script. Writing needs a real tap and is covered by BotMobileSystemUITests; nothing here touches the pasteboard.
@MainActor final class BotWebClipboardTests: XCTestCase {
    func testServicePageCarriesTheReadDenialOnceInEveryFrame() throws {
        let host = try Host(); defer { host.close() }
        let scripts = host.session.webView.configuration.userContentController.userScripts
            .filter { $0.source == WebClipboardScripts.readDenialSource }
        XCTAssertEqual(scripts.count, 1)
        XCTAssertEqual(scripts.first?.injectionTime, .atDocumentStart)
        XCTAssertEqual(scripts.first?.isForMainFrameOnly, false)
    }

    func testReadingIsRefusedLikeAndroidWebViewAndWritingStaysNative() async throws {
        let host = try Host(); defer { host.close() }
        try await host.load()
        let result = try await host.session.webView.callAsyncJavaScript("""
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
                       "Reads refused with Chromium's error, execCommand('paste') false, other commands untouched")
    }

    @MainActor private final class Host {
        let session: BotWebSession
        let window: UIWindow
        let controller = UIViewController()
        let previous: UIWindow?
        var closed = false
        init() throws {
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            previous = scene.windows.first(where: \.isKeyWindow)
            window = UIWindow(windowScene: scene)
            var service = try BotServiceRecord(name: "Clipboard fixture", address: "https://clipboard.example.invalid")
            service.webProfileSelected = true
            session = BotWebSession(service: service, dataStore: .nonPersistent(), isSelected: { _ in true })
            controller.view = session.webView
            window.rootViewController = controller; window.makeKeyAndVisible()
        }
        func load() async throws {
            let marker = UUID().uuidString
            _ = try XCTUnwrap(session.webView.loadHTMLString("<!doctype html><title>\(marker)</title><body contenteditable>x</body>",
                                                             baseURL: session.service.policy.url))
            let deadline = ProcessInfo.processInfo.systemUptime + 75
            while session.webView.title != marker || session.loading, ProcessInfo.processInfo.systemUptime < deadline {
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            XCTAssertEqual(session.webView.title, marker)
        }
        func close() {
            guard !closed else { return }; closed = true
            session.invalidate()
            controller.view = UIView(); window.isHidden = true; window.rootViewController = nil; previous?.makeKey()
            let folder = PendingFileFolder.live("BotDownloads/" + session.service.profileID.uuidString).root
            if FileManager.default.fileExists(atPath: folder.path) { try? FileManager.default.removeItem(at: folder) }
        }
    }
}
#endif

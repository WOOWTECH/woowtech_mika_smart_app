import Foundation
import WebKit

/// The clipboard as Play's web pages have it (G7, e1606772): the woowtechbot
/// service page (BotServiceActivity.kt), the browser (UserBrowser.kt) and the
/// chat's web-task tabs (WebStack.kt) all use a plain Android WebView with no
/// clipboard policy: no setting, no bridge, and their permission callbacks
/// (BotWebMediaPermissions.kt; WebTab.kt onPermissionRequest) deny everything
/// but, for the service page, camera and microphone. So Android WebView's
/// defaults decide:
/// - writing (navigator.clipboard.writeText / write, execCommand copy and cut
///   after a tap) works, with no App prompt;
/// - reading (navigator.clipboard.readText / read) is refused with
///   NotAllowedError and no prompt, and execCommand('paste') returns false;
/// - the person can still paste into a field with the system menu or keyboard.
/// iOS WebKit would instead let a page read after a tap (its own Paste callout,
/// or no callout for text the page copied itself), so this page-world script
/// takes the reading paths away in every frame. Writing is left to WebKit.
enum WebClipboardScripts {
    /// The read denial, in every frame from document start.
    static func readDenial() -> WKUserScript {
        WKUserScript(source: readDenialSource, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
    }

    /// Adds `readDenial()` once; a popup's configuration can share its opener's controller.
    static func installReadDenial(in controller: WKUserContentController) {
        guard !controller.userScripts.contains(where: { $0.source == readDenialSource }) else { return }
        controller.addUserScript(readDenial())
    }

    static let readDenialSource = """
        (function () {
          function refused() {
            return Promise.reject(new DOMException('Read permission denied.', 'NotAllowedError'));
          }
          var clip = navigator.clipboard;
          if (clip) {
            var methods = { read: function read() { return refused(); },
                            readText: function readText() { return refused(); } };
            [Object.getPrototypeOf(clip), clip].forEach(function (target) {
              Object.keys(methods).forEach(function (name) {
                try { Object.defineProperty(target, name, { value: methods[name], writable: false, configurable: false }); }
                catch (e) {}
              });
            });
          }
          var exec = Document.prototype.execCommand;
          if (typeof exec === 'function') {
            var guarded = function execCommand(command) {
              if (String(command).toLowerCase() === 'paste') return false;
              return exec.apply(this, arguments);
            };
            try { Object.defineProperty(Document.prototype, 'execCommand', { value: guarded, writable: false, configurable: false }); }
            catch (e) {}
          }
        })();
        """
}

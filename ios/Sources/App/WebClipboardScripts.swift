import Foundation
import WebKit

/// The clipboard as Play's woowtechbot service page has it (G7, e1606772).
/// BotServiceActivity.kt gives its WebView no clipboard policy (no setting, no
/// bridge, and BotWebMediaPermissions.kt denies every permission request other
/// than camera and microphone), so Android WebView's defaults decide:
/// - writing (navigator.clipboard.writeText / write, execCommand copy and cut
///   after a tap) works, with no App prompt;
/// - reading (navigator.clipboard.readText / read) is refused with
///   NotAllowedError and no prompt, and execCommand('paste') returns false;
/// - the person can still paste into a field with the system menu or keyboard.
/// iOS WebKit would instead let a page read after a tap (its own Paste callout,
/// or no callout for text the page copied itself), so this page-world script
/// takes the reading paths away in every frame. Writing is left to WebKit.
enum WebClipboardScripts {
    static func botReadDenial() -> WKUserScript {
        WKUserScript(source: readDenialSource, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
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

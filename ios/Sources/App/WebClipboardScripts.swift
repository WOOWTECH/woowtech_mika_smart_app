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
/// takes the reading paths away in every frame, including the blank frames and
/// windows a page opens itself (WebFrameGuard). Writing is left to WebKit.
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

    /// The whole script: `readDenialPatch` in this frame and, through WebFrameGuard, in every blank frame or
    /// window the page opens itself.
    static let readDenialSource = WebFrameGuard.script(patch: readDenialPatch)

    /// Replaces the readers of one window's realm and locks them; running it again on the same realm changes
    /// nothing. The command is turned into a string once, so an object cannot say "copy" to the check and "paste"
    /// to WebKit.
    static let readDenialPatch = """
        function (win) {
          var clip = win.navigator && win.navigator.clipboard;
          if (clip) {
            var Refusal = win.DOMException, Pending = win.Promise, reject = Pending.reject;
            var refused = function () {
              return apply(reject, Pending, [new Refusal('Read permission denied.', 'NotAllowedError')]);
            };
            var methods = [['read', function read() { return refused(); }],
                           ['readText', function readText() { return refused(); }]];
            var targets = [protoOf(clip), clip];
            for (var t = 0; t < targets.length; t += 1) {
              for (var m = 0; m < methods.length; m += 1) lock(targets[t], methods[m][0], methods[m][1]);
            }
          }
          var docProto = win.Document && win.Document.prototype;
          var exec = docProto && docProto.execCommand;
          if (typeof exec === 'function') {
            lock(docProto, 'execCommand', function execCommand(command) {
              var name = toStr(command);
              if (apply(lower, name, []) === 'paste') return false;
              return apply(exec, this, [name, arguments[1], arguments[2]]);
            });
          }
        }
        """
}

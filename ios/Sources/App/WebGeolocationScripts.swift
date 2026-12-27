import Foundation
import WebKit

/// navigator.geolocation as Play's woowtech edition has it (G5, F5):
/// - the browser and the chat's web-task pages never get a location
///   (Play WebTab.kt onGeolocationPermissionsShowPrompt answers false);
/// - a selected woowtechbot service page asks the App, which asks the person
///   first and only then the system, and hands over an approximate position
///   (Play BotWebGeolocationPermissions.kt).
/// iOS WebKit before iOS 27 has no geolocation permission delegate, so both are
/// page-world scripts that replace the three Geolocation methods in every frame,
/// including the blank frames and windows a page opens itself (WebFrameGuard).
enum WebGeolocationScripts {
    /// The message handler name the woowtechbot service page uses.
    static let botHandlerName = "woowBotLocation"

    /// Adds `denyAll()` once; a popup's configuration can share its opener's controller.
    static func installDenial(in controller: WKUserContentController) {
        let script = denyAll()
        guard !controller.userScripts.contains(where: { $0.source == script.source }) else { return }
        controller.addUserScript(script)
    }

    /// Every request fails with PERMISSION_DENIED and nothing reaches the system.
    static func denyAll() -> WKUserScript {
        WKUserScript(source: install(ask: """
            function (success, error, alive) {
              setTimeout(function () { if (alive()) fail(error, 1); }, 0);
            }
            """), injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
    }

    /// Each request goes to the App; it answers {ok, latitude, longitude,
    /// accuracy, timestamp} or {ok: false, code}. A watch gets one position.
    static func botBridge() -> WKUserScript {
        WKUserScript(source: install(ask: """
            function (success, error, alive) {
              var handlers = window.webkit && window.webkit.messageHandlers;
              var bridge = handlers && handlers.\(botHandlerName);
              if (!bridge) { setTimeout(function () { if (alive()) fail(error, 1); }, 0); return; }
              Promise.resolve(bridge.postMessage('position')).then(function (r) {
                if (!alive()) return;
                if (r && r.ok === true) success(position(r));
                else fail(error, r && r.code === 2 ? 2 : 1);
              }, function () { if (alive()) fail(error, 2); });
            }
            """), injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
    }

    /// One window's realm gets the three methods, locked; running it again on the same realm changes nothing.
    /// WebFrameGuard runs it in this frame and in every blank frame or window the page opens itself; `ask` is
    /// this frame's, so a blank frame's request goes through this frame's bridge, under this frame's origin.
    private static func install(ask: String) -> String {
        WebFrameGuard.script(patch: """
            function (win) {
              var geo = win.navigator && win.navigator.geolocation;
              if (!geo) return;
              var Wrong = win.TypeError;
              function fail(callback, code) {
                if (typeof callback !== 'function') return;
                callback({ code: code, message: code === 1 ? 'User denied Geolocation' : 'Position unavailable',
                           PERMISSION_DENIED: 1, POSITION_UNAVAILABLE: 2, TIMEOUT: 3 });
              }
              function position(r) {
                return { coords: { latitude: r.latitude, longitude: r.longitude, accuracy: r.accuracy,
                                   altitude: null, altitudeAccuracy: null, heading: null, speed: null },
                         timestamp: r.timestamp };
              }
              var ask = \(ask);
              var watches = empty(null), next = 1;
              function getCurrentPosition(success, error) {
                if (typeof success !== 'function') throw new Wrong('getCurrentPosition needs a callback');
                ask(success, error, function () { return true; });
              }
              function watchPosition(success, error) {
                if (typeof success !== 'function') throw new Wrong('watchPosition needs a callback');
                var id = next++;
                watches[id] = true;
                ask(success, error, function () { return watches[id] === true; });
                return id;
              }
              function clearWatch(id) { delete watches[id]; }
              var methods = [['getCurrentPosition', getCurrentPosition], ['watchPosition', watchPosition],
                             ['clearWatch', clearWatch]];
              var targets = [protoOf(geo), geo];
              for (var t = 0; t < targets.length; t += 1) {
                for (var m = 0; m < methods.length; m += 1) lock(targets[t], methods[m][0], methods[m][1]);
              }
            }
            """)
    }
}

#if WOOWTECHBOT
import CoreLocation
import Foundation
import WebKit

/// The website's question, shown by the App before the system is asked (Play
/// bot_web_location_title / bot_web_location_explain).
struct BotWebLocationConsent: Identifiable, Equatable {
    let id: UUID
    let generation: UUID
    let origin: String
}

/// One approximate position: CoreLocation's reduced accuracy, never precise.
struct BotWebLocationFix: Equatable, Sendable {
    let latitude: Double
    let longitude: Double
    let accuracy: Double
    /// Milliseconds since 1970, as Geolocation's timestamp.
    let timestamp: Double
}

/// What the page script receives. Denied is PERMISSION_DENIED (1), as Play's
/// WebView reports a refused or timed-out request; unavailable is 2.
enum BotWebLocationReply: Equatable {
    case denied, unavailable, position(BotWebLocationFix)

    var javaScriptValue: [String: Any] {
        switch self {
        case .denied: return ["ok": false, "code": 1]
        case .unavailable: return ["ok": false, "code": 2]
        case .position(let fix):
            return ["ok": true, "latitude": fix.latitude, "longitude": fix.longitude,
                    "accuracy": fix.accuracy, "timestamp": fix.timestamp]
        }
    }
}

/// The controller retains this proxy, not the session.
@MainActor final class BotWebLocationMessages: NSObject, WKScriptMessageHandlerWithReply {
    weak var session: BotWebSession?
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let session else { replyHandler(BotWebLocationReply.denied.javaScriptValue, nil); return }
        session.requestWebLocation(frame: message.frameInfo, from: message.webView) { replyHandler($0.javaScriptValue, nil) }
    }
}

/// While-in-use authorization and one reduced-accuracy fix. Like Play's
/// ACCESS_COARSE_LOCATION only: kCLLocationAccuracyReduced gives the position the
/// App would get without precise location, even if the person turned it on.
@MainActor final class BotWebLocationProvider: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var authorizationWaiters: [CheckedContinuation<Void, Never>] = []
    private var fixWaiters: [CheckedContinuation<BotWebLocationFix?, Never>] = []

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyReduced
    }

    var authorized: Bool {
        manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways
    }

    /// Shows the system prompt only when the person has not answered it yet.
    func authorize() async -> Bool {
        if manager.authorizationStatus == .notDetermined {
            await withCheckedContinuation { continuation in
                authorizationWaiters.append(continuation)
                manager.requestWhenInUseAuthorization()
            }
        }
        return authorized
    }

    func fix() async -> BotWebLocationFix? {
        guard authorized else { return nil }
        return await withCheckedContinuation { continuation in
            fixWaiters.append(continuation)
            if fixWaiters.count == 1 { manager.requestLocation() }
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let answered = manager.authorizationStatus != .notDetermined
        Task { @MainActor [weak self] in if answered { self?.authorizationAnswered() } }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let fix = locations.last.map {
            BotWebLocationFix(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude,
                              accuracy: $0.horizontalAccuracy, timestamp: $0.timestamp.timeIntervalSince1970 * 1000)
        }
        Task { @MainActor [weak self] in self?.delivered(fix) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor [weak self] in self?.delivered(nil) }
    }

    private func authorizationAnswered() {
        let waiters = authorizationWaiters; authorizationWaiters = []
        waiters.forEach { $0.resume() }
    }

    private func delivered(_ fix: BotWebLocationFix?) {
        let waiters = fixWaiters; fixWaiters = []
        waiters.forEach { $0.resume(returning: fix) }
    }
}
#endif

#if DEBUG && targetEnvironment(simulator) && canImport(WoowAssistant)
import AssistantBrowser
import AssistantPersistence
import UIKit
import WebKit
import XCTest
@testable import WoowAssistant

/// G5 and F5 (Play BotWebGeolocationPermissions.kt, WebTab.kt): real WK documents and the real page script; only
/// the system answer and the CoreLocation fix are injected. These do not prove the OS prompt or reduced accuracy.
@MainActor final class BotWebGeolocationTests: XCTestCase {
    private let fix = BotWebLocationFix(latitude: 25.03, longitude: 121.56, accuracy: 3000, timestamp: 1_800_000_000_000)

    func testPackagedAppAsksForReducedAccuracy() {
        // Info-Debug.plist and Info-Release.plist: the system prompt offers approximate location by default.
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "NSLocationDefaultAccuracyReduced") as? Bool, true)
    }

    func testDecliningTheWebsiteNeverAsksTheSystem() async throws {
        let host = try Host.make(); defer { host.close() }
        try await host.load()
        var asked: [Bool] = [], fixes = 0
        host.session.locationAuthorizationForTesting = { asked.append($0); return true }
        host.session.locationFixForTesting = { fixes += 1; return self.fix }
        try await host.ask()
        try await host.wait { host.session.locationConsent != nil }
        XCTAssertEqual(host.session.locationConsent?.origin, host.session.service.origin)
        host.session.decideLocationConsent(try XCTUnwrap(host.session.locationConsent).id, allow: false)
        try await host.waitForResult("error:1")
        XCTAssertEqual(asked, []); XCTAssertEqual(fixes, 0)
        XCTAssertNil(host.session.locationConsent)
    }

    func testAllowingAsksTheSystemThenGivesTheApproximateFix() async throws {
        let host = try Host.make(); defer { host.close() }
        try await host.load()
        var asked: [Bool] = []
        host.session.locationAuthorizationForTesting = { asked.append($0); return true }
        host.session.locationFixForTesting = { self.fix }
        try await host.ask()
        try await host.wait { host.session.locationConsent != nil }
        XCTAssertEqual(asked, [], "The system is asked only after the website is allowed")
        host.session.decideLocationConsent(try XCTUnwrap(host.session.locationConsent).id, allow: true)
        try await host.waitForResult("ok:25.03:121.56:3000")
        XCTAssertEqual(asked, [true])
    }

    func testSystemDenialDeniesTheWebsite() async throws {
        let host = try Host.make(); defer { host.close() }
        try await host.load()
        var fixes = 0
        host.session.locationAuthorizationForTesting = { _ in false }
        host.session.locationFixForTesting = { fixes += 1; return self.fix }
        try await host.ask()
        try await host.wait { host.session.locationConsent != nil }
        host.session.decideLocationConsent(try XCTUnwrap(host.session.locationConsent).id, allow: true)
        try await host.waitForResult("error:1")
        XCTAssertEqual(fixes, 0)
    }

    func testNoFixIsPositionUnavailable() async throws {
        let host = try Host.make(); defer { host.close() }
        try await host.load()
        host.session.locationAuthorizationForTesting = { _ in true }
        host.session.locationFixForTesting = { nil }
        try await host.ask()
        try await host.wait { host.session.locationConsent != nil }
        host.session.decideLocationConsent(try XCTUnwrap(host.session.locationConsent).id, allow: true)
        try await host.waitForResult("error:2")
    }

    func testTheSamePageIsNotAskedAgainButANewPageIs() async throws {
        let host = try Host.make(); defer { host.close() }
        try await host.load()
        var asked: [Bool] = []
        host.session.locationAuthorizationForTesting = { asked.append($0); return true }
        host.session.locationFixForTesting = { self.fix }
        try await host.ask()
        try await host.wait { host.session.locationConsent != nil }
        host.session.decideLocationConsent(try XCTUnwrap(host.session.locationConsent).id, allow: true)
        try await host.waitForResult("ok:25.03:121.56:3000")
        // Play keeps the page's answer; the system permission is only read again.
        try await host.ask()
        try await host.waitForResult("ok:25.03:121.56:3000")
        XCTAssertNil(host.session.locationConsent)
        XCTAssertEqual(asked, [true, false])
        // A declined page stays declined without asking.
        try await host.load()
        try await host.ask()
        try await host.wait { host.session.locationConsent != nil }
        host.session.decideLocationConsent(try XCTUnwrap(host.session.locationConsent).id, allow: false)
        try await host.waitForResult("error:1")
        try await host.ask()
        try await host.waitForResult("error:1")
        XCTAssertNil(host.session.locationConsent)
        XCTAssertEqual(asked, [true, false])
    }

    func testNavigationAndLeavingCancelThePendingQuestion() async throws {
        let host = try Host.make(); defer { host.close() }
        try await host.load()
        var asked = 0
        host.session.locationAuthorizationForTesting = { _ in asked += 1; return true }
        try await host.ask()
        try await host.wait { host.session.locationConsent != nil }
        host.session.leaveMediaScreen()
        XCTAssertNil(host.session.locationConsent)
        XCTAssertFalse(host.session.locationPendingForTesting)
        try await host.waitForResult("error:1")
        host.session.enterMediaScreen()
        try await host.ask()
        try await host.wait { host.session.locationConsent != nil }
        let stale = try XCTUnwrap(host.session.locationConsent).id
        try await host.load()
        XCTAssertNil(host.session.locationConsent)
        host.session.decideLocationConsent(stale, allow: true)
        XCTAssertEqual(asked, 0)
    }

    func testUnselectedServiceIsDeniedWithoutAQuestion() async throws {
        let host = try Host.make(); defer { host.close() }
        try await host.load()
        host.selection.selected = false
        try await host.ask()
        try await host.waitForResult("error:1")
        XCTAssertNil(host.session.locationConsent)
    }

    func testAnswersStopAfterInvalidation() async throws {
        let host = try Host.make(); defer { host.close() }
        try await host.load()
        try await host.ask()
        try await host.wait { host.session.locationConsent != nil }
        host.close()
        XCTAssertNil(host.session.locationConsent)
        XCTAssertFalse(host.session.locationPendingForTesting)
    }

    // MARK: F5: the browser and web tasks never give a location (Play WebTab.kt).

    func testBrowserAndWebTaskPagesCarryTheDenialOnce() {
        let source = WebGeolocationScripts.denyAll().source
        let browser = BrowserSession(dataStore: .nonPersistent())
        XCTAssertEqual(browser.webView.configuration.userContentController.userScripts.filter { $0.source == source }.count, 1)
        let task = ChatWebTaskTab(dataStore: .nonPersistent())
        XCTAssertEqual(task.webView.configuration.userContentController.userScripts.filter { $0.source == source }.count, 1)
        // A popup shares its opener's controller: installing again adds nothing.
        let shared = WKUserContentController()
        WebGeolocationScripts.installDenial(in: shared)
        WebGeolocationScripts.installDenial(in: shared)
        XCTAssertEqual(shared.userScripts.filter { $0.source == source }.count, 1)
    }

    func testDeniedPageGetsPermissionDeniedWithoutAPrompt() async throws {
        // The same configuration step BrowserSession and ChatWebTaskTab take, on a bare web view.
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        WebGeolocationScripts.installDenial(in: configuration.userContentController)
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 480), configuration: configuration)
        // On screen, as a browser page is, so page timers run.
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene), controller = UIViewController()
        controller.view = view; window.rootViewController = controller; window.makeKeyAndVisible()
        defer { controller.view = UIView(); window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        let marker = UUID().uuidString
        view.loadHTMLString("<!doctype html><title>\(marker)</title>", baseURL: URL(string: "https://geo.example.invalid/"))
        let deadline = ProcessInfo.processInfo.systemUptime + 30
        while view.title != marker, ProcessInfo.processInfo.systemUptime < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(view.title, marker)
        let result = try await view.callAsyncJavaScript("""
            return await new Promise(function (resolve) {
              navigator.geolocation.getCurrentPosition(function () { resolve('ok'); },
                                                       function (e) { resolve('error:' + e.code); });
            });
            """, arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(result as? String, "error:1")
        let watch = try await view.callAsyncJavaScript("""
            return await new Promise(function (resolve) {
              navigator.geolocation.watchPosition(function () { resolve('ok'); },
                                                  function (e) { resolve('error:' + e.code); });
            });
            """, arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(watch as? String, "error:1")
    }

    private final class Selection { var selected = true }

    @MainActor private final class Host {
        let selection: Selection
        let session: BotWebSession
        let window: UIWindow
        let controller = UIViewController()
        let previous: UIWindow?
        var documentID = UUID().uuidString
        var requests = 0
        var closed = false
        static func make() throws -> Host {
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            return try Host(scene: scene)
        }
        private init(scene: UIWindowScene) throws {
            previous = scene.windows.first(where: \.isKeyWindow)
            window = UIWindow(windowScene: scene)
            var service = try BotServiceRecord(name: "Location fixture", address: "https://location.example.invalid")
            service.webProfileSelected = true
            let selected = Selection(); selection = selected
            session = BotWebSession(service: service, dataStore: .nonPersistent(), isSelected: { _ in selected.selected })
            controller.view = session.webView
            window.rootViewController = controller; window.makeKeyAndVisible()
            session.enterMediaScreen(); session.mediaSceneChanged(.active)
        }
        func load() async throws {
            documentID = UUID().uuidString
            _ = try XCTUnwrap(session.webView.loadHTMLString("<!doctype html><title>\(documentID)</title>",
                                                             baseURL: session.service.policy.url))
            try await wait(timeout: 75) {
                self.session.webView.title == self.documentID && !self.session.loading && self.session.mediaReadyForTesting
            }
        }
        /// Starts one getCurrentPosition; its callback writes window.locationResult.
        func ask() async throws {
            requests += 1
            let started = try await session.webView.evaluateJavaScript("""
                (() => {
                  window.locationResult = null;
                  navigator.geolocation.getCurrentPosition(
                    p => { window.locationResult = 'ok:' + p.coords.latitude + ':' + p.coords.longitude + ':' + p.coords.accuracy; },
                    e => { window.locationResult = 'error:' + e.code; });
                  return true;
                })()
                """)
            XCTAssertEqual(started as? Bool, true)
        }
        func waitForResult(_ expected: String, file: StaticString = #filePath, line: UInt = #line) async throws {
            var last: String?
            let deadline = ProcessInfo.processInfo.systemUptime + 10
            while ProcessInfo.processInfo.systemUptime < deadline {
                last = try await session.webView.evaluateJavaScript("window.locationResult || ''") as? String
                if last == expected { return }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            XCTFail("Location result \(last ?? "nil"), expected \(expected)", file: file, line: line)
        }
        func wait(timeout: TimeInterval = 5, _ predicate: () -> Bool) async throws {
            let deadline = ProcessInfo.processInfo.systemUptime + timeout
            while !predicate(), ProcessInfo.processInfo.systemUptime < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
            XCTAssertTrue(predicate(), "Location fixture deadline")
        }
        func close() {
            guard !closed else { return }; closed = true
            session.locationAuthorizationForTesting = nil; session.locationFixForTesting = nil
            session.invalidate()
            controller.view = UIView(); window.isHidden = true; window.rootViewController = nil; previous?.makeKey()
            let folder = PendingFileFolder.live("BotDownloads/" + session.service.profileID.uuidString).root
            if FileManager.default.fileExists(atPath: folder.path) { try? FileManager.default.removeItem(at: folder) }
        }
    }
}
#endif

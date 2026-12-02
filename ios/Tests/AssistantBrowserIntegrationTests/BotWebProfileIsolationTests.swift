#if DEBUG && targetEnvironment(simulator) && canImport(WoowAssistant)
import AssistantBrowser
import AssistantPersistence
import UIKit
import WebKit
import XCTest
@testable import WoowAssistant

/// Actual BotWebSession and persistent WebKit profiles, with local HTML at an
/// HTTPS identity URL. No network, TLS, login, camera or process relaunch proof.
/// Every profile, vault and credential below is a newly generated test fixture.
@MainActor final class BotWebProfileIsolationTests: XCTestCase {
    func testSameOriginProfilesKeepSeparateWebsiteStateAndNativeCredentialWhenReopened() async throws {
        let host = try Host()
        addTeardownBlock { await host.close() }
        let savedRegistry = try XCTUnwrap(host.store).state.registry
        let nativeBefore = host.nativeKeys.values
        let fileBefore = try Data(contentsOf: host.file)

        do {
            let store = try XCTUnwrap(host.store)
            let first = try host.session(host.first)
            XCTAssertTrue(store.websiteDataStore(host.first.profileID) === first.webView.configuration.websiteDataStore)
            let second = try host.session(host.second)
            XCTAssertFalse(first.webView.configuration.websiteDataStore === second.webView.configuration.websiteDataStore)
            try await host.load(first, marker: "first")
            try await host.installState("FIRST", in: first)
            try await host.load(second, marker: "second")
            try await host.assertState(nil, in: second)
            try await host.installState("SECOND", in: second)
            try await host.assertState("FIRST", in: first)
            try await host.assertState("SECOND", in: second)
            let nativeCookies = await host.cookies(in: store.websiteDataStore(host.native.profileID))
            XCTAssertTrue(nativeCookies.isEmpty, "A native record must not inherit either website's cookie")
        }
        // Release the original workspace and both WK views, then reacquire the
        // same profile identifiers. This is object reconstruction, not restart.
        host.releaseViews()
        host.store = nil
        host.store = BotWorkspaceStore(vault: EncryptedLearningFile(url: host.file, keys: host.vaultKeys),
                                       nativeKeys: host.nativeKeys)
        let reopened = try XCTUnwrap(host.store)
        XCTAssertTrue(reopened.available)
        XCTAssertEqual(reopened.state.registry, savedRegistry)
        let reopenedFirst = try host.session(host.first)
        try await host.load(reopenedFirst, marker: "reopened-first")
        try await host.assertState("FIRST", in: reopenedFirst)
        let reopenedSecond = try host.session(host.second)
        try await host.load(reopenedSecond, marker: "reopened-second")
        try await host.assertState("SECOND", in: reopenedSecond)
        XCTAssertEqual(host.nativeKeys.values, nativeBefore)
        XCTAssertEqual(host.nativeKeys.reads, 0)
        XCTAssertEqual(host.nativeKeys.writes, 0)
        XCTAssertEqual(try Data(contentsOf: host.file), fileBefore)
    }

    private final class Keys: BotNativeKeyStore {
        var values: [String: Data] = [:]
        var reads = 0, writes = 0
        func read(id: String) throws -> Data? { reads += 1; return values[id] }
        func insert(_ data: Data, id: String) throws {
            guard values[id] == nil else { throw LearningFileError.conflict }
            writes += 1; values[id] = data
        }
        func replace(_ data: Data, id: String) throws {
            guard values[id] != nil else { throw LearningFileError.unavailable }
            writes += 1; values[id] = data
        }
        func remove(id: String) throws { writes += 1; values.removeValue(forKey: id) }
        func removeAll(except id: String) throws { writes += 1; values = values.filter { $0.key == id } }
    }

    @MainActor private final class Host {
        static let origin = "https://workspace-profile.example.invalid"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("bot-web-profiles-" + UUID().uuidString)
        var file: URL { root.appendingPathComponent("workspace.vault") }
        let vaultKeys = Keys(), nativeKeys = Keys()
        let first: BotServiceRecord, second: BotServiceRecord, native: BotServiceRecord
        var store: BotWorkspaceStore?
        private var sessions: [BotWebSession] = []
        private let window: UIWindow
        private let controller = UIViewController()
        private let previousKeyWindow: UIWindow?
        private var loaded = false

        init() throws {
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            previousKeyWindow = scene.windows.first(where: \.isKeyWindow)
            window = UIWindow(windowScene: scene)
            window.rootViewController = controller
            window.makeKeyAndVisible()
            var firstWeb = try BotServiceRecord(name: "Website first", address: Self.origin)
            firstWeb.webProfileSelected = true; first = firstWeb
            var secondWeb = try BotServiceRecord(name: "Website second", address: Self.origin)
            secondWeb.webProfileSelected = true; second = secondWeb
            var savedNative = try BotServiceRecord(name: "Existing native", address: Self.origin)
            savedNative.nativePairing = true; savedNative.nativeVerified = true
            native = savedNative
            nativeKeys.values[native.profileID.uuidString] = Data("SYNTHETIC_NATIVE_CREDENTIAL_DO_NOT_TRANSFER".utf8)
            let vault = EncryptedLearningFile(url: file, keys: vaultKeys)
            store = BotWorkspaceStore(vault: vault, nativeKeys: nativeKeys)
            guard let store, store.available else { throw Failure.vaultUnavailable }
            try store.change { snapshot in
                for record in [first, second, native] { try snapshot.registry.add(record) }
            }
        }

        func session(_ record: BotServiceRecord) throws -> BotWebSession {
            // Exercise the product profile factory and WebKit session without
            // implying these synthetic records have authenticated on a server.
            let session = try XCTUnwrap(store?.session(record.id))
            sessions.append(session)
            return session
        }

        func load(_ session: BotWebSession, marker: String) async throws {
            controller.view = session.webView
            let url = URL(string: Self.origin + "/fixture/" + marker)!
            let html = "<!doctype html><html><head><title>\(marker)</title></head><body>Isolated website profile</body></html>"
            _ = try XCTUnwrap(session.webView.loadHTMLString(html, baseURL: url))
            let deadline = ProcessInfo.processInfo.systemUptime + (loaded ? 20 : 75)
            while (session.webView.title != marker || session.loading), !session.failed,
                  ProcessInfo.processInfo.systemUptime < deadline {
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            XCTAssertEqual(session.webView.url, url)
            XCTAssertEqual(session.webView.title, marker)
            XCTAssertFalse(session.failed)
            XCTAssertFalse(session.loading)
            guard session.webView.title == marker, !session.failed, !session.loading else { throw Failure.loadDeadline }
            loaded = true
        }

        func installState(_ value: String, in session: BotWebSession) async throws {
            let cookie = try XCTUnwrap(HTTPCookie(properties: [
                .name: "profile_fixture", .value: value, .domain: "workspace-profile.example.invalid",
                .path: "/", .secure: "TRUE", .expires: Date().addingTimeInterval(3600)
            ]))
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                session.webView.configuration.websiteDataStore.httpCookieStore.setCookie(cookie) { continuation.resume() }
            }
            _ = try await session.webView.callAsyncJavaScript("localStorage.setItem('profile_fixture', value); return true;",
                arguments: ["value": value], in: nil, contentWorld: .page)
            try await assertState(value, in: session)
        }

        func assertState(_ value: String?, in session: BotWebSession) async throws {
            let stored = await cookies(in: session.webView.configuration.websiteDataStore)
            XCTAssertEqual(stored.filter { $0.name == "profile_fixture" }.map(\.value), value.map { [$0] } ?? [])
            let result = try await session.webView.callAsyncJavaScript(
                "return { cookie: document.cookie, value: localStorage.getItem('profile_fixture') };",
                arguments: [:], in: nil, contentWorld: .page)
            let state = try XCTUnwrap(result as? [String: Any])
            XCTAssertEqual(state["value"] as? String, value)
            XCTAssertEqual(state["cookie"] as? String, value.map { "profile_fixture=" + $0 } ?? "")
        }

        func cookies(in store: WKWebsiteDataStore) async -> [HTTPCookie] {
            await withCheckedContinuation { continuation in
                store.httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
            }
        }

        func releaseViews() {
            for session in sessions { session.invalidate() }
            sessions.removeAll()
            controller.view = UIView()
        }

        func close() async {
            releaseViews(); store = nil
            window.isHidden = true; window.rootViewController = nil
            previousKeyWindow?.makeKey()
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { continuation.resume() }
            }
            for id in [first.profileID, second.profileID, native.profileID] {
                let downloads = PendingFileFolder.live("BotDownloads/" + id.uuidString).root
                do { if FileManager.default.fileExists(atPath: downloads.path) { try FileManager.default.removeItem(at: downloads) } }
                catch { XCTFail("Failed to remove this fixture's download directory") }
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    WKWebsiteDataStore.remove(forIdentifier: id) { error in
                        XCTAssertNil(error, "Failed to remove this fixture's random profile")
                        continuation.resume()
                    }
                }
            }
            do { if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) } }
            catch { XCTFail("Failed to remove this fixture's vault") }
        }
    }
    private enum Failure: Error { case vaultUnavailable, loadDeadline }
}
#endif

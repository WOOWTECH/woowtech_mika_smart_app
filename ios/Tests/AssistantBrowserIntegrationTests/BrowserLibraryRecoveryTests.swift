#if os(iOS) && canImport(XCTest)
import AssistantBrowser
import AssistantPersistence
import UIKit
import WebKit
import XCTest
@testable import WoowAssistant

/// Real encrypted files and the product workspace, with an isolated faulting
/// key store. Local WK HTML is not TLS, sign-in or physical Keychain evidence.
@MainActor final class BrowserLibraryRecoveryTests: XCTestCase {
    func testFailedSaveAndFailedReloadPreserveSnapshotKeysAndCiphertext() throws {
        let fixture = try Fixture(); defer { fixture.close() }
        let workspace = try XCTUnwrap(fixture.workspace)
        let before = workspace.library, session = workspace.selected
        let bytes = try Data(contentsOf: fixture.file), keys = fixture.keys.values
        workspace.pageLoans.offer("old-offer")
        fixture.keys.unavailable = true
        XCTAssertFalse(workspace.selectSearchEngine("bing"))
        XCTAssertFalse(workspace.available)
        XCTAssertNil(workspace.pageLoans.offeredTo)
        workspace.pageLoans.offer("while-unavailable")
        XCTAssertNil(workspace.borrowPage(for: "while-unavailable", runID: UUID()))
        XCTAssertTrue(workspace.canReloadLibrary)
        XCTAssertFalse(workspace.reloadLibrary())
        XCTAssertEqual(workspace.library, before)
        XCTAssertTrue(workspace.selected === session)
        fixture.keys.unavailable = false
        XCTAssertFalse(workspace.selectSearchEngine("bing"), "Unlock alone cannot retry an uncertain save")
        workspace.newTab(); workspace.clearHistory()
        XCTAssertEqual(workspace.library, before)
        XCTAssertEqual(try Data(contentsOf: fixture.file), bytes)
        XCTAssertEqual(fixture.keys.values, keys)
        XCTAssertTrue(workspace.reloadLibrary())
        XCTAssertNil(workspace.pageLoans.offeredTo)
        XCTAssertEqual(workspace.library, before, "Reload does not replay the failed edit")
        XCTAssertTrue(workspace.selectSearchEngine("bing"), "A new explicit edit can save after reload")
    }

    func testPublishedWriteWithFailedKeyReadbackIsOnlyRevealedByExplicitReload() throws {
        let fixture = try Fixture(); defer { fixture.close() }
        let workspace = try XCTUnwrap(fixture.workspace)
        let before = workspace.library, bytes = try Data(contentsOf: fixture.file)
        let keys = fixture.keys.values
        fixture.keys.reads = 0; fixture.keys.failRead = 2 // key read after ciphertext publication
        XCTAssertFalse(workspace.selectSearchEngine("bing"))
        XCTAssertEqual(workspace.library, before)
        XCTAssertFalse(workspace.available)
        let published = try Data(contentsOf: fixture.file)
        XCTAssertNotEqual(published, bytes)
        XCTAssertEqual(fixture.keys.values, keys, "Unknown publication must retain its decrypting key")
        XCTAssertFalse(workspace.selectSearchEngine("duckduckgo"))
        XCTAssertEqual(try Data(contentsOf: fixture.file), published)
        fixture.keys.failRead = nil
        XCTAssertTrue(workspace.reloadLibrary())
        XCTAssertEqual(workspace.library.searchSettings.selectedID, "bing")
        XCTAssertEqual(try Data(contentsOf: fixture.file), published, "Reload is read-only")
        XCTAssertTrue(workspace.selectSearchEngine("duckduckgo"))
    }

    func testInitialReadFailureCanRecoverInTheSameWorkspaceWithoutEmptyOverwrite() throws {
        let fixture = try Fixture(); defer { fixture.close() }
        XCTAssertTrue(fixture.workspace.selectSearchEngine("bing"))
        let before = fixture.workspace.library, bytes = try Data(contentsOf: fixture.file)
        fixture.keys.unavailable = true
        let reopened = BrowserWorkspace(dataStore: .nonPersistent(), vault: fixture.makeVault())
        defer { reopened.cancelAllWork() }
        XCTAssertFalse(reopened.available)
        XCTAssertTrue(reopened.canReloadLibrary)
        XCTAssertFalse(reopened.selectSearchEngine("google"))
        XCTAssertFalse(reopened.reloadLibrary())
        fixture.keys.unavailable = false
        XCTAssertTrue(reopened.reloadLibrary())
        XCTAssertEqual(reopened.library, before)
        XCTAssertEqual(try Data(contentsOf: fixture.file), bytes)
        XCTAssertNil(reopened.selected.loadedURL, "Metadata reload never opens a saved website")
    }

    func testConcurrentWorkspaceCannotOverwriteANewerPublishedSnapshot() throws {
        let fixture = try Fixture(); defer { fixture.close() }
        let second = BrowserWorkspace(dataStore: .nonPersistent(), vault: fixture.makeVault())
        defer { second.cancelAllWork() }
        let old = fixture.workspace.library
        XCTAssertTrue(second.selectSearchEngine("bing"))
        let bytes = try Data(contentsOf: fixture.file)
        XCTAssertFalse(fixture.workspace.selectSearchEngine("duckduckgo"))
        XCTAssertEqual(fixture.workspace.library, old)
        XCTAssertEqual(try Data(contentsOf: fixture.file), bytes)
        XCTAssertTrue(fixture.workspace.reloadLibrary())
        XCTAssertEqual(fixture.workspace.library, second.library)
        XCTAssertTrue(fixture.workspace.selectSearchEngine("duckduckgo"))
    }

    func testValidationErrorDoesNotDisableAnOtherwiseReadableLibrary() throws {
        let fixture = try Fixture(); defer { fixture.close() }
        let before = fixture.workspace.library, bytes = try Data(contentsOf: fixture.file)
        XCTAssertFalse(fixture.workspace.addSearchEngine(name: "Unsafe", template: "https://127.0.0.1/?q=%s"))
        XCTAssertTrue(fixture.workspace.available)
        XCTAssertFalse(fixture.workspace.canReloadLibrary)
        XCTAssertEqual(fixture.workspace.library, before)
        XCTAssertEqual(try Data(contentsOf: fixture.file), bytes)
        XCTAssertTrue(fixture.workspace.selectSearchEngine("bing"))
    }

    func testBookkeepingFailureAndLateSignInCannotPublishAcrossRecovery() async throws {
        let fixture = try Fixture(); defer { fixture.close() }
        let workspace = try XCTUnwrap(fixture.workspace), session = workspace.selected
        session.signInFor = "research.example.invalid"
        workspace.confirmSignIn() // Enqueued before the synchronous failure/reload.
        fixture.keys.unavailable = true
        workspace.recordSiteVisit(URL(string: "https://research.example.invalid/fixture")!, source: .you)
        XCTAssertFalse(workspace.available, "Background bookkeeping also exposes failed persistence")
        fixture.keys.unavailable = false
        XCTAssertTrue(workspace.reloadLibrary())
        let reloaded = workspace.library, bytes = try Data(contentsOf: fixture.file)
        try await Task.sleep(nanoseconds: 3_000_000_000)
        XCTAssertEqual(workspace.library, reloaded)
        XCTAssertEqual(try Data(contentsOf: fixture.file), bytes)
        XCTAssertTrue(workspace.selected === session)
        XCTAssertFalse(workspace.library.isSignedIn(site: "research.example.invalid"))
        XCTAssertNil(workspace.siteNotice)
    }

    func testReloadWaitsForAnExistingBorrowerWithoutEndingItsLoan() throws {
        let fixture = try Fixture(); defer { fixture.close() }
        let workspace = try XCTUnwrap(fixture.workspace), run = UUID()
        workspace.pageLoans.offer("synthetic")
        let loan = try XCTUnwrap(workspace.pageLoans.claim("synthetic", runID: run, tab: workspace.selected))
        fixture.keys.unavailable = true
        XCTAssertFalse(workspace.selectSearchEngine("bing"))
        fixture.keys.unavailable = false
        let bytes = try Data(contentsOf: fixture.file)
        XCTAssertFalse(workspace.canReloadLibrary)
        XCTAssertFalse(workspace.reloadLibrary())
        XCTAssertTrue(workspace.pageLoans.current === loan)
        XCTAssertEqual(try Data(contentsOf: fixture.file), bytes)
        workspace.pageLoans.end(runID: run)
        XCTAssertTrue(workspace.canReloadLibrary)
        XCTAssertTrue(workspace.reloadLibrary())
    }

    func testReloadPreservesTheRetainedWebDocumentDraftAndCookies() async throws {
        let fixture = try Fixture(); defer { fixture.close() }
        let workspace = try XCTUnwrap(fixture.workspace), browser = workspace.selected
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene), controller = UIViewController()
        controller.view = browser.webView; window.rootViewController = controller; window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        let url = URL(string: "https://research.example.invalid/recovery")!
        browser.manualNavigation(to: url) {
            browser.webView.loadHTMLString("<title>Local recovery</title><input id='draft' value='Unsent exact draft'><script>window.sentinel='same-document'</script>", baseURL: url)
        }
        let deadline = Date().addingTimeInterval(75)
        while browser.loadedURL != url || browser.webView.isLoading {
            guard Date() < deadline else { XCTFail("Local recovery document never loaded"); return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let cookie = HTTPCookie(properties: [.domain: "research.example.invalid", .path: "/", .name: "isolated_recovery", .value: "synthetic"])!
        await workspace.websiteDataStore.httpCookieStore.setCookie(cookie)
        fixture.keys.unavailable = true
        XCTAssertFalse(workspace.selectSearchEngine("bing"))
        fixture.keys.unavailable = false
        XCTAssertTrue(workspace.reloadLibrary())
        XCTAssertTrue(workspace.selected === browser)
        XCTAssertEqual(browser.loadedURL, url)
        let value = try await browser.webView.evaluateJavaScript("window.sentinel+'|'+document.getElementById('draft').value") as? String
        XCTAssertEqual(value, "same-document|Unsent exact draft")
        let cookies = await workspace.websiteDataStore.httpCookieStore.allCookies()
        XCTAssertTrue(cookies.contains { $0.name == cookie.name && $0.value == cookie.value })
    }

    private final class Keys: LearningKeyStore {
        var values: [String: Data] = [:]
        var unavailable = false
        var reads = 0
        var failRead: Int?
        func read(id: String) throws -> Data? {
            reads += 1
            if unavailable || reads == failRead { throw LearningFileError.unavailable }
            return values[id]
        }
        func insert(_ key: Data, id: String) throws {
            if unavailable { throw LearningFileError.unavailable }
            values[id] = key
        }
        func remove(id: String) throws { values.removeValue(forKey: id) }
        func removeAll(except id: String) throws { values = values.filter { $0.key == id } }
    }

    @MainActor private final class Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("browser-recovery-" + UUID().uuidString)
        let keys = Keys()
        var file: URL { root.appendingPathComponent("library.vault") }
        private(set) var workspace: BrowserWorkspace!
        init() throws {
            workspace = BrowserWorkspace(dataStore: .nonPersistent(), vault: makeVault())
            guard workspace.available, workspace.selectSearchEngine("google") else {
                throw LearningFileError.unavailable
            }
        }
        func makeVault() -> EncryptedLearningFile { EncryptedLearningFile(url: file, keys: keys) }
        func close() { workspace.cancelAllWork(); try? FileManager.default.removeItem(at: root) }
    }
}
#endif

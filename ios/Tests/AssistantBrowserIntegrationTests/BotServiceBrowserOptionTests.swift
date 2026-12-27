#if DEBUG && targetEnvironment(simulator) && canImport(WoowAssistant)
import AssistantPersistence
import WebKit
import XCTest
@testable import WoowAssistant

/// G10 (docs/play-parity-20261227/platform-diff.md): Play's App Store edition offers 「在瀏覽器開啟服務網站」 with its help
/// text on a sign-in page or after a blocked link, and the sign-in note on a sign-in page (BotServiceActivity.kt:290-297).
/// The App Store app has them (WoowFeatureServiceBrowserOption on); the Bot app, like Play's other builds, does not. No
/// browser is opened here: the opener is a closure.
@MainActor final class BotServiceBrowserOptionTests: XCTestCase {
    private func session(_ address: String = "https://workspace.example.invalid") throws -> BotWebSession {
        var service = try BotServiceRecord(name: "Browser option fixture", address: address)
        service.webProfileSelected = true
        return BotWebSession(service: service, dataStore: .nonPersistent(), isSelected: { _ in true })
    }

    private func wait(_ condition: @escaping () -> Bool) async throws {
        for _ in 0..<100 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), "timed out")
    }

    /// Play's safeExternal: https, a host, no user or password, at most 2,048 characters.
    func testOnlyASafeHTTPSAddressGoesToTheBrowser() {
        XCTAssertEqual(BotWebSession.browserOptionURL("https://workspace.example.invalid")?.host, "workspace.example.invalid")
        XCTAssertEqual(BotWebSession.browserOptionURL("https://workspace.example.invalid:8443")?.port, 8443)
        for address in ["http://workspace.example.invalid", "https://user@workspace.example.invalid",
                        "https://user:pass@workspace.example.invalid", "https://", "javascript:alert(1)", "",
                        "https://workspace.example.invalid/" + String(repeating: "a", count: 2_048)] {
            XCTAssertNil(BotWebSession.browserOptionURL(address), address)
        }
    }

    func testTheOptionFollowsASignInPageOrABlockedLink() throws {
        let web = try session()
        XCTAssertFalse(web.webLoginPrompt)
        XCTAssertNil(web.browserOptionURL, "nothing on an ordinary page")

        web.noteTransitionShown("form")
        guard AppEditionFeatures.serviceBrowserOption else {
            // The Bot app, like Play's builds outside the App Store edition.
            XCTAssertFalse(web.webLoginPrompt)
            web.linkBlocked = true
            XCTAssertNil(web.browserOptionURL)
            return
        }
        XCTAssertTrue(web.webLoginPrompt, "a sign-in form shows the note")
        XCTAssertEqual(web.browserOptionURL, BotWebSession.browserOptionURL(web.service.origin))
        web.noteTransitionShown(nil)
        XCTAssertTrue(web.webLoginPrompt, "a page that did not answer changes nothing, as Play")
        web.noteTransitionShown("open")
        XCTAssertFalse(web.webLoginPrompt)
        XCTAssertNil(web.browserOptionURL, "the workspace itself offers no browser")

        web.linkBlocked = true
        XCTAssertFalse(web.webLoginPrompt, "a blocked link shows the option without the sign-in note")
        XCTAssertEqual(web.browserOptionURL, BotWebSession.browserOptionURL(web.service.origin))
        web.linkBlocked = false
        XCTAssertNil(web.browserOptionURL)
    }

    func testOpeningUsesTheServiceAddressAndAFailureShowsTheBlockedRow() async throws {
        let web = try session()
        let address = try XCTUnwrap(BotWebSession.browserOptionURL(web.service.origin))
        var opened: [URL] = []
        web.openServiceInBrowser(try XCTUnwrap(URL(string: "https://other.example.invalid"))) { url, _ in opened.append(url) }
        XCTAssertTrue(opened.isEmpty, "only the service's own address is opened")

        web.openServiceInBrowser(address) { url, completion in opened.append(url); completion(true) }
        XCTAssertEqual(opened, [address])
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(web.linkBlocked, "an opened browser leaves no notice")

        web.openServiceInBrowser(address) { url, completion in opened.append(url); completion(false) }
        try await wait { web.linkBlocked }
        XCTAssertEqual(opened, [address, address])
    }
}
#endif

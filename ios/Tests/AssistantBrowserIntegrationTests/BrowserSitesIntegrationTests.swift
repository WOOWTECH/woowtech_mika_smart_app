#if os(iOS) && canImport(XCTest)
import XCTest
import WebKit
import AssistantBrowser
import AssistantPersistence
@testable import WoowAssistant

/// b13 and b14 in the App's BrowserWorkspace, with an isolated vault and a non-persistent website
/// data store: what web tasks report is saved, × hides a tile, and a page that shows the person
/// signed in while it is open for 給渥屋助理登入 ends the banner and says so. No page is loaded here;
/// the banner, 登入好了 and the grid run on the App path in BrowserSitesUITests.
final class BrowserSitesIntegrationTests: XCTestCase {
    private final class Keys: LearningKeyStore {
        var values: [String: Data] = [:]
        func read(id: String) throws -> Data? { values[id] }
        func insert(_ key: Data, id: String) throws { values[id] = key }
        func remove(id: String) throws { values.removeValue(forKey: id) }
        func removeAll(except id: String) throws { values = values.filter { $0.key == id } }
    }
    private let keys = Keys()
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("woow-sites-" + UUID().uuidString, isDirectory: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    @MainActor private func workspace() -> BrowserWorkspace {
        BrowserWorkspace(dataStore: .nonPersistent(),
                         vault: EncryptedLearningFile(url: root.appendingPathComponent("library.vault"), keys: keys))
    }

    @MainActor func testWebTaskReportsAreSavedAndCrossHides() throws {
        let first = workspace()
        XCTAssertTrue(first.available)
        first.recordSiteVisit(URL(string: "https://www.news.example.org/a")!, source: .search)
        first.recordSiteVisit(URL(string: "https://blocked.example.com/")!, source: .webTask)
        first.recordSiteChallenge(URL(string: "https://blocked.example.com/check")!, .captcha)
        XCTAssertEqual(Set(first.signInSites.map(\.host)), ["news.example.org", "blocked.example.com"])
        XCTAssertEqual(first.library.frequentSites.map(\.site), ["example.com", "example.org"])
        let tile = try XCTUnwrap(first.library.frequentSites.first { $0.site == "example.org" })
        first.removeFrequentSite(tile)
        XCTAssertEqual(first.library.frequentSites.map(\.site), ["example.com"])
        XCTAssertEqual(first.signInSites.count, 2, "× keeps the site in 網站登入")

        let reopened = workspace()
        XCTAssertEqual(reopened.library, first.library, "Saved in the browser library's vault")
        XCTAssertEqual(reopened.library.hiddenSites, ["example.org"])
        XCTAssertEqual(reopened.signInSites.first { $0.host == "blocked.example.com" }?.isChallenged(), true)
        XCTAssertNil(reopened.siteNotice)
    }

    @MainActor func testSigningInOnThePageEndsTheBannerAndSaysSo() throws {
        let browser = workspace()
        XCTAssertNil(browser.signInBannerHost, "Ordinary browsing has no banner")
        browser.selected.signInFor = "shop.example.com"
        XCTAssertEqual(browser.signInBannerHost, "shop.example.com")
        browser.observeSignIn(URL(string: "https://other.example.net/")!, .signedIn)
        XCTAssertNil(browser.siteNotice, "Another website signing in says nothing")
        XCTAssertEqual(browser.signInBannerHost, "shop.example.com")
        browser.observeSignIn(URL(string: "https://shop.example.com/login")!, .signedOut)
        XCTAssertNil(browser.siteNotice)
        browser.observeSignIn(URL(string: "https://accounts.example.com/me")!, .signedIn)
        XCTAssertEqual(browser.siteNotice?.text, .sitesLoggedIn, "Another host of the same website counts, like Play")
        XCTAssertNil(browser.signInBannerHost, "The banner goes with the sign-in")
        XCTAssertTrue(browser.library.isSignedIn(site: "shop.example.com"))
        let notice = browser.siteNotice
        browser.observeSignIn(URL(string: "https://accounts.example.com/me")!, .signedIn)
        XCTAssertEqual(browser.siteNotice, notice, "Signed in already: no second notice")
    }
}
#endif

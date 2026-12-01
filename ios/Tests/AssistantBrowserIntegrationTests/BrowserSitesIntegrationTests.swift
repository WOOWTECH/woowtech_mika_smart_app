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
        enum Failure: Error { case unavailable }
        var failRead = false
        var values: [String: Data] = [:]
        func read(id: String) throws -> Data? {
            if failRead { throw Failure.unavailable }
            return values[id]
        }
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

    @MainActor func testClearFeedbackWaitsForSuccessAndRejectsFailureAndStaleCompletion() throws {
        let feedback = WebsiteSignInClearFeedback()
        var reply: ((Bool) -> Void)?
        feedback.start(notice: "success") { reply = $0 }
        XCTAssertNil(feedback.notice, "Starting an asynchronous operation is not success")
        XCTAssertFalse(feedback.failed)
        try XCTUnwrap(reply)(true)
        XCTAssertEqual(feedback.notice, "success")

        feedback.start(notice: "success") { reply = $0 }
        try XCTUnwrap(reply)(false)
        XCTAssertNil(feedback.notice)
        XCTAssertTrue(feedback.failed, "A failed clear must not publish a success notice")

        feedback.start(notice: "success") { reply = $0 }
        feedback.invalidate()
        try XCTUnwrap(reply)(true)
        XCTAssertNil(feedback.notice, "A completion after leaving the page must not present success")
        XCTAssertFalse(feedback.failed)
    }

    @MainActor func testClearCompletionRequiresSavedListAndReportsStorageFailure() async throws {
        let browser = workspace()
        let url = try XCTUnwrap(URL(string: "https://clear.example.invalid/"))
        browser.recordSiteVisit(url, source: .webTask)
        let site = try XCTUnwrap(browser.signInSites.first)
        let feedback = WebsiteSignInClearFeedback()
        let finished = expectation(description: "failed save completes")
        keys.failRead = true
        feedback.start(notice: "success") { done in
            browser.signOut(site: site) { success in done(success); finished.fulfill() }
        }
        XCTAssertTrue(browser.isClearingWebsiteData)
        XCTAssertNil(feedback.notice)
        await fulfillment(of: [finished], timeout: 30)
        XCTAssertFalse(browser.isClearingWebsiteData)
        XCTAssertTrue(feedback.failed)
        XCTAssertNil(feedback.notice)
        XCTAssertEqual(browser.errorText, .browserSaveError)
        XCTAssertEqual(browser.signInSites.map(\.host), [site.host])
        keys.failRead = false
        XCTAssertEqual(workspace().signInSites.map(\.host), [site.host], "A failed save must not claim the persisted list changed")
    }

    @MainActor func testClearCompletionReportsSuccessOnlyAfterPersistingList() async throws {
        let browser = workspace()
        browser.recordSiteVisit(try XCTUnwrap(URL(string: "https://clear.example.invalid/")), source: .webTask)
        let site = try XCTUnwrap(browser.signInSites.first)
        let feedback = WebsiteSignInClearFeedback()
        let finished = expectation(description: "saved clear completes")
        feedback.start(notice: "success") { done in
            browser.signOut(site: site) { success in done(success); finished.fulfill() }
        }
        XCTAssertTrue(browser.isClearingWebsiteData)
        XCTAssertNil(feedback.notice)
        await fulfillment(of: [finished], timeout: 30)
        XCTAssertFalse(browser.isClearingWebsiteData)
        XCTAssertNil(browser.errorText)
        XCTAssertEqual(feedback.notice, "success")
        XCTAssertTrue(browser.signInSites.isEmpty)
        XCTAssertTrue(workspace().signInSites.isEmpty, "Success requires the saved list to be empty on reopening")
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

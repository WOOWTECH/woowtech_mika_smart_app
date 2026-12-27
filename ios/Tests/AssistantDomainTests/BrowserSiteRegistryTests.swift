import XCTest
import AssistantModels
@testable import AssistantBrowser

/// b13: Play's SiteRegistry and BrowserFavorites on iOS. One website per registrable
/// domain, 常用網站 from bookmarks and the registry (at most 11, × hides), sign-in
/// marks, checks and blocks, persistence, and what a web task reports. No WebKit.
final class BrowserSiteRegistryTests: XCTestCase {
    private let day = Date(timeIntervalSince1970: 1_800_000_000)

    func testWebsiteIsTheRegistrableDomainLikePlay() {
        XCTAssertEqual(BrowserSiteKey.of("shop.example.com"), "example.com")
        XCTAssertEqual(BrowserSiteKey.of("mail.google.com"), "google.com")
        XCTAssertEqual(BrowserSiteKey.of("news.bbc.co.uk"), "bbc.co.uk")
        XCTAssertEqual(BrowserSiteKey.of("www.104.com.tw"), "104.com.tw")
        XCTAssertEqual(BrowserSiteKey.of("www.cwb.gov.tw"), "cwb.gov.tw", "A short second label under a country code is public")
        XCTAssertEqual(BrowserSiteKey.of("tw.shopee.tw"), "shopee.tw")
        XCTAssertEqual(BrowserSiteKey.of("me.github.io"), "me.github.io", "Each user of a hosting platform is a website")
        XCTAssertEqual(BrowserSiteKey.of("a.me.github.io"), "me.github.io")
        XCTAssertNil(BrowserSiteKey.registrable("abc.tw"), "An unclear suffix decides nothing")
        XCTAssertEqual(BrowserSiteKey.of("abc.tw"), "abc.tw")
        XCTAssertNil(BrowserSiteKey.registrable("co.uk"))
        XCTAssertNil(BrowserSiteKey.registrable("localhost"))
        XCTAssertNil(BrowserSiteKey.registrable("127.0.0.1"))
        XCTAssertNil(BrowserSiteKey.registrable("::1"))
        XCTAssertEqual(BrowserSiteKey.of("192.168.1.1"), "192.168.1.1")
    }

    func testFrequentSitesPutBookmarksFirstAndOneTilePerWebsite() throws {
        var state = BrowserLibraryState()
        try state.bookmark(url: URL(string: "https://docs.example.com/a")!, title: "Docs", at: day)
        try state.bookmark(url: URL(string: "https://www.example.com/page")!, title: "Example", at: day)
        try state.recordVisit(host: "mail.example.com", source: .webTask, at: day)
        try state.recordVisit(host: "www.shop.other.com", source: .search, at: day.addingTimeInterval(60))
        try state.recordVisit(host: "signed.net", source: .webTask, at: day.addingTimeInterval(30))
        try state.observeSignIn(host: "accounts.signed.net", signedIn: true, at: day.addingTimeInterval(10))
        let tiles = state.frequentSites
        XCTAssertEqual(tiles.map(\.site), ["example.com", "signed.net", "other.com"],
                       "Bookmarks first, then signed-in sites, then the latest visit")
        XCTAssertEqual(tiles[0].bookmark?.title, "Example", "The newest bookmark of the website")
        XCTAssertEqual(tiles[0].url, URL(string: "https://www.example.com/page")!)
        XCTAssertFalse(tiles[0].signedIn)
        XCTAssertEqual(tiles[1].host, "signed.net", "A registry tile opens the website's shortest host")
        XCTAssertEqual(tiles[1].url, URL(string: "https://signed.net/")!)
        XCTAssertTrue(tiles[1].signedIn, "Any host of the website signed in counts")
        XCTAssertNil(tiles[1].bookmark)
        XCTAssertEqual(tiles[2].host, "shop.other.com")
        XCTAssertTrue(state.isSignedIn(site: "www.signed.net"))
        XCTAssertFalse(state.isSignedIn(site: "example.com"))
    }

    /// Play's BrowserFavorites.add appends a site to the person's own ones (adding it again moves it last), so
    /// the tiles run in the order they were added; BrowserFavorites.contains finds a page's website among them.
    func testOwnSitesRunInTheOrderAddedLikePlay() throws {
        var state = BrowserLibraryState()
        try state.bookmark(url: URL(string: "https://first-site.com/a")!, title: "First", at: day)
        try state.bookmark(url: URL(string: "https://second-site.com/b")!, title: "Second", at: day.addingTimeInterval(1))
        try state.bookmark(url: URL(string: "https://third-site.com/c")!, title: "Third", at: day.addingTimeInterval(2))
        XCTAssertEqual(state.frequentSites.map(\.site), ["first-site.com", "second-site.com", "third-site.com"])
        try state.bookmark(url: URL(string: "https://www.first-site.com/again")!, title: "Again", at: day.addingTimeInterval(3))
        XCTAssertEqual(state.frequentSites.map(\.site), ["second-site.com", "third-site.com", "first-site.com"],
                       "Adding a website again moves it last")
        XCTAssertEqual(state.frequentSites.last?.bookmark?.title, "Again", "The newest bookmark is the website's tile")

        try state.recordVisit(host: "mail.visited-site.com", source: .webTask, at: day)
        XCTAssertEqual(state.frequentSite(containing: "shop.second-site.com")?.site, "second-site.com",
                       "Another host of a website in 常用網站 is in it too")
        XCTAssertEqual(state.frequentSite(containing: "visited-site.com")?.bookmark, nil, "A registry tile counts too")
        XCTAssertNotNil(state.frequentSite(containing: "visited-site.com"))
        XCTAssertNil(state.frequentSite(containing: "elsewhere-site.com"))
        XCTAssertNil(state.frequentSite(containing: nil))
        state.hideFrequentSite(host: "visited-site.com")
        XCTAssertNil(state.frequentSite(containing: "visited-site.com"), "A hidden website is not in it")
    }

    func testAtMostElevenTilesAndCrossOnlyHides() throws {
        var state = BrowserLibraryState()
        for index in 0..<15 {
            try state.recordVisit(host: "site\(index).com", source: .webTask, at: day.addingTimeInterval(Double(index)))
        }
        XCTAssertEqual(state.frequentSites.count, BrowserLibraryState.maximumFrequentSites)
        XCTAssertEqual(state.frequentSites.first?.site, "site14.com")
        state.hideFrequentSite(host: "www.site14.com")
        XCTAssertEqual(state.frequentSites.first?.site, "site13.com")
        XCTAssertEqual(state.frequentSites.count, 11, "The next site takes the free tile")
        XCTAssertEqual(state.signInSites.count, 15, "Hiding keeps the registry entry")
        XCTAssertEqual(state.hiddenSites, ["site14.com"])

        let page = URL(string: "https://blog.site14.com/post")!
        try state.bookmark(url: page, title: "Post", at: day)
        XCTAssertTrue(state.hiddenSites.isEmpty, "Adding a page of the website shows it again")
        XCTAssertEqual(state.frequentSites.first?.bookmark?.url, page)
        state.removeBookmark(try XCTUnwrap(state.bookmarks.first?.id))
        XCTAssertTrue(state.bookmarks.isEmpty)
        XCTAssertEqual(state.hiddenSites, ["site14.com"], "Removing a bookmark keeps its website out, like Play's remove")
        XCTAssertFalse(state.frequentSites.contains { $0.site == "site14.com" })
        state.hideFrequentSite(host: "site14.com")
        XCTAssertEqual(state.hiddenSites, ["site14.com"], "Hidden once")
        try state.validate()
    }

    func testVisitsSignInMarksAndChecks() throws {
        var state = BrowserLibraryState()
        try state.recordVisit(host: "WWW.Shop.Example.com", source: .webTask, at: day)
        XCTAssertEqual(state.signInSites.map(\.host), ["shop.example.com"])
        XCTAssertEqual(state.signInSites.first?.signedIn, false, "A visit lists the site, not signed in")
        try state.recordVisit(host: "shop.example.com", source: .search, at: day.addingTimeInterval(60))
        XCTAssertEqual(state.signInSites.count, 1)
        XCTAssertEqual(state.signInSites.first?.lastVisit, day.addingTimeInterval(60))
        XCTAssertEqual(state.signInSites.first?.sources, [.webTask, .search])
        try state.markSignedIn(host: "shop.example.com", at: day.addingTimeInterval(120))
        XCTAssertEqual(state.signInSites.first?.signedIn, true)
        XCTAssertEqual(state.signInSites.first?.sources, [.webTask, .search, .you])
        try state.markSignedIn(host: "login.example.org", at: day)
        XCTAssertEqual(state.signInList.map(\.host), ["shop.example.com", "login.example.org"])
        XCTAssertThrowsError(try state.recordVisit(host: "not a host", source: .webTask))
        XCTAssertThrowsError(try state.markSignedIn(host: ""))

        // Play's challenged: kept for a week; the same kind within ten minutes is not written again.
        try state.recordChallenge(host: "shop.example.com", .captcha, at: day)
        var site = try XCTUnwrap(state.signInSites.first { $0.host == "shop.example.com" })
        XCTAssertEqual(site.challenge, .captcha)
        XCTAssertTrue(site.isChallenged(at: day.addingTimeInterval(6 * 86_400)))
        XCTAssertFalse(site.isChallenged(at: day.addingTimeInterval(8 * 86_400)))
        try state.recordChallenge(host: "shop.example.com", .captcha, at: day.addingTimeInterval(300))
        site = try XCTUnwrap(state.signInSites.first { $0.host == "shop.example.com" })
        XCTAssertEqual(site.challengedAt, day, "Within ten minutes the record stays")
        try state.recordChallenge(host: "shop.example.com", .accessBlocked, at: day.addingTimeInterval(400))
        site = try XCTUnwrap(state.signInSites.first { $0.host == "shop.example.com" })
        XCTAssertEqual(site.challenge, .accessBlocked)
        XCTAssertEqual(site.challengedAt, day.addingTimeInterval(400))
        XCTAssertTrue(site.signedIn, "A check does not sign the site out")
        try state.recordChallenge(host: "blocked.example.net", .captcha, at: day)
        let blocked = try XCTUnwrap(state.signInSites.first { $0.host == "blocked.example.net" })
        XCTAssertFalse(blocked.signedIn)
        XCTAssertEqual(blocked.sources, [.webTask])
        XCTAssertFalse(BrowserSignInSite(host: "a.com", lastVisit: day, signedIn: false).isChallenged(at: day))
        XCTAssertEqual(BrowserSiteChallenge(handover: .captcha), .captcha)
        XCTAssertEqual(BrowserSiteChallenge(handover: .accessBlocked), .accessBlocked)
        XCTAssertNil(BrowserSiteChallenge(handover: .login))
        try state.validate()
    }

    func testOverTwoHundredSitesTheOldestNotSignedInGoesFirst() throws {
        var state = BrowserLibraryState()
        try state.observeSignIn(host: "oldest-signed.com", signedIn: true, at: day)
        for index in 1..<BrowserLibraryState.maximumSignInSites {
            try state.recordVisit(host: "visit\(index).com", source: .webTask, at: day.addingTimeInterval(Double(index)))
        }
        XCTAssertEqual(state.signInSites.count, BrowserLibraryState.maximumSignInSites)
        try state.recordVisit(host: "newest.com", source: .webTask, at: day.addingTimeInterval(1_000))
        XCTAssertEqual(state.signInSites.count, BrowserLibraryState.maximumSignInSites)
        XCTAssertTrue(state.signInSites.contains { $0.host == "oldest-signed.com" }, "A signed-in site stays")
        XCTAssertFalse(state.signInSites.contains { $0.host == "visit1.com" })
        XCTAssertTrue(state.signInSites.contains { $0.host == "newest.com" })
        try state.validate()
    }

    func testRegistryRoundTripsAndOlderFilesStillLoad() throws {
        var state = BrowserLibraryState()
        try state.bookmark(url: URL(string: "https://example.com/")!, title: "Saved", at: day)
        try state.observeSignIn(host: "signed.example.org", signedIn: true, at: day)
        try state.recordVisit(host: "news.example.net", source: .search, at: day)
        try state.recordChallenge(host: "news.example.net", .captcha, at: day)
        state.hideFrequentSite(host: "hidden.example.io")
        let data = try JSONEncoder().encode(state)
        let restored = try JSONDecoder().decode(BrowserLibraryState.self, from: data)
        try restored.validate()
        XCTAssertEqual(restored, state)

        // A site listed before b13 saves exactly its three fields.
        let plain = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(
            BrowserSignInSite(host: "old.example.com", lastVisit: day, signedIn: true))) as? [String: Any])
        XCTAssertEqual(Set(plain.keys), ["host", "lastVisit", "signedIn"])

        // A library from before b13: no hidden list, sites without the new fields.
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "hiddenSites")
        object["signInSites"] = [["host": "legacy.net", "lastVisit": 0, "signedIn": true] as [String: Any]]
        let legacy = try JSONDecoder().decode(BrowserLibraryState.self, from: JSONSerialization.data(withJSONObject: object))
        try legacy.validate()
        XCTAssertTrue(legacy.hiddenSites.isEmpty)
        XCTAssertEqual(legacy.signInSites.first?.sources, [])
        XCTAssertNil(legacy.signInSites.first?.challengedAt)
        XCTAssertEqual(legacy.frequentSites.map(\.site), ["example.com", "legacy.net"])
        XCTAssertEqual(legacy.frequentSites.last?.signedIn, true)

        // What a newer build writes that this one does not know is left out, not a failure.
        object["signInSites"] = [["host": "new.example.com", "lastVisit": 0, "signedIn": false,
                                  "challengedAt": 0, "challenge": "rate_limit", "sources": ["webTask", "assistantPanel"]] as [String: Any]]
        let newer = try JSONDecoder().decode(BrowserLibraryState.self, from: JSONSerialization.data(withJSONObject: object))
        try newer.validate()
        XCTAssertNil(newer.signInSites.first?.challenge)
        XCTAssertEqual(newer.signInSites.first?.sources, [.webTask])

        for bad in [["Bad Host"], ["dup.com", "dup.com"]] {
            object["hiddenSites"] = bad
            object["signInSites"] = [Any]()
            let malformed = try JSONDecoder().decode(BrowserLibraryState.self, from: JSONSerialization.data(withJSONObject: object))
            XCTAssertThrowsError(try malformed.validate(), "\(bad)")
        }
    }

    @MainActor func testWebTaskReportsVisitsSearchesAndChecks() async throws {
        let search = URL(string: "https://www.google.com/search?q=iOS")!
        let job = URL(string: "https://jobs.example.com/1")!
        let other = URL(string: "https://other.example.org/")!
        func tab() -> FakeWebTab {
            FakeWebTab(pages: [
                search: .init(title: "iOS - Google", text: String(repeating: "結果 ", count: 80),
                              links: [ChatWebCapturedLink(title: "iOS 工作", url: job)]),
                job: .init(title: "iOS 工作", text: String(repeating: "工作內容 ", count: 80), links: [ChatWebCapturedLink(title: "其他", url: other)]),
                other: .init(title: "其他", text: String(repeating: "說明 ", count: 80), links: []),
            ])
        }
        let entry = #"{"action":"web_read_page","url":"https://www.google.com/search?q=iOS"}"#
        func run(_ replies: [String], host: Bool) async throws -> ([String], [String]) {
            let task = ChatWebTaskRunner(client: ScriptedModel(replies), executor: tab(),
                                         configuration: ChatWebTaskChecks.config, apiKey: "dummy",
                                         settings: .init(searchTemplate: "https://www.google.com/search?q=%s"),
                                         sleep: { _ in }, jitter: { 0 })
            var visits: [String] = [], checks: [String] = []
            task.onVisit = { visits.append($0.absoluteString + " " + $1.rawValue) }
            task.onChallenge = { checks.append($0.absoluteString + " " + $1.rawValue) }
            if host { task.handOver = { _ in .handedBack } }
            _ = await task.run(conversation: ChatWebTaskChecks.conversation,
                               entry: try ChatWebCommand.parseEntry(entry), entryRaw: entry)
            return (visits, checks)
        }
        let (visits, checks) = try await run([
            #"{"action":"web_open_link","linkID":1}"#,
            #"{"action":"hand_to_user","reason":"captcha","message":"請完成驗證"}"#,
            #"{"action":"web_open_link","linkID":1}"#,
            #"{"action":"hand_to_user","reason":"login","message":"請登入"}"#,
            #"{"action":"finish","answer":"好了"}"#], host: true)
        XCTAssertEqual(visits, [search.absoluteString + " webTask", job.absoluteString + " search", other.absoluteString + " webTask"],
                       "A page opened from the search results was found by search")
        XCTAssertEqual(checks, [job.absoluteString + " captcha"], "Only a check or a block is recorded, with its page")
        let (_, unhosted) = try await run([#"{"action":"hand_to_user","reason":"access_blocked","message":"被擋"}"#,
                                           #"{"action":"finish","answer":"好了"}"#], host: false)
        XCTAssertTrue(unhosted.isEmpty, "Without anyone to hand the page to, nothing was shown or recorded")
    }
}

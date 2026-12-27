import XCTest
@testable import AssistantBrowser

/// Play's SiteLooksTest (e1606772 app/src/test/.../browser/SiteLooksTest.kt), case by case,
/// on iOS's BrowserSiteLooks, plus the iOS parts: tile colours pinned to the values Play's
/// FNV-1a gives, where an icon is fetched from, and the size rule Play's onIcon uses.
final class BrowserSiteLooksTests: XCTestCase {
    private var root: URL!
    private var now: Int64 = 1_000

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("site-looks-" + UUID().uuidString, isDirectory: true)
        now = 1_000
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func store() -> BrowserSiteLooks { BrowserSiteLooks(directory: root, clock: { [unowned self] in self.now }) }
    private var file: URL { root.appendingPathComponent("browser_sites.json") }
    private func write(_ text: String) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    func testFallbackNameDropsWwwSubdomainsAndSuffix() {
        XCTAssertEqual(BrowserSiteNames.fallback("www.example.com"), "example")
        XCTAssertEqual(BrowserSiteNames.fallback("shop.example.com"), "example")
        XCTAssertEqual(BrowserSiteNames.fallback("mail.example.com.cn"), "example")
        XCTAssertEqual(BrowserSiteNames.fallback("localhost"), "localhost")
        XCTAssertEqual(BrowserSiteNames.fallback("192.168.1.1"), "192.168.1.1")
        // The UI tests' fixture host.
        XCTAssertEqual(BrowserSiteNames.fallback("research.example.invalid"), "example")
    }

    func testInitialIsFirstCharacterUppercased() {
        XCTAssertEqual(BrowserSiteNames.initial("example"), "E")
        XCTAssertEqual(BrowserSiteNames.initial("購物"), "購")
        XCTAssertEqual(BrowserSiteNames.initial(" "), "?")
    }

    func testTileColorIsStablePerHostAndFromThePalette() {
        let a = BrowserSiteTiles.color("shop.example.com")
        XCTAssertEqual(a, BrowserSiteTiles.color("shop.example.com"))
        XCTAssertEqual(BrowserSiteTiles.color("example.com"), BrowserSiteTiles.color("www.example.com"))
        XCTAssertTrue(BrowserSiteTiles.palette.contains(a))
        // Different hosts spread over the colours.
        let colors = Set((1...40).map { BrowserSiteTiles.color("site\($0).example.com") })
        XCTAssertGreaterThanOrEqual(colors.count, 6)
    }

    /// Play's SiteTiles.color with Kotlin's 32-bit Int arithmetic over UTF-16 units and Math.floorMod,
    /// worked out for these hosts: the same website gets the same colour on Play and iOS.
    func testTileColorMatchesPlaysHashExactly() {
        XCTAssertEqual(BrowserSiteTiles.color("example.com"), 0xFFD6457F)
        XCTAssertEqual(BrowserSiteTiles.color("shop.example.com"), 0xFF5B5BD6)
        XCTAssertEqual(BrowserSiteTiles.color("woowtech.io"), 0xFF6B7280)
        XCTAssertEqual(BrowserSiteTiles.color("購物.tw"), 0xFF9A4FD0)
        XCTAssertEqual(BrowserSiteTiles.color("news.example.org"), 0xFF16A0A0)
    }

    func testPickPrefersDeclaredNameThenTitlePart() {
        XCTAssertTrue(BrowserSiteNames.pick(declared: "購物", title: "隨便什麼 - 別的", homePage: false)! == ("購物", BrowserSiteNames.rankDeclared))
        XCTAssertTrue(BrowserSiteNames.pick(declared: nil, title: "購物 - 好東西都在這裡", homePage: true)! == ("購物", BrowserSiteNames.rankHomeTitle))
        XCTAssertTrue(BrowserSiteNames.pick(declared: "購物", title: "登入 - 購物", homePage: false)! == ("購物", BrowserSiteNames.rankDeclared))
        XCTAssertTrue(BrowserSiteNames.pick(declared: nil, title: "12306-鐵路", homePage: true)! == ("12306-鐵路", BrowserSiteNames.rankHomeTitle))
        XCTAssertNil(BrowserSiteNames.pick(declared: nil, title: "  ", homePage: true))
        XCTAssertEqual(BrowserSiteNames.pick(declared: "一二三四五六七八九十一二三四五", title: nil, homePage: true)?.name.count,
                       BrowserSiteNames.maximumLength)
        // Play's other separators: a bar, an underscore, a middle dot, a full-width colon with spaces.
        XCTAssertEqual(BrowserSiteNames.pick(declared: nil, title: "新聞｜頭條", homePage: true)?.name, "新聞")
        XCTAssertEqual(BrowserSiteNames.pick(declared: nil, title: "Shop_Home", homePage: true)?.name, "Shop")
        XCTAssertEqual(BrowserSiteNames.pick(declared: nil, title: "地圖 ： 首頁", homePage: true)?.name, "地圖")
        XCTAssertEqual(BrowserSiteNames.pick(declared: "  Big \n Shop ", title: nil, homePage: false)?.name, "Big Shop")
    }

    func testOtherPagesTitlesDoNotNameTheSite() {
        // Which part of a sign-in or article page's title is the site is unclear: no name.
        XCTAssertNil(BrowserSiteNames.pick(declared: nil, title: "示例 - 統一登入", homePage: false))
        XCTAssertNil(BrowserSiteNames.pick(declared: " ", title: "清新薄荷牙膏 | 購物", homePage: false))
        // The same title on the home page gives its first part.
        XCTAssertTrue(BrowserSiteNames.pick(declared: nil, title: "示例 - 統一登入", homePage: true)! == ("示例", BrowserSiteNames.rankHomeTitle))
    }

    func testNamesFromOtherPagesTitlesSavedEarlierAreDropped() throws {
        try write(#"{"example.com":{"name":"統一登入","rank":1,"iconAt":5},"shop.example.com":{"name":"購物","rank":2}}"#)
        let s = store()
        XCTAssertEqual(s.entries["example.com"], BrowserSiteLook(name: nil, rank: 0, iconAtMs: 5))
        XCTAssertEqual(s.face("m.example.com").name, "example")
        XCTAssertEqual(s.face("shop.example.com").name, "購物")
        // The home page's name fills in.
        s.named(host: "example.com", name: "示例", rank: BrowserSiteNames.rankHomeTitle)
        XCTAssertEqual(s.face("m.example.com").name, "示例")
    }

    func testHomePageIsRootPath() {
        XCTAssertTrue(BrowserSiteNames.isHomePage("https://example.com"))
        XCTAssertTrue(BrowserSiteNames.isHomePage("https://example.com/?from=x"))
        XCTAssertFalse(BrowserSiteNames.isHomePage("https://example.com/a"))
    }

    /// WebKit hands back the script's own string (Android wraps it once more, which Play's parse unwraps).
    func testParseReadsTheScriptResult() {
        XCTAssertTrue(BrowserSiteNames.parse(#"{"site":"購物","title":"首頁"}"#)! == ("購物", "首頁"))
        XCTAssertTrue(BrowserSiteNames.parse(#"{"site":"","title":"首頁"}"#)! == (nil, "首頁"))
        XCTAssertNil(BrowserSiteNames.parse("null"))
        XCTAssertNil(BrowserSiteNames.parse(nil))
        XCTAssertTrue(BrowserSiteNames.script.contains(#"meta[property="og:site_name"]"#))
        XCTAssertTrue(BrowserSiteNames.script.contains(#"meta[name="application-name"]"#))
        XCTAssertTrue(BrowserSiteNames.script.contains(#"meta[name="apple-mobile-web-app-title"]"#))
    }

    func testNamesKeepTheMostReliableAndReachTheRegistrableDomain() {
        let s = store()
        s.named(host: "shop.example.com", name: "購物頻道", rank: BrowserSiteNames.rankHomeTitle)
        XCTAssertEqual(s.face("shop.example.com").name, "購物頻道")
        XCTAssertEqual(s.face("m.example.com").name, "購物頻道")
        s.named(host: "example.com", name: "購物", rank: BrowserSiteNames.rankDeclared)
        // Another subdomain's home title does not take the more reliable name of the registrable domain.
        s.named(host: "m.example.com", name: "行動版", rank: BrowserSiteNames.rankHomeTitle)
        XCTAssertEqual(s.face("example.com").name, "購物")
        XCTAssertEqual(s.face("m.example.com").name, "行動版")
        // The host itself: replaced when no worse.
        s.named(host: "shop.example.com", name: "購物商城", rank: BrowserSiteNames.rankDeclared)
        s.named(host: "shop.example.com", name: "首頁標題", rank: BrowserSiteNames.rankHomeTitle)
        XCTAssertEqual(s.face("shop.example.com").name, "購物商城")
        // Saved.
        XCTAssertEqual(s.entries, store().entries)
    }

    func testFaceFallsBackWhenNothingKnown() {
        let f = store().face("news.example.org")
        XCTAssertEqual(f.name, "example")
        XCTAssertEqual(f.initial, "E")
        XCTAssertEqual(f.color, BrowserSiteTiles.color("news.example.org"))
        XCTAssertNil(f.icon)
    }

    func testIconsGoToHostAndToRegistrableOnlyWhenMissing() throws {
        let s = store()
        XCTAssertEqual(s.iconTargets("m.example.com"), ["m.example.com", "example.com"])
        XCTAssertTrue(s.writeIcon(Data("x".utf8), host: "m.example.com"))
        s.iconSaved("m.example.com")
        s.iconSaved("example.com")
        XCTAssertEqual(s.iconTargets("shop.example.com"), ["shop.example.com"])
        // Not saved again right after, only after a while.
        XCTAssertEqual(s.iconTargets("example.com"), [])
        XCTAssertEqual(s.iconTargets("m.example.com"), [])
        // A subdomain without its own icon uses the registrable domain's.
        let f = s.face("shop.example.com")
        XCTAssertEqual(f.icon, s.iconFile("example.com"))
        XCTAssertEqual(f.iconAtMs, 1_000)
        now = 1_000 + BrowserSiteLooks.iconRefreshMs
        XCTAssertEqual(s.iconTargets("m.example.com"), ["m.example.com"])
        s.iconSaved("shop.example.com")
        XCTAssertEqual(s.face("shop.example.com").icon, s.iconFile("shop.example.com"))
        XCTAssertNotEqual(f.iconAtMs, s.face("shop.example.com").iconAtMs)
    }

    func testCorruptFileStartsEmpty() throws {
        try write("{not json")
        XCTAssertEqual(store().entries, [:])
    }

    /// Play's file format, so the entries read the same; icon files are named by a digest, not the host.
    func testSavedFileKeepsPlaysFormatAndIconNamesHideTheHost() throws {
        let s = store()
        s.named(host: "www.shop.example.com", name: "購物", rank: BrowserSiteNames.rankDeclared)
        s.iconSaved("shop.example.com")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: [String: Any]])
        XCTAssertEqual(object["shop.example.com"]?["name"] as? String, "購物")
        XCTAssertEqual(object["shop.example.com"]?["rank"] as? Int, BrowserSiteNames.rankDeclared)
        XCTAssertEqual((object["shop.example.com"]?["iconAt"] as? NSNumber)?.int64Value, 1_000)
        XCTAssertEqual(object["example.com"]?["name"] as? String, "購物")
        XCTAssertNil(object["example.com"]?["iconAt"])
        let icon = s.iconFile("Shop.Example.com")
        XCTAssertEqual(icon, s.iconFile("shop.example.com"))
        XCTAssertFalse(icon.lastPathComponent.contains("example"))
        XCTAssertEqual(icon.pathExtension, "png")
        XCTAssertNotEqual(icon, s.iconFile("example.com"))
    }

    func testClearRemovesNamesAndIcons() throws {
        let s = store()
        s.named(host: "example.com", name: "示例", rank: BrowserSiteNames.rankDeclared)
        XCTAssertTrue(s.writeIcon(Data("x".utf8), host: "example.com"))
        s.iconSaved("example.com")
        var changes = 0
        s.onChange = { _ in changes += 1 }
        s.clear()
        XCTAssertEqual(changes, 1)
        XCTAssertEqual(s.entries, [:])
        XCTAssertFalse(FileManager.default.fileExists(atPath: s.iconFile("example.com").path))
        XCTAssertEqual(store().entries, [:])
    }

    func testChangesAreReportedOnlyWhenSomethingChanged() {
        let s = store()
        var changes = 0
        s.onChange = { _ in changes += 1 }
        s.named(host: "example.com", name: "示例", rank: BrowserSiteNames.rankHomeTitle)
        XCTAssertEqual(changes, 1)
        s.named(host: "example.com", name: "示例", rank: BrowserSiteNames.rankHomeTitle)
        s.named(host: "example.com", name: "  ", rank: BrowserSiteNames.rankDeclared)
        XCTAssertEqual(changes, 1, "The same name, or an empty one, changes nothing")
    }

    // MARK: Icons (Play's WebView onIcon on iOS)

    func testIconSizeFollowsPlaysOnIcon() {
        XCTAssertNil(BrowserSiteIcons.side(width: 15, height: 32), "Below 16 pixels on a side is not kept")
        XCTAssertEqual(BrowserSiteIcons.side(width: 16, height: 16), 16)
        XCTAssertEqual(BrowserSiteIcons.side(width: 48, height: 32), 48, "Square, the longer side")
        XCTAssertEqual(BrowserSiteIcons.side(width: 512, height: 512), 128, "At most 128 pixels")
    }

    func testIconSourceIsTheDeclaredIconOrTheSitesFavicon() {
        let page = URL(string: "https://shop.example.com/item/1?x=1")!
        XCTAssertEqual(BrowserSiteIcons.source(declared: "https://cdn.example.net/icon-32.png", page: page)?.absoluteString,
                       "https://cdn.example.net/icon-32.png")
        XCTAssertEqual(BrowserSiteIcons.source(declared: "", page: page)?.absoluteString, "https://shop.example.com/favicon.ico")
        XCTAssertEqual(BrowserSiteIcons.source(declared: nil, page: page)?.absoluteString, "https://shop.example.com/favicon.ico")
        // An address the browser would not open falls back to the site's own favicon.
        XCTAssertEqual(BrowserSiteIcons.source(declared: "http://cdn.example.net/icon.png", page: page)?.absoluteString,
                       "https://shop.example.com/favicon.ico")
        XCTAssertEqual(BrowserSiteIcons.source(declared: "https://192.168.1.1/icon.png", page: page)?.absoluteString,
                       "https://shop.example.com/favicon.ico", "A declared icon never reaches the local network")
        XCTAssertEqual(BrowserSiteIcons.source(declared: "javascript:alert(1)", page: page)?.absoluteString,
                       "https://shop.example.com/favicon.ico")
        XCTAssertEqual(BrowserSiteIcons.source(declared: "data:image/png;base64,iVBORw0KGgo=", page: page)?.scheme, "data")
        XCTAssertEqual(BrowserSiteIcons.source(declared: "data:image/svg+xml,<svg/>", page: page)?.absoluteString,
                       "https://shop.example.com/favicon.ico", "SVG is not a bitmap")
        // A page on the local network keeps its own host, scheme and port.
        let local = URL(string: "http://192.168.1.20:8123/lovelace")!
        XCTAssertEqual(BrowserSiteIcons.source(declared: "http://192.168.1.20:8123/static/icon.png", page: local)?.absoluteString,
                       "http://192.168.1.20:8123/static/icon.png")
        XCTAssertEqual(BrowserSiteIcons.source(declared: nil, page: local)?.absoluteString, "http://192.168.1.20:8123/favicon.ico")
        XCTAssertNil(BrowserSiteIcons.source(declared: nil, page: URL(string: "about:blank")!))
    }

    func testIconRedirectsOnlyWhereTheBrowserMayGo() {
        let page = URL(string: "https://shop.example.com/")!
        XCTAssertTrue(BrowserSiteIcons.allows(URL(string: "https://cdn.example.net/a.ico")!, page: page))
        XCTAssertTrue(BrowserSiteIcons.allows(URL(string: "https://shop.example.com/favicon.ico")!, page: page))
        XCTAssertFalse(BrowserSiteIcons.allows(URL(string: "http://shop.example.com/favicon.ico")!, page: page))
        XCTAssertFalse(BrowserSiteIcons.allows(URL(string: "https://127.0.0.1/favicon.ico")!, page: page))
        XCTAssertFalse(BrowserSiteIcons.allows(URL(string: "file:///etc/hosts")!, page: page))
    }

    func testIconScriptOnlyReadsTheDeclaredIcon() {
        let script = BrowserSiteIcons.script
        XCTAssertTrue(script.contains("link[rel][href]"))
        XCTAssertTrue(script.contains("' icon '"))
        XCTAssertTrue(script.contains("svg"))
        for write in ["fetch(", "XMLHttpRequest", ".innerHTML", "document.cookie", "localStorage"] {
            XCTAssertFalse(script.contains(write), write)
        }
    }
}

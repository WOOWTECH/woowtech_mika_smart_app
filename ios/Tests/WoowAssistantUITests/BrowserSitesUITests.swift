import XCTest

/// b13 and b14 on the native App path. BrowserSitesFixture (-UITestBrowserSites) gives 常用網站
/// a bookmark on the local research fixture and three registry sites (one signed in, one with a
/// human check, one found by search); a web task on the Debug site (-UITestChatWeb) adds the site
/// it visits. No real site, account or model provider. The bot build opens the browser and the
/// memory page from the inbox's shortcuts.
final class BrowserSitesUITests: XCTestCase {
    private let app = XCUIApplication()
    private let namespace = UUID().uuidString
    private let legend = "已登入，渥屋助理辦事時也能直接用"

    override func setUpWithError() throws { continueAfterFailure = false; executionTimeAllowance = 300 }
    override func tearDownWithError() throws {
        if let testRun, testRun.failureCount > 0 {
            let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "browser-sites"; shot.lifetime = .keepAlways; add(shot)
        }
        app.terminate()
    }

    /// 常用網站: the bookmark first, then the registry (signed in first, then the latest visit), the
    /// green dot with its legend, × hiding a tile; the banner's 登入好了 refusing a page that still
    /// shows 登入 and accepting it once it does not; 網站登入 with the check and 清除這個網站的資料.
    func testFrequentSitesBannerAndSignInsList() {
        launch("-UITestBrowserSites")
        open("browser")
        XCTAssertTrue(app.descendants(matching: .any)["browser.start"].waitForExistence(timeout: 15))
        let bookmark = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "browser.favorite.open.")).firstMatch
        XCTAssertTrue(bookmark.waitForExistence(timeout: 10))
        XCTAssertEqual(bookmark.label, "example", "Play SiteLooks: no name read yet, so the registrable domain without its suffix")
        let signed = app.buttons["sites.favorite.open.example.net"]
        let checked = app.buttons["sites.favorite.open.example.com"]
        let searched = app.buttons["sites.favorite.open.example.org"]
        for tile in [signed, checked, searched] { XCTAssertTrue(tile.exists, tile.identifier) }
        XCTAssertEqual(signed.label, "example")
        XCTAssertEqual(signed.value as? String, legend, "A signed-in site carries the dot")
        XCTAssertTrue(app.descendants(matching: .any)["sites.legend"].exists)
        XCTAssertTrue(bookmark.frame.minX < signed.frame.minX && signed.frame.minX < checked.frame.minX
                      && checked.frame.minX < searched.frame.minX && abs(bookmark.frame.minY - searched.frame.minY) < 1,
                      "One row: the bookmark, the signed-in site, then the latest visits")

        // × only hides the tile; the site stays in 網站登入.
        app.buttons["browser.favorites.edit"].tap()
        let remove = app.buttons["sites.favorite.remove.example.org"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        remove.tap()
        let removed = app.staticTexts["browser.toast"].firstMatch
        XCTAssertTrue(removed.exists || removed.waitForExistence(timeout: 3))
        XCTAssertEqual(removed.label, "已移除「example」")
        app.buttons["browser.favorites.done"].tap()
        waitUntilGone(app.buttons["browser.favorites.done"])
        waitUntilGone(searched)

        // 給渥屋助理登入: the bookmark is not signed in, so it opens with the banner.
        bookmark.press(forDuration: 0.05)
        XCTAssertTrue(app.webViews.staticTexts["SITES_SIGN_IN"].waitForExistence(timeout: 75))
        let banner = app.descendants(matching: .any)["sites.banner"]
        XCTAssertTrue(banner.waitForExistence(timeout: 10))
        let bannerText = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@",
                                                                "給渥屋助理登入", "用渥屋助理辦事時的手機版開啟")).firstMatch
        XCTAssertTrue(bannerText.exists, "Android's banner text, with the version web tasks use on an iPhone")
        let done = app.buttons["sites.banner.done"]
        XCTAssertEqual(done.label, "登入好了")
        done.tap()
        let notice = app.staticTexts["sites.notice"]
        waitForLabel(notice, "頁面上看著還沒登入，登入好了再點「登入好了」。")
        XCTAssertTrue(banner.exists, "The page still shows 登入, so the banner stays")
        XCTAssertTrue(app.buttons["browser.addressPill"].exists)

        app.webViews.buttons["登入"].tap()
        XCTAssertTrue(app.webViews.buttons["登出"].waitForExistence(timeout: 10))
        done.tap()
        waitForLabel(notice, "已登入，渥屋助理辦事時也能用了。")
        XCTAssertTrue(app.descendants(matching: .any)["browser.start"].waitForExistence(timeout: 15), "Back to the start page")
        let signedBookmark = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "browser.favorite.open.")).firstMatch
        XCTAssertEqual(signedBookmark.value as? String, legend, "The site is signed in now")

        // 網站登入 lists every site, the hidden one too.
        open("memory")
        let entry = app.buttons["memory.manageWebsites"]
        revealLearningElement(entry, in: app)
        XCTAssertTrue(entry.label.contains("4 個"), entry.label)
        entry.tap()
        let fixtureRow = app.buttons["signIns.site.research.example.invalid"]
        XCTAssertTrue(fixtureRow.waitForExistence(timeout: 15))
        XCTAssertTrue(fixtureRow.label.contains("在渥屋助理裡登入過"), fixtureRow.label)
        let searchedRow = app.buttons["signIns.site.news.example.org"]
        XCTAssertTrue(searchedRow.exists)
        XCTAssertTrue(searchedRow.label.contains("最近造訪") && !searchedRow.label.contains("在渥屋助理裡登入過"), searchedRow.label)
        let checkedRow = app.buttons["signIns.site.blocked.example.com"]
        XCTAssertTrue(checkedRow.label.contains("碰到過驗證或攔截"), checkedRow.label)
        checkedRow.tap()
        let clear = app.buttons["sites.clearSite"]
        XCTAssertTrue(clear.waitForExistence(timeout: 10))
        XCTAssertEqual(clear.label, "清除這個網站的資料")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "碰到過人機驗證或存取攔截")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "渥屋助理造訪過這個網站。")).firstMatch.exists)
        app.buttons["signIns.cancel"].tap()
        XCTAssertTrue(checkedRow.exists, "Cancelling must retain the site")
        XCTAssertFalse(app.buttons["signIns.notice.done"].exists, "Cancelling must not report success")
        checkedRow.tap()
        XCTAssertTrue(clear.waitForExistence(timeout: 10))
        clear.tap()
        waitUntilGone(app.descendants(matching: .any)["signIns.clearing"], seconds: 60)
        let cleared = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "已清除 blocked.example.com 的 Cookie 與網頁儲存")).firstMatch
        XCTAssertTrue(cleared.waitForExistence(timeout: 15))
        app.buttons["signIns.notice.done"].tap()
        XCTAssertFalse(checkedRow.exists)
        XCTAssertTrue(fixtureRow.exists)
    }

    /// A web task's pages go to 網站登入 and 常用網站 (Play's SiteRegistry.visited).
    func testWebTaskVisitIsListed() {
        launch("-UITestChatWeb")
        // The bot build opens on the inbox; 返回對話 shows the assistant's chat.
        let inboxBack = app.buttons["bot.history.back"]
        if inboxBack.waitForExistence(timeout: 15) { inboxBack.tap() }
        XCTAssertTrue(app.staticTexts["uitest.banner"].firstMatch.waitForExistence(timeout: 15))
        let draft = chatDraftControl(in: app)
        XCTAssertTrue(draft.waitForExistence(timeout: 15))
        draft.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        draft.typeText("104 iOS")
        let send = app.buttons["chat.send"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: send)],
                                      timeout: 10), .completed)
        send.tap()
        let answer = app.staticTexts["chat.message.1.assistant"].firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 120))
        XCTAssertTrue(answer.label.contains("WEB_TASK_JOBS_DONE"), answer.label)

        open("browser")
        let tile = app.buttons["sites.favorite.open.127.0.0.1"]
        XCTAssertTrue(tile.waitForExistence(timeout: 15), "The visited site fills 常用網站")
        XCTAssertEqual(tile.label, "127.0.0.1")

        open("memory")
        let entry = app.buttons["memory.manageWebsites"]
        revealLearningElement(entry, in: app)
        XCTAssertTrue(entry.label.contains("1 個"), entry.label)
        entry.tap()
        let row = app.buttons["signIns.site.127.0.0.1"]
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        XCTAssertTrue(row.label.contains("最近造訪") && !row.label.contains("在渥屋助理裡登入過"), row.label)
        row.tap()
        XCTAssertTrue(app.staticTexts["渥屋助理造訪過這個網站。"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["signIns.signOutSite"].exists, "No check or block: 登出這個網站")
        app.buttons["signIns.cancel"].tap()
    }

    private func launch(_ fixture: String) {
        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-UITestMode",
                               "-UITestNamespace", namespace, "-UITestResetStorage", fixture, "-WoowSkipOnboarding"]
        app.launch()
    }

    /// The bot build's inbox shortcuts open the browser (bot.tool.browser) and memory (bot.tool.memory).
    private func open(_ destination: String) {
        let back = app.buttons["section.back"]
        if back.exists, back.isHittable { back.tap() }
        let shortcuts = app.buttons["bot.history.shortcuts"]
        if !shortcuts.waitForExistence(timeout: 3) {
            let menu = app.buttons["chat.menu"]
            XCTAssertTrue(menu.waitForExistence(timeout: 15))
            menu.tap()
        }
        XCTAssertTrue(shortcuts.waitForExistence(timeout: 10))
        shortcuts.tap()
        let row = app.buttons["bot.tool.\(destination)"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(back.waitForExistence(timeout: 10))
    }

    /// The notice lasts two seconds and the next one replaces it: wait for its words.
    private func waitForLabel(_ element: XCUIElement, _ label: String) {
        if element.exists && element.label == label { return }
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND label == %@", label), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [shown], timeout: 5), .completed, label)
    }

    private func waitUntilGone(_ element: XCUIElement, seconds: TimeInterval = 10) {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: seconds), .completed, element.identifier)
    }
}

import XCTest

/// 問這一頁 (b6) on the native path of the woowtechbot UI: the browser's
/// synthetic interaction page (research.example.invalid/interaction in the Debug
/// fixture mode) and the Debug model's page script (BrowserPageAskUITestModel),
/// never an external site or a model provider. The model is preconfigured for
/// this namespace.
final class BrowserPageAskUITests: XCTestCase {
    private let app = XCUIApplication()
    private let namespace = UUID().uuidString
    private let pageURL = "https://research.example.invalid/interaction"
    override func setUpWithError() throws { continueAfterFailure = false; executionTimeAllowance = 360 }
    override func tearDownWithError() throws {
        if let testRun, testRun.failureCount > 0 {
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = "page-ask-AX"; tree.lifetime = .keepAlways; add(tree)
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "page-ask"; screenshot.lifetime = .keepAlways; add(screenshot)
        }
        app.terminate()
    }

    /// The question runs on the page in front of the person: the note they typed into its form is there when the
    /// task saves it, the answer shows in the panel, the chat shows the question under 「網頁 · host」, the inbox row
    /// names the site, and the page later offers to continue that conversation.
    func testQuestionWorksOnThePageAndShowsInTheChatAndTheInbox() {
        launch()
        openPage()
        typeIntoPageNote("HALF")
        ask("[fixture:page-ask]")
        let panel = app.descendants(matching: .any)["pageAsk.panel"].firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 30), "Asking opens the panel over the page")
        XCTAssertTrue(app.staticTexts["pageAsk.panel.fromPage"].firstMatch.label.hasPrefix("從這一頁開始"))
        let answer = app.descendants(matching: .any)["pageAsk.panel.answer"].firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 120))
        // Where the caret landed in the note decides where HALF went; it is in what was saved either way.
        XCTAssertTrue(answer.label.contains("PAGE_ASK_DONE：SAVED ") && answer.label.contains("HALF"), answer.label)
        XCTAssertTrue(dom(matching: "label BEGINSWITH 'SAVED ' AND label CONTAINS 'HALF'").exists,
                      "The task saved the very form the person had filled in")
        XCTAssertTrue(app.textFields["pageAsk.panel.field"].waitForExistence(timeout: 10), "Over, the panel asks again on this page")

        app.buttons["pageAsk.panel.openChat"].tap()
        let label = app.descendants(matching: .any).matching(NSPredicate(format: "identifier ENDSWITH '.page'")).firstMatch
        XCTAssertTrue(label.waitForExistence(timeout: 15))
        XCTAssertEqual(label.label, "網頁 · research.example.invalid")
        let question = app.staticTexts.matching(NSPredicate(format: "identifier ENDSWITH '.user'")).firstMatch
        XCTAssertEqual(question.label, "[fixture:page-ask]", "The bubble shows the words, not the page's block")

        app.buttons["chat.menu"].tap()
        // The row is one button; its label reads the site line under the preview.
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bot.chat.' AND label CONTAINS 'research.example.invalid'"))
            .firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "The inbox row names the site the chat was asked on")

        // The same page again: it continues that conversation, or a new one.
        openBrowser()
        loadPage()
        let continuing = app.staticTexts["pageAsk.continuing"].firstMatch
        XCTAssertTrue(continuing.waitForExistence(timeout: 15))
        XCTAssertTrue(continuing.label.hasPrefix("接著「"), continuing.label)
        app.buttons["pageAsk.fresh"].tap()
        XCTAssertEqual(continuing.label, "新對話")
    }

    /// The person's touch on the page pauses the task before its next step: the panel folds into 已暫停, the top of the
    /// page says 你在操作，渥屋助理已暫停, and nothing is tapped until 繼續.
    func testTouchingThePagePausesTheTaskUntilContinue() {
        launch()
        openPage()
        ask("[fixture:page-ask-wait]")
        let panel = app.descendants(matching: .any)["pageAsk.panel"].firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 30))
        // The fixture holds its tap for 8 s; the person touches the page meanwhile.
        Thread.sleep(forTimeInterval: 2)
        dom("Interaction fixture").tap()
        let banner = app.descendants(matching: .any)["pageAsk.paused"].firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["你在操作，渥屋助理已暫停"].exists)
        let card = app.descendants(matching: .any)["pageAsk.card"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5), "The panel folds so the page is the person's")
        XCTAssertEqual(app.staticTexts["pageAsk.card.line"].firstMatch.label, "已暫停")
        XCTAssertFalse(panel.exists)
        Thread.sleep(forTimeInterval: 9)
        XCTAssertTrue(dom("NOT SAVED").exists, "The held tap waits for 繼續")
        app.buttons["pageAsk.paused.resume"].tap()
        XCTAssertTrue(dom("SAVED initial basic").waitForExistence(timeout: 60))
        XCTAssertTrue(app.textFields["pageAsk.field"].waitForExistence(timeout: 30), "Over and folded, the bar is back")
        XCTAssertFalse(banner.exists)
    }

    // MARK: Steps

    private func launch() {
        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-UITestMode",
                               "-UITestNamespace", namespace, "-UITestResetStorage", "-UITestChatWeb",
                               "-UITestEnableAskThisPage", "-WoowSkipOnboarding"]
        app.launchEnvironment = [:]
        app.launch()
    }

    /// The inbox's 快捷功能 → 瀏覽器.
    private func openBrowser() {
        let shortcuts = app.buttons["bot.history.shortcuts"]
        XCTAssertTrue(shortcuts.waitForExistence(timeout: 20))
        shortcuts.tap()
        let browser = app.buttons["bot.tool.browser"]
        XCTAssertTrue(browser.waitForExistence(timeout: 5))
        browser.tap()
    }

    private func openPage() {
        openBrowser()
        loadPage()
    }

    private func loadPage() {
        focusBrowserAddress(in: app).typeText(pageURL + "\n")
        let status = app.staticTexts["browser.status"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "頁面已載入"),
                                                                     object: status)], timeout: 75), .completed)
        XCTAssertTrue(dom("Interaction fixture").waitForExistence(timeout: 10))
        XCTAssertTrue(app.textFields["pageAsk.field"].waitForExistence(timeout: 10), "A page shows the ask bar")
    }

    /// The person half fills in the page's form themselves.
    private func typeIntoPageNote(_ text: String) {
        let field = app.webViews.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        field.typeText(text)
    }

    private func ask(_ words: String) {
        let field = app.textFields["pageAsk.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        field.typeText(words)
        let send = app.buttons["pageAsk.send"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: send)],
                                      timeout: 10), .completed)
        send.tap()
    }

    private func dom(_ label: String) -> XCUIElement {
        app.webViews.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    private func dom(matching predicate: String) -> XCUIElement {
        app.webViews.descendants(matching: .any).matching(NSPredicate(format: predicate)).firstMatch
    }
}

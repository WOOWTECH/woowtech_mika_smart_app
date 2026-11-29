import XCTest

/// 「測試並儲存」 in the Bot app (Android woow.33 ModelSetupViewModel.testAndSave). In UI test
/// mode ModelSetupProbeFixture stands in for the model list and the model: the typed key picks
/// what they answer, so nothing reaches a network and every key is a dummy string. Run with the
/// Bot variant, whose form lists the models before it tries any.
final class ModelSetupProbeUITests: XCTestCase {
    private let namespace = UUID().uuidString

    override func setUpWithError() throws {
        continueAfterFailure = false
        executionTimeAllowance = 300
    }

    /// 先試的 … 沒測試通過: the first model fails on its own account, the next passes and becomes the main model.
    func testALaterModelThatPassesBecomesTheMainModelAndTheNoteSaysSo() {
        let app = launch()
        openModelPage(in: app)
        XCTAssertFalse(app.textFields["settings.model"].exists, "no model name is needed to test")
        XCTAssertEqual(app.buttons["probe.manualModel"].label, "手動填寫模型名")
        enterKey("fixture-probe-fallback", in: app)
        tapTest(in: app)
        agreeToModelConsent(in: app)
        waitLabel(app.staticTexts["settings.notice"], "先試的 fixture-old 沒測試通過：服務商那裡沒有這個模型。主模型用了測試通過的「fixture-new」。")
        waitLabel(app.buttons["models.role.main"], containing: "fixture-new")
        attach("probe-fallback", app)
    }

    /// 服務商已連上，但 … 沒測試通過 and 試了 …: the provider is saved without a main model, and a
    /// model picked for it is tried before it becomes the main one.
    func testWhenNoModelPassesTheProviderIsSavedAndItsModelIsTriedFirst() {
        let app = launch()
        openModelPage(in: app)
        enterKey("fixture-probe-none", in: app)
        tapTest(in: app)
        XCTAssertFalse(app.buttons["consent.agree"].waitForExistence(timeout: 2), "nothing becomes the main model, so no consent yet")
        waitLabel(app.staticTexts["settings.notice"], "服務商已連上，但「fixture-a」沒測試通過：它不會呼叫工具，渥屋助理做事需要會呼叫工具的模型。"
                  + "從列表裡選一個你開通了的模型。\n試了 fixture-a、fixture-b、fixture-c，都沒測試通過。")
        XCTAssertTrue(app.buttons["models.provider.OpenRouter"].exists)
        attach("probe-none", app)
        let pick = app.buttons["setup.pickMain"]
        revealLearningElement(pick, in: app)
        XCTAssertTrue(tapExpecting(pick, app.buttons["picker.model.fixture-b"]))
        app.buttons["picker.model.fixture-b"].tap()
        waitLabel(app.staticTexts["picker.failed.OpenRouter"], "連線失敗：fixture-b 沒有呼叫工具，渥屋助理做事需要會呼叫工具的模型，換一個當主模型。")
        attach("probe-none-pick", app)
    }

    /// 這家沒有列出模型: the field for a name appears, and the typed model passes and is saved.
    func testNothingListedAsksForAModelNameAndTheTypedOneIsSaved() {
        let app = launch()
        openModelPage(in: app)
        enterKey("fixture-probe-plain", in: app)
        tapTest(in: app)
        waitLabel(app.staticTexts["probe.noList"], "這家沒有列出模型。填一個模型名再點「測試並儲存」，用它試呼叫一次，通了才儲存。")
        let model = app.textFields["settings.model"]
        XCTAssertTrue(model.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["setup.test"].isEnabled, "a model name is needed now")
        XCTAssertFalse(app.buttons["probe.manualModel"].exists, "the field is there already")
        attach("probe-no-list", app)
        type("fixture-typed", into: model, in: app)
        tapTest(in: app)
        agreeToModelConsent(in: app)
        waitLabel(app.buttons["models.role.main"], containing: "fixture-typed")
        XCTAssertFalse(app.staticTexts["settings.notice"].exists, "the model tried passed: nothing to tell")
    }

    /// The key refused on the first try saves nothing and says why; 「手動填寫模型名」 shows the field.
    func testARefusedKeySavesNothingAndAModelNameCanBeTyped() {
        let app = launch()
        openModelPage(in: app)
        enterKey("fixture-probe-blocked", in: app)
        tapTest(in: app)
        waitLabel(app.staticTexts["setup.testFailed"], "連線失敗：試著讓 fixture-a 呼叫一個工具沒成功：API Key 無效或沒有權限")
        XCTAssertFalse(app.buttons["models.provider.OpenRouter"].exists, "nothing was saved")
        attach("probe-blocked", app)
        let manual = app.buttons["probe.manualModel"]
        revealLearningElement(manual, in: app)
        manual.tap()
        XCTAssertTrue(app.textFields["settings.model"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["probe.manualNote"].exists)
        waitGone(app.staticTexts["setup.testFailed"], "an edit drops the last result")
        waitLabel(manual, "不填模型名")
        manual.tap()
        waitGone(app.textFields["settings.model"], "不填模型名 hides the field")
    }

    // MARK: Steps

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-UITestMode", "-UITestNamespace", namespace,
                               "-WoowSkipOnboarding", "-UITestResetStorage"]
        app.launch()
        return app
    }

    /// The Bot app opens on its inbox: its gear, 設定, then 模型. With no provider the add form is open.
    private func openModelPage(in app: XCUIApplication) {
        let gear = app.buttons["bot.history.settings"]
        if !gear.waitForExistence(timeout: 30) {
            // The chat is in front: its back button shows the inbox.
            let inbox = app.buttons["chat.menu"]
            XCTAssertTrue(inbox.waitForExistence(timeout: 10))
            inbox.tap()
            XCTAssertTrue(gear.waitForExistence(timeout: 10))
        }
        XCTAssertTrue(tapExpecting(gear, app.buttons["bot.popover.settings"]))
        XCTAssertTrue(tapExpecting(app.buttons["bot.popover.settings"], app.buttons["settings.modelJump"]))
        XCTAssertTrue(tapExpecting(app.buttons["settings.modelJump"], app.buttons["setup.test"], timeout: 15))
        attach("probe-form", app)
    }

    private func enterKey(_ key: String, in app: XCUIApplication) {
        let field = app.secureTextFields["settings.apiKey"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        type(key, into: field, in: app)
    }

    private func type(_ text: String, into field: XCUIElement, in app: XCUIApplication) {
        revealLearningElement(field, in: app)
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        field.typeText(text)
        let done = app.buttons["settings.dismissKeyboard"]
        if done.waitForExistence(timeout: 3) { done.tap() }
    }

    private func tapTest(in app: XCUIApplication) {
        let test = app.buttons["setup.test"]
        revealLearningElement(test, in: app)
        XCTAssertTrue(test.isEnabled)
        test.tap()
    }

    private func waitLabel(_ element: XCUIElement, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", label), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 30), .completed,
                       "\(element.identifier) should read \(label); it reads \(element.exists ? element.label : "nothing")",
                       file: file, line: line)
    }

    private func waitLabel(_ element: XCUIElement, containing text: String, file: StaticString = #filePath, line: UInt = #line) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", text), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 15), .completed,
                       "\(element.identifier) should name \(text); it reads \(element.exists ? element.label : "nothing")",
                       file: file, line: line)
    }

    private func waitGone(_ element: XCUIElement, _ why: String, file: StaticString = #filePath, line: UInt = #line) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 10), .completed, why, file: file, line: line)
    }

    private func attach(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

import XCTest

/// b9 思考強度 and b10 上下文與壓縮 on Settings › 模型, with the DEBUG sign-in fixture
/// (-UITestAccountSignIn): a ChatGPT sign-in becomes the main model; its list names no
/// levels, so the dialog offers the manual ones with Android's note. Nothing reaches a server.
final class ModelRoleOptionsUITests: XCTestCase {
    private let namespace = UUID().uuidString

    override func setUpWithError() throws {
        continueAfterFailure = false
        executionTimeAllowance = 300
    }

    func testTheMainModelsThinkingEffortAndContextAndTheLightModelFollowingIt() {
        let app = launch()
        navigateMikaSection("settings", in: app)
        XCTAssertTrue(app.staticTexts["settings.status"].waitForExistence(timeout: 10))
        openModelSettings(in: app)
        signInWithChatGPT(app)

        let reasoning = app.buttons["roles.reasoning.main"]
        revealLearningElement(reasoning, in: app)
        waitLabel(reasoning, "思考強度 · 預設")
        // 用主模型 follows the main model's level.
        XCTAssertTrue(app.staticTexts["roles.reasoning.inherit.light"].exists)
        XCTAssertEqual(app.staticTexts["roles.reasoning.inherit.light"].label, "思考強度也跟隨主模型。要單獨設定，請為此用途選擇具體模型。")
        XCTAssertTrue(tapExpecting(reasoning, app.buttons["roles.reasoning.option.high"]))
        XCTAssertTrue(app.staticTexts["思考強度 · 主模型"].exists)
        XCTAssertTrue(app.staticTexts["服務商未說明可用檔位。不支援的選擇可能導致任務失敗，遇到這種情況請改回「預設」。"].exists)
        for level in ["default", "none", "minimal", "low", "medium", "high", "xhigh", "max"] {
            XCTAssertTrue(app.buttons["roles.reasoning.option." + level].exists, level)
        }
        XCTAssertTrue(app.buttons["roles.reasoning.option.default"].isSelected)
        attach("reasoning-dialog", app)
        app.buttons["roles.reasoning.option.high"].tap()
        let chosen = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                                               object: app.buttons["roles.reasoning.option.high"])
        XCTAssertEqual(XCTWaiter.wait(for: [chosen], timeout: 10), .completed, "choosing closes the dialog")
        waitLabel(reasoning, "思考強度 · 高")

        let context = app.buttons["roles.context.main"]
        XCTAssertEqual(context.label, "上下文與壓縮")
        XCTAssertTrue(tapExpecting(context, app.textFields["roles.context.window"]))
        // gpt-fixture's list gives no window: Android's 64K.
        waitLabel(app.staticTexts["roles.context.effective"], "生效視窗 64000 · 觸發點 36000 個 token")
        let window = app.textFields["roles.context.window"]
        window.tap()
        window.typeText("32000")
        waitLabel(app.staticTexts["roles.context.effective"], "生效視窗 32000 · 觸發點 18000 個 token")
        waitLabel(app.staticTexts["roles.context.range"], "可填 16000–24000 個 token")
        let trigger = app.textFields["roles.context.trigger"]
        trigger.tap()
        trigger.typeText("1000")
        XCTAssertFalse(app.buttons["roles.context.save"].isEnabled, "a trigger under half the window is not saved")
        attach("context-out-of-range", app)
        app.buttons["roles.context.reset"].tap()
        waitLabel(app.staticTexts["roles.context.effective"], "生效視窗 64000 · 觸發點 36000 個 token")
        window.tap()
        window.typeText("32000")
        trigger.tap()
        trigger.typeText("20000")
        waitLabel(app.staticTexts["roles.context.effective"], "生效視窗 32000 · 觸發點 20000 個 token")
        XCTAssertTrue(app.buttons["roles.context.save"].isEnabled)
        app.buttons["roles.context.save"].tap()
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: window)
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 10), .completed)
        // Saved for this provider's model: the dialog opens with it again.
        XCTAssertTrue(tapExpecting(context, app.textFields["roles.context.window"]))
        XCTAssertEqual(app.textFields["roles.context.window"].value as? String, "32000")
        XCTAssertEqual(app.textFields["roles.context.trigger"].value as? String, "20000")
        app.buttons["roles.context.cancel"].tap()
    }

    // MARK: Helpers

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-UITestMode", "-UITestNamespace", namespace,
                               "-WoowSkipOnboarding", "-UITestResetStorage", "-UITestAccountSignIn"]
        app.launch()
        XCTAssertTrue(app.staticTexts["chat.status"].waitForExistence(timeout: 30))
        return app
    }

    /// As ModelAccountSignInUITests: the fixture approves for the person; the first model
    /// becomes the main one after the consent, then the provider's page opens.
    private func signInWithChatGPT(_ app: XCUIApplication) {
        let row = app.buttons["signin.chatGPT"]
        revealLearningElement(row, in: app)
        XCTAssertTrue(tapExpecting(row, app.buttons["signin.start"]))
        app.buttons["signin.start"].tap()
        let approve = app.buttons["signin.fixture.approve"]
        XCTAssertTrue(approve.waitForExistence(timeout: 10))
        approve.tap()
        agreeToModelConsent(in: app)
        returnFromModelProvider("ChatGPT", in: app)
        let main = app.buttons["models.role.main"]
        revealLearningElement(main, in: app)
        XCTAssertTrue(main.label.contains("gpt-fixture"), main.label)
    }

    private func waitLabel(_ element: XCUIElement, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", label), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 15), .completed,
                       "\(element.identifier): \(element.label)", file: file, line: line)
    }

    private func attach(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

import XCTest

/// b5 on Settings › 模型 in the woowtechbot app (Android woow.33): the presets in Android's order,
/// 自訂's 「介面」 with the official-address hint, a service on the user's own machine starting at its
/// local port, and the provider page naming the interface it was saved with. Launches in zh-Hant with
/// the UI-test fixtures; nothing reaches a network (saving without a test sends nothing).
final class ModelProviderPresetsUITests: XCTestCase {
    private let namespace = "presets-" + UUID().uuidString.lowercased()

    override func setUp() {
        continueAfterFailure = false
    }

    func testPresetsFollowAndroidAndLocalServicesStartAtTheirPort() {
        let app = launch()
        openModelPage(in: app)
        for name in ["OpenRouter", "Requesty", "OpenCode Go", "Anthropic", "Gemini", "OpenAI", "xAI", "Mistral", "Groq",
                     "Ollama", "LM Studio", "custom"] {
            XCTAssertTrue(app.buttons["setup.preset." + name].waitForExistence(timeout: 5), name)
        }
        let anthropic = app.buttons["setup.preset.Anthropic"].frame, xai = app.buttons["setup.preset.xAI"].frame
        XCTAssertTrue(anthropic.minY < xai.minY || (anthropic.minY == xai.minY && anthropic.minX < xai.minX),
                      "Anthropic comes before xAI, as on Android")
        XCTAssertFalse(app.buttons["setup.kind.anthropic"].exists, "「介面」 belongs to 自訂 only")
        reveal(app.buttons["setup.preset.Ollama"], in: app).tap()
        let address = app.textFields["settings.baseURL"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        XCTAssertEqual(address.value as? String, "http://127.0.0.1:11434/v1")
        XCTAssertTrue(app.descendants(matching: .any)["setup.selfHostedNote"].waitForExistence(timeout: 5))
        reveal(app.buttons["setup.preset.LM Studio"], in: app).tap()
        XCTAssertEqual(app.textFields["settings.baseURL"].value as? String, "http://127.0.0.1:1234/v1")
        reveal(app.buttons["setup.preset.Anthropic"], in: app).tap()
        XCTAssertFalse(app.textFields["settings.baseURL"].exists, "a hosted preset's address is fixed")
        attach("presets", app)
    }

    func testCustomInterfaceHintsAndTheSavedInterface() {
        let app = launch()
        openModelPage(in: app)
        reveal(app.buttons["setup.preset.custom"], in: app).tap()
        let compatible = app.buttons["setup.kind.openAICompatible"]
        XCTAssertTrue(compatible.waitForExistence(timeout: 5))
        XCTAssertTrue(compatible.isSelected)
        for kind in ["anthropic", "gemini", "openAIResponses"] { XCTAssertFalse(app.buttons["setup.kind." + kind].isSelected, kind) }
        let address = reveal(app.textFields["settings.baseURL"], in: app)
        address.tap()
        address.typeText("https://api.anthropic.com")
        let hint = app.descendants(matching: .any)["setup.presetHint"]
        XCTAssertTrue(hint.waitForExistence(timeout: 5))
        XCTAssertTrue(hint.label.contains("介面型別也對不上"), hint.label)
        reveal(app.buttons["setup.kind.anthropic"], in: app).tap()
        XCTAssertTrue(app.buttons["setup.kind.anthropic"].isSelected)
        XCTAssertFalse(app.descendants(matching: .any)["setup.presetHint"].label.contains("介面型別也對不上"))
        let key = reveal(app.secureTextFields["settings.apiKey"], in: app)
        key.tap()
        key.typeText("fixture-only-not-a-real-key")
        attach("custom-anthropic", app)
        let done = app.buttons["settings.dismissKeyboard"]
        if done.waitForExistence(timeout: 2) { done.tap() }
        reveal(app.buttons["settings.save"], in: app).tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        alert.buttons["仍然儲存"].tap()
        let provider = app.buttons["models.provider.Anthropic"]
        XCTAssertTrue(provider.waitForExistence(timeout: 10))
        reveal(provider, in: app).tap()
        let kind = app.descendants(matching: .any)["provider.kind"]
        XCTAssertTrue(kind.waitForExistence(timeout: 10))
        XCTAssertTrue(kind.label.contains("Anthropic"), kind.label)
        attach("provider-anthropic", app)
    }

    // MARK: Helpers

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-UITestMode", "-UITestNamespace", namespace,
                               "-WoowSkipOnboarding", "-UITestResetStorage"]
        app.launch()
        return app
    }

    /// The woowtechbot app's way in: the history's gear, 設定, then 模型 (no provider yet, so its add form is open).
    private func openModelPage(in app: XCUIApplication) {
        let gear = app.buttons["bot.history.settings"]
        XCTAssertTrue(gear.waitForExistence(timeout: 30))
        gear.tap()
        let settings = app.buttons["bot.popover.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        let models = app.buttons["settings.modelJump"]
        XCTAssertTrue(models.waitForExistence(timeout: 10))
        models.tap()
        XCTAssertTrue(app.buttons["models.role.main"].waitForExistence(timeout: 10))
        attach("model-page", app)
    }

    /// Scrolls the page until the element can be tapped: down the page first, then back up.
    @discardableResult
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) -> XCUIElement {
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        for _ in 0..<4 where !element.isHittable { app.scrollViews.firstMatch.swipeUp() }
        for _ in 0..<8 where !element.isHittable { app.scrollViews.firstMatch.swipeDown() }
        XCTAssertTrue(element.isHittable)
        return element
    }

    private func attach(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

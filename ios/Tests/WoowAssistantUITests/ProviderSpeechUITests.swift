import XCTest

/// 語音轉文字 with a provider's speech model (b12), in the Bot app. Simulator-only
/// Debug fixture (-UITestProviderSpeech): one provider, Speech Fixture, with an
/// in-process transport and microphone; no network, no recording, no real key.
final class ProviderSpeechUITests: XCTestCase {
    private let app = XCUIApplication()
    private let provider = "Speech Fixture"
    override func setUpWithError() throws {
        continueAfterFailure = false
        executionTimeAllowance = 300
        #if !targetEnvironment(simulator)
        throw XCTSkip("The provider speech fixture runs only on a simulator.")
        #endif
    }
    override func tearDownWithError() throws { app.terminate() }

    func testProviderModelIsTriedThenTranscribesIntoTheDraftAndSurvivesARestart() throws {
        try launch()
        try openSpeechPage()
        XCTAssertTrue(app.staticTexts["settings.voice.hint"].label.contains("服務商模型"))
        XCTAssertTrue(app.staticTexts["speech.group." + provider].exists)
        XCTAssertTrue(app.buttons[row("whisper-fixture")].exists, "a speech model is listed")
        XCTAssertTrue(app.buttons[row("whisper-fixture")].label.contains("語音"), "tagged 語音")
        XCTAssertFalse(app.buttons[row("gpt-fixture")].exists, "a chat model is not")
        XCTAssertTrue(app.staticTexts["speech.footer"].exists)

        // A model that cannot transcribe: the recordings' consent first, then the reason; nothing changes.
        tap(row("broken-asr"))
        XCTAssertTrue(app.descendants(matching: .any)["consent.item.recording"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["consent.item.chat"].exists, "only the recordings go to it")
        XCTAssertFalse(app.descendants(matching: .any)["consent.webTasks"].exists)
        agreeToModelConsent(in: app)
        let failed = app.staticTexts["speech.failed." + provider]
        XCTAssertTrue(failed.waitForExistence(timeout: 30))
        XCTAssertTrue(failed.label.hasPrefix("這個模型沒能轉寫："), failed.label)
        XCTAssertTrue(app.buttons["settings.voice.system"].isSelected, "a failed trial keeps the old choice")

        // A typed name that passes its trial is chosen and gets a row of its own.
        let field = app.textFields["speech.manual." + provider]
        revealLearningElement(field, in: app)
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
        field.typeText("whisper-typed")
        XCTAssertEqual(field.value as? String, "whisper-typed")
        tap("speech.use." + provider)
        agreeToModelConsent(in: app)
        waitSelected(row("whisper-typed"))
        XCTAssertFalse(failed.exists, "a new pick forgets the last reason")
        // Another model of the chosen provider asks nothing again.
        tap(row("whisper-fixture"))
        XCTAssertFalse(app.buttons["consent.agree"].waitForExistence(timeout: 2))
        waitSelected(row("whisper-fixture"))
        XCTAssertFalse(app.buttons["settings.voice.system"].isSelected)

        app.navigationBars["語音轉文字"].buttons.firstMatch.tap()
        let speechRow = app.buttons["settings.voice.open"]
        XCTAssertTrue(speechRow.waitForExistence(timeout: 10))
        XCTAssertTrue(speechRow.label.contains("whisper-fixture") && speechRow.label.contains(provider), speechRow.label)
        returnToChat()
        holdToTalk()
        waitValue(chatDraftControl(in: app), "語音測試")

        // After a restart the choice records at once, without another trial or consent.
        clearDraft()
        app.terminate()
        app.launchArguments.removeAll { $0 == "-UITestResetStorage" }
        app.launch()
        enterChat(in: app)
        holdToTalk()
        waitValue(chatDraftControl(in: app), "語音測試")
    }

    func testSelectedProviderTranscribesAndSurvivesRestart() throws {
        try launch()
        try openSpeechPage()
        tap(row("whisper-fixture"))
        agreeToModelConsent(in: app)
        waitSelected(row("whisper-fixture"))
        app.navigationBars["語音轉文字"].buttons.firstMatch.tap()
        returnToChat()
        holdToTalk()
        waitValue(chatDraftControl(in: app), "語音測試")

        clearDraft()
        app.terminate()
        app.launchArguments.removeAll { $0 == "-UITestResetStorage" }
        app.launch()
        enterChat(in: app)
        holdToTalk()
        waitValue(chatDraftControl(in: app), "語音測試")
    }

    func testDeletingTheProviderLeavesSpeechToTextUnset() throws {
        try launch()
        try openSpeechPage()
        tap(row("whisper-fixture"))
        agreeToModelConsent(in: app)
        waitSelected(row("whisper-fixture"))
        app.navigationBars["語音轉文字"].buttons.firstMatch.tap()
        // The Bot app confirms in its own dialog, not a system alert.
        openModelProvider(provider, in: app)
        let delete = app.buttons["provider.delete"]
        revealLearningElement(delete, in: app)
        delete.tap()
        tap("provider.delete.confirm")
        XCTAssertTrue(app.navigationBars["模型"].waitForExistence(timeout: 10))
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                                             object: app.buttons["models.provider." + provider])
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 10), .completed)
        let speechRow = app.buttons["settings.voice.open"]
        revealLearningElement(speechRow, in: app)
        XCTAssertTrue(speechRow.label.contains("未設定"), speechRow.label)
        returnToChat()
        holdToTalk()
        let status = app.staticTexts["chat.voice.status"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        XCTAssertTrue(status.label.hasPrefix("目前無法使用語音輸入"), status.label)
    }

    private func row(_ model: String) -> String { "speech.model." + provider + "." + model }

    private func launch() throws {
        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW",
                               "-UITestMode", "-UITestNamespace", UUID().uuidString,
                               "-UITestResetStorage", "-UITestProviderSpeech", "-WoowSkipOnboarding"]
        app.launchEnvironment = [:]
        app.launch()
        enterChat(in: app)
        XCTAssertTrue(app.buttons["chat.menu"].waitForExistence(timeout: 15))
        guard app.buttons["bot.chat.menu"].waitForExistence(timeout: 5) else {
            throw XCTSkip("The provider groups are part of the Bot app's interface.")
        }
    }

    /// The inbox, ⚙, 設定, 模型, then 語音轉文字.
    private func openSpeechPage() throws {
        tap("chat.menu")
        tap("bot.history.settings")
        tap("bot.popover.settings")
        openModelSettings(in: app)
        let open = app.buttons["settings.voice.open"]
        revealLearningElement(open, in: app)
        open.tap()
        XCTAssertTrue(app.navigationBars["語音轉文字"].waitForExistence(timeout: 10))
        guard app.staticTexts["speech.footer"].waitForExistence(timeout: 5) else {
            throw XCTSkip("Provider speech is off in this edition.")
        }
    }

    /// Back to 設定, to the inbox, and to the chat.
    private func returnToChat() {
        returnFromModelSettings(in: app)
        tap("section.back")
        tap("bot.history.back")
        XCTAssertTrue(app.buttons["chat.menu"].waitForExistence(timeout: 10))
    }

    private func holdToTalk() {
        let mic = app.buttons["chat.voice"].firstMatch
        XCTAssertTrue(mic.waitForExistence(timeout: 15) && mic.isHittable && mic.isEnabled)
        mic.press(forDuration: 1.2)
    }

    private func clearDraft() {
        let field = chatDraftControl(in: app)
        XCTAssertTrue(field.waitForExistence(timeout: 10) && field.isHittable)
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 12))
        tap("chat.dismissKeyboard")
    }

    private func tap(_ identifier: String) {
        let button = app.buttons[identifier].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), identifier)
        if !button.isHittable { revealLearningElement(button, in: app) }
        XCTAssertTrue(button.isHittable, identifier)
        button.tap()
    }

    private func waitSelected(_ identifier: String) {
        let button = app.buttons[identifier].firstMatch
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: button)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 30), .completed, identifier)
    }

    private func waitValue(_ element: XCUIElement, _ value: String) {
        let predicate = NSPredicate(format: "value == %@", value)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: 40), .completed)
    }
}

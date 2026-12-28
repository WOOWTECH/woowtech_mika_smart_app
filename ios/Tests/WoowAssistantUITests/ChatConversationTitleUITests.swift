import XCTest

/// b2 自動對話標題 in the Bot app (Android ConversationTitler, woow.33). The UI model fixture titles a chat whose
/// first message has [fixture:title] 「測試標題」。, which the cleanup unwraps; any other chat gets no title and keeps
/// its first message, as when the model fails.
final class ChatConversationTitleUITests: XCTestCase {
    private let app = XCUIApplication()
    private let namespace = UUID().uuidString

    override func setUpWithError() throws { continueAfterFailure = false; executionTimeAllowance = 240 }
    override func tearDownWithError() throws { app.terminate() }

    func testTheFirstReplyNamesTheChatInTheCapsuleAndTheInbox() {
        launch()
        send("[fixture:title] nearby noodles")
        expect(app.buttons["bot.chat.identity"].firstMatch, labelContains: "測試標題")
        openInbox(in: app)
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                   "bot.chat.", "測試標題")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
    }

    func testAChatWithoutATitleKeepsItsFirstMessage() {
        launch()
        send("Weather today")
        let identity = app.buttons["bot.chat.identity"].firstMatch
        expect(identity, labelContains: "Weather today")
        // The title request has answered by now (the fixture answers at once) and wrote nothing.
        Thread.sleep(forTimeInterval: 2)
        XCTAssertTrue(identity.label.contains("Weather today"))
        XCTAssertFalse(identity.label.contains("測試標題"))
    }

    private func launch() {
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-WoowSkipOnboarding",
                               "-UITestMode", "-UITestNamespace", namespace, "-UITestTranscriptFixture", "-UITestResetStorage"]
        app.launchEnvironment = [:]
        app.launch()
        // Like Android, the Bot app opens on its inbox; 返回對話 shows the chat.
        let back = app.buttons["bot.history.back"].firstMatch
        if back.waitForExistence(timeout: 20) { back.tap() }
        XCTAssertTrue(chatDraftControl(in: app).waitForExistence(timeout: 20))
    }

    private func send(_ text: String) {
        let draft = chatDraftControl(in: app)
        ready(draft)
        // ea9's iPad recording shows XCTest's implicit hit point at the
        // field's leading/top edge (5 pt inset), without keyboard focus.
        // Tap the visible field's centre once; still require the real keyboard
        // and exact draft before sending. Do not retry or inject focus.
        XCTAssertFalse(draft.frame.isEmpty)
        XCTAssertTrue(app.frame.contains(draft.frame))
        draft.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        let introduction = app.buttons["Continue"].firstMatch
        if introduction.waitForExistence(timeout: 2) { introduction.tap() }
        draft.typeText(text)
        // typeText can return while the focused field's AX value is still a prefix (CI 52249184489 read "We" for
        // "Weather today" right after one synthesized event; runs 47479871783/47487086199 saw the same in
        // WoowAssistantUITests.enterChatDraft). Wait for the exact text, never retype or accept a prefix.
        let typed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", text), object: draft)
        _ = XCTWaiter.wait(for: [typed], timeout: 10)
        XCTAssertEqual(draft.value as? String, text)
        tap("chat.send")
        expect(app.staticTexts["chat.message.1.assistant"].firstMatch, labelContains: "測試回覆：" + text)
    }

    private func tap(_ id: String) {
        let button = app.buttons[id].firstMatch
        ready(button); button.tap()
    }

    private func ready(_ element: XCUIElement) {
        let hittable = NSPredicate(format: "hittable == true")
        if !hittable.evaluate(with: element) {
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: hittable, object: element)], timeout: 10), .completed)
        }
        XCTAssertTrue(element.exists)
    }

    private func expect(_ element: XCUIElement, labelContains text: String) {
        let predicate = NSPredicate(format: "exists == true AND label CONTAINS %@", text)
        if !predicate.evaluate(with: element) {
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: 15),
                           .completed, "\(element) should show \(text)")
        }
    }
}

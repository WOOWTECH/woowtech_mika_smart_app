import XCTest

/// b1 回覆中也能打字 in the Bot app (queue version, owner 11/29): while a reply runs the composer takes words,
/// 停止 and 傳送 both show, and what is sent waits under the reply (將作為下一件事) until it ends, then goes as the next
/// message; 收回訊息 takes it back and 停止 cancels it (已取消). [fixture:wait] answers after 60 s.
final class ChatFollowUpUITests: XCTestCase {
    private let app = XCUIApplication()
    private let namespace = UUID().uuidString

    override func setUpWithError() throws { continueAfterFailure = false; executionTimeAllowance = 240 }
    override func tearDownWithError() throws { app.terminate() }

    func testWordsSentDuringAReplyGoWhenItEnds() {
        launch()
        send("[fixture:wait]")
        let draft = chatDraftControl(in: app)
        type("Tomorrow too", into: draft)
        XCTAssertTrue(app.buttons["chat.cancel"].firstMatch.exists, "停止 stays while a reply runs")
        tap("chat.send")
        expect(app.descendants(matching: .any)["chat.followUp.0"].firstMatch, labelContains: "Tomorrow too")
        expect(app.staticTexts["chat.followUp.0.status"].firstMatch, labelContains: "將作為下一件事")
        // The composer is empty again (an empty field reads its hint).
        XCTAssertNotEqual(draft.value as? String, "Tomorrow too")
        // Leave time for CI to type and inspect the queue before the first reply completes.
        expect(app.staticTexts["chat.message.1.assistant"].firstMatch, labelContains: "測試回覆：[fixture:wait]", timeout: 90)
        expect(app.staticTexts["chat.message.2.user"].firstMatch, labelContains: "Tomorrow too", timeout: 30)
        expect(app.staticTexts["chat.message.3.assistant"].firstMatch, labelContains: "測試回覆：Tomorrow too", timeout: 30)
        XCTAssertFalse(app.descendants(matching: .any)["chat.followUp.0"].firstMatch.exists)
    }

    func testWithdrawnWordsDoNotGoAndStopCancelsTheRest() {
        launch()
        // Keep the reply running while UI automation opens the context menu and types twice.
        send("[fixture:wait]")
        let draft = chatDraftControl(in: app)
        type("First idea", into: draft)
        tap("chat.send")
        let bubble = app.descendants(matching: .any)["chat.followUp.0"].firstMatch
        expect(bubble, labelContains: "First idea")
        bubble.press(forDuration: 1)
        tap("chat.followUpMenu.withdraw")
        XCTAssertTrue(bubble.waitForNonExistence(timeout: 5))

        type("Second idea", into: draft)
        tap("chat.send")
        expect(app.staticTexts["chat.followUp.0.status"].firstMatch, labelContains: "將作為下一件事")
        tap("chat.cancel")
        expect(app.staticTexts["chat.followUp.0.status"].firstMatch, labelContains: "已取消")
        // Nothing more is sent after the stop.
        Thread.sleep(forTimeInterval: 10)
        XCTAssertFalse(app.staticTexts["chat.message.2.user"].firstMatch.exists)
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
        type(text, into: chatDraftControl(in: app))
        tap("chat.send")
        XCTAssertTrue(app.buttons["chat.cancel"].firstMatch.waitForExistence(timeout: 10))
    }

    private func type(_ text: String, into field: XCUIElement) {
        ready(field); field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        let introduction = app.buttons["Continue"].firstMatch
        if introduction.waitForExistence(timeout: 2) { introduction.tap() }
        field.typeText(text)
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

    private func expect(_ element: XCUIElement, labelContains text: String, timeout: TimeInterval = 15) {
        let predicate = NSPredicate(format: "exists == true AND label CONTAINS %@", text)
        if !predicate.evaluate(with: element) {
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: timeout),
                           .completed, "\(element) should show \(text)")
        }
    }
}

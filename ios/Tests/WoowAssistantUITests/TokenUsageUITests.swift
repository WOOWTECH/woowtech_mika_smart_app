import Foundation
import XCTest

/// b7 and b8 in the woowtechbot UI (Android woow.33): the turn's line and the chat's total from a synthetic reply that
/// reports usage ([fixture:usage]), and the Token usage page over a synthetic ledger (-UITestUsageFixture). Fixtures
/// only, in a UUID namespace; no provider is contacted.
final class TokenUsageUITests: XCTestCase {
    private let app = XCUIApplication()
    private let namespace = UUID().uuidString

    override func setUpWithError() throws {
        continueAfterFailure = false
        executionTimeAllowance = 300
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDownWithError() throws {
        if (testRun?.failureCount ?? 0) > 0, app.state == .runningForeground {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "token-usage-failure"; shot.lifetime = .keepAlways; add(shot)
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = "token-usage-failure-hierarchy"; tree.lifetime = .keepAlways; add(tree)
        }
        app.terminate()
    }

    func testATurnShowsItsTimeAndTokensAndTheHeaderTheChatTotal() {
        launch()
        send("[fixture:usage]")
        expect(NSPredicate(format: "exists == true AND label == %@", "測試回覆：[fixture:usage]"), on: element("chat.message.1.assistant"), seconds: 20)
        let line = element("usage.turn.1")
        expect(NSPredicate(format: "exists == true AND label CONTAINS %@ AND label CONTAINS %@", " 秒 · ", "1.23 萬 Token"), on: line)
        XCTAssertFalse(element("usage.turn.0").exists, "the question has no line")
        expect(NSPredicate(format: "exists == true AND label == %@", "本對話共 1.23 萬 Token"), on: element("usage.chat.subtitle"))
    }

    func testTheUsagePageShowsTheLedgerByRangeProviderAndModel() {
        launch(usage: true)
        tap("bot.chat.identity")
        tap("bot.panel.model")
        let entry = app.buttons["usage.entry"].firstMatch
        reveal(entry); entry.tap()

        // 7 days by default: both providers, one call without usage.
        expectLabel("usage.total", "6.58 萬")
        expect(NSPredicate(format: "label CONTAINS %@", "8000"), on: element("usage.total.cached"))
        expect(NSPredicate(format: "label CONTAINS %@", "4 次"), on: element("usage.total.calls"))
        expectLabel("usage.missing", "有 1 次呼叫服務商沒報用量，沒算進去。")
        XCTAssertTrue(element("usage.chart").exists)
        expect(NSPredicate(format: "exists == true AND label CONTAINS %@", "Old provider（已刪除）"),
               on: element("usage.rank.provider.uitest-deleted"))
        XCTAssertEqual(modelRows.count, 2)

        // The last 24 hours hold the recent reply only.
        tap("usage.range.day")
        expectLabel("usage.total", "1.23 萬")
        expectLabel("usage.rangeText", "過去 24 小時")
        XCTAssertFalse(element("usage.missing").exists)

        // 自訂 opens the dates; 檢視 shows them (the last 7 days by default) and 改日期 opens them again.
        tap("usage.range.custom")
        tap("usage.dates.view")
        ready(app.buttons["usage.changeDates"].firstMatch)
        expectLabel("usage.total", "6.58 萬")

        // Picking the deleted provider narrows the model list; the total stays everything.
        let deleted = element("usage.rank.provider.uitest-deleted")
        reveal(deleted); deleted.tap()
        expect(NSPredicate(format: "count == 1"), on: modelRows)
        XCTAssertTrue(element("usage.rank.model.uitest-deleted.old-model").exists)
        expectLabel("usage.total", "6.58 萬")
        let all = app.buttons["usage.chip.all"].firstMatch
        reveal(all); all.tap()
        expect(NSPredicate(format: "count == 2"), on: modelRows)
    }

    // MARK: Helpers

    private func launch(usage: Bool = false) {
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-WoowSkipOnboarding",
                               "-UITestMode", "-UITestNamespace", namespace, "-UITestTranscriptFixture", "-UITestResetStorage"]
        if usage { app.launchArguments.append("-UITestUsageFixture") }
        app.launchEnvironment = [:]
        app.launch()
        // The woowtechbot app opens on its inbox; 返回對話 shows the chat.
        let back = app.buttons["bot.history.back"].firstMatch
        if back.waitForExistence(timeout: 10) { back.tap() }
        ready(chatDraftControl(in: app))
    }

    private func send(_ text: String) {
        let draft = chatDraftControl(in: app)
        ready(draft); draft.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        let introduction = app.buttons["Continue"].firstMatch
        if introduction.exists { introduction.tap() }
        func latin() -> Bool {
            app.keyboards.firstMatch.keys.matching(NSPredicate(format: "label IN %@", ["q", "Q"])).firstMatch.exists
        }
        if !latin() {
            let globe = app.buttons.matching(NSPredicate(format: "label IN %@", ["Next keyboard", "下一個鍵盤"])).firstMatch
            ready(globe); globe.press(forDuration: 1)
            let english = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "English (US)")).firstMatch
            ready(english); english.tap()
            expect(NSPredicate { _, _ in latin() }, on: app.keyboards.firstMatch)
        }
        draft.typeText(text)
        XCTAssertEqual(draft.value as? String, text)
        tap("chat.send")
    }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    private var modelRows: XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "usage.rank.model."))
    }
    /// Scrolls the page up until the element can be tapped.
    private func reveal(_ target: XCUIElement) {
        for _ in 0..<6 where !(target.exists && target.isHittable) { app.swipeUp() }
        ready(target)
    }
    private func tap(_ id: String) { let target = element(id); ready(target); target.tap() }
    private func ready(_ target: XCUIElement) {
        expect(NSPredicate(format: "exists == true AND hittable == true"), on: target)
    }
    private func expectLabel(_ id: String, _ text: String) {
        expect(NSPredicate(format: "exists == true AND label == %@", text), on: element(id), seconds: 15)
    }
    private func expect(_ predicate: NSPredicate, on target: Any, seconds: TimeInterval = 10,
                        file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: target)], timeout: seconds),
                       .completed, file: file, line: line)
    }
}

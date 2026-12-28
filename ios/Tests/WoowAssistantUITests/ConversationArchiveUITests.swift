import CoreGraphics
import XCTest

/// Native interaction with the real encrypted archive. Only model replies use
/// the existing isolated UI fixture; no archive rows are seeded by the test.
final class ConversationArchiveUITests: XCTestCase {
    private let app = XCUIApplication()
    private let namespace = UUID().uuidString

    override func setUpWithError() throws { continueAfterFailure = false; executionTimeAllowance = 240 }
    override func tearDownWithError() throws { app.terminate() }

    func testTwoCompletedConversationsSurviveRelaunchAndOpenExplicitly() {
        launch(); configure()
        send("Archive first"); tapNewConversation(in: app)
        send("Archive second")
        // The woowtechbot app reopens on the inbox, which lists every saved chat (there is no history sheet).
        launch(reset: false, stayOnInbox: true)
        XCTAssertTrue(revealRecentRow("Archive second").exists)
        let first = revealRecentRow("Archive first")
        ready(first); first.tap()
        assertLabel(app.staticTexts["chat.message.0.user"].firstMatch, "Archive first")
        assertLabel(app.staticTexts["chat.message.1.assistant"].firstMatch, "測試回覆：Archive first")
        XCTAssertFalse(app.buttons["chat.cancel"].firstMatch.exists)
        XCTAssertFalse(app.staticTexts["chat.profileReceipt"].firstMatch.exists)
        XCTAssertFalse(app.staticTexts["chat.memoryReceipt"].firstMatch.exists)
    }

    func testDrawerRecentRowsComeFromSavedArchiveAndOpenWithoutRestartingWork() {
        launch(); configure()
        send("Recent first"); tapNewConversation(in: app)
        send("Recent second")
        openInbox(in: app)
        // The open chat's row is the picked one (woowtechbot's raised row).
        let current = revealRecentRow("Recent second")
        XCTAssertTrue(current.isSelected)
        ready(current); current.tap()
        assertLabel(app.staticTexts["chat.message.0.user"].firstMatch, "Recent second")
        XCTAssertFalse(app.buttons["bot.history.back"].exists, "Picking a row closes the inbox")

        launch(reset: false, stayOnInbox: true)
        let saved = revealRecentRow("Recent first")
        ready(saved); saved.tap()
        assertLabel(app.staticTexts["chat.message.0.user"].firstMatch, "Recent first")
        assertLabel(app.staticTexts["chat.message.1.assistant"].firstMatch, "測試回覆：Recent first")
        XCTAssertFalse(app.buttons["chat.cancel"].firstMatch.exists)
        XCTAssertFalse(app.staticTexts["chat.profileReceipt"].firstMatch.exists)
        XCTAssertFalse(app.staticTexts["chat.memoryReceipt"].firstMatch.exists)
    }

    func testDrawerFillsTheScreenHeightWithItsTitleBelowTheStatusBar() throws {
        launch()
        try XCTSkipIf(inboxStaysBesideChat(in: app), "A wide window keeps the inbox beside the chat")
        let menu = app.buttons["chat.menu"].firstMatch
        ready(menu)
        let menuTop = menu.frame.minY
        openInbox(in: app)
        // Like Android's history page the inbox covers the whole window, so no part of the chat composer stays reachable.
        let settings = inboxShownMarker(in: app)
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        let draft = chatDraftControl(in: app)
        XCTAssertFalse(draft.exists && draft.isHittable, "The chat composer shows through the inbox")
        // Its round buttons stay out of the status bar: no higher than the chat's own 收件匣 button, which is below the clock.
        XCTAssertGreaterThanOrEqual(settings.frame.minY, menuTop - 8, "Settings \(settings.frame), menu top \(menuTop)")
        let window = app.windows.firstMatch.frame
        let shortcuts = app.buttons["bot.history.shortcuts"].firstMatch
        XCTAssertTrue(shortcuts.exists)
        XCTAssertGreaterThan(shortcuts.frame.minY, window.midY, "The shortcuts and search stay at the bottom")
    }

    func testDrawerRenameSurvivesRelaunchWithoutChangingSavedTurns() {
        launch(); configure(); send("A")
        openInbox(in: app)
        // woowtechbot's row "…" › 名稱與圖示 opens the name and icon page.
        openRowMenu(revealRecentRow("A")); tap("bot.row.edit")
        let field = app.textFields["bot.edit.name"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "A")
        tap("bot.edit.nameButton")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        field.typeText("B")
        XCTAssertEqual(field.value as? String, "AB")
        tap("bot.edit.save")
        assertGone(field)
        let renamed = revealRecentRow("AB")
        ready(renamed); renamed.tap()
        assertLabel(app.staticTexts["chat.message.0.user"].firstMatch, "A")
        assertLabel(app.staticTexts["chat.message.1.assistant"].firstMatch, "測試回覆：A")
        launch(reset: false, stayOnInbox: true)
        XCTAssertTrue(revealRecentRow("AB").exists)
        XCTAssertFalse(recentRow("A").exists)
    }

    func testDrawerRenameCancellationKeepsOriginalArchive() {
        launch(); configure(); send("A")
        openInbox(in: app)
        openRowMenu(revealRecentRow("A")); tap("bot.row.edit")
        let field = app.textFields["bot.edit.name"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "A")
        tap("bot.edit.nameButton")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        field.typeText("B")
        XCTAssertEqual(field.value as? String, "AB")
        tap("bot.edit.cancel")
        assertGone(field)
        XCTAssertTrue(revealRecentRow("A").exists)
        XCTAssertFalse(recentRow("AB").exists)
        launch(reset: false, stayOnInbox: true)
        XCTAssertTrue(revealRecentRow("A").exists)
        XCTAssertFalse(recentRow("AB").exists)
    }

    func testDrawerPinAndUnpinSurviveRelaunchWithoutChangingSavedTurns() {
        executionTimeAllowance = 300
        launch(); configure(); send("Older")
        tapNewConversation(in: app); send("Newer")
        openInbox(in: app)
        let older = revealRecentRow("Older")
        let olderIdentifier = older.identifier
        let rowPrefix = "bot.chat."
        XCTAssertTrue(olderIdentifier.hasPrefix(rowPrefix))
        XCTAssertNotNil(UUID(uuidString: String(olderIdentifier.dropFirst(rowPrefix.count))))
        // woowtechbot's row "…" › 置頂: a pinned chat comes first, with the pin before its name.
        openRowMenu(older)
        let pin = app.buttons["bot.row.pin"].firstMatch
        ready(pin); XCTAssertEqual(pin.label, "置頂"); pin.tap()
        assertPinned("Older", identifier: olderIdentifier, pinned: true)
        XCTAssertTrue(revealRecentRow("Newer").isSelected)
        openRowMenu(revealRecentRow("Older"))
        let liveUnpin = app.buttons["bot.row.pin"].firstMatch
        ready(liveUnpin); XCTAssertEqual(liveUnpin.label, "取消置頂")
        closeRowMenu(olderIdentifier)

        launch(reset: false, stayOnInbox: true)
        let pinned = assertPinned("Older", identifier: olderIdentifier, pinned: true)
        openRowMenu(pinned)
        let unpin = app.buttons["bot.row.pin"].firstMatch
        ready(unpin); XCTAssertEqual(unpin.label, "取消置頂"); unpin.tap()
        assertPinned("Older", identifier: olderIdentifier, pinned: false)
        let olderRow = revealRecentRow("Older")
        ready(olderRow); olderRow.tap()
        assertLabel(app.staticTexts["chat.message.0.user"].firstMatch, "Older")
        assertLabel(app.staticTexts["chat.message.1.assistant"].firstMatch, "測試回覆：Older")
        launch(reset: false, stayOnInbox: true)
        assertPinned("Older", identifier: olderIdentifier, pinned: false)
        XCTAssertTrue(recentRow("Newer").exists)
    }

    func testDrawerPinMenuCancellationKeepsOriginalHistory() {
        launch(); configure(); send("Cancel pin")
        openInbox(in: app)
        let original = revealRecentRow("Cancel pin")
        let identifier = original.identifier
        openRowMenu(original)
        ready(app.buttons["bot.row.pin"].firstMatch); ready(app.buttons["bot.row.edit"].firstMatch)
        closeRowMenu(identifier)
        launch(reset: false, stayOnInbox: true)
        assertPinned("Cancel pin", identifier: identifier, pinned: false)
        let saved = revealRecentRow("Cancel pin")
        ready(saved); saved.tap()
        assertLabel(app.staticTexts["chat.message.0.user"].firstMatch, "Cancel pin")
        assertLabel(app.staticTexts["chat.message.1.assistant"].firstMatch, "測試回覆：Cancel pin")
    }

    /// Like Android, a typed draft stays with its own chat: switching away and back, or to a new chat and back, keeps it.
    func testDrawerRecentSwitchKeepsDraft() {
        launch(); configure(); send("Recent guarded")
        compose("Keep this unsent draft")
        openInbox(in: app)
        let current = revealRecentRow("Recent guarded")
        ready(current); XCTAssertTrue(current.isSelected)
        current.tap()
        XCTAssertEqual(app.descendants(matching: .any)["chat.draft"].firstMatch.value as? String, "Keep this unsent draft")
        assertLabel(app.staticTexts["chat.message.0.user"].firstMatch, "Recent guarded")

        tapNewConversation(in: app)
        XCTAssertNotEqual(chatDraftControl(in: app).value as? String, "Keep this unsent draft", "A new chat starts empty")
        openInbox(in: app)
        let saved = revealRecentRow("Recent guarded")
        XCTAssertTrue(saved.isEnabled, "A waiting draft does not block switching")
        saved.tap()
        XCTAssertEqual(app.descendants(matching: .any)["chat.draft"].firstMatch.value as? String, "Keep this unsent draft")
        assertLabel(app.staticTexts["chat.message.0.user"].firstMatch, "Recent guarded")
    }

    /// Both 新對話 controls (the chat's "…" and the inbox's ＋) open an empty chat without asking; the typed text waits with
    /// its own chat, listed in the inbox as a draft (Android parks it).
    func testNewConversationKeepsOrdinaryTextDraftFromBothControls() {
        launch(); configure(); compose("Keep ordinary unsent text")
        tapNewConversation(in: app)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        XCTAssertNotEqual(chatDraftControl(in: app).value as? String, "Keep ordinary unsent text")
        openInbox(in: app); tap("bot.history.new"); tap("bot.popover.new")
        XCTAssertFalse(app.alerts.firstMatch.exists)
        XCTAssertTrue(chatShownMarker(in: app).waitForExistence(timeout: 10))
        XCTAssertNotEqual(chatDraftControl(in: app).value as? String, "Keep ordinary unsent text")
        XCTAssertFalse(app.staticTexts["chat.message.0.user"].firstMatch.exists)
        openInbox(in: app)
        let waiting = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@",
                                                       "bot.draft.", "Keep ordinary unsent text")).firstMatch
        ready(waiting); waiting.tap()
        XCTAssertEqual(app.descendants(matching: .any)["chat.draft"].firstMatch.value as? String,
                       "Keep ordinary unsent text")
    }

    /// Like the Play build a stop saves the question with 已停止。, so there is no
    /// unfinished fragment left to confirm before a new conversation.
    func testStoppedReplyIsSavedAndNewConversationNeedsNoConfirmation() {
        launch(streaming: true); configure(); disableMemory(); compose("[fixture:stream-cancel]"); tap("chat.send")
        assertLabel(app.staticTexts["chat.partialReply"].firstMatch, "串流測試：第一段")
        tap("chat.cancel")
        assertLabel(turn("chat.message.1.assistant"), "已停止。")
        XCTAssertFalse(app.staticTexts["chat.partialReply"].firstMatch.exists)

        tapNewConversation(in: app)
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 2))
        XCTAssertFalse(turn("chat.message.0.user").exists)
        openInbox(in: app)
        let saved = revealRecentRow("[fixture:stream-cancel]")
        ready(saved); saved.tap()
        assertLabel(turn("chat.message.0.user"), "[fixture:stream-cancel]")
        assertLabel(turn("chat.message.1.assistant"), "已停止。")
    }

    /// Like the Play build a conversation is not tied to its model: the model
    /// change keeps it open, and it continues from the inbox on the new model.
    func testChangedModelStillContinuesFromTheDrawer() {
        launch(); configure(); send("Archive original")
        navigate("settings")
        openModelSettings(in: app)
        // Another main model of the same provider, typed in the main-model picker. Since 11/30 (cee97e975) a typed
        // main model is probed first and must call the tool; ModelSetupProbeFixture passes only ui-test-model and
        // fixture-typed, so "different" stayed in the picker as 連線失敗 (CI 52249184489).
        chooseTypedMainModel("ui-test-model", provider: "model.invalid", in: app)
        XCTAssertFalse(app.staticTexts["settings.error"].firstMatch.exists)
        returnFromModelSettings(in: app)
        navigate("chat")
        assertLabel(turn("chat.message.1.assistant"), "測試回覆：Archive original")
        tapNewConversation(in: app); openInbox(in: app)
        let original = revealRecentRow("Archive original")
        XCTAssertTrue(original.isEnabled, "A chat saved with another main model continues on this one.")
        original.tap()
        assertLabel(turn("chat.message.1.assistant"), "測試回覆：Archive original")
        compose("Continue on the new model"); tap("chat.send")
        assertLabel(turn("chat.message.3.assistant"), "測試回覆：Continue on the new model")
        XCTAssertFalse(app.staticTexts["chat.error"].firstMatch.exists)
    }

    /// woowtechbot's row "…" › 刪除 and its dialog. The deleted chat's draft goes with it: the chat behind the inbox is new.
    func testDeletionRemainsAbsentAfterRelaunch() {
        launch(); configure(); send("Archive delete")
        compose("Keep text while deleting saved row")
        openInbox(in: app)
        openRowMenu(revealRecentRow("Archive delete"))
        tap("bot.row.delete")
        tap("bot.delete.confirm")
        assertGone(recentRow("Archive delete"))
        XCTAssertEqual(savedRows().count, 0)
        navigateMikaSection("chat", in: app)
        XCTAssertNotEqual(chatDraftControl(in: app).value as? String, "Keep text while deleting saved row")
        XCTAssertFalse(turn("chat.message.0.user").exists)
        launch(reset: false, stayOnInbox: true)
        XCTAssertTrue(inboxShownMarker(in: app).exists)
        XCTAssertFalse(recentRow("Archive delete").exists)
        XCTAssertEqual(savedRows().count, 0)
    }

    /// Like the Play build a stopped run stays in the conversation as 已停止。,
    /// saved with it, and the input bar is empty.
    func testCancelledRunIsSavedAsStopped() {
        launch(); configure()
        compose("[fixture:wait]"); tap("chat.send")
        ready(app.buttons["chat.cancel"].firstMatch)
        assertLabel(turn("chat.message.0.user"), "[fixture:wait]")
        assertArchiveUnavailableDuringRun()
        tap("chat.cancel")
        waitForReplyRunning(false, in: app)
        assertLabel(turn("chat.message.1.assistant"), "已停止。")
        XCTAssertNotEqual(chatDraftControl(in: app).value as? String, "[fixture:wait]")
        launch(reset: false, stayOnInbox: true)
        let saved = revealRecentRow("[fixture:wait]")
        ready(saved); saved.tap()
        assertLabel(turn("chat.message.0.user"), "[fixture:wait]")
        assertLabel(turn("chat.message.1.assistant"), "已停止。")
    }

    /// Android MessageMenu: quote a reply and send with it, then ask again from your
    /// own message; its words replace a typed draft, a waiting quote goes, and
    /// they wait unsent in the branch and can be sent there.
    func testMessageMenuQuotesAndAsksAgainLikeAndroid() {
        launch(); configure(); send("Menu first")
        openMessageMenu("chat.message.1.assistant")
        for id in ["copy", "quote", "selectText", "report", "branch"] {
            XCTAssertTrue(app.buttons["chat.messageMenu." + id].firstMatch.exists, id)
        }
        XCTAssertFalse(app.buttons["chat.messageMenu.askAgain"].firstMatch.exists, "a reply is not asked again")
        XCTAssertFalse(app.buttons["chat.messageMenu.document"].firstMatch.exists, "like Play's MessageMenu, no reply export (D5)")
        tap("chat.messageMenu.quote")
        assertLabel(app.staticTexts["chat.quote.text"].firstMatch, "引用渥屋助理：測試回覆：Menu first")
        compose("Explain"); tap("chat.send")
        XCTAssertTrue(app.staticTexts["chat.message.3.assistant"].firstMatch.waitForExistence(timeout: 15))
        assertLabel(app.staticTexts["chat.message.2.user"].firstMatch, "Explain")
        assertLabel(app.descendants(matching: .any)["chat.message.2.quote"].firstMatch, "引用渥屋助理：測試回覆：Menu first")
        XCTAssertFalse(app.staticTexts["chat.quote.text"].firstMatch.exists, "the quote went with the message")

        // Like Android (onBranchRetry), nothing asks first: the typed draft is
        // replaced and the waiting quote cleared.
        compose("Draft to replace")
        openMessageMenu("chat.message.3.assistant"); tap("chat.messageMenu.quote")
        let waitingQuote = app.staticTexts["chat.quote.text"].firstMatch
        XCTAssertTrue(waitingQuote.waitForExistence(timeout: 5))
        openMessageMenu("chat.message.2.user")
        XCTAssertTrue(app.buttons["chat.messageMenu.askAgain"].firstMatch.exists)
        XCTAssertFalse(app.buttons["chat.messageMenu.branch"].firstMatch.exists, "your own message is not a branch point")
        XCTAssertFalse(app.buttons["chat.messageMenu.report"].firstMatch.exists, "only AI replies are reported")
        tap("chat.messageMenu.askAgain")
        assertLabel(app.staticTexts["chat.toast"].firstMatch, "已建立分支")
        XCTAssertEqual(chatDraftControl(in: app).value as? String, "Explain")
        assertGone(waitingQuote)
        assertLabel(app.staticTexts["chat.message.0.user"].firstMatch, "Menu first")
        XCTAssertFalse(app.staticTexts["chat.message.2.user"].firstMatch.exists, "the branch ends before that message")
        tap("chat.send")
        assertLabel(app.staticTexts["chat.message.3.assistant"].firstMatch, "測試回覆：Explain")
        assertBranchInSidebar("Menu first · 分支")
    }

    /// Like Android (onBranch), 從這裡分支 opens the branch with an empty input
    /// bar: a typed draft and a waiting quote are cleared without asking. Copy
    /// and 選取文字 use plain text.
    func testMessageMenuBranchesCopiesAndSelectsTextLikeAndroid() {
        launch(); configure(); send("Menu first")
        compose("Unsent words")
        openMessageMenu("chat.message.1.assistant"); tap("chat.messageMenu.quote")
        let quote = app.staticTexts["chat.quote.text"].firstMatch
        XCTAssertTrue(quote.waitForExistence(timeout: 5))
        openMessageMenu("chat.message.1.assistant"); tap("chat.messageMenu.branch")
        assertLabel(app.staticTexts["chat.toast"].firstMatch, "已建立分支")
        assertGone(quote)
        let draft = chatDraftControl(in: app).value as? String ?? ""
        XCTAssertTrue(["", "繼續說點什麼…"].contains(draft), "the branch opens with an empty input bar")
        assertLabel(app.staticTexts["chat.message.1.assistant"].firstMatch, "測試回覆：Menu first")

        openMessageMenu("chat.message.1.assistant"); tap("chat.messageMenu.copy")
        assertLabel(app.staticTexts["chat.toast"].firstMatch, "已複製")
        openMessageMenu("chat.message.0.user"); tap("chat.messageMenu.selectText")
        let body = app.textViews["chat.selectText.body"].firstMatch
        XCTAssertTrue(body.waitForExistence(timeout: 5))
        XCTAssertEqual(body.value as? String, "Menu first")
        tap("chat.selectText.done")
        assertGone(body)
        assertBranchInSidebar("Menu first · 分支")
    }

    /// Play's 檢舉 AI 回覆 (964d7bec): the sheet sends the reply's report (to the
    /// UI test relay, never the real one), shows it received, and deletes it.
    func testMessageMenuReportsAReplyLikePlay() {
        launch(); configure(); send("Report me")
        openMessageMenu("chat.message.1.assistant"); tap("chat.messageMenu.report")
        assertLabel(app.staticTexts["chat.report.notice"].firstMatch, "檢舉內容會傳送給開發者。伺服器確認收到前，會保留在這台裝置上等待傳送。")
        XCTAssertTrue(app.staticTexts["chat.report.reference"].firstMatch.label.hasPrefix("回覆編號："))
        assertLabel(app.staticTexts["chat.report.response"].firstMatch, "測試回覆：Report me")
        XCTAssertTrue(app.buttons["chat.report.reason.offensive"].firstMatch.isSelected, "冒犯性內容 is chosen first, as on Play")
        tap("chat.report.reason.unsafe")
        XCTAssertTrue(app.buttons["chat.report.reason.unsafe"].firstMatch.isSelected)
        XCTAssertFalse(app.buttons["chat.report.reason.offensive"].firstMatch.isSelected)
        assertLabel(app.buttons["chat.report.confirm"].firstMatch, "送出檢舉")
        tap("chat.report.confirm")
        let status = app.staticTexts["chat.report.status"].firstMatch
        let received = NSPredicate(format: "exists == true AND label BEGINSWITH %@", "開發者已收到。編號：")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: received, object: status)], timeout: 15), .completed)
        assertLabel(app.buttons["chat.report.dismiss"].firstMatch, "關閉")
        tap("chat.report.delete")
        let confirm = app.alerts.buttons["刪除檢舉"].firstMatch
        ready(confirm); confirm.tap()
        assertLabel(app.staticTexts["chat.report.deleted"].firstMatch, "檢舉已刪除。")
        assertGone(status)
        tap("chat.report.dismiss")
        assertGone(app.staticTexts["chat.report.notice"].firstMatch)
        openMessageMenu("chat.message.0.user")
        XCTAssertFalse(app.buttons["chat.messageMenu.report"].firstMatch.exists, "only AI replies are reported")
        tap("chat.messageMenu.copy")
    }

    private func openMessageMenu(_ identifier: String) {
        // Wait out the last toast, as a person would, before the next long press.
        assertGone(app.staticTexts["chat.toast"].firstMatch)
        let message = app.staticTexts[identifier].firstMatch
        ready(message); message.press(forDuration: 1)
        XCTAssertTrue(app.buttons["chat.messageMenu.copy"].firstMatch.waitForExistence(timeout: 5))
    }
    private func assertGone(_ element: XCUIElement) {
        let gone = NSPredicate(format: "exists == false")
        if !gone.evaluate(with: element) {
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: gone, object: element)], timeout: 5), .completed)
        }
    }
    /// Android's sidebar marks a branch (從另一個對話分支, before the name); its title gets " · 分支".
    private func assertBranchInSidebar(_ title: String) {
        openInbox(in: app)
        let row = revealRecentRow(title)
        XCTAssertTrue(row.label.contains("從另一個對話分支"), row.label)
    }
    /// The woowtechbot app opens on the inbox; `stayOnInbox` keeps it there instead of returning to the chat.
    private func launch(reset: Bool = true, streaming: Bool = false, stayOnInbox: Bool = false) {
        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW",
            "-UITestMode", "-UITestNamespace", namespace, "-WoowSkipOnboarding"]
        if streaming { app.launchArguments.append("-UITestChatStreaming") }
        if reset { app.launchArguments.append("-UITestResetStorage") }
        app.launchEnvironment = [:]; app.launch()
        if stayOnInbox {
            XCTAssertTrue(app.buttons["bot.history.back"].waitForExistence(timeout: 30))
            ready(inboxShownMarker(in: app))
            return
        }
        enterChat(in: app)
        XCTAssertTrue(app.staticTexts["uitest.banner"].firstMatch.exists)
        if !reset { assertChatModelConfigured(true, in: app) }
    }
    private func configure() {
        navigate("settings")
        openModelSettings(in: app)
        enableManualModelField(in: app)
        write("https://model.invalid/v1", field: app.textFields["settings.baseURL"].firstMatch, scroll: true)
        tap("settings.dismissKeyboard")
        write("fixture-typed", field: app.textFields["settings.model"].firstMatch, scroll: true)
        tap("settings.dismissKeyboard")
        let key = app.secureTextFields["settings.apiKey"].firstMatch
        revealLearningElement(key, in: app); ready(key); key.tap(); prepareKeyboard(); key.typeText("fixture-key")
        tap("settings.dismissKeyboard"); tap("setup.test", scroll: true)
        agreeToModelConsent(in: app)
        // Android: a save whose test passed says nothing; the form folds (Q7).
        XCTAssertTrue(app.buttons["setup.test"].firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["settings.notice"].firstMatch.exists)
        XCTAssertFalse(app.staticTexts["settings.error"].firstMatch.exists)
        returnFromModelSettings(in: app)
        navigate("chat"); assertChatModelConfigured(true, in: app)
    }
    private func disableMemory() {
        navigate("memory")
        let toggle = app.switches["memory.toggle.useMemory"].firstMatch
        revealLearningElement(toggle, in: app); ready(toggle)
        XCTAssertEqual(toggle.value as? String, "1")
        let native = toggle.switches.firstMatch
        let target = native.exists ? native : toggle
        ready(target)
        XCTAssertTrue(target.isHittable)
        target.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", "0"), object: toggle)], timeout: 10), .completed)
        XCTAssertEqual(toggle.value as? String, "0")
        assertNoMemoryProblem(in: app)
        navigate("chat")
    }
    private func compose(_ text: String) {
        let draft = chatDraftControl(in: app)
        write(text, field: draft, scroll: false); tap("chat.dismissKeyboard")
        XCTAssertEqual(draft.value as? String, text)
    }
    private func send(_ text: String) {
        compose(text); tap("chat.send")
        assertLabel(app.staticTexts["chat.message.1.assistant"].firstMatch, "測試回覆：" + text)
        XCTAssertFalse(app.staticTexts["chat.error"].firstMatch.exists)
        XCTAssertFalse(app.staticTexts["chat.archiveNotice"].firstMatch.exists)
    }
    /// A transcript message by identifier, whatever element type it is (沒有完成
    /// and 已停止。 rows are one combined element).
    private func turn(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
    /// A saved chat's inbox row: its label starts with the name (after the pin or branch mark), then its time and preview.
    private func recentRow(_ title: String) -> XCUIElement {
        // SwiftUI's combined label uses the localized separator (zh-Hant: 、).
        // Only saved UUID rows qualify; bot.chat.identity may have the same title
        // while hidden behind the inbox and is not an archive row.
        let separator = #"[,、]\s*"#
        let pattern = "^(置頂" + separator + ")?(從另一個對話分支" + separator + ")?"
            + NSRegularExpression.escapedPattern(for: title) + "([,、].*)?$"
        return savedRows().matching(NSPredicate(format: "label MATCHES %@", pattern)).firstMatch
    }
    private func savedRows() -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier MATCHES %@",
            #"^bot\.chat\.[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$"#))
    }
    /// A pinned chat's row starts with the pin and comes first; the row keeps its UUID and has no stale duplicate.
    @discardableResult private func assertPinned(_ title: String, identifier: String, pinned: Bool) -> XCUIElement {
        let row = app.buttons.matching(identifier: identifier).firstMatch
        let state = NSPredicate(format: pinned ? "exists == true AND label BEGINSWITH %@" : "exists == true AND NOT (label BEGINSWITH %@)", "置頂")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: state, object: row)], timeout: 5), .completed,
                       "The same visible row must update before relaunch")
        XCTAssertEqual(app.buttons.matching(identifier: identifier).count, 1, "No stale duplicate accessibility row may mask the current row")
        XCTAssertTrue(row.label.contains(title), row.label)
        if pinned { XCTAssertEqual(savedRows().firstMatch.identifier, identifier, "A pinned chat comes first") }
        return row
    }
    /// The row's "…" (bot.row.menu.<UUID>) opens its popover: 名稱與圖示, 置頂, 刪除.
    private func openRowMenu(_ row: XCUIElement) {
        let id = row.identifier.replacingOccurrences(of: "bot.chat.", with: "")
        tap("bot.row.menu." + id)
        XCTAssertTrue(app.buttons["bot.row.edit"].firstMatch.waitForExistence(timeout: 5))
    }
    /// A second tap on the row's "…" closes its popover without a choice.
    private func closeRowMenu(_ identifier: String) {
        let id = identifier.replacingOccurrences(of: "bot.chat.", with: "")
        app.buttons["bot.row.menu." + id].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        assertGone(app.buttons["bot.row.edit"].firstMatch)
    }
    private func revealRecentRow(_ title: String) -> XCUIElement {
        XCTAssertTrue(inboxShownMarker(in: app).waitForExistence(timeout: 10))
        let target = recentRow(title)
        for _ in 0..<4 where !target.exists || !target.isHittable { app.swipeUp() }
        if !target.exists || !target.isHittable {
            // Keep the original assertion. The old query also includes the
            // offscreen bot.chat.identity header; record actual candidates and
            // row labels before deciding whether selection or layout is wrong.
            let candidates = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "bot.chat."))
            let rows = candidates.allElementsBoundByIndex.map {
                "id=\($0.identifier) label=\($0.label) frame=\($0.frame) hittable=\($0.isHittable)"
            }.joined(separator: "\n")
            for (name, value) in [("archive-row-candidates", rows), ("archive-row-hierarchy", app.debugDescription)] {
                let attachment = XCTAttachment(string: value)
                attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
            }
            let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            image.name = "archive-row-screen"; image.lifetime = .keepAlways; add(image)
        }
        XCTAssertTrue(target.exists, title)
        XCTAssertTrue(target.isHittable, title)
        return target
    }
    private func navigate(_ section: String) {
        navigateMikaSection(section, in: app)
        XCTAssertTrue(sectionShownMarker(section, in: app).waitForExistence(timeout: 5))
    }
    private func write(_ text: String, field: XCUIElement, scroll: Bool) {
        if scroll { revealLearningElement(field, in: app) }
        ready(field)
        if !scroll {
            XCTAssertTrue(app.frame.contains(field.frame)); XCTAssertFalse(field.frame.isEmpty)
            XCTAssertLessThanOrEqual(field.frame.maxY, mikaUnobscuredBottom(in: app))
        }
        field.tap(); prepareKeyboard()
        var entered = "", remaining = text[...]
        while !remaining.isEmpty {
            let chunk = String(remaining.prefix(entered.isEmpty ? 1 : 16))
            field.typeText(chunk); entered += chunk; remaining = remaining.dropFirst(chunk.count)
            XCTAssertEqual(field.value as? String, entered, "Native text must be exact without repair or retry")
            guard field.value as? String == entered else { return }
        }
    }
    private func prepareKeyboard() {
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5)); dismissIntroduction()
        let keyboard = app.keyboards.firstMatch
        func latin() -> Bool {
            keyboard.keys.matching(NSPredicate(format: "label IN %@", ["q", "Q"])).firstMatch.exists
                && keyboard.keys.matching(NSPredicate(format: "label IN %@", ["a", "A"])).firstMatch.exists
        }
        if latin() { return }
        let globe = app.buttons.matching(NSPredicate(format: "label IN %@", ["Next keyboard", "下一個鍵盤"])).firstMatch
        ready(globe); globe.press(forDuration: 1)
        let english = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "English (US)")).firstMatch
        ready(english); english.tap(); dismissIntroduction()
        if !latin() { XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in latin() }, object: nil)], timeout: 10), .completed) }
    }
    private func dismissIntroduction() {
        let button = app.buttons["Continue"].firstMatch
        guard button.waitForExistence(timeout: 3) else { return }
        XCTAssertTrue(app.staticTexts["Speed up your typing by sliding your finger across the letters to compose a word."].firstMatch.exists)
        ready(button); button.tap()
        let absent = NSPredicate(format: "exists == false")
        if !absent.evaluate(with: button) { XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: absent, object: button)], timeout: 5), .completed) }
    }
    /// The inbox's ＋ › 新對話 waits until the run ends (Android canSwitch); a tap on ＋ again closes the popover.
    private func assertArchiveUnavailableDuringRun() {
        openInbox(in: app)
        tap("bot.history.new")
        let newConversation = app.buttons["bot.popover.new"].firstMatch
        XCTAssertTrue(newConversation.waitForExistence(timeout: 5))
        XCTAssertFalse(newConversation.isEnabled, "A new chat waits until the run ends")
        app.buttons["bot.history.new"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        assertGone(newConversation)
        navigateMikaSection("chat", in: app)
    }
    private func tap(_ id: String, scroll: Bool = false) {
        let button = app.buttons[id].firstMatch
        if scroll { revealLearningElement(button, in: app) }
        ready(button); XCTAssertTrue(app.frame.contains(button.frame))
        // The menu only opens the inbox, so a lost tap may be repeated once.
        if id == "chat.menu" { tapExpecting(button, inboxShownMarker(in: app)) } else { button.tap() }
    }
    private func ready(_ element: XCUIElement) {
        let hittable = NSPredicate(format: "hittable == true")
        if !hittable.evaluate(with: element) { XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: hittable, object: element)], timeout: 10), .completed) }
        XCTAssertTrue(element.exists); XCTAssertTrue(element.isEnabled)
    }
    private func assertLabel(_ element: XCUIElement, _ value: String) {
        let predicate = NSPredicate(format: "exists == true AND label == %@", value)
        if !predicate.evaluate(with: element) { XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: 15), .completed) }
        XCTAssertEqual(element.label, value)
    }
}

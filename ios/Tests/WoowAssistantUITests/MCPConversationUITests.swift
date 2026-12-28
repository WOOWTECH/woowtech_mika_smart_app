import UIKit
import XCTest

final class MCPConversationUITests: XCTestCase {
    private var app = XCUIApplication()
    private let namespace = UUID().uuidString

    override func setUpWithError() throws {
        continueAfterFailure = false
        // The background-and-reconnect case ran past 180 s on the slower iPad
        // simulator (run 43669040242); iPad cases get the ui-mcp job's 300 s cap.
        executionTimeAllowance = UIDevice.current.userInterfaceIdiom == .pad ? 300 : 180
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW",
            "-UITestMode", "-UITestNamespace", namespace, "-UITestResetStorage", "-UITestMCPFixture", "-WoowSkipOnboarding"]
        app.launchEnvironment = [:]
        app.launch()
        connectFixture()
    }

    /// Like Android there is no switch in the chat: the saved server is used
    /// in every chat. The dialog's 儲存並測試 reads its tools first; every tool
    /// starts allowed (an empty 允許的工具).
    private func connectFixture() {
        navigateMikaSection("tools", in: app)
        openMCPServer(0, in: app)
        saveAndTestMCPServer(in: app)
        XCTAssertEqual(mcpDialogField("mcp.dialog.allowlist", in: app).value as? String ?? "", "")
        saveMCPDialog(in: app)
        navigateMikaSection("chat", in: app)
        XCTAssertTrue(chatDraftControl(in: app).waitForExistence(timeout: 5))
        XCTAssertFalse(app.switches["chat.useMCP"].exists, "There is no per-chat MCP switch")
    }

    private func relaunch(_ fixtures: [String]) {
        app.terminate()
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW",
            "-UITestMode", "-UITestNamespace", UUID().uuidString, "-UITestResetStorage", "-WoowSkipOnboarding"] + fixtures
        app.launchEnvironment = [:]
        app.launch()
        enterChat(in: app)
        XCTAssertTrue(chatDraftControl(in: app).waitForExistence(timeout: 15))
    }

    func testMemorySwitchChangesWhileAnMCPCallIsHeld() {
        executionTimeAllowance = 300 // Two launches; the shard allows 300 s a case.
        // Start a new isolated namespace so no production state or previous
        // fixture run can supply the result. The held fake executor is reached
        // through the real MCP runner.
        app.terminate()
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW",
            "-UITestMode", "-UITestNamespace", UUID().uuidString, "-UITestResetStorage",
            "-UITestMCPFixture", "-UITestMCPLeaseHold", "-WoowSkipOnboarding"]
        app.launchEnvironment = [:]
        app.launch()
        connectFixture()
        // No approval card: the selected tool runs and holds at once.
        send("[fixture:mcp] hello")
        navigateMikaSection("memory", in: app)
        XCTAssertTrue(app.staticTexts["fixture.mcp.lease.holding"].waitForExistence(timeout: 10),
                      "The synthetic executor must enter its held call")
        let release = app.buttons["fixture.mcp.lease.release"]
        revealLearningElement(release, in: app)
        XCTAssertTrue(release.waitForExistence(timeout: 10), "The actual fixture executor must be holding before the switch is touched")
        // Like the Play build, the running MCP call does not lock memory.
        let toggle = app.switches["memory.toggle.useMemory"].firstMatch
        revealLearningElement(toggle, in: app)
        XCTAssertEqual(toggle.value as? String, "1")
        setSwitch(toggle, on: false)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        revealLearningElement(release, in: app)
        release.tap()
        // The turn still finishes after the change.
        navigateMikaSection("chat", in: app)
        let activity = app.staticTexts["chat.mcpActivity"]
        let completed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "結果紀錄 1 筆"), object: activity)
        XCTAssertEqual(XCTWaiter.wait(for: [completed], timeout: 15), .completed)
        XCTAssertTrue(app.staticTexts["chat.message.1.assistant"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["chat.error"].exists)
        // Reload the real store through a fresh app launch in the same isolated
        // namespace, without resetting it, to prove the change was persisted.
        let args = app.launchArguments.filter { $0 != "-UITestResetStorage" && $0 != "-UITestMCPLeaseHold" }
        app.terminate()
        app = XCUIApplication(); app.launchArguments = args; app.launchEnvironment = [:]; app.launch()
        navigateMikaSection("memory", in: app)
        let restored = app.switches["memory.toggle.useMemory"].firstMatch
        revealLearningElement(restored, in: app)
        XCTAssertEqual(restored.value as? String, "0")
    }

    override func tearDownWithError() throws {
        if let testRun, testRun.failureCount > 0 {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = "mcp-conversation-fixture-failure"
            attachment.lifetime = .keepAlways
            add(attachment)
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = "mcp-conversation-fixture-tree"
            tree.lifetime = .keepAlways
            add(tree)
        }
        app.terminate()
    }

    /// Like the Play build, a selected tool runs with no approval card: the
    /// answer arrives with no tap, and the results list shows the call.
    func testSelectedToolRunsWithoutApprovalAndReturnsResult() {
        send("[fixture:mcp] hello")
        assertAnswer("FIXTURE_CALL_1: hello")
        let draft = chatDraftControl(in: app).value as? String ?? ""
        XCTAssertTrue(["", "想讓渥屋助理做什麼？", "繼續說點什麼…"].contains(draft), "the sent draft is cleared")
        assertAudit(attempts: 1, results: 1)
        app.buttons["chat.mcpResults"].tap()
        let result = app.staticTexts["mcp.result.0"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertTrue(result.label.contains("FIXTURE_CALL_1: hello"))
        XCTAssertEqual(app.staticTexts["mcp.result.0.server"].label, "Fixture A", "the results name the server")
        XCTAssertFalse(app.staticTexts["mcp.result.1"].exists)
        let category = app.staticTexts["mcp.result.0.category"]
        XCTAssertTrue(category.waitForExistence(timeout: 5))
        XCTAssertEqual(category.label, "已收到工具結果")
        XCTAssertFalse(app.staticTexts["mcp.result.0.unknownOutcome"].exists)
        let scope = app.staticTexts["mcp.results.transient"]
        XCTAssertTrue(scope.waitForExistence(timeout: 5))
        XCTAssertEqual(scope.label, "僅顯示本次送出訊息的紀錄；下次送出時會清除，不會隨對話儲存。")
    }

    /// Like the Play build, discovered resources are offered without a picker
    /// and read with no approval card.
    func testDiscoveredResourceIsReadWithoutApprovalAndResultIsReviewable() {
        send("[fixture:mcp-resource]")
        assertAnswer("FIXTURE_RESOURCE_OK")
        assertAudit(attempts: 1, results: 1)
        app.buttons["chat.mcpResults"].tap()
        XCTAssertTrue(app.staticTexts["mcp.result.0"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["mcp.result.0"].label.contains("FIXTURE_RESOURCE_OK"))
    }

    /// The tool selection is the limit: a tool that is not allowed never runs.
    /// 允許的工具 naming only another tool leaves fixture_echo out (Android's allowlist).
    func testUnselectedToolNeverRunsAndTheTurnIsNotDone() {
        navigateMikaSection("tools", in: app)
        openMCPServer(0, in: app)
        setMCPAllowlist("fixture_other", in: app)
        saveMCPDialog(in: app)
        navigateMikaSection("chat", in: app)
        // The offered resource keeps MCP in this chat; the model still asks for fixture_echo.
        let prompt = "[fixture:mcp] hello"
        send(prompt)
        // Like the Play build the turn stays as 沒有完成 with its reason.
        let failed = app.descendants(matching: .any)["chat.message.1.assistant"]
        XCTAssertTrue(failed.waitForExistence(timeout: 10))
        XCTAssertTrue(failed.label.hasPrefix("沒有完成"), failed.label)
        XCTAssertFalse(app.staticTexts["chat.error"].exists)
        XCTAssertNotEqual(chatDraftControl(in: app).value as? String, prompt)
        XCTAssertFalse(app.buttons["chat.mcpResults"].exists)
        navigateMikaSection("tools", in: app)
        openMCPServer(0, in: app)
        setMCPAllowlist("", in: app)
        saveMCPDialog(in: app)
        navigateMikaSection("chat", in: app)
        send(prompt)
        // Same actor connection: count 1 proves the unselected call never ran.
        assertAnswer("FIXTURE_CALL_1: hello", index: 3)
    }

    /// Leaving the app stops a tool call that is still running (held by the
    /// fixture). Play keeps it running in its foreground service; iOS cannot
    /// (platform-diff D13), so since 11/23 (ChatSession.cancelMCP(leavingScreen:))
    /// the turn ends as 沒有完成 saying why, not the person's 已停止。. MCP stays set
    /// up: the connection comes back by itself with the same tool choice.
    func testBackgroundStopsRunningToolAndReconnects() {
        // Two launches and a reconnect: 151 s in run 44300764046, over 180 s on a slower runner.
        executionTimeAllowance = 300
        app.terminate()
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW",
            "-UITestMode", "-UITestNamespace", UUID().uuidString, "-UITestResetStorage",
            "-UITestMCPFixture", "-UITestMCPLeaseHold", "-WoowSkipOnboarding"]
        app.launchEnvironment = [:]
        app.launch()
        connectFixture()
        let prompt = "[fixture:mcp] hello"
        send(prompt)
        let dispatched = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "MCP 嘗試呼叫 1 次"),
                                                   object: app.staticTexts["chat.mcpActivity"])
        XCTAssertEqual(XCTWaiter.wait(for: [dispatched], timeout: 10), .completed, "The call must be running with no approval card")
        XCUIDevice.shared.press(.home)
        app.activate()
        // The run has ended: 停止 is gone. The bot composer shows 傳送 only with words in the draft, which is empty here.
        waitForReplyRunning(false, in: app)
        let stopped = app.descendants(matching: .any)["chat.message.1.assistant"]
        XCTAssertTrue(stopped.waitForExistence(timeout: 10))
        XCTAssertEqual(stopped.label, "沒有完成\nApp 離開畫面時，iOS 會停止正在進行的 MCP 查詢，這次沒有完成。回到 App 後可以再問一次。")
        XCTAssertNotEqual(chatDraftControl(in: app).value as? String, prompt)
        navigateMikaSection("tools", in: app)
        waitForMCPServerRow(0, contains: "可用", in: app)
        openMCPServer(0, in: app)
        XCTAssertEqual(mcpDialogField("mcp.dialog.allowlist", in: app).value as? String ?? "", "",
                       "The tool choice survives the background")
        saveMCPDialog(in: app)
        navigateMikaSection("chat", in: app)
        send(prompt)
        navigateMikaSection("memory", in: app)
        XCTAssertTrue(app.staticTexts["fixture.mcp.lease.holding"].waitForExistence(timeout: 10),
                      "The resent call runs on the restored connection")
        let release = app.buttons["fixture.mcp.lease.release"]
        revealLearningElement(release, in: app)
        XCTAssertTrue(release.waitForExistence(timeout: 10))
        release.tap()
        navigateMikaSection("chat", in: app)
        // The stopped call never finished, so this is the first result.
        assertAnswer("FIXTURE_CALL_1: hello", index: 3)
    }

    /// Like Android a tool error goes back to the model, which answers from the
    /// actual error; the error result stays in the results list.
    func testToolErrorGoesBackToTheModelAndStaysInTheResults() {
        send("[fixture:mcp-error]")
        assertAnswer("FIXTURE_CALL_1: error", index: 1)
        let answer = app.descendants(matching: .any)["chat.message.1.assistant"]
        XCTAssertFalse(answer.label.hasPrefix("沒有完成"), answer.label)
        XCTAssertFalse(app.staticTexts["chat.error"].exists)
        XCTAssertNotEqual(chatDraftControl(in: app).value as? String, "[fixture:mcp-error]")
        app.buttons["chat.mcpResults"].tap()
        let result = app.staticTexts["mcp.result.0"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertTrue(result.label.contains("FIXTURE_CALL_1: error"))
        XCTAssertTrue(result.label.contains("\"isError\" : true"))
        let category = app.staticTexts["mcp.result.0.category"]
        XCTAssertTrue(category.waitForExistence(timeout: 5))
        XCTAssertEqual(category.label, "工具回報錯誤")
        let unknown = app.staticTexts["mcp.result.0.unknownOutcome"]
        XCTAssertTrue(unknown.waitForExistence(timeout: 5))
        XCTAssertEqual(unknown.label, "是否已套用變更未知。若操作會修改資料，請勿重送；請先以唯讀操作確認。")
        let scope = app.staticTexts["mcp.results.transient"]
        XCTAssertTrue(scope.waitForExistence(timeout: 5))
        XCTAssertEqual(scope.label, "僅顯示本次送出訊息的紀錄；下次送出時會清除，不會隨對話儲存。")
    }

    /// Like Android: two servers offer the same tool name and each call goes to
    /// its own server; a server that is down is named and left out, and the
    /// others still work. Deleting it removes only that server.
    func testTwoServersShareAToolNameAndOneIsDown() {
        executionTimeAllowance = 300 // Two launches, two turns and a deletion.
        relaunch(["-UITestMCPServers"])
        navigateMikaSection("tools", in: app)
        assertMCPServerCount(3, in: app)
        for (index, name) in ["Fixture A", "Fixture B", "Fixture down"].enumerated() {
            XCTAssertTrue(app.buttons["mcp.server.\(index)"].label.contains(name), app.buttons["mcp.server.\(index)"].label)
        }
        tap("mcp.testAll")
        waitForMCPServerRow(0, contains: "可用 · 1 個工具", in: app)
        waitForMCPServerRow(1, contains: "可用 · 1 個工具", in: app)
        waitForMCPServerRow(2, contains: "連線失敗", in: app)
        navigateMikaSection("chat", in: app)
        XCTAssertFalse(app.switches["chat.useMCP"].exists)
        send("[fixture:mcp-two] hello")
        assertAnswer("FIXTURE_CALL_1: hello | FIXTURE_B_CALL_1: hello")
        XCTAssertEqual(app.staticTexts["chat.mcpUnavailable"].label, "MCP 伺服器連線失敗：Fixture down")
        assertAudit(attempts: 2, results: 2)
        app.buttons["chat.mcpResults"].tap()
        XCTAssertTrue(app.staticTexts["mcp.result.1"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["mcp.result.0"].label.contains("FIXTURE_CALL_1: hello"))
        XCTAssertEqual(app.staticTexts["mcp.result.0.server"].label, "Fixture A")
        XCTAssertTrue(app.staticTexts["mcp.result.1"].label.contains("FIXTURE_B_CALL_1: hello"))
        XCTAssertEqual(app.staticTexts["mcp.result.1.server"].label, "Fixture B")
        app.buttons["mcp.results.close"].tap()
        // Delete the server that is down: the others keep their settings.
        // The dialog's 刪除 deletes at once, as Android's (Q6).
        navigateMikaSection("tools", in: app)
        openMCPServer(2, in: app)
        tap("mcp.dialog.delete")
        XCTAssertTrue(mcpDialogField("mcp.dialog.name", in: app).waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.buttons["mcp.server.1"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["mcp.server.2"].exists)
        assertMCPServerCount(2, in: app)
        navigateMikaSection("chat", in: app)
        send("[fixture:mcp-two] hello")
        assertAnswer("FIXTURE_CALL_2: hello | FIXTURE_B_CALL_2: hello", index: 3)
        XCTAssertFalse(app.staticTexts["chat.mcpUnavailable"].exists, "no server is left out now")
    }

    /// With a saved server and no switch on screen, one chat calls an MCP
    /// tool and then runs a web task, and in its next turn calls the tool and
    /// then uses a skill: the MCP results go along to both.
    func testOneChatUsesMCPThenAWebTaskThenASkill() {
        executionTimeAllowance = 300 // Two launches, a web task and a skill step.
        relaunch(["-UITestMCPFixture", "-UITestChatWeb"])
        XCTAssertFalse(app.switches["chat.useMCP"].exists)
        send("[fixture:mcp-web]")
        let web = app.staticTexts["chat.message.1.assistant"]
        XCTAssertTrue(web.waitForExistence(timeout: 60))
        XCTAssertTrue(web.label.hasPrefix("WEB_TASK_NEWS_DONE"), web.label)
        XCTAssertTrue(app.buttons["chat.mcpResults"].waitForExistence(timeout: 5), "the MCP call ran before the web task")
        app.buttons["chat.mcpResults"].tap()
        XCTAssertTrue(app.staticTexts["mcp.result.0"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["mcp.result.0"].label.contains("FIXTURE_CALL_1: hello"))
        app.buttons["mcp.results.close"].tap()
        send("[fixture:mcp-skill]")
        assertAnswer("FIXTURE_SKILL_AFTER_MCP：FIXTURE_CALL_2: hello", index: 3)
    }

    /// Like Android's single tool list a skill tool may come first: the MCP
    /// tools are still there after it, in the same request.
    func testASkillToolThenAnMCPCallInOneRequest() {
        send("[fixture:mcp-after-skill]")
        assertAnswer("FIXTURE_MCP_AFTER_SKILL：FIXTURE_CALL_1: hello")
        assertAudit(attempts: 1, results: 1)
    }

    /// The single server of earlier versions becomes the first server of the
    /// list with its endpoint, access token and tool choice.
    func testEarlierSingleServerMovesIntoTheList() {
        relaunch(["-UITestMCPLegacyServer"])
        navigateMikaSection("tools", in: app)
        assertMCPServerCount(1, in: app)
        XCTAssertTrue(app.buttons["mcp.server.0"].label.contains("MCP 伺服器"), app.buttons["mcp.server.0"].label)
        // The woowtechbot dialog shows the moved endpoint in plain text (Q25) and says a token is saved without showing it.
        openMCPServer(0, in: app)
        XCTAssertFalse((mcpDialogField("mcp.dialog.url", in: app).value as? String ?? "").isEmpty, "the endpoint moved with the server")
        XCTAssertEqual(mcpDialogField("mcp.dialog.token", in: app).placeholderValue, "已儲存存取權杖；不顯示內容。",
                       "the access token moved with the server")
        saveAndTestMCPServer(in: app)
        saveMCPDialog(in: app)
    }

    private func send(_ text: String) {
        let draft = chatDraftControl(in: app)
        XCTAssertTrue(draft.isHittable)
        draft.tap(); draft.typeText(text)
        XCTAssertEqual(draft.value as? String, text)
        app.buttons["chat.dismissKeyboard"].tap()
        app.buttons["chat.send"].tap()
    }
    /// The fixed run counters behind the activity line: one call, one result.
    private func assertAudit(attempts: Int, results: Int) {
        let fields = (app.staticTexts["chat.mcpActivity"].value as? String ?? "").components(separatedBy: ";")
        XCTAssertTrue(fields.contains("attempts=\(attempts)"))
        XCTAssertTrue(fields.contains("results=\(results)"))
        XCTAssertTrue(fields.contains("failure=none"))
    }
    private func assertAnswer(_ text: String, index: Int = 1) {
        let answer = app.staticTexts["chat.message.\(index).assistant"]
        XCTAssertTrue(answer.waitForExistence(timeout: 15))
        XCTAssertEqual(answer.label, text)
        XCTAssertFalse(app.staticTexts["chat.error"].exists)
    }
    private func tap(_ id: String) {
        let button = app.buttons[id]
        revealLearningElement(button, in: app)
        button.tap()
    }
    /// MCP tools start allowed, like the Play build, so only tap when the value differs.
    private func setSwitch(_ toggle: XCUIElement, on: Bool) {
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        if toggle.value as? String != (on ? "1" : "0") {
            let target = toggle.switches.firstMatch.exists ? toggle.switches.firstMatch : toggle
            XCTAssertTrue(target.isHittable)
            target.tap()
        }
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", on ? "1" : "0"), object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 5), .completed)
    }
}

import XCTest

/// 設定 › 進階與其他 › 網路代理 (Play B7: SettingsScreen's first 網路與連接 row and NetProxyDialog): 未設定 by
/// default; the dialog says how to write an address and keeps 儲存 off until the text is one; a saved address shows
/// without its user name and password and survives a relaunch; an empty field goes back to 未設定.
final class NetProxyUITests: XCTestCase {
    private let app = XCUIApplication()
    private let namespace = UUID().uuidString
    override func setUpWithError() throws { continueAfterFailure = false; executionTimeAllowance = 240 }
    override func tearDownWithError() throws { app.terminate() }

    func testTheProxyRowAndDialogFollowPlay() {
        openAdvanced(reset: true)
        let row = app.buttons["settings.netProxy"]
        revealLearningElement(row, in: app)
        XCTAssertTrue(row.label.contains("網路代理"), row.label)
        XCTAssertTrue(row.label.contains("呼叫模型、帳號登入和內建瀏覽器都走它"), row.label)
        XCTAssertTrue(row.label.contains("未設定"), "none by default, like Play")
        XCTAssertGreaterThanOrEqual(row.frame.height, 44)
        XCTAssertTrue(app.buttons["settings.mcpJump"].exists, "MCP 伺服器 stays under the proxy row")

        row.tap()
        let field = app.textFields["settings.netProxy.input"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["網路代理"].exists)
        XCTAssertTrue(app.staticTexts["settings.netProxy.hint"].label.contains("留空表示直連"))
        let save = app.buttons["settings.netProxy.save"]
        XCTAssertTrue(save.isEnabled, "empty is a valid setting (direct)")
        XCTAssertFalse(app.staticTexts["settings.netProxy.invalid"].exists)

        field.tap(); field.typeText("127.0.0.1:7890")
        XCTAssertTrue(app.staticTexts["settings.netProxy.invalid"].waitForExistence(timeout: 5), "no scheme")
        XCTAssertTrue(app.staticTexts["settings.netProxy.invalid"].label.contains("http://主機:連接埠"))
        XCTAssertFalse(save.isEnabled)
        clear(field)
        field.typeText("http://alice:s3cret@10.0.0.2:8080")
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: save)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 5), .completed)
        save.tap()
        expectLabel(of: row, containing: "http://10.0.0.2:8080")
        XCTAssertFalse(row.label.contains("s3cret"), "the row never shows the password")
        XCTAssertFalse(row.label.contains("alice"))

        // Cancel keeps what was saved.
        row.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        clear(field)
        field.typeText("socks5://127.0.0.1:1080")
        app.buttons["settings.netProxy.cancel"].tap()
        expectLabel(of: row, containing: "http://10.0.0.2:8080")

        app.terminate()
        openAdvanced(reset: false)
        let again = app.buttons["settings.netProxy"]
        revealLearningElement(again, in: app)
        XCTAssertTrue(again.label.contains("http://10.0.0.2:8080"), "the proxy survives a relaunch")
        again.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "http://alice:s3cret@10.0.0.2:8080", "the dialog opens with what is saved")

        // Play's notes where the proxy is not used.
        clear(field)
        field.typeText("socks5://u:p@127.0.0.1:1080")
        app.buttons["settings.netProxy.save"].tap()
        expectLabel(of: again, containing: "內建瀏覽器用不了需要帳號密碼的 SOCKS 代理")
        again.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        clear(field)
        field.typeText("https://proxy.example.com:443")
        app.buttons["settings.netProxy.save"].tap()
        expectLabel(of: again, containing: "https:// 代理不用於渥屋助理的連線")

        // Empty goes back to direct.
        again.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        clear(field)
        app.buttons["settings.netProxy.save"].tap()
        expectLabel(of: again, containing: "未設定")
    }

    func testTheAdvancedRowNamesTheProxy() {
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW",
                               "-UITestMode", "-UITestNamespace", namespace, "-WoowSkipOnboarding"]
        app.launch()
        navigateMikaSection("settings", in: app)
        let advanced = app.buttons["settings.advanced"]
        revealLearningElement(advanced, in: app)
        XCTAssertTrue(advanced.label.contains("網路代理與 MCP 伺服器"), advanced.label)
    }

    private func clear(_ field: XCUIElement) {
        // A tap in the middle of a focused field puts the cursor in the middle of a long address, and the deletes
        // then leave its end behind (run 52249184489 kept "http://alice:s3cret@10.0.0.2:8080" half-cleared, so
        // 儲存 stayed off). Tap at the trailing edge, where the cursor lands after the text, and check it is empty.
        let trailing = field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5))
        for _ in 0..<3 {
            let current = (field.value as? String) ?? ""
            trailing.tap()
            guard !current.isEmpty, current != field.placeholderValue else { return }
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count + 4))
        }
        let left = (field.value as? String) ?? ""
        XCTAssertTrue(left.isEmpty || left == field.placeholderValue, "the field must be empty; it shows \(left)")
    }

    private func expectLabel(of element: XCUIElement, containing text: String) {
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", text), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [shown], timeout: 5), .completed, text)
    }

    private func openAdvanced(reset: Bool) {
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW",
                               "-UITestMode", "-UITestNamespace", namespace, "-WoowSkipOnboarding"]
            + (reset ? ["-UITestResetStorage"] : [])
        app.launch()
        navigateMikaSection("settings", in: app)
        let advanced = app.buttons["settings.advanced"]
        revealLearningElement(advanced, in: app); advanced.tap()
        XCTAssertTrue(app.navigationBars["進階與其他"].waitForExistence(timeout: 10))
    }
}

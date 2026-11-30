import XCTest

// Only the manual live-MCP workflow injects this secret. Never attach screenshots,
// emit app debugDescription, or publish live xcresult/xctestrun files.
final class LiveMCPUITests: XCTestCase {
    private let namespace = UUID().uuidString
    private var launched = false
    private var initialLaunchCompleted = false

    override func setUpWithError() throws {
        continueAfterFailure = false
        executionTimeAllowance = 240
        guard let endpoint = ProcessInfo.processInfo.environment["WOOW_LIVE_MCP_URL"], !endpoint.isEmpty else {
            throw XCTSkip("Private MCP test configuration was not supplied.")
        }
    }

    override func tearDownWithError() throws {
        guard launched else { return }
        let app = XCUIApplication()
        try LiveMCPNativeLifecycle.stopAndShowHome(app)
        guard initialLaunchCompleted else {
            XCTFail("LIVE_MCP_CLEANUP initial launch did not complete; namespace cleanup is unverified and isolated simulator removal is required.")
            return
        }
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-UITestMode", "-UITestNamespace", namespace, "-UITestResetStorage", "-WoowSkipOnboarding"]
        app.launchEnvironment = [:]
        app.launch()
        try LiveMCPNativeLifecycle.requireForeground(app)
        navigateMikaSection("tools", in: app)
        XCTAssertTrue(app.staticTexts["mcp.status"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["mcp.status"].label, "尚未設定 MCP")
        try LiveMCPNativeLifecycle.stopAndShowHome(app)
    }

    func testRealDiscoveryReconnectAndDelete() throws {
        let endpoint = try XCTUnwrap(ProcessInfo.processInfo.environment["WOOW_LIVE_MCP_URL"])
        let app = XCUIApplication()
        try LiveMCPNativeLifecycle.stopAndShowHome(app)
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW",
                               "-UITestMode", "-UITestNamespace", namespace, "-UITestResetStorage", "-LiveMCPUITest", "-WoowSkipOnboarding"]
        app.launchEnvironment = ["WOOW_LIVE_MCP_URL": endpoint]
        launched = true
        app.launch()
        try LiveMCPNativeLifecycle.requireForeground(app)
        initialLaunchCompleted = true
        navigateMikaSection("tools", in: app)
        XCTAssertTrue(app.staticTexts["mcp.status"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["mcp.status"].label, "已儲存 1 個伺服器")
        // The woowtechbot UI edits a server in Android's dialog: 儲存並測試 connects and reads the actual catalog there.
        openMCPServer(0, in: app)
        let answer = saveAndTestMCPServer(in: app, timeout: 95, confidential: true)
        XCTAssertFalse(answer.hasSuffix(" · 0"), "Live MCP discovery listed no tools.")
        saveMCPDialog(in: app)
        waitForMCPServerRow(0, contains: "可用 · ", in: app, timeout: 30, confidential: true)
        // Like the Play build, leaving the app does not cost the setup: the
        // connection comes back on its own, with the catalog, when it returns.
        XCUIDevice.shared.press(.home)
        app.activate()
        waitForMCPServerRow(0, contains: "可用 · ", in: app, timeout: 95, confidential: true)
        XCTAssertFalse(app.buttons["mcp.server.0"].label.contains("可用 · 0 個工具"), "The reconnect must bring the catalog back.")
        print("LIVE_MCP_RECONNECT completed=true")
        // Q6: 刪除 removes the server at once, with its connection and the discovered catalog.
        openMCPServer(0, in: app)
        let delete = app.buttons["mcp.dialog.delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        delete.tap()
        let removed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "尚未設定 MCP"),
                                                object: app.staticTexts["mcp.status"])
        XCTAssertEqual(XCTWaiter.wait(for: [removed], timeout: 10), .completed)
        XCTAssertFalse(app.buttons["mcp.server.0"].exists, "Deleting must remove the server and its catalog.")
    }
}

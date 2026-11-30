import XCTest

/// b15 and b17 in the Bot app's server dialog (Android McpServerDialog): 「HTTP」/「SSE」 under the name and
/// 「信任伺服器的唯讀註解」 under 允許本機／區域網路 HTTP, off by default, saved with the server and shown again.
/// Isolated settings with networking off: nothing connects. The App Store build has no such dialog, so the test
/// skips there.
final class MCPServerTransportUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testTransportAndTrustAreSavedAndShownAgain() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-UITestMode",
                               "-UITestNamespace", UUID().uuidString, "-WoowSkipOnboarding", "-UITestResetStorage"]
        app.launch()
        try openMCPServers(in: app)

        tap("mcp.addServer", in: app)
        let sse = app.buttons["mcp.dialog.transport.sse"], http = app.buttons["mcp.dialog.transport.http"]
        let trust = app.buttons["mcp.dialog.trustAnnotations"]
        require(sse, in: app)
        XCTAssertTrue(http.isSelected, "a new server starts on HTTP, like Android's streamable-http")
        XCTAssertFalse(sse.isSelected)
        XCTAssertFalse(trust.isSelected, "信任伺服器的唯讀註解 starts off")
        XCTAssertEqual(trust.label, "信任伺服器的唯讀註解")
        type("Legacy SSE", into: "mcp.dialog.name", in: app)
        type("https://mcp.example.com/sse", into: "mcp.dialog.url", in: app)
        dismissKeyboard(in: app)
        sse.tap()
        XCTAssertTrue(sse.isSelected)
        XCTAssertFalse(http.isSelected)
        trust.tap()
        XCTAssertTrue(trust.isSelected)
        tap("mcp.dialog.save", in: app)
        XCTAssertTrue(sse.waitForNonExistence(timeout: 10), "儲存 closes the dialog")

        tap("mcp.server.0", in: app)
        require(sse, in: app)
        XCTAssertTrue(sse.isSelected, "the saved transport is shown again")
        XCTAssertTrue(trust.isSelected, "the saved trust is shown again")
        http.tap()
        trust.tap()
        tap("mcp.dialog.save", in: app)
        XCTAssertTrue(sse.waitForNonExistence(timeout: 10))

        tap("mcp.server.0", in: app)
        require(http, in: app)
        XCTAssertTrue(http.isSelected)
        XCTAssertFalse(sse.isSelected)
        XCTAssertFalse(trust.isSelected)
    }

    /// The Bot app opens on its history; Shortcuts › MCP 伺服器 opens the server list.
    private func openMCPServers(in app: XCUIApplication) throws {
        let shortcuts = app.buttons["bot.history.shortcuts"], inbox = app.buttons["chat.menu"]
        let end = Date().addingTimeInterval(30)
        while Date() < end, !shortcuts.exists {
            if inbox.exists, inbox.isHittable { inbox.tap() }
            _ = shortcuts.waitForExistence(timeout: 1)
        }
        guard shortcuts.exists else {
            if app.staticTexts["chat.status"].exists, !app.buttons["bot.chat.identity"].exists {
                throw XCTSkip("Only the Bot app has the MCP server dialog.")
            }
            XCTFail("The history's Shortcuts did not appear: " + String(app.debugDescription.prefix(4000)))
            return
        }
        shortcuts.tap()
        tap("bot.tool.tools", in: app)
        require(app.buttons["mcp.addServer"], in: app)
    }

    private func tap(_ identifier: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let element = app.buttons[identifier]
        require(element, in: app, file: file, line: line)
        element.tap()
    }

    private func type(_ text: String, into identifier: String, in app: XCUIApplication,
                      file: StaticString = #filePath, line: UInt = #line) {
        let field = app.textFields[identifier]
        require(field, in: app, file: file, line: line)
        field.tap()
        field.typeText(text)
    }

    private func dismissKeyboard(in app: XCUIApplication) {
        let done = app.buttons["mcp.dialog.done"]
        if done.waitForExistence(timeout: 2), done.isHittable { done.tap() }
    }

    private func require(_ element: XCUIElement, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        guard element.waitForExistence(timeout: 10) else {
            XCTFail("\(element) did not appear: " + String(app.debugDescription.prefix(4000)), file: file, line: line)
            return
        }
    }
}

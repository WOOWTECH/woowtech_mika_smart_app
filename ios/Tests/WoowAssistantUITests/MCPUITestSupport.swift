import XCTest

/// Settings › MCP 伺服器 lists the saved servers. In the woowtechbot UI a server opens in Android's dialog (名稱, 伺服器位址,
/// 存取權杖, 允許的工具, OAuth, local HTTP, 刪除, 儲存並測試, 儲存) over the list, so the section's back control stays
/// available to navigateMikaSection.
func openMCPServer(_ index: Int, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
    let row = app.buttons["mcp.server.\(index)"]
    XCTAssertTrue(row.waitForExistence(timeout: 10), "MCP server \(index) must be listed", file: file, line: line)
    revealLearningElement(row, in: app)
    row.tap()
    XCTAssertTrue(mcpDialogField("mcp.dialog.name", in: app).waitForExistence(timeout: 10), "the server's dialog opens",
                  file: file, line: line)
}

/// A field of the server dialog, whatever element type it is.
func mcpDialogField(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any)[identifier].firstMatch
}

/// 儲存並測試 saves, connects and reads the catalog; the dialog stays open and answers on one line (`OK: <name> · <tools>`).
func testMCPServerInDialog(in app: XCUIApplication, expecting prefix: String = "OK:",
                           file: StaticString = #filePath, line: UInt = #line) {
    let button = app.buttons["mcp.dialog.saveTest"]
    XCTAssertTrue(button.waitForExistence(timeout: 5), file: file, line: line)
    button.tap()
    let feedback = app.staticTexts["mcp.dialog.feedback"]
    let answered = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH %@", prefix), object: feedback)
    XCTAssertEqual(XCTWaiter.wait(for: [answered], timeout: 15), .completed,
                   "儲存並測試 should answer \(prefix); it says \(feedback.exists ? feedback.label : "nothing")", file: file, line: line)
}

/// 允許的工具, Android's comma-separated allowlist: empty for every tool; a name the server lacks allows none of its tools.
func setMCPAllowlist(_ names: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
    let field = mcpDialogField("mcp.dialog.allowlist", in: app)
    XCTAssertTrue(field.waitForExistence(timeout: 5), file: file, line: line)
    // The caret goes to the end of the one-line field, then what is there is deleted.
    field.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), file: file, line: line)
    let current = field.value as? String ?? ""
    field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count) + names)
    XCTAssertEqual(field.value as? String ?? "", names, file: file, line: line)
}

/// 儲存 saves what the dialog says and closes it.
func saveMCPDialog(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
    let save = app.buttons["mcp.dialog.save"]
    XCTAssertTrue(save.waitForExistence(timeout: 5), file: file, line: line)
    save.tap()
    let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                                         object: mcpDialogField("mcp.dialog.name", in: app))
    XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 10), .completed, "儲存 closes the dialog", file: file, line: line)
}

/// Waits until a server's row in the list says this, like Android's 可用 · N 個工具.
func waitForMCPServerRow(_ index: Int, contains text: String, in app: XCUIApplication, timeout: TimeInterval = 15,
                         file: StaticString = #filePath, line: UInt = #line) {
    let row = app.buttons["mcp.server.\(index)"]
    let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", text), object: row)
    XCTAssertEqual(XCTWaiter.wait(for: [shown], timeout: timeout), .completed,
                   "MCP server \(index) should show \(text); it shows \(row.exists ? row.label : "nothing")", file: file, line: line)
}

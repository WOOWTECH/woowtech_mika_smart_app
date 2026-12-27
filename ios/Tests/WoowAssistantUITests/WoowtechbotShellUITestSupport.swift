import XCTest

// The woowtechbot shell both apps use since 0.3.0 (owner 11/29: the App Store app is the woowtechbot app too). The app
// opens on the inbox; 返回對話 (bot.history.back) or a row enters a chat, and the chat's 收件匣 button (chat.menu) goes
// back. Sections open from the inbox: ⚙ › 設定／關於 and the shortcuts popover (記憶與技能, MCP 伺服器, 瀏覽器, 檔案);
// a section's back returns to where it was opened from. On a wide window the inbox stays beside the chat, which then has
// no 收件匣 button. The old shell's chat bar (chat.status, chat.newConversation) and drawer are gone.

/// The chat header's "…": there while a chat is shown, on every width.
func chatShownMarker(in app: XCUIApplication) -> XCUIElement { app.buttons["bot.chat.menu"] }

/// The inbox's ⚙: there while the inbox is shown (beside the chat too).
func inboxShownMarker(in app: XCUIApplication) -> XCUIElement { app.buttons["bot.history.settings"] }

private func becomesHittable(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
    let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true"), object: element)
    return XCTWaiter.wait(for: [ready], timeout: timeout) == .completed
}

/// From a launch or the inbox to the chat (the old shell started on it). A chat already shown is left as it is.
func enterChat(in app: XCUIApplication, timeout: TimeInterval = 30, file: StaticString = #filePath, line: UInt = #line) {
    let chat = chatShownMarker(in: app), back = app.buttons["bot.history.back"]
    let first = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
        (back.exists && back.isHittable) || (chat.exists && chat.isHittable)
    }, object: nil)
    guard XCTWaiter.wait(for: [first], timeout: timeout) == .completed else {
        XCTFail("Neither the inbox nor a chat appeared", file: file, line: line); return
    }
    if back.exists && back.isHittable { _ = tapExpecting(back, chat) }
    XCTAssertTrue(becomesHittable(chat, timeout: 10), "The chat did not open", file: file, line: line)
}

/// To the inbox from a chat or a section (at most three bounded steps: a section opened from another section, then the
/// chat).
func openInbox(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
    let inbox = inboxShownMarker(in: app)
    for _ in 0..<3 {
        if inbox.exists && inbox.isHittable { return }
        let back = app.buttons["section.back"], menu = app.buttons["chat.menu"]
        if back.exists && back.isHittable { _ = tapExpecting(back, inbox, timeout: 5) }
        else if menu.exists && menu.isHittable { _ = tapExpecting(menu, inbox, timeout: 5) }
        else { _ = inbox.waitForExistence(timeout: 5) }
    }
    XCTAssertTrue(becomesHittable(inbox, timeout: 10), "The inbox is not reachable", file: file, line: line)
}

/// The chat's "…" › 新對話, the old chat bar's 新對話. It does nothing while a reply runs (the row is disabled).
func tapNewConversation(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
    let more = chatShownMarker(in: app), row = app.buttons["bot.chat.menu.new"]
    XCTAssertTrue(becomesHittable(more, timeout: 10), file: file, line: line)
    XCTAssertTrue(tapExpecting(more, row), file: file, line: line)
    XCTAssertTrue(becomesHittable(row, timeout: 5), file: file, line: line)
    row.tap()
    XCTAssertTrue(row.waitForNonExistence(timeout: 5), "The chat menu stayed open", file: file, line: line)
}

/// The old chat bar's status line said 模型已設定 or 尚未設定模型. The bot panel's 模型 row shows the same condition (a saved
/// model with its key, else 未設定): open the panel from the chat's name capsule, read the row and close the panel again.
func chatModelIsConfigured(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) -> Bool {
    let identity = app.buttons["bot.chat.identity"], model = app.buttons["bot.panel.model"]
    XCTAssertTrue(becomesHittable(identity, timeout: 15), "The chat is not shown", file: file, line: line)
    XCTAssertTrue(tapExpecting(identity, model), "The bot panel did not open", file: file, line: line)
    let label = model.label
    let close = app.buttons["bot.panel.close"]
    XCTAssertTrue(becomesHittable(close, timeout: 5), file: file, line: line)
    close.tap()
    let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: model)
    XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 5), .completed, "The bot panel did not close", file: file, line: line)
    return !(label.contains("未設定") || label.contains("Not set"))
}

func assertChatModelConfigured(_ configured: Bool, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(chatModelIsConfigured(in: app, file: file, line: line), configured,
                   configured ? "The bot panel shows no model" : "The bot panel still shows a model", file: file, line: line)
}

/// The old status line's 正在處理: in the woowtechbot composer a running reply shows Stop (chat.cancel).
func waitForReplyRunning(_ running: Bool, in app: XCUIApplication, timeout: TimeInterval = 10,
                         file: StaticString = #filePath, line: UInt = #line) {
    let stop = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == %@", NSNumber(value: running)),
                                         object: app.buttons["chat.cancel"])
    XCTAssertEqual(XCTWaiter.wait(for: [stop], timeout: timeout), .completed,
                   running ? "No reply is running" : "The reply is still running", file: file, line: line)
}

/// What proves a section is shown: the chat's header, Android's MCP server list (woow.27, no status card) by its 新增伺服器
/// pill, or the section's own status text.
func sectionShownMarker(_ section: String, in app: XCUIApplication) -> XCUIElement {
    switch section {
    case "chat": return chatShownMarker(in: app)
    case "tools": return app.buttons["mcp.addServer"].firstMatch
    default: return app.staticTexts["\(section).status"].firstMatch
    }
}

/// The old memory page's error card (memory.error) is a dialog in the woowtechbot UI (memory.notice, shared with notices);
/// where the old card had to be absent, no such dialog may be open either.
func assertNoMemoryProblem(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertFalse(app.staticTexts["memory.error"].exists, file: file, line: line)
    let notice = app.staticTexts["memory.notice"]
    XCTAssertFalse(notice.exists, "memory.notice: \(notice.exists ? notice.label : "")", file: file, line: line)
}

/// From a 768-point window the inbox stays beside the chat (owner 11/29): no 收件匣 button, no 返回對話.
func inboxStaysBesideChat(in app: XCUIApplication) -> Bool {
    app.windows.firstMatch.frame.width >= 768
}

/// The scroll view in front. 設定 is a sheet over the page it was opened from (B1, Play's settings sheet), and that page's
/// list (the inbox's, beside the chat on an iPad) can come first in the query while the sheet covers it: the first one that
/// can be touched is the sheet's page.
func frontScrollView(in app: XCUIApplication) -> XCUIElement {
    app.scrollViews.allElementsBoundByIndex.first { $0.exists && $0.isHittable } ?? app.scrollViews.firstMatch
}

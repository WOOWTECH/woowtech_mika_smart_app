import XCTest
import CoreGraphics

final class BrowserSiteModesUITests: XCTestCase {
    private let app = XCUIApplication()
    private let namespace = UUID().uuidString
    // On iPhone 17 (iOS 26.2, run 43628091777) one tap on the page's note field
    // waited 120 s for the web content, so 180 s ran out; the ui-workspace job
    // allows 420 s per case.
    override func setUpWithError() throws { continueAfterFailure = false; executionTimeAllowance = 300 }
    override func tearDownWithError() throws {
        if let testRun, testRun.failureCount > 0 {
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = "site-mode-failure-AX"; tree.lifetime = .keepAlways; add(tree)
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "site-mode-failure"; shot.lifetime = .keepAlways; add(shot)
        }
        app.terminate()
    }

    func testManualGETChoiceReloadsAndSurvivesRelaunch() throws {
        launch(reset: true)
        openWorkspace()
        let note = app.webViews.textFields["Tab note"]
        XCTAssertTrue(note.waitForExistence(timeout: 75))
        note.tap()
        var typed = ""
        for part in ["Retain", " this", " note"] {
            note.typeText(part)
            typed += part
            let received = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", typed), object: note)
            XCTAssertEqual(XCTWaiter.wait(for: [received], timeout: 5), .completed,
                           "The WebKit field must receive each complete input segment")
        }
        try dismissWebKeyboard()
        try chooseMode("desktop", from: "手機版")
        try waitForMode("電腦版")
        let reloaded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND value == %@", ""), object: note)
        XCTAssertEqual(XCTWaiter.wait(for: [reloaded], timeout: 30), .completed, "Known manual GET must reload and replace the form field")
        XCTAssertTrue(app.staticTexts["browser.siteMode.notice"].exists)
        // Play browser_switched_desktop.
        XCTAssertEqual(app.staticTexts["browser.siteMode.notice"].label, "已換成電腦版，這個網站下次也用電腦版")
        // Like Play's page bar, the address pill carries a 電腦版 tag.
        let pill = app.buttons["browser.addressPill"]
        XCTAssertEqual(pill.value as? String, "https://research.example.invalid/workspace-one")
        XCTAssertEqual(pill.label, "research.example.invalid 電腦版")
        // Like Play, a relaunch opens the start page; the site's choice is kept.
        launch(reset: false)
        openWorkspace()
        XCTAssertTrue(app.webViews.staticTexts["Workspace first"].waitForExistence(timeout: 75))
        try waitForMode("電腦版")
        XCTAssertEqual(pill.value as? String, "https://research.example.invalid/workspace-one")
        XCTAssertEqual(pill.label, "research.example.invalid 電腦版")
        try chooseMode("mobile", from: "電腦版")
        try waitForMode("手機版")
        XCTAssertEqual(pill.label, "research.example.invalid")
        launch(reset: false)
        openWorkspace()
        XCTAssertTrue(app.webViews.staticTexts["Workspace first"].waitForExistence(timeout: 75))
        try waitForMode("手機版")
        XCTAssertEqual(pill.value as? String, "https://research.example.invalid/workspace-one")
        XCTAssertEqual(pill.label, "research.example.invalid")
    }

    /// Type the fixture page on the start page, where the browser opens.
    private func openWorkspace() {
        focusBrowserAddress(in: app).typeText("https://research.example.invalid/workspace-one\n")
    }

    private func dismissWebKeyboard() throws {
        // The captured failure includes this real WebKit input-accessory Done
        // button. A tap on an already-selected app tab does not resign focus.
        let done = app.toolbars.buttons.matching(NSPredicate(format: "label IN %@", ["Done", "完成"])).firstMatch
        // An iPad keyboard has no input-accessory Done (iPad row, run 43606357170);
        // its own key hides it.
        let hide = app.keyboards.descendants(matching: .any).matching(
            NSPredicate(format: "label IN %@", ["隱藏鍵盤", "Hide keyboard", "Dismiss keyboard"])).firstMatch
        if app.keyboards.firstMatch.exists || done.exists {
            try wait("WebKit keyboard Done, or the iPad keyboard's hide key, must be visible and hittable") {
                self.canTap(done) || self.canTap(hide)
            }
            if canTap(done) { done.tap() } else { hide.tap() }
        }
        try wait("WebKit keyboard and input accessory must actually close") {
            !self.app.keyboards.firstMatch.exists && !done.exists
        }
    }

    /// Like Play's page bar, the address pill of a loaded page carries the 電腦版 tag; the mobile site has none.
    private func waitForMode(_ expected: String) throws {
        try wait("Loaded manual document must expose the saved site mode: " + expected) {
            let pill = self.app.buttons["browser.addressPill"]
            guard pill.exists, self.onScreen(pill) else { return false }
            return expected == "電腦版" ? pill.label.hasSuffix(" 電腦版") : !pill.label.contains("電腦版")
        }
    }

    /// Q11: the site mode switch is in the browser's … sheet: one row that offers the other mode and closes the sheet.
    private func chooseMode(_ choice: String, from expected: String) throws {
        try waitForMode(expected)
        let more = app.buttons["browser.more"]
        try wait("The browser's … must be visible and hittable") { self.canTap(more) }
        more.tap()
        let item = app.buttons["browser.more.siteMode"]
        XCTAssertTrue(revealBrowserMoreItem(item, in: app), "The … list must show the site mode")
        try wait("The … sheet must offer the other site mode") { self.canTap(item) }
        // Play browser_to_desktop / browser_to_mobile; 這個網站下次也用… is its hint.
        XCTAssertEqual(item.label, choice == "desktop" ? "換成電腦版" : "換回手機版")
        item.tap()
        try wait("Choosing a site mode closes the … sheet") { !item.exists }
    }

    private func onScreen(_ element: XCUIElement) -> Bool {
        guard element.exists else { return false }
        let frame = element.frame
        return !frame.isEmpty && !frame.isNull && !frame.isInfinite && app.frame.contains(frame)
    }

    private func canTap(_ element: XCUIElement) -> Bool {
        element.exists && element.isEnabled && element.isHittable && onScreen(element)
    }

    private func wait(_ message: String, until condition: @escaping () -> Bool) throws {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
        let result = XCTWaiter.wait(for: [ready], timeout: 10)
        XCTAssertEqual(result, .completed, message)
        guard result == .completed else { throw DriverNotReady() }
    }
    private struct DriverNotReady: Error {}

    private func launch(reset: Bool) {
        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-UITestMode", "-UITestNamespace", namespace, "-WoowSkipOnboarding"]
        if reset { app.launchArguments.append("-UITestResetStorage") }
        app.launch()
        navigateMikaSection("browser", in: app)
    }
}

import XCTest

/// Both editions use these routes. Only isolated UI-test storage and synthetic
/// service metadata are used; no service is opened and no pairing is redeemed.
final class PlayVisualAlignmentUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
        executionTimeAllowance = 180
    }

    override func tearDownWithError() throws { app.terminate() }

    func testSwitcherSelectionAndCloseAtLargestText() {
        launch(large: true)
        openSwitcher()
        let local = app.buttons["bot.serviceTools.local"]
        reveal(local)
        XCTAssertTrue(local.isSelected)
        assertTarget(local)
        let title = app.staticTexts["bot.services.done.title"]
        XCTAssertEqual(title.label, "切換助理／服務")
        XCTAssertLessThanOrEqual(title.frame.maxX, app.buttons["bot.services.done"].frame.minX)
        assertTarget(app.buttons["bot.services.done"])
        capture("switcher-largest-text")
        local.tap()
        XCTAssertTrue(app.buttons["bot.services.done"].waitForNonExistence(timeout: 10))
        openSwitcher()
        app.buttons["bot.services.done"].tap()
        XCTAssertTrue(app.buttons["bot.services.done"].waitForNonExistence(timeout: 10))
    }

    func testUnverifiedServicesStayHiddenWithExplicitManagement() {
        launch()
        openSwitcher()
        for name in ["Synthetic service with a long name for layout", "Second synthetic service"] {
            tap("bot.services.add")
            let nameField = app.textFields["bot.add.name"]
            reveal(nameField)
            nameField.tap()
            nameField.typeText(name + "\n")
            let address = app.textFields["bot.add.address"]
            reveal(address)
            address.tap()
            address.typeText("https://visual-fixture.invalid\n")
            tap("bot.add.save")
            XCTAssertTrue(app.buttons["bot.add.save"].waitForNonExistence(timeout: 10))
        }
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bot.service.' AND identifier ENDSWITH '.open'"))
        XCTAssertEqual(rows.count, 0, "Saving an origin alone does not verify a service")
        tap("bot.services.saved")
        let removals = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bot.savedService.' AND identifier ENDSWITH '.remove'"))
        XCTAssertEqual(removals.count, 2, "Hidden records remain available through explicit management")
        for button in removals.allElementsBoundByIndex {
            reveal(button)
            assertTarget(button, minimum: 48)
            XCTAssertTrue(button.label.contains("service"))
        }
        capture("saved-service-management")
        reveal(removals.firstMatch)
        removals.firstMatch.tap()
        XCTAssertTrue(app.buttons["bot.retire.confirm"].waitForExistence(timeout: 10))
        tap("bot.retire.cancel")
        XCTAssertEqual(removals.count, 2, "Cancelling removal preserves both named services")
        tap("bot.savedServices.close")
        XCTAssertEqual(rows.count, 0, "Managing records must not reopen or verify them")
        tap("bot.services.saved")
        XCTAssertEqual(removals.count, 2)
    }

    func testAddServiceCancelRemainsReachableWithKeyboard() {
        launch(english: true)
        openSwitcher()
        tap("bot.services.add")
        let field = app.textFields["bot.add.name"]
        reveal(field)
        field.tap()
        field.typeText("Unsaved synthetic service")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
        tap("bot.add.cancel")
        XCTAssertTrue(field.waitForNonExistence(timeout: 10))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bot.service.' AND identifier ENDSWITH '.open'")).count, 0)
        assertTarget(app.buttons["bot.services.done"])
    }

    func testSettingsHomeAtLargestText() {
        checkSettings(large: true, english: false)
    }

    func testSettingsHomeInEnglish() {
        checkSettings(large: false, english: true)
    }

    func testInboxRobotGroupKeepsSearchReachableWhenCollapsed() {
        launch()
        enterChat(in: app)
        let draft = chatDraftControl(in: app)
        XCTAssertTrue(draft.waitForExistence(timeout: 10))
        draft.tap()
        draft.typeText("visual-synthetic-draft")
        openInbox(in: app)
        let section = app.buttons["bot.history.robotSection"]
        reveal(section)
        assertTarget(section)
        XCTAssertEqual(section.label, "機器人")
        XCTAssertEqual(section.value as? String, "已展開")
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bot.draft.'"))
        XCTAssertEqual(rows.count, 1)
        section.tap()
        XCTAssertEqual(section.value as? String, "已收合")
        XCTAssertEqual(rows.count, 0)
        let search = app.textFields["bot.history.search"]
        search.tap()
        search.typeText("visual-synthetic-draft\n")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 10), "Search bypasses the collapsed category")
        tap("bot.history.search.clear")
        XCTAssertTrue(section.waitForExistence(timeout: 10))
        XCTAssertEqual(section.value as? String, "已收合")
        XCTAssertEqual(rows.count, 0)
        reveal(section)
        section.tap()
        XCTAssertEqual(rows.count, 1)
        let bell = app.buttons["bot.history.notifications"]
        if bell.exists {
            XCTAssertGreaterThan(bell.frame.minX, app.frame.midX)
            XCTAssertLessThanOrEqual(bell.frame.maxX, app.buttons["bot.history.new"].frame.minX)
        }
        capture("inbox-robot-section")
    }

    private func checkSettings(large: Bool, english: Bool) {
        launch(large: large, english: english)
        navigateMikaSection("settings", in: app)
        let fix = app.buttons["settings.status.fix"]
        reveal(fix)
        assertTarget(fix)
        capture(large ? "settings-largest-text" : "settings-english")
        for id in ["settings.modelJump", "settings.appearance", "settings.notifications", "settings.memoryJump", "settings.advanced", "settings.about"] {
            let row = app.buttons[id]
            reveal(row)
            assertTarget(row, minimum: 48)
            XCTAssertFalse(row.label.isEmpty)
        }
        tap("settings.appearance")
        XCTAssertTrue(app.buttons["selfConfiguration.appearance.system"].waitForExistence(timeout: 10))
        let bar = app.navigationBars.firstMatch
        let back = bar.buttons.matching(NSPredicate(format: "identifier != 'section.back'")).firstMatch
        XCTAssertTrue(back.isHittable)
        back.tap()
        XCTAssertTrue(app.scrollViews["settings.home.scroll"].waitForExistence(timeout: 10))
        tap("settings.status.fix")
        XCTAssertTrue(app.buttons["models.role.main"].waitForExistence(timeout: 10))
    }

    private func launch(large: Bool = false, english: Bool = false) {
        app.launchArguments = ["-AppleLanguages", english ? "(en)" : "(zh-Hant)", "-AppleLocale", english ? "en_US" : "zh_TW",
                               "-UITestMode", "-UITestNamespace", UUID().uuidString, "-UITestResetStorage", "-WoowSkipOnboarding"]
        if large { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launchEnvironment = [:]
        app.launch()
    }

    private func openSwitcher() {
        openInbox(in: app)
        tap("bot.serviceSwitcher")
        XCTAssertTrue(app.buttons["bot.services.done"].waitForExistence(timeout: 10))
    }

    private func reveal(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        revealLearningElement(element, in: app)
        XCTAssertTrue(element.isHittable)
    }

    private func tap(_ id: String) {
        let button = app.buttons[id]
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        if !button.isHittable { reveal(button) }
        button.tap()
    }

    private func assertTarget(_ element: XCUIElement, minimum: CGFloat = 44) {
        XCTAssertTrue(element.isHittable)
        XCTAssertGreaterThanOrEqual(element.frame.height, minimum)
        XCTAssertGreaterThanOrEqual(element.frame.width, minimum)
        XCTAssertGreaterThanOrEqual(element.frame.minX, app.frame.minX)
        XCTAssertLessThanOrEqual(element.frame.maxX, app.frame.maxX)
    }

    private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}

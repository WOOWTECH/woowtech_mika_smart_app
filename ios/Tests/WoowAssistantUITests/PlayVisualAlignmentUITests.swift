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

    func testLongServiceRowsHaveSeparateManagementTargets() {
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
        XCTAssertEqual(rows.count, 2)
        for row in rows.allElementsBoundByIndex {
            reveal(row)
            assertTarget(row, minimum: 48)
            XCTAssertFalse(row.isSelected)
            let menu = app.buttons[String(row.identifier.dropLast(5)) + ".menu"]
            assertTarget(menu, minimum: 48)
            XCTAssertLessThanOrEqual(row.frame.maxX, menu.frame.minX + 1)
            XCTAssertFalse((menu.value as? String ?? "").isEmpty, "VoiceOver identifies the service managed by this button")
        }
        capture("switcher-service-rows")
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

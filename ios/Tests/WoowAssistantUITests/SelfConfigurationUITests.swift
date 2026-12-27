import XCTest

final class SelfConfigurationUITests: XCTestCase {
    private let app = XCUIApplication()
    private let namespace = UUID().uuidString
    override func setUpWithError() throws { continueAfterFailure = false; executionTimeAllowance = 240 }
    override func tearDownWithError() throws { app.terminate() }

    /// Settings › 語言與外觀 is Play's single-choice list. The assistant does
    /// not change it unless 允許渥屋助理改自己的設定 is turned on.
    func testManualAppearanceChoicePersistsWithoutModelPermission() {
        launch()
        let rows = [("system", "跟隨系統"), ("light", "一直淺色"), ("dark", "一直深色")]
        for (value, title) in rows {
            let row = app.buttons["selfConfiguration.appearance." + value]
            revealLearningElement(row, in: app)
            XCTAssertTrue(row.label.hasPrefix(title), value)
        }
        assertSelected("system")
        XCTAssertTrue(app.buttons["selfConfiguration.appearance.system"].label.contains("裝置是淺色就淺色，深色就深色"))
        // The scheme the page really renders with, not only the selected row.
        let applied = app.staticTexts["selfConfiguration.appliedScheme"]
        XCTAssertTrue(applied.waitForExistence(timeout: 5))
        let systemScheme = applied.label
        for (value, scheme) in [("dark", "dark"), ("light", "light"), ("system", systemScheme), ("dark", "dark")] {
            let row = app.buttons["selfConfiguration.appearance." + value]
            revealLearningElement(row, in: app); row.tap()
            assertSelected(value)
            let rendered = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", scheme), object: applied)
            XCTAssertEqual(XCTWaiter.wait(for: [rendered], timeout: 5), .completed, value)
        }
        app.terminate(); launch()
        assertSelected("dark")
        XCTAssertEqual(app.staticTexts["selfConfiguration.appliedScheme"].label, "dark", "dark survives relaunch")
    }

    /// Large text still has separate, tappable settings rows and a usable selected control.
    func testSettingsRowsAndAppearanceSelectionAtAccessibilitySize() {
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW",
                               "-UITestMode", "-UITestNamespace", namespace, "-UITestResetStorage", "-WoowSkipOnboarding",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        navigateMikaSection("settings", in: app)
        for id in ["settings.modelJump", "settings.taskRun", "settings.appearance", "settings.notifications"] {
            let row = app.buttons[id]
            revealLearningElement(row, in: app)
            XCTAssertTrue(row.isHittable, id)
            XCTAssertGreaterThanOrEqual(row.frame.height, 44, id)
            XCTAssertFalse(row.label.isEmpty, id)
        }
        let appearance = app.buttons["settings.appearance"]
        revealLearningElement(appearance, in: app); appearance.tap()
        assertSelected("system")
        let dark = app.buttons["selfConfiguration.appearance.dark"]
        revealLearningElement(dark, in: app)
        XCTAssertTrue(dark.isHittable)
        XCTAssertGreaterThanOrEqual(dark.frame.height, 44)
        dark.tap()
        assertSelected("dark")
    }

    /// 設定 › 任務執行 › 允許渥屋助理改自己的設定 (Play B4e): off by default,
    /// and the user's choice survives a relaunch.
    func testAssistantSettingsSwitchIsOffByDefaultAndPersists() {
        openTaskRun()
        let toggle = app.switches["settings.selfConfig"].firstMatch
        revealLearningElement(toggle, in: app)
        XCTAssertEqual(toggle.value as? String, "0", "off by default, like Play")
        XCTAssertTrue(toggle.label.contains("允許渥屋助理改自己的設定"))
        XCTAssertTrue(toggle.label.contains("外觀"), "the caption names what the assistant may change")
        XCTAssertGreaterThanOrEqual(toggle.frame.height, 44)
        toggle.tap()
        let on = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [on], timeout: 5), .completed)
        app.terminate()
        openTaskRun()
        let reopened = app.switches["settings.selfConfig"].firstMatch
        revealLearningElement(reopened, in: app)
        XCTAssertEqual(reopened.value as? String, "1", "the choice survives a relaunch")
    }

    private func openTaskRun() {
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW",
                               "-UITestMode", "-UITestNamespace", namespace, "-WoowSkipOnboarding"]
        app.launch()
        navigateMikaSection("settings", in: app)
        let row = app.buttons["settings.taskRun"]
        revealLearningElement(row, in: app)
        XCTAssertTrue(row.label.contains("任務執行"))
        row.tap()
    }

    private func assertSelected(_ value: String) {
        let row = app.buttons["selfConfiguration.appearance." + value]
        revealLearningElement(row, in: app)
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: row)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed, value)
    }

    private func launch() {
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW",
                               "-UITestMode", "-UITestNamespace", namespace, "-WoowSkipOnboarding"]
        app.launch()
        navigateMikaSection("settings", in: app)
        let link = app.buttons["settings.appearance"]
        revealLearningElement(link, in: app); link.tap()
    }
}

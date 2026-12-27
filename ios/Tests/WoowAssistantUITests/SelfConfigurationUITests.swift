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
        XCTAssertTrue(toggle.label.contains("外觀、螢幕常亮"), "the caption names what the assistant may change, like Play")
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

    /// 自主模式 under 做事方式 (Play B4a, DuringWorkScreen with AutonomyCopy): the
    /// first row of 任務執行, without an icon, off by default; its caption says
    /// paying always asks first, and the choice survives a relaunch.
    func testAutonomousModeFollowsPlay() {
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW",
                               "-UITestMode", "-UITestNamespace", namespace, "-WoowSkipOnboarding"]
        app.launch()
        navigateMikaSection("settings", in: app)
        let row = app.buttons["settings.taskRun"]
        revealLearningElement(row, in: app)
        XCTAssertTrue(row.label.contains("自主模式、螢幕常亮與步數上限"), row.label)
        row.tap()

        let group = app.staticTexts["做事方式"]
        XCTAssertTrue(group.waitForExistence(timeout: 5), "Play's group label")
        let toggle = app.switches["settings.autonomous"].firstMatch
        revealLearningElement(toggle, in: app)
        XCTAssertEqual(toggle.value as? String, "0", "off by default, like Play")
        XCTAssertTrue(toggle.label.contains("自主模式"))
        XCTAssertTrue(toggle.label.contains("付款不論開關，一律先問你"), "paying still asks first, like Play's store build")
        XCTAssertGreaterThanOrEqual(toggle.frame.height, 44)
        let keep = app.switches["settings.keepScreenOn"].firstMatch
        revealLearningElement(keep, in: app)
        XCTAssertLessThan(group.frame.minY, toggle.frame.minY)
        XCTAssertLessThan(toggle.frame.minY, keep.frame.minY, "自主模式 comes before 螢幕保持常亮, like Play")
        revealLearningElement(toggle, in: app)
        toggle.tap()
        let on = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [on], timeout: 5), .completed)
        XCTAssertEqual(app.switches["settings.keepScreenOn"].firstMatch.value as? String, "1", "the other rows do not change")
        XCTAssertEqual(app.switches["settings.selfConfig"].firstMatch.value as? String, "0")

        app.terminate()
        openTaskRun()
        let reopened = app.switches["settings.autonomous"].firstMatch
        revealLearningElement(reopened, in: app)
        XCTAssertEqual(reopened.value as? String, "1", "the choice survives a relaunch")
        reopened.tap()
        let off = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "0"), object: reopened)
        XCTAssertEqual(XCTWaiter.wait(for: [off], timeout: 5), .completed)
    }

    /// 螢幕保持常亮 and 每個任務的步數上限 (Play B4b, B4c): on and 不限制 by
    /// default; a preset applies when picked, a typed 1–500 with 使用, and
    /// both survive a relaunch.
    func testKeepScreenOnAndStepLimitFollowPlay() {
        openTaskRun()
        let keep = app.switches["settings.keepScreenOn"].firstMatch
        revealLearningElement(keep, in: app)
        XCTAssertEqual(keep.value as? String, "1", "on by default, like Play")
        XCTAssertTrue(keep.label.contains("螢幕保持常亮") && keep.label.contains("任務進行時螢幕不熄滅"))
        XCTAssertGreaterThanOrEqual(keep.frame.height, 44)
        keep.tap()
        let off = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "0"), object: keep)
        XCTAssertEqual(XCTWaiter.wait(for: [off], timeout: 5), .completed)

        let limit = app.buttons["settings.stepLimit"]
        revealLearningElement(limit, in: app)
        XCTAssertTrue(limit.label.contains("每個任務的步數上限") && limit.label.contains("不限制"), limit.label)
        XCTAssertGreaterThanOrEqual(limit.frame.height, 44)
        limit.tap()
        let unlimited = app.buttons["settings.stepLimit.off"]
        XCTAssertTrue(unlimited.waitForExistence(timeout: 5))
        XCTAssertTrue(unlimited.isSelected, "不限制 is chosen by default")
        XCTAssertTrue(app.staticTexts["關著表示不限制。到達上限時任務會停下，並說明停在哪一步。"].exists)
        for steps in [30, 60, 120, 240] {
            XCTAssertTrue(app.buttons["settings.stepLimit.\(steps)"].label.contains("\(steps) 步"), "\(steps)")
        }
        app.buttons["settings.stepLimit.60"].tap()
        expectLabel(of: limit, containing: "60 步")

        limit.tap()
        let field = app.textFields["settings.stepLimit.custom"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["settings.stepLimit.60"].isSelected)
        let apply = app.buttons["settings.stepLimit.apply"]
        XCTAssertFalse(apply.isEnabled, "使用 waits for a number")
        field.tap(); field.typeText("600")
        XCTAssertTrue(app.staticTexts["settings.stepLimit.invalid"].waitForExistence(timeout: 5), "600 is more than 500")
        XCTAssertFalse(apply.isEnabled)
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3) + "75")
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: apply)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 5), .completed)
        apply.tap()
        expectLabel(of: limit, containing: "75 步")

        app.terminate()
        openTaskRun()
        let keepAgain = app.switches["settings.keepScreenOn"].firstMatch
        revealLearningElement(keepAgain, in: app)
        XCTAssertEqual(keepAgain.value as? String, "0", "keep-screen-on survives a relaunch")
        let limitAgain = app.buttons["settings.stepLimit"]
        revealLearningElement(limitAgain, in: app)
        XCTAssertTrue(limitAgain.label.contains("75 步"), "the step limit survives a relaunch")
        limitAgain.tap()
        let fieldAgain = app.textFields["settings.stepLimit.custom"]
        XCTAssertTrue(fieldAgain.waitForExistence(timeout: 5))
        XCTAssertEqual(fieldAgain.value as? String, "75", "a typed limit shows in the field")
        app.buttons["settings.stepLimit.off"].tap()
        expectLabel(of: limitAgain, containing: "不限制")
    }

    private func expectLabel(of element: XCUIElement, containing text: String) {
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", text), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [shown], timeout: 5), .completed, text)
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

import XCTest

/// Both editions use these routes. Only isolated UI-test storage and synthetic
/// pairing input are used; no service is opened and no pairing is redeemed.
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

    /// Play 0.1.37-play.10: 新增服務 opens BotWebEntryActivity itself — no choice dialog, no name/LAN form.
    func testAddServiceOpensPlayEntryAndCancelKeepsListEmpty() {
        launch()
        openSwitcher()
        tap("bot.services.add")
        XCTAssertTrue(app.textFields["bot.webPair.address"].waitForExistence(timeout: 15))
        for id in ["bot.webPair.email", "bot.webPair.useLink", "bot.webPair.scan", "bot.webPair.useCode", "bot.webPair.close"] {
            XCTAssertTrue(app.buttons[id].exists, id)
        }
        for id in ["bot.webPair.link", "bot.webPair.code"] { XCTAssertTrue(app.secureTextFields[id].exists, id) }
        for id in ["bot.add.web", "bot.add.scanPair", "bot.add.manualPair", "bot.add.cancel",
                   "bot.add.name", "bot.add.address", "bot.add.lan", "bot.add.save", "bot.webPair.paste"] {
            XCTAssertFalse(app.descendants(matching: .any)[id].firstMatch.exists, "Not in the Play entry: \(id)")
        }
        capture("website-pairing-methods")
        tap("bot.webPair.close")
        XCTAssertTrue(app.textFields["bot.webPair.address"].waitForNonExistence(timeout: 10))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bot.service.' AND identifier ENDSWITH '.open'")).count, 0)
        XCTAssertFalse(app.buttons["bot.services.saved"].exists, "Cancelling does not create even a hidden record")
        XCTAssertTrue(app.buttons["bot.serviceTools.local"].isSelected)
    }

    func testNativeManualPairingCancelRemainsReachableWithKeyboard() {
        launch(english: true, pairingDiagnostics: true)
        openSwitcher()
        tap("bot.services.add")
        let scroll = app.scrollViews["bot.nativePair.scroll"]
        XCTAssertTrue(scroll.waitForExistence(timeout: 15))
        let origin = app.textFields["bot.nativePair.origin"]
        reveal(origin)
        origin.tap()
        origin.typeText("https://visual-fixture.invalid")
        tap("bot.nativePair.keyboardDone")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 10))
        let code = app.secureTextFields["bot.nativePair.code"]
        reveal(code)
        code.tap()
        code.typeText("23456789ABCD") // Synthetic; never submitted or confirmed.
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["bot.nativePair.confirm"].exists)
        let counts = app.staticTexts["bot.nativePair.attemptCounts"].firstMatch
        XCTAssertTrue(counts.waitForExistence(timeout: 10))
        XCTAssertEqual(counts.label, "authPair=0 legacyPair=0")
        assertTarget(app.buttons["bot.nativePair.cancel"])
        tap("bot.nativePair.cancel")
        XCTAssertTrue(scroll.waitForNonExistence(timeout: 10))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bot.service.' AND identifier ENDSWITH '.open'")).count, 0)
        XCTAssertFalse(app.buttons["bot.services.saved"].exists)
        assertTarget(app.buttons["bot.services.done"])
        tap("bot.services.add")
        XCTAssertTrue(counts.waitForExistence(timeout: 10))
        XCTAssertEqual(counts.label, "authPair=0 legacyPair=0", "Cancelling must not initiate a pairing POST")
        tap("bot.nativePair.cancel")
    }

    #if DEBUG && targetEnvironment(simulator)
    func testLegacyRecordsStayHiddenAfterCancelledRemovalAndRelaunch() {
        let namespace = UUID().uuidString
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-WoowSkipOnboarding",
                               "-UITestMode", "-UITestNamespace", namespace, "-UITestResetStorage",
                               "-UITestLegacyServicesFixture", "-UITestLegacyServicesSeed"]
        app.launchEnvironment = [:]
        app.launch()
        let records = [
            (id: "C8C2FC44-215B-42CD-93A1-3AA5F88850E1", name: "Legacy web fixture", origin: "https://legacy-web.invalid"),
            (id: "C8C2FC44-215B-42CD-93A1-3AA5F88850E2", name: "Legacy native fixture", origin: "https://legacy-native.invalid")
        ]
        func assertVisibility() {
            XCTAssertFalse(app.buttons["bot.service.\(records[0].id).open"].exists)
            XCTAssertFalse(app.buttons["bot.service.\(records[0].id).menu"].exists)
            XCTAssertFalse(app.buttons["bot.service.\(records[1].id).open"].exists)
            XCTAssertFalse(app.buttons["bot.service.\(records[1].id).menu"].exists)
            XCTAssertTrue(app.buttons["bot.serviceTools.local"].isSelected)
            XCTAssertTrue(app.buttons["bot.services.saved"].exists)
        }
        func assertSaved() {
            XCTAssertTrue(app.buttons["bot.savedServices.close"].waitForExistence(timeout: 10))
            let rows = app.descendants(matching: .any).matching(NSPredicate(
                format: "identifier BEGINSWITH 'bot.savedService.' AND NOT (identifier ENDSWITH '.remove') AND NOT (identifier ENDSWITH '.restore')"))
            XCTAssertEqual(Set(rows.allElementsBoundByIndex.map(\.identifier)), Set(records.map { "bot.savedService.\($0.id)" }))
            XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bot.savedService.' AND identifier ENDSWITH '.remove'")).count, records.count)
            XCTAssertTrue(app.buttons["bot.savedService.\(records[0].id).restore"].exists)
            XCTAssertFalse(app.buttons["bot.savedService.\(records[1].id).restore"].exists)
            XCTAssertFalse(app.staticTexts["bot.savedServices.error"].exists)
            XCTAssertFalse(app.staticTexts["bot.savedServices.empty"].exists)
            for record in records {
                let row = app.descendants(matching: .any)["bot.savedService.\(record.id)"].firstMatch
                XCTAssertTrue(row.waitForExistence(timeout: 10))
                XCTAssertTrue(row.label.contains(record.name), "The saved name must survive unchanged")
                XCTAssertTrue(row.label.contains(record.origin), "The saved origin must survive unchanged")
                XCTAssertTrue(app.buttons["bot.savedService.\(record.id).remove"].exists)
            }
        }

        openSwitcher()
        assertVisibility()
        tap("bot.services.saved")
        assertSaved()
        for record in records {
            tap("bot.savedService.\(record.id).remove")
            XCTAssertTrue(app.buttons["bot.retire.confirm"].waitForExistence(timeout: 10))
            let title = app.staticTexts["刪除 \(record.name)"].firstMatch
            XCTAssertTrue(title.waitForExistence(timeout: 10))
            tap("bot.retire.cancel")
            XCTAssertTrue(app.buttons["bot.retire.confirm"].waitForNonExistence(timeout: 10))
            XCTAssertTrue(title.waitForNonExistence(timeout: 10))
            assertSaved()
        }
        tap("bot.savedServices.close")
        XCTAssertTrue(app.buttons["bot.savedServices.close"].waitForNonExistence(timeout: 10))
        assertVisibility()

        app.terminate()
        // Same namespace, with neither seed nor reset: missing persisted data must fail the test.
        app.launchArguments.removeAll { $0 == "-UITestLegacyServicesSeed" || $0 == "-UITestResetStorage" }
        app.launch()
        openSwitcher()
        assertVisibility()
        tap("bot.services.saved")
        assertSaved()
        capture("legacy-saved-services-after-relaunch")
        // This case proves UI visibility and persistence, not absence of network verification.
    }
    func testLegacyWebProfileRequiresExplicitRestoreAndSurvivesRelaunch() {
        let namespace = UUID().uuidString
        let webID = "C8C2FC44-215B-42CD-93A1-3AA5F88850E1"
        let nativeID = "C8C2FC44-215B-42CD-93A1-3AA5F88850E2"
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-WoowSkipOnboarding",
                               "-UITestMode", "-UITestNamespace", namespace, "-UITestResetStorage",
                               "-UITestLegacyServicesFixture", "-UITestLegacyServicesSeed"]
        app.launchEnvironment = [:]; app.launch(); openSwitcher()
        XCTAssertFalse(app.buttons["bot.service.\(webID).open"].exists)
        tap("bot.services.saved")
        tap("bot.savedService.\(webID).restore")
        XCTAssertFalse(app.buttons["bot.savedService.\(webID).restore"].exists)
        tap("bot.savedServices.close")
        XCTAssertTrue(app.buttons["bot.service.\(webID).open"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["bot.service.\(nativeID).open"].exists)
        app.terminate()
        app.launchArguments.removeAll { $0 == "-UITestLegacyServicesSeed" || $0 == "-UITestResetStorage" }
        app.launch(); openSwitcher()
        XCTAssertTrue(app.buttons["bot.service.\(webID).open"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["bot.service.\(nativeID).open"].exists)
        XCTAssertFalse(app.webViews["bot.webview"].exists)
    }
    #endif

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
        for id in ["settings.modelJump", "settings.appearance", "settings.notifications", "settings.memoryJump", "settings.privacyPolicy", "settings.advanced", "settings.about"] {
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

    private func launch(large: Bool = false, english: Bool = false, pairingDiagnostics: Bool = false) {
        app.launchArguments = ["-AppleLanguages", english ? "(en)" : "(zh-Hant)", "-AppleLocale", english ? "en_US" : "zh_TW",
                               "-UITestMode", "-UITestNamespace", UUID().uuidString, "-UITestResetStorage", "-WoowSkipOnboarding"]
        if large { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        if pairingDiagnostics { app.launchArguments += ["-UITestNativePairDiagnostics", "-UITestNativePairSynthetic"] }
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

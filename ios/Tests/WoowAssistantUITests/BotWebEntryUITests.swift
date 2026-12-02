import XCTest

/// UI-only synthetic input. Cancels before creating a profile or loading a site.
final class BotWebEntryUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false; executionTimeAllowance = 180 }

    func testManualWebsitePairingCancellationKeepsRegistryEmptyWithKeyboard() {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-UITestMode",
                               "-UITestNamespace", UUID().uuidString, "-UITestResetStorage", "-WoowSkipOnboarding"]
        app.launchEnvironment = [:]; app.launch()
        defer { app.terminate() }
        openInbox(in: app); app.buttons["bot.serviceSwitcher"].tap()
        XCTAssertTrue(app.buttons["bot.services.add"].waitForExistence(timeout: 10))
        app.buttons["bot.services.add"].tap(); app.buttons["bot.add.manualPair"].tap()
        let address = app.textFields["bot.webPair.address"]
        XCTAssertTrue(address.waitForExistence(timeout: 15))
        XCTAssertFalse(app.scrollViews["bot.nativePair.scroll"].exists)
        address.tap(); address.typeText("https://synthetic.example.invalid")
        app.buttons["bot.webPair.keyboardDone"].tap()
        let code = app.secureTextFields["bot.webPair.code"]
        code.tap(); code.typeText("23456789ABCD")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
        app.buttons["bot.webPair.keyboardDone"].tap()
        app.buttons["bot.webPair.useCode"].tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        XCTAssertFalse(app.webViews["bot.webview"].exists)
        alert.buttons["Cancel"].tap()
        XCTAssertFalse(app.buttons["bot.webPair.useCode"].isEnabled, "Cancellation consumes the in-memory input")
        app.buttons["bot.webPair.close"].tap()
        XCTAssertTrue(app.buttons["bot.services.add"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["bot.services.saved"].exists)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bot.service.' AND identifier ENDSWITH '.open'")).count, 0)
    }

    func testPairingAndEmailChoicesShowDestinationBeforeOpening() {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-UITestMode",
                               "-UITestNamespace", UUID().uuidString, "-UITestResetStorage", "-WoowSkipOnboarding"]
        app.launchEnvironment = [:]
        app.launch()
        defer { app.terminate() }
        openInbox(in: app)
        app.buttons["bot.serviceSwitcher"].tap()
        XCTAssertTrue(app.buttons["bot.services.add"].waitForExistence(timeout: 10))
        app.buttons["bot.services.add"].tap()
        XCTAssertTrue(app.buttons["bot.add.web"].waitForExistence(timeout: 10))
        app.buttons["bot.add.web"].tap()
        let address = app.textFields["bot.webPair.address"]
        XCTAssertTrue(address.waitForExistence(timeout: 10))
        XCTAssertTrue(app.secureTextFields["bot.webPair.link"].exists)
        XCTAssertTrue(app.secureTextFields["bot.webPair.code"].exists)
        XCTAssertTrue(app.buttons["bot.webPair.email"].exists)
        address.tap(); address.typeText("https://synthetic.example.invalid")
        app.buttons["bot.webPair.email"].tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        XCTAssertTrue(alert.staticTexts["https://synthetic.example.invalid\nThe website handles its own sign-in and may require pairing again."].exists)
        alert.buttons["Cancel"].tap()
        XCTAssertFalse(app.webViews["bot.webview"].exists)
    }
}

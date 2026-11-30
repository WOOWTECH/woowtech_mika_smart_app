import XCTest

/// A synthetic manual invitation only; this does not validate a real camera
/// or prove that an actual server received zero requests.
final class BotNativePairingUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
        executionTimeAllowance = 180
    }

    override func tearDownWithError() throws { app.terminate() }

    func testManualConfirmationCancelDoesNotAddService() {
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-UITestMode",
                               "-UITestNamespace", UUID().uuidString, "-UITestResetStorage", "-WoowSkipOnboarding",
                               "-UITestNativePairDiagnostics"]
        app.launchEnvironment = [:]
        app.launch()
        openInbox(in: app)
        tap("bot.serviceSwitcher")
        tap("bot.services.add")
        tap("bot.add.manualPair")

        let origin = app.textFields["bot.nativePair.origin"]
        XCTAssertTrue(origin.waitForExistence(timeout: 15))
        origin.tap()
        origin.typeText("https://bot.example.com")
        let code = app.secureTextFields["bot.nativePair.code"]
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        code.tap()
        code.typeText("23456789ABCD")
        tap("bot.nativePair.manual")
        XCTAssertTrue(app.staticTexts["https://bot.example.com"].waitForExistence(timeout: 10))
        tap("bot.nativePair.confirmCancel")
        let counts = app.staticTexts["bot.nativePair.attemptCounts"].firstMatch
        XCTAssertTrue(counts.waitForExistence(timeout: 10))
        XCTAssertEqual(counts.label, "authPair=0 legacyPair=0")
        tap("bot.nativePair.cancel")
        XCTAssertTrue(app.buttons["bot.services.add"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["https://bot.example.com"].exists)
        tap("bot.services.done")
        tap("bot.serviceSwitcher")
        XCTAssertTrue(app.buttons["bot.services.add"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["https://bot.example.com"].exists)
    }

    private func tap(_ identifier: String) {
        let button = app.buttons[identifier].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 15), "Missing \(identifier)")
        XCTAssertTrue(button.isHittable, "Not hittable: \(identifier)")
        button.tap()
    }
}

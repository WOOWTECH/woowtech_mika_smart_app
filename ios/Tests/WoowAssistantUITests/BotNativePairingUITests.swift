import XCTest

/// Synthetic invitations only; this does not validate a real camera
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
        reveal(origin)
        origin.tap()
        origin.typeText("https://bot.example.com")
        let code = app.secureTextFields["bot.nativePair.code"]
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        reveal(code)
        code.tap()
        code.typeText("23456789ABCD")
        tap("bot.nativePair.manual")
        XCTAssertTrue(app.staticTexts["https://bot.example.com"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["bot.nativePair.continue"].exists)
        let counts = app.staticTexts["bot.nativePair.attemptCounts"].firstMatch
        XCTAssertTrue(counts.waitForExistence(timeout: 10))
        XCTAssertEqual(counts.label, "authPair=0 legacyPair=0")
        tap("bot.nativePair.confirmCancel")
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

    func testLinkRequiresConfirmationAndRejectsUnsupportedInvitation() {
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-UITestMode",
                               "-UITestNamespace", UUID().uuidString, "-UITestResetStorage", "-WoowSkipOnboarding",
                               "-UITestNativePairDiagnostics"]
        app.launchEnvironment = [:]
        app.launch()
        openInbox(in: app)
        tap("bot.serviceSwitcher")
        tap("bot.services.add")
        tap("bot.add.manualPair")

        XCTAssertTrue(app.descendants(matching: .any)["bot.nativePair.scannerCard"].firstMatch.waitForExistence(timeout: 15))
        let link = app.secureTextFields["bot.nativePair.link"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 15))
        reveal(link)
        link.tap()
        // Synthetic, never issued by a server. Typing exercises the same path
        // as the system Paste action without reading the device clipboard.
        link.typeText("https://bot.example.com/pair#code=23456789ABCD")
        tap("bot.nativePair.useLink")
        XCTAssertTrue(app.staticTexts["https://bot.example.com"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["bot.nativePair.continue"].exists)
        let counts = app.staticTexts["bot.nativePair.attemptCounts"].firstMatch
        XCTAssertTrue(counts.waitForExistence(timeout: 10))
        XCTAssertEqual(counts.label, "authPair=0 legacyPair=0")
        tap("bot.nativePair.confirmCancel")
        reveal(counts)
        XCTAssertEqual(counts.label, "authPair=0 legacyPair=0")

        reveal(link)
        link.tap()
        link.typeText("https://bot.example.com/pair#code=23456789ABCD&e2e=unsupported")
        tap("bot.nativePair.useLink")
        XCTAssertTrue(app.staticTexts["bot.nativePair.error"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["bot.nativePair.confirm"].exists)
        XCTAssertFalse(app.buttons["bot.nativePair.continue"].exists)
        reveal(counts)
        XCTAssertEqual(counts.label, "authPair=0 legacyPair=0")
    }

    private func reveal(_ element: XCUIElement) {
        for attempt in 0..<8 {
            if element.isHittable { return }
            if attempt < 4 { app.swipeUp() } else { app.swipeDown() }
        }
        XCTAssertTrue(element.isHittable, "Element must be reachable")
    }

    private func tap(_ identifier: String) {
        let button = app.buttons[identifier].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 15), "Missing \(identifier)")
        reveal(button)
        XCTAssertTrue(button.isHittable, "Not hittable: \(identifier)")
        button.tap()
    }
}

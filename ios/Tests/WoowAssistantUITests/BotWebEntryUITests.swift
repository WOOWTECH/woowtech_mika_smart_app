import XCTest

/// UI-only synthetic input. Cancels before creating a profile or loading a site.
/// The screen is Play 0.1.37-play.10's BotWebEntryActivity (e1606772): 新增服務 opens it directly.
final class BotWebEntryUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false; executionTimeAllowance = 180 }

    private func launch(english: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", english ? "(en)" : "(zh-Hant)", "-AppleLocale", english ? "en_US" : "zh_TW",
                               "-UITestMode", "-UITestNamespace", UUID().uuidString, "-UITestResetStorage", "-WoowSkipOnboarding"]
        app.launchEnvironment = [:]
        app.launch()
        return app
    }

    private func openEntryFromSwitcher(_ app: XCUIApplication) {
        openInbox(in: app)
        app.buttons["bot.serviceSwitcher"].tap()
        XCTAssertTrue(app.buttons["bot.services.add"].waitForExistence(timeout: 10))
        app.buttons["bot.services.add"].tap()
        XCTAssertTrue(app.textFields["bot.webPair.address"].waitForExistence(timeout: 15))
    }

    private var noServices: NSPredicate {
        NSPredicate(format: "identifier BEGINSWITH 'bot.service.' AND identifier ENDSWITH '.open'")
    }

    func testServiceSheetEntryCanCancelReopenAndUseKeyboard() {
        checkRepeatedEntry(fromNewPopover: false)
    }

    func testNewPopoverEntryCanCancelReopenAndUseKeyboard() {
        checkRepeatedEntry(fromNewPopover: true)
    }

    private func checkRepeatedEntry(fromNewPopover: Bool) {
        let app = launch()
        defer { app.terminate() }
        openInbox(in: app)
        for _ in 0..<2 {
            if fromNewPopover {
                app.buttons["bot.history.new"].tap()
                XCTAssertTrue(app.buttons["bot.popover.addService"].waitForExistence(timeout: 10))
                app.buttons["bot.popover.addService"].tap()
            } else {
                app.buttons["bot.serviceSwitcher"].tap()
                XCTAssertTrue(app.buttons["bot.services.add"].waitForExistence(timeout: 10))
                app.buttons["bot.services.add"].tap()
            }
            // Play: the entry itself, never a choice dialog in between.
            let address = app.textFields["bot.webPair.address"]
            XCTAssertTrue(address.waitForExistence(timeout: 15))
            XCTAssertFalse(app.buttons["bot.add.manualPair"].exists)
            address.tap(); address.typeText("https://synthetic.example.invalid")
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
            app.buttons["bot.webPair.keyboardDone"].tap()
            app.buttons["bot.webPair.close"].tap()
            XCTAssertTrue(address.waitForNonExistence(timeout: 10))
            XCTAssertFalse(app.webViews["bot.webview"].exists)
            if fromNewPopover {
                // Play finishes BotServicesActivity before opening the entry: Cancel returns to the inbox.
                XCTAssertTrue(app.buttons["bot.history.new"].waitForExistence(timeout: 10))
                XCTAssertFalse(app.buttons["bot.services.add"].exists)
            } else {
                XCTAssertTrue(app.buttons["bot.services.add"].waitForExistence(timeout: 10))
                XCTAssertFalse(app.buttons["bot.services.saved"].exists)
                XCTAssertEqual(app.buttons.matching(noServices).count, 0)
                app.buttons["bot.services.done"].tap()
                XCTAssertTrue(app.buttons["bot.serviceSwitcher"].waitForExistence(timeout: 10))
            }
        }
    }

    /// Play's order: title, notice, address, email sign-in, then the pairing code (link, scan, code), then Cancel.
    func testEntryFollowsPlayOrderAndWording() {
        let app = launch()
        defer { app.terminate() }
        openEntryFromSwitcher(app)
        let ordered: [XCUIElement] = [
            app.staticTexts["bot.webPair.title"],
            app.staticTexts["The website has its own sign-in. If you are not signed in there, you must sign in or pair on the website to use the workspace."],
            app.textFields["bot.webPair.address"],
            app.staticTexts["Email sign-in"],
            app.buttons["bot.webPair.email"],
            app.secureTextFields["bot.webPair.link"],
            app.buttons["bot.webPair.useLink"],
            app.buttons["bot.webPair.scan"],
            app.secureTextFields["bot.webPair.code"],
            app.buttons["bot.webPair.useCode"],
            app.buttons["bot.webPair.close"],
        ]
        for element in ordered { XCTAssertTrue(element.exists, element.debugDescription) }
        for (upper, lower) in zip(ordered, ordered.dropFirst()) {
            XCTAssertLessThan(upper.frame.minY, lower.frame.minY, "\(upper.identifier) before \(lower.identifier)")
        }
        XCTAssertEqual(app.staticTexts["bot.webPair.title"].label, "Open service website")
        XCTAssertEqual(app.buttons["bot.webPair.email"].label, "Open website for sign-in")
        XCTAssertEqual(app.buttons["bot.webPair.useLink"].label, "Continue with link")
        XCTAssertEqual(app.buttons["bot.webPair.scan"].label, "Scan pairing QR")
        XCTAssertEqual(app.buttons["bot.webPair.useCode"].label, "Continue to website")
        XCTAssertEqual(app.buttons["bot.webPair.close"].label, "Cancel")
        XCTAssertEqual(app.textFields["bot.webPair.address"].label, "Service origin (https://bot.example.com)")
        XCTAssertEqual(app.secureTextFields["bot.webPair.link"].label, "Paste a pairing link")
        XCTAssertEqual(app.secureTextFields["bot.webPair.code"].label, "Pairing code")
        // Play enables these only once there is input.
        XCTAssertFalse(app.buttons["bot.webPair.useLink"].isEnabled)
        XCTAssertFalse(app.buttons["bot.webPair.useCode"].isEnabled)
        XCTAssertTrue(app.buttons["bot.webPair.email"].isEnabled)
        app.buttons["bot.webPair.close"].tap()
    }

    func testEntryUsesPlayTraditionalChineseWording() {
        let app = launch(english: false)
        defer { app.terminate() }
        openEntryFromSwitcher(app)
        XCTAssertEqual(app.staticTexts["bot.webPair.title"].label, "開啟服務網站")
        XCTAssertTrue(app.staticTexts["電子信箱登入"].exists)
        XCTAssertEqual(app.buttons["bot.webPair.email"].label, "開啟網站登入")
        XCTAssertEqual(app.buttons["bot.webPair.useLink"].label, "使用連結繼續")
        XCTAssertEqual(app.buttons["bot.webPair.scan"].label, "掃描配對 QR")
        XCTAssertEqual(app.buttons["bot.webPair.useCode"].label, "繼續至網站")
        XCTAssertEqual(app.textFields["bot.webPair.address"].label, "服務網址（https://bot.example.com）")
        XCTAssertEqual(app.secureTextFields["bot.webPair.link"].label, "貼上配對連結")
        app.buttons["bot.webPair.close"].tap()
    }

    /// Play opens email sign-in without a confirmation; an address that is not an HTTPS origin shows its error instead.
    func testEmailSignInRejectsNonHTTPSOriginWithPlayError() {
        let app = launch()
        defer { app.terminate() }
        openEntryFromSwitcher(app)
        let address = app.textFields["bot.webPair.address"]
        address.tap(); address.typeText("http://synthetic.example.invalid/path")
        app.buttons["bot.webPair.keyboardDone"].tap()
        app.buttons["bot.webPair.email"].tap()
        let error = app.staticTexts["bot.webPair.error"]
        XCTAssertTrue(error.waitForExistence(timeout: 10))
        XCTAssertEqual(error.label, "Enter a name and an HTTPS origin only: no path, sign-in code, credentials, or query.")
        XCTAssertFalse(app.alerts.firstMatch.exists)
        XCTAssertFalse(app.webViews["bot.webview"].exists)
        app.buttons["bot.webPair.close"].tap()
        XCTAssertTrue(app.buttons["bot.services.add"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons.matching(noServices).count, 0)
    }

    func testInvalidPairingLinkShowsPlayErrorAndConsumesInput() {
        let app = launch()
        defer { app.terminate() }
        openEntryFromSwitcher(app)
        let link = app.secureTextFields["bot.webPair.link"]
        link.tap(); link.typeText("not-a-pairing-link")
        app.buttons["bot.webPair.keyboardDone"].tap()
        app.buttons["bot.webPair.useLink"].tap()
        let error = app.staticTexts["bot.webPair.error"]
        XCTAssertTrue(error.waitForExistence(timeout: 10))
        XCTAssertEqual(error.label, "This QR is not a valid pairing link for this service.")
        XCTAssertFalse(app.buttons["bot.webPair.useLink"].isEnabled, "The link is consumed, as in Play")
        app.buttons["bot.webPair.close"].tap()
    }

    func testManualWebsitePairingConfirmationShowsPlayTextAndCancelKeepsRegistryEmpty() {
        let app = launch()
        defer { app.terminate() }
        openEntryFromSwitcher(app)
        XCTAssertFalse(app.scrollViews["bot.nativePair.scroll"].exists)
        let address = app.textFields["bot.webPair.address"]
        address.tap(); address.typeText("https://synthetic.example.invalid")
        app.buttons["bot.webPair.keyboardDone"].tap()
        let code = app.secureTextFields["bot.webPair.code"]
        code.tap(); code.typeText("23456789ABCD")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
        app.buttons["bot.webPair.keyboardDone"].tap()
        app.buttons["bot.webPair.useCode"].tap()
        let alert = app.alerts["Connect to this service?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        // The message is longer than XCUITest's 128-character identifier limit, so match its label.
        let message = "Open the pairing page on https://synthetic.example.invalid? The code will be sent to this website once; its result is shown by the website."
        XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label == %@", message)).firstMatch.exists)
        XCTAssertTrue(alert.buttons["Create new website profile"].exists)
        XCTAssertFalse(app.webViews["bot.webview"].exists)
        alert.buttons["Cancel"].tap()
        XCTAssertFalse(app.buttons["bot.webPair.useCode"].isEnabled, "Cancellation consumes the in-memory input")
        app.buttons["bot.webPair.close"].tap()
        XCTAssertTrue(app.buttons["bot.services.add"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["bot.services.saved"].exists)
        XCTAssertEqual(app.buttons.matching(noServices).count, 0)
    }
}

import XCTest

/// 用 OpenRouter 帳號登入 with the DEBUG sign-in fixture (-UITestAccountSignIn): no page opens and
/// nothing reaches OpenRouter. The fixture buttons stand in for the person approving or declining
/// on OpenRouter's authorize page, and the key it hands over is a dummy string in this test's own
/// Keychain service. A real account is signed in by a person on a device.
final class OpenRouterSignInUITests: XCTestCase {
    private let namespace = UUID().uuidString
    private let shownName = "OpenRouter（帳號登入）"

    override func setUpWithError() throws {
        continueAfterFailure = false
        executionTimeAllowance = 300
    }

    func testOpenRouterExplainsFirstThenADeclineSaysSoAndApprovingSavesASignedInProvider() {
        let app = launch()
        openSettings(in: app)
        openModelSettings(in: app)
        let row = app.buttons["signin.openRouter"]
        revealLearningElement(row, in: app)
        XCTAssertTrue(row.label.contains("一個帳號接幾百個模型，用你自己的餘額"), row.label)
        XCTAssertTrue(tapExpecting(row, app.buttons["signin.start"]))
        // The explanation comes first: nothing starts before 去 OpenRouter 授權.
        XCTAssertEqual(app.staticTexts["signin.title"].label, "用 OpenRouter 帳號登入")
        XCTAssertTrue(app.staticTexts["signin.body"].label.hasPrefix("會打開 OpenRouter 的授權頁。"))
        XCTAssertTrue(app.staticTexts["signin.openRouterNote"].label.contains("OpenRouter 的 Keys 頁面"))
        XCTAssertFalse(app.staticTexts["signin.risk"].exists, "OpenRouter's own sign-in borrows no one's client")
        XCTAssertEqual(app.buttons["signin.start"].label, "去 OpenRouter 授權")
        XCTAssertTrue(app.buttons["signin.useKey"].exists)
        waitLabel(app.staticTexts["signin.fixture"], "Fixture: 0,0")
        attach("openrouter-explanation", app)
        app.buttons["signin.start"].tap()
        waitLabel(app.staticTexts["signin.fixture"], "Fixture: 1,0")
        XCTAssertEqual(app.staticTexts["signin.waiting"].label, "請在瀏覽器裡同意授權，再回到渥屋助理。")
        XCTAssertTrue(app.buttons["signin.cancel"].exists)
        XCTAssertFalse(app.buttons["signin.useKey"].exists, "not while it runs")
        attach("openrouter-waiting", app)
        // Declining on OpenRouter's page says why, and another try can start.
        app.buttons["signin.fixture.refuse"].tap()
        let failed = app.staticTexts["signin.failed"]
        XCTAssertTrue(failed.waitForExistence(timeout: 10))
        XCTAssertEqual(failed.label, "已取消登入。")
        attach("openrouter-declined", app)
        app.buttons["signin.start"].tap()
        waitLabel(app.staticTexts["signin.fixture"], "Fixture: 2,0")
        app.buttons["signin.fixture.approve"].tap()
        // No main model yet: its first model becomes the main one after the consent.
        agreeToModelConsent(in: app)
        XCTAssertTrue(app.navigationBars[shownName].waitForExistence(timeout: 15))
        waitLabel(app.staticTexts["provider.account.status"], "已登入")
        XCTAssertTrue(app.buttons["provider.model.fixture/router-model"].exists)
        XCTAssertTrue(app.buttons["provider.model.fixture/router-mini"].exists)
        XCTAssertFalse(app.buttons["provider.changeKey"].exists, "a signed-in key is not typed over")
        let manage = app.descendants(matching: .any).matching(identifier: "provider.account.manage").firstMatch
        XCTAssertTrue(manage.exists)
        XCTAssertTrue(manage.label.contains("打開 OpenRouter 的 Keys 頁面"), manage.label)
        let note = app.staticTexts["provider.account.note"]
        revealLearningElement(note, in: app, visibility: .readableText)
        XCTAssertTrue(note.label.contains("名為「woowtech agent」的那把"), note.label)
        attach("openrouter-provider", app)
        let signOut = app.buttons["provider.account.signOut"]
        revealLearningElement(signOut, in: app)
        signOut.tap()
        waitLabel(app.staticTexts["provider.account.status"], "已登出")
        // Only this device's key is deleted: the provider and its models stay.
        let signInAgain = app.buttons["provider.account.signIn"]
        XCTAssertTrue(signInAgain.waitForExistence(timeout: 5))
        XCTAssertEqual(signInAgain.label, "去 OpenRouter 授權")
        XCTAssertTrue(note.label.hasPrefix("這台裝置上的 Key 已刪掉。"), note.label)
        XCTAssertTrue(app.buttons["provider.model.fixture/router-model"].exists)
        attach("openrouter-signed-out", app)
        returnFromModelProvider(shownName, in: app)
        let listed = app.buttons["models.provider.OpenRouter"]
        revealLearningElement(listed, in: app)
        XCTAssertTrue(listed.label.contains(shownName) && listed.label.contains("已登出"), listed.label)
        // Signed out, the row opens the explanation again; signing in again keeps the same provider.
        let again = app.buttons["signin.openRouter"]
        if !again.exists, app.buttons["models.addProvider"].exists {
            revealLearningElement(app.buttons["models.addProvider"], in: app)
            app.buttons["models.addProvider"].tap()
        }
        revealLearningElement(again, in: app)
        XCTAssertTrue(tapExpecting(again, app.buttons["signin.start"]))
        app.buttons["signin.start"].tap()
        waitLabel(app.staticTexts["signin.fixture"], "Fixture: 3,0")
        app.buttons["signin.fixture.approve"].tap()
        XCTAssertTrue(app.navigationBars[shownName].waitForExistence(timeout: 15))
        waitLabel(app.staticTexts["provider.account.status"], "已登入")
        returnFromModelProvider(shownName, in: app)
        let main = app.buttons["models.role.main"]
        revealLearningElement(main, in: app)
        XCTAssertTrue(main.label.contains("fixture/router-model"), main.label)
        XCTAssertEqual(app.buttons.matching(identifier: "models.provider.OpenRouter").count, 1, "one provider, signed in again")
    }

    func testUseAnAPIKeyInsteadOpensTheOpenRouterPresetInTheKeyForm() {
        let app = launch()
        openSettings(in: app)
        openModelSettings(in: app)
        let row = app.buttons["signin.openRouter"]
        revealLearningElement(row, in: app)
        XCTAssertTrue(tapExpecting(row, app.buttons["signin.useKey"]))
        app.buttons["signin.useKey"].tap()
        let chip = app.buttons["setup.preset.OpenRouter"]
        XCTAssertTrue(chip.waitForExistence(timeout: 10))
        let chosen = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: chip)
        XCTAssertEqual(XCTWaiter.wait(for: [chosen], timeout: 10), .completed, "the OpenRouter preset is chosen for a typed key")
        XCTAssertFalse(app.buttons["signin.start"].exists, "the sheet has closed")
        attach("openrouter-use-key", app)
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-UITestMode", "-UITestNamespace", namespace,
                               "-WoowSkipOnboarding", "-UITestResetStorage", "-UITestAccountSignIn"]
        app.launch()
        XCTAssertTrue(app.staticTexts["chat.status"].waitForExistence(timeout: 30))
        return app
    }

    private func openSettings(in app: XCUIApplication) {
        navigateMikaSection("settings", in: app)
        XCTAssertTrue(app.staticTexts["settings.status"].waitForExistence(timeout: 10))
    }

    private func waitLabel(_ element: XCUIElement, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", label), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 15), .completed,
                       "\(element.identifier) should read \(label); it reads \(element.exists ? element.label : "nothing")",
                       file: file, line: line)
    }

    private func attach(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

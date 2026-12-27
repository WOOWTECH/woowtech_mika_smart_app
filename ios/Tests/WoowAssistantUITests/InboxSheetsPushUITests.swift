import XCTest

/// A notification tap while the inbox's own 切換助理／服務 sheet is open (BotConversationList). Play's nav.reset leaves every
/// page over the inbox before it opens the notified service; here the sheet closes first and the service's screen then
/// opens over the window. Raised while the inbox's sheet was still up, the service's cover was dropped and the tap showed
/// nothing. DEBUG fixture only: synthetic records, no credentials, no network.
final class InboxSheetsPushUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        executionTimeAllowance = 180
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-WoowSkipOnboarding",
                               "-UITestMode", "-UITestNamespace", UUID().uuidString, "-UITestResetStorage",
                               "-UITestLegacyServicesFixture", "-UITestLegacyServicesSeed", "-UITestLegacyServicesPushTap"]
        app.launch()
    }

    override func tearDownWithError() throws {
        if let run = testRun, run.failureCount > 0, let app {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "failure"; shot.lifetime = .keepAlways
            add(shot)
        }
        app?.terminate()
    }

    private func becomesHittable(_ element: XCUIElement, timeout: TimeInterval = 10) -> Bool {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true"), object: element)
        return XCTWaiter.wait(for: [ready], timeout: timeout) == .completed
    }

    /// The inbox's ⇄ opens the service list sheet; its 完成 marks it.
    private func openServicesSheet() -> XCUIElement {
        openInbox(in: app)
        let switcher = app.buttons["bot.serviceSwitcher"]
        XCTAssertTrue(becomesHittable(switcher), "The inbox's service switcher is shown")
        switcher.tap()
        let done = app.buttons["bot.services.done"]
        XCTAssertTrue(becomesHittable(done), "The service list sheet opens")
        return done
    }

    #if DEBUG && targetEnvironment(simulator)
    func testNotificationTapOverTheInboxServiceSheetOpensTheService() {
        let webID = "C8C2FC44-215B-42CD-93A1-3AA5F88850E1"
        let done = openServicesSheet()
        let deliver = app.buttons["uitest.push.deliver"]
        XCTAssertTrue(becomesHittable(deliver), "The fixture's tap control is shown in the service list sheet")
        deliver.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 10), "The tap leaves the inbox's service list sheet")
        let choiceClose = app.buttons["bot.webProfile.close"]
        XCTAssertTrue(becomesHittable(choiceClose, timeout: 15), "The service's screen opens after the sheet has gone")
        XCTAssertTrue(app.buttons["bot.webProfile.\(webID)"].exists, "It is the notified service's profile choice")
        XCTAssertFalse(deliver.exists)

        // Closing it returns to the inbox; the sheet does not come back by itself, and opens again as usual.
        choiceClose.tap()
        XCTAssertTrue(choiceClose.waitForNonExistence(timeout: 10))
        XCTAssertFalse(app.buttons["bot.services.done"].exists)
        XCTAssertTrue(becomesHittable(inboxShownMarker(in: app)), "Back on the inbox")
        let reopened = openServicesSheet()
        reopened.tap()
        XCTAssertTrue(reopened.waitForNonExistence(timeout: 10))
        XCTAssertTrue(becomesHittable(app.buttons["bot.serviceSwitcher"]))
    }

    /// A second tap after the first service was closed still waits for the sheet: the inbox reported its close, so
    /// nothing is left marked open and nothing is opened twice.
    func testSecondNotificationTapOverTheReopenedSheetOpensTheServiceAgain() {
        for round in 0..<2 {
            let done = openServicesSheet()
            let deliver = app.buttons["uitest.push.deliver"]
            XCTAssertTrue(becomesHittable(deliver), "Round \(round): the fixture's tap control is shown")
            deliver.tap()
            XCTAssertTrue(done.waitForNonExistence(timeout: 10), "Round \(round): the sheet closes")
            let choiceClose = app.buttons["bot.webProfile.close"]
            XCTAssertTrue(becomesHittable(choiceClose, timeout: 15), "Round \(round): the service's screen opens")
            choiceClose.tap()
            XCTAssertTrue(choiceClose.waitForNonExistence(timeout: 10), "Round \(round): the service's screen closes")
        }
    }
    #endif
}

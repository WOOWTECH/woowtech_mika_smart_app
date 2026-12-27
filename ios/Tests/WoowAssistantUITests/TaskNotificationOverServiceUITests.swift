import XCTest

/// A tap on a task notification while a woowtechbot service is shown over the window. Play 0.1.37-play.10 opens the chat
/// with nav.reset in MainActivity, which is singleTask, so the tap also clears the service screen above it and does not
/// resume it (BotResumeEntry). Here the service's full-screen cover closes first and the chat is shown once it has gone.
/// DEBUG fixture only: synthetic service records and a synthetic notification route, no credentials, no network.
final class TaskNotificationOverServiceUITests: XCTestCase {
    private var app: XCUIApplication!
    private let webID = "C8C2FC44-215B-42CD-93A1-3AA5F88850E1"

    override func setUpWithError() throws {
        continueAfterFailure = false
        executionTimeAllowance = 180
        app = XCUIApplication()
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

    #if DEBUG && targetEnvironment(simulator)
    func testTaskNotificationTapOverTheServiceClosesItAndShowsTheChat() {
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-WoowSkipOnboarding",
                               "-UITestMode", "-UITestNamespace", UUID().uuidString, "-UITestResetStorage",
                               "-UITestLegacyServicesFixture", "-UITestLegacyServicesSeed", "-UITestLegacyServicesPushTap",
                               "-UITestLegacyServicesTaskTap"]
        app.launch()

        // The service's screen over the window: the push fixture's tap opens its website profile choice.
        openInbox(in: app)
        navigateMikaSection("settings", in: app)
        let settings = app.navigationBars["設定"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        let push = app.buttons["uitest.push.deliver"]
        XCTAssertTrue(becomesHittable(push), "The fixture's push tap control is shown in the settings sheet")
        push.tap()
        XCTAssertTrue(settings.waitForNonExistence(timeout: 10))
        let serviceClose = app.buttons["bot.webProfile.close"]
        XCTAssertTrue(becomesHittable(serviceClose, timeout: 15), "The service's screen is shown")
        XCTAssertTrue(app.buttons["bot.webProfile.\(webID)"].exists)

        // A tap on a task notification about the chat, from inside the service's screen.
        let taskTap = app.buttons["uitest.taskNotice.deliver"]
        XCTAssertTrue(becomesHittable(taskTap), "The fixture's task notification control is shown over the service")
        taskTap.tap()
        XCTAssertTrue(serviceClose.waitForNonExistence(timeout: 10), "The tap closes the service's screen, as Play's nav.reset")
        XCTAssertFalse(taskTap.exists)
        XCTAssertTrue(becomesHittable(chatShownMarker(in: app), timeout: 10), "The tap lands on the chat")
        XCTAssertFalse(settings.exists, "The settings sheet does not come back")

        // Nothing raises the service again afterwards (no resume over a notification tap, no late fallback).
        let later = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true"), object: serviceClose)
        XCTAssertEqual(XCTWaiter.wait(for: [later], timeout: 3), .timedOut, "The service's screen stays closed")
        XCTAssertTrue(chatShownMarker(in: app).isHittable)
    }
    #endif
}

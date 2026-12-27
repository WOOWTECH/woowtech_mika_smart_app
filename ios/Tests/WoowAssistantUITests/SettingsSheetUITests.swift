import XCTest
import UIKit

/// B1: 設定 as Play 0.1.37-play.10 shows it (MainActivity.kt:335-543, BotUiSettingsSheet.kt:66-80): over the page it was
/// opened from, a bottom sheet with a handle that closes when dragged down on a phone, a centred window 580 wide on a
/// wide iPad. Its pages push inside it; "‹ 設定" on its first page and ✕ on its pages close it, back to that page as it was.
/// DEBUG fixture only: no credentials, no network.
final class SettingsSheetUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        executionTimeAllowance = 180
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-UITestMode",
                               "-UITestNamespace", UUID().uuidString, "-UITestResetStorage", "-WoowSkipOnboarding"]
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

    /// Play's centred window: an iPad from 600 wide (SettingsSheetLayout.showsWindow).
    private var showsWindow: Bool {
        UIDevice.current.userInterfaceIdiom == .pad && app.windows.firstMatch.frame.width >= 600
    }

    private func becomesHittable(_ element: XCUIElement, timeout: TimeInterval = 10) -> Bool {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true"), object: element)
        return XCTWaiter.wait(for: [ready], timeout: timeout) == .completed
    }

    private func openSettingsFromInbox() -> XCUIElement {
        openInbox(in: app)
        navigateMikaSection("settings", in: app)
        let bar = app.navigationBars["設定"]
        XCTAssertTrue(bar.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["settings.modelJump"].waitForExistence(timeout: 10))
        return bar
    }

    func testSettingsIsASheetOverTheInboxAndClosesBackToIt() {
        let bar = openSettingsFromInbox()
        let back = app.buttons["section.back"], close = app.buttons["settings.sheet.close"]
        XCTAssertTrue(becomesHittable(back))
        XCTAssertEqual(back.label, "返回設定")
        XCTAssertTrue(becomesHittable(close))
        XCTAssertEqual(close.label, "關閉設定")
        // The inbox stays under the sheet, not replaced by it.
        let inbox = inboxShownMarker(in: app)
        XCTAssertTrue(inbox.exists)
        XCTAssertFalse(inbox.isHittable, "The sheet covers the inbox")

        let window = app.windows.firstMatch.frame
        if showsWindow {
            // iOS 17 cannot size a sheet; there the iPad's own form sheet is used.
            if ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 18 {
                XCTAssertEqual(bar.frame.width, 580, accuracy: 1, "Play's window is 580 wide")
            }
            XCTAssertEqual(bar.frame.midX, window.midX, accuracy: 2, "Play's window is centred")
            XCTAssertGreaterThan(bar.frame.minX, window.minX)
        } else {
            // A bottom sheet across the width, starting under the status bar.
            XCTAssertEqual(bar.frame.width, window.width, accuracy: 1)
            XCTAssertGreaterThan(bar.frame.minY, window.minY)
        }

        close.tap()
        XCTAssertTrue(bar.waitForNonExistence(timeout: 10), "✕ closes the sheet")
        XCTAssertTrue(becomesHittable(inbox), "Closing returns to the inbox it was opened from")

        // "‹ 設定" on the first page closes it too.
        _ = openSettingsFromInbox()
        XCTAssertTrue(becomesHittable(back))
        back.tap()
        XCTAssertTrue(app.navigationBars["設定"].waitForNonExistence(timeout: 10))
        XCTAssertTrue(becomesHittable(inbox))
    }

    func testPagesPushInsideTheSheetAndTheirCloseLeavesIt() {
        _ = openSettingsFromInbox()
        let appearance = app.buttons["settings.appearance"]
        XCTAssertTrue(becomesHittable(appearance))
        appearance.tap()
        let page = app.navigationBars["語言與外觀"]
        XCTAssertTrue(page.waitForExistence(timeout: 10))
        XCTAssertTrue(page.buttons["settings.sheet.close"].exists, "Every page of the sheet has ✕, as Play's header")
        let rootBack = app.buttons["section.back"]
        XCTAssertFalse(rootBack.exists && rootBack.isHittable, "The first page's back is not on a pushed page")
        // The native back returns to the first page of the sheet, still inside it.
        let nativeBack = page.buttons.matching(NSPredicate(format: "identifier != %@", "settings.sheet.close")).firstMatch
        XCTAssertTrue(becomesHittable(nativeBack))
        nativeBack.tap()
        XCTAssertTrue(app.navigationBars["設定"].waitForExistence(timeout: 10))

        let about = app.buttons["settings.about"]
        for _ in 0..<4 where !about.isHittable { frontScrollView(in: app).swipeUp() }
        XCTAssertTrue(becomesHittable(about))
        about.tap()
        let aboutBar = app.navigationBars["關於渥屋助理"]
        XCTAssertTrue(aboutBar.waitForExistence(timeout: 10))
        let close = aboutBar.buttons["settings.sheet.close"]
        XCTAssertTrue(becomesHittable(close))
        close.tap()
        XCTAssertTrue(aboutBar.waitForNonExistence(timeout: 10), "✕ on a pushed page closes the whole sheet")
        XCTAssertTrue(becomesHittable(inboxShownMarker(in: app)))

        // Opened again, the sheet starts on its first page.
        _ = openSettingsFromInbox()
        XCTAssertFalse(app.navigationBars["關於渥屋助理"].exists)
        app.buttons["settings.sheet.close"].tap()
    }

    func testPhoneSheetClosesWhenDraggedDown() throws {
        let bar = openSettingsFromInbox()
        if showsWindow { throw XCTSkip("Play's centred window has no drag; the bottom sheet is checked on a phone-width window") }
        let start = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98))
        start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(bar.waitForNonExistence(timeout: 10), "Dragging the sheet down closes it, as Play's handle")
        XCTAssertTrue(becomesHittable(inboxShownMarker(in: app)))
    }

    func testSettingsFromTheBotPanelReturnsToTheChatWithItsPanel() {
        enterChat(in: app)
        let identity = app.buttons["bot.chat.identity"], gear = app.buttons["bot.panel.settings"]
        XCTAssertTrue(becomesHittable(identity, timeout: 15))
        XCTAssertTrue(tapExpecting(identity, gear))
        XCTAssertTrue(becomesHittable(gear))
        gear.tap()
        let bar = app.navigationBars["設定"]
        XCTAssertTrue(bar.waitForExistence(timeout: 10))
        let back = app.buttons["section.back"]
        XCTAssertTrue(becomesHittable(back))
        back.tap()
        XCTAssertTrue(bar.waitForNonExistence(timeout: 10))
        // The page under the sheet is as it was: the chat with its panel open.
        XCTAssertTrue(becomesHittable(gear), "The bot panel is still open under where the sheet was")
        XCTAssertTrue(chatShownMarker(in: app).exists)
    }

    #if DEBUG && targetEnvironment(simulator)
    /// A notification tap while the sheet is open: the sheet closes first and the service's screen then opens over the
    /// window (here the explicit website profile choice a tap asks for). Raised in the same update as the sheet's
    /// dismissal, SwiftUI dropped the service's cover and the tap showed nothing. Synthetic records only, no network.
    func testNotificationTapOverTheSheetOpensTheService() {
        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-WoowSkipOnboarding",
                               "-UITestMode", "-UITestNamespace", UUID().uuidString, "-UITestResetStorage",
                               "-UITestLegacyServicesFixture", "-UITestLegacyServicesSeed", "-UITestLegacyServicesPushTap"]
        app.launch()
        let webID = "C8C2FC44-215B-42CD-93A1-3AA5F88850E1"
        let bar = openSettingsFromInbox()
        let deliver = app.buttons["uitest.push.deliver"]
        XCTAssertTrue(becomesHittable(deliver), "The fixture's tap control is shown in the sheet")
        deliver.tap()
        XCTAssertTrue(bar.waitForNonExistence(timeout: 10), "The tap leaves the settings sheet")
        let choiceClose = app.buttons["bot.webProfile.close"]
        XCTAssertTrue(becomesHittable(choiceClose, timeout: 15), "The service's screen opens after the sheet has gone")
        XCTAssertTrue(app.buttons["bot.webProfile.\(webID)"].exists, "It is the notified service's profile choice")
        XCTAssertFalse(deliver.exists)

        // Closing it returns to the window; the sheet does not come back by itself, and opens again as usual.
        choiceClose.tap()
        XCTAssertTrue(choiceClose.waitForNonExistence(timeout: 10))
        XCTAssertFalse(app.navigationBars["設定"].exists)
        let reopened = openSettingsFromInbox()
        XCTAssertTrue(becomesHittable(app.buttons["section.back"]))
        app.buttons["section.back"].tap()
        XCTAssertTrue(reopened.waitForNonExistence(timeout: 10))
    }
    #endif
}

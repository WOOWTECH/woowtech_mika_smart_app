import XCTest

/// G7 in the browser, as Play's browser tab (e1606772 UserBrowser.kt on WebTab.kt: an Android WebView with no
/// clipboard policy): a page may copy after the person's tap, but reading is refused without any prompt, even the
/// text it just copied itself (which WebKit alone would hand back without a Paste callout). The local DEBUG fixture
/// page (research.example.invalid/clipboard-fixture), real taps; no personal clipboard content is read or asserted.
final class BrowserClipboardUITests: XCTestCase {
    private let app = XCUIApplication()
    private let fixtureURL = "https://research.example.invalid/clipboard-fixture"
    override func setUpWithError() throws {
        continueAfterFailure = false; executionTimeAllowance = 180
        #if !targetEnvironment(simulator)
        throw XCTSkip("The clipboard fixture writes the pasteboard and needs a disposable simulator")
        #endif
    }
    override func tearDownWithError() throws {
        if testRun?.hasSucceeded == false {
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = "browser-clipboard-failure-hierarchy"; tree.lifetime = .keepAlways; add(tree)
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "browser-clipboard-failure"; shot.lifetime = .keepAlways; add(shot)
        }
        app.terminate()
    }

    func testBrowserPageCopiesButCannotReadLikePlay() {
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-UITestMode",
                               "-UITestNamespace", UUID().uuidString, "-UITestResetStorage", "-WoowSkipOnboarding"]
        app.launch()
        enterChat(in: app)
        navigateMikaSection("browser", in: app)
        focusBrowserAddress(in: app).typeText(fixtureURL + "\n")
        XCTAssertTrue(text("Clipboard fixture").waitForExistence(timeout: 75))
        XCTAssertTrue(text("CLIPBOARD_IDLE").exists)

        tap("Copy fixture text")
        XCTAssertTrue(text("CLIPBOARD_WRITTEN").waitForExistence(timeout: 15), "Writing after a tap stays allowed")
        tap("Read fixture text")
        XCTAssertTrue(text("CLIPBOARD_ERROR_NotAllowedError").waitForExistence(timeout: 15),
                      "readText must be refused like Android WebView, not read back")
        let pasteCallout = app.menuItems.matching(NSPredicate(format: "label IN %@", ["Paste", "貼上", "粘贴"])).firstMatch
        XCTAssertFalse(pasteCallout.exists, "Refusal must not show WebKit's Paste callout")
        tap("Paste fixture by command")
        XCTAssertTrue(text("CLIPBOARD_COMMAND_FALSE_0").waitForExistence(timeout: 15),
                      "execCommand('paste') must return false and deliver no paste event, like Android WebView")
        XCTAssertFalse(pasteCallout.exists)
        XCTAssertFalse(app.staticTexts["browser.error"].exists)
    }

    private func text(_ value: String) -> XCUIElement { app.webViews.staticTexts[value].firstMatch }
    private func tap(_ label: String) {
        let button = app.webViews.buttons[label].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 15))
        for _ in 0..<6 { if button.isHittable { break }; app.webViews.firstMatch.swipeUp() }
        XCTAssertTrue(button.isHittable); button.tap()
    }
}

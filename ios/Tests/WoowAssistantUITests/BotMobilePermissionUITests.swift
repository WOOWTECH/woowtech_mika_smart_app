import XCTest

/// Actual getUserMedia -> product site consent -> actual OS refusal. No
/// injected AVFoundation answer, hardware frames or server submission.
final class BotMobilePermissionUITests: XCTestCase {
    private let app = XCUIApplication()
    override func setUpWithError() throws {
        continueAfterFailure = false; executionTimeAllowance = 180
        #if !targetEnvironment(simulator)
        throw XCTSkip("Uses only the disposable simulator's permissions")
        #endif
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-UITestMode",
            "-UITestNamespace", UUID().uuidString, "-UITestBotMobileCapabilities"]
        app.launchEnvironment = [:]
    }
    override func tearDownWithError() throws {
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "actual-capture-permission-hierarchy"; tree.lifetime = .keepAlways; add(tree)
        if testRun?.hasSucceeded == false {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "capture-permission-failure"; shot.lifetime = .keepAlways; add(shot)
        }
        app.terminate()
    }
    func testWebsiteCameraSiteConsentThenActualSystemDenial() {
        check(resource: .camera, button: "Request camera", words: ["camera", "相機", "相机"])
    }
    func testWebsiteMicrophoneSiteConsentThenActualSystemDenial() {
        check(resource: .microphone, button: "Request microphone", words: ["microphone", "麥克風", "麦克风"])
    }
    private func check(resource: XCUIProtectedResource, button: String, words: [String]) {
        app.resetAuthorizationStatus(for: resource)
        app.launch()
        XCTAssertTrue(text("BOT_MOBILE_READY").waitForExistence(timeout: 75))
        let request = app.webViews.buttons[button].firstMatch
        for _ in 0..<4 { if request.isHittable { break }; app.webViews.firstMatch.swipeUp() }
        XCTAssertTrue(request.exists && request.isHittable); request.tap()
        let allow = app.buttons["mobile.capture.allow"]
        XCTAssertTrue(allow.waitForExistence(timeout: 15) && allow.isHittable)
        XCTAssertTrue(text("CAPTURE_PENDING").exists)
        allow.tap()
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        let alert = system.waitForExistence(timeout: 10) ? system : app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10),
                      "Actual system permission UI is required; an unsupported device is not a pass")
        let message = ([alert.label] + alert.staticTexts.allElementsBoundByIndex.map(\.label)).joined(separator: " ")
        XCTAssertTrue(words.contains { message.localizedCaseInsensitiveContains($0) },
                      "Only answer the permission for the requested capture device")
        let deny = alert.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow", "不允許", "不允许"])).firstMatch
        XCTAssertTrue(deny.exists && deny.isHittable); deny.tap()
        let readState = app.buttons["mobile.capture.readSystemState"]
        XCTAssertTrue(readState.waitForExistence(timeout: 10) && readState.isHittable)
        readState.tap()
        let status = app.staticTexts["mobile.capture.systemState"]
        let requested = button == "Request camera" ? "camera=denied" : "microphone=denied"
        XCTAssertTrue(status.label.contains(requested), "Actual OS authorization must be denied")
        let diagnostic = XCTAttachment(string: app.debugDescription)
        diagnostic.name = "capture-after-actual-system-denial"; diagnostic.lifetime = .keepAlways; add(diagnostic)
        XCTAssertTrue(text("CAPTURE_ERROR_NotAllowedError").waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["mobile.capture.allow"].exists)
        XCTAssertFalse(text("CAPTURE_ACQUIRED_AND_STOP_REQUESTED").exists)
    }
    private func text(_ value: String) -> XCUIElement { app.webViews.staticTexts[value].firstMatch }
}

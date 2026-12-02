import XCTest

/// Actual getUserMedia -> product site consent -> actual OS permission UI. No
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
    func testWebsiteCameraSystemApprovalAcquiresAndStopsTracks() {
        check(resource: .camera, button: "Request camera", words: ["camera", "相機", "相机"], approve: true)
    }
    func testWebsiteMicrophoneSystemApprovalAcquiresAndStopsTracks() {
        check(resource: .microphone, button: "Request microphone", words: ["microphone", "麥克風", "麦克风"], approve: true)
    }
    private func check(resource: XCUIProtectedResource, button: String, words: [String], approve: Bool = false) {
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
        let labels = approve ? ["Allow", "允許", "允许", "OK", "好"] : ["Don’t Allow", "Don't Allow", "不允許", "不允许"]
        let answer = alert.buttons.matching(NSPredicate(format: "label IN %@", labels)).firstMatch
        XCTAssertTrue(answer.exists && answer.isHittable); answer.tap()
        let readState = app.buttons["mobile.capture.readSystemState"]
        XCTAssertTrue(readState.waitForExistence(timeout: 10) && readState.isHittable)
        readState.tap()
        let status = app.staticTexts["mobile.capture.systemState"]
        let requested = (button == "Request camera" ? "camera=" : "microphone=") + (approve ? "authorized" : "denied")
        XCTAssertTrue(status.label.contains(requested), "Read the actual OS authorization; no injected answer")
        let diagnostic = XCTAttachment(string: app.debugDescription)
        diagnostic.name = approve ? "capture-after-actual-system-approval" : "capture-after-actual-system-denial"
        diagnostic.lifetime = .keepAlways; add(diagnostic)
        if approve {
            let kind = button == "Request camera" ? "video" : "audio"
            XCTAssertTrue(text("CAPTURE_TRACKS_" + kind + "_LIVE_THEN_ENDED").waitForExistence(timeout: 20),
                          "Require nonempty live tracks of the requested kind and ended after stop; missing Simulator capture is a blocker, not a pass")
            XCTAssertTrue(text("CAPTURE_ACQUIRED_AND_STOP_REQUESTED").exists)
            XCTAssertFalse(app.buttons["mobile.capture.allow"].exists)
            return
        }
        XCTAssertTrue(text("CAPTURE_ERROR_NotAllowedError").waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["mobile.capture.allow"].exists)
        XCTAssertFalse(text("CAPTURE_ACQUIRED_AND_STOP_REQUESTED").exists)
    }
    private func text(_ value: String) -> XCUIElement { app.webViews.staticTexts[value].firstMatch }
}

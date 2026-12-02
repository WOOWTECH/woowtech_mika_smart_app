import XCTest

/// Real Simulator OS authorization, live getUserMedia and system transitions.
/// No injected permission answer, JS stop, physical samples or service upload.
final class BotMobileCaptureLifecycleUITests: XCTestCase {
    private let app = XCUIApplication()
    private let unsent = "Unsent capture lifecycle draft"

    override func setUpWithError() throws {
        continueAfterFailure = false; executionTimeAllowance = 180
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires a disposable simulator, never a physical device")
        #endif
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-UITestMode",
            "-UITestNamespace", UUID().uuidString, "-UITestBotMobileCapabilities"]
        app.launchEnvironment = [:]
    }

    override func tearDownWithError() throws {
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "actual-capture-lifecycle-final"; tree.lifetime = .keepAlways; add(tree)
        if let run = testRun, run.failureCount > 0 || run.unexpectedExceptionCount > 0 {
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "actual-capture-lifecycle-failure"; shot.lifetime = .keepAlways; add(shot)
        }
        app.terminate()
    }

    func testLiveCameraEndsOnActualBackgroundAndPreservesWebsiteDraft() {
        let identity = start(resource: .camera, kind: "video", button: "Hold fixture camera",
                             words: ["camera", "相機", "相机"], native: "cameraCapture")
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10), "Must actually leave the foreground")
        app.activate()
        assertEnded(kind: "video", native: "cameraCapture", identity: identity)
        XCTAssertTrue(app.staticTexts["mobile.capture.systemState"].label.contains("scene.background"))
    }

    func testLiveMicrophoneEndsAcrossActualFilesCancelAndPreservesWebsiteDraft() {
        let identity = start(resource: .microphone, kind: "audio", button: "Hold fixture microphone",
                             words: ["microphone", "麥克風", "麦克风"], native: "microphoneCapture")
        let input = app.webViews.descendants(matching: .any)
            .matching(NSPredicate(format: "label == 'Choose fixture file'")).firstMatch
        for _ in 0..<6 { if input.isHittable { break }; app.webViews.firstMatch.swipeDown() }
        XCTAssertTrue(input.exists && input.isHittable)
        let offset = CGVector(dx: min(44, input.frame.width * 0.2), dy: input.frame.height / 2)
        let point = CGPoint(x: input.frame.minX + offset.dx, y: input.frame.minY + offset.dy)
        XCTAssertTrue(app.webViews.firstMatch.frame.intersection(app.frame).contains(point))
        input.coordinate(withNormalizedOffset: .zero).withOffset(offset).tap()
        let cancel = app.navigationBars.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "取消"])).firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 30) && cancel.isHittable, "Real system Files picker required")
        let picker = XCTAttachment(string: app.debugDescription)
        picker.name = "actual-files-during-capture"; picker.lifetime = .keepAlways; add(picker)
        cancel.tap()
        XCTAssertTrue(text("FILE_NONE").waitForExistence(timeout: 15))
        assertEnded(kind: "audio", native: "microphoneCapture", identity: identity)
    }

    private func start(resource: XCUIProtectedResource, kind: String, button: String,
                       words: [String], native: String) -> String {
        app.resetAuthorizationStatus(for: resource); app.launch()
        XCTAssertTrue(text("BOT_MOBILE_READY").waitForExistence(timeout: 75))
        let identity = documentIdentity
        let draft = app.webViews.textViews["Website draft"].firstMatch
        XCTAssertTrue(draft.exists); draft.tap(); draft.typeText(unsent)
        app.buttons["mobile.keyboardDone"].tap()
        tapWeb(button)
        let allow = app.buttons["mobile.capture.allow"]
        XCTAssertTrue(allow.waitForExistence(timeout: 15) && allow.isHittable)
        XCTAssertTrue(text("HELD_PENDING").exists); allow.tap()
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        let alert = system.waitForExistence(timeout: 10) ? system : app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        let message = ([alert.label] + alert.staticTexts.allElementsBoundByIndex.map(\.label)).joined(separator: " ")
        XCTAssertTrue(words.contains { message.localizedCaseInsensitiveContains($0) })
        let answer = alert.buttons.matching(NSPredicate(format: "label IN %@", ["Allow", "允許", "允许", "OK", "好"])).firstMatch
        XCTAssertTrue(answer.exists && answer.isHittable); answer.tap()
        XCTAssertTrue(text("HELD_" + kind + "_LIVE").waitForExistence(timeout: 20), "Require nonempty live tracks before transition")
        readNative()
        let state = app.staticTexts["mobile.capture.systemState"].label
        XCTAssertTrue(state.contains((kind == "video" ? "camera=" : "microphone=") + "authorized"))
        XCTAssertTrue(state.contains(native + "=active"), "Require actual WebKit capture before transition")
        let before = XCTAttachment(string: app.debugDescription)
        before.name = "actual-live-capture-before-transition"; before.lifetime = .keepAlways; add(before)
        return identity
    }

    private func assertEnded(kind: String, native: String, identity: String) {
        // Refresh before the assertion as well, so a failed ended wait does not
        // leave the only native state/trace snapshot from BEFORE the transition.
        readNative()
        let after = XCTAttachment(string: app.debugDescription)
        after.name = "actual-capture-after-transition-before-ended-check"; after.lifetime = .keepAlways; add(after)
        tapWeb("Read held capture tracks")
        XCTAssertTrue(text("HELD_" + kind + "_ENDED").waitForExistence(timeout: 15),
                      "No page stop() call: the actual transition must end every retained track")
        readNative()
        XCTAssertTrue(app.staticTexts["mobile.capture.systemState"].label.contains(native + "=none"))
        XCTAssertEqual(documentIdentity, identity)
        XCTAssertEqual(app.webViews.textViews["Website draft"].firstMatch.value as? String, unsent)
        XCTAssertFalse(app.buttons["mobile.capture.allow"].exists)
    }

    private func readNative() {
        let read = app.buttons["mobile.capture.readSystemState"]
        XCTAssertTrue(read.waitForExistence(timeout: 10) && read.isHittable); read.tap()
    }
    private func text(_ value: String) -> XCUIElement { app.webViews.staticTexts[value].firstMatch }
    private var documentIdentity: String {
        let marker = app.webViews.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'DOCUMENT_' ")).firstMatch
        XCTAssertTrue(marker.exists); return marker.label
    }
    private func tapWeb(_ label: String) {
        let button = app.webViews.buttons[label].firstMatch
        for _ in 0..<6 { if button.isHittable { break }; app.webViews.firstMatch.swipeUp() }
        XCTAssertTrue(button.exists && button.isHittable); button.tap()
    }
}

import XCTest

/// Product BotWebSession + BotWebSurface with closed local HTML, actual taps,
/// native OS pickers and WK download/playback. Not service login/TLS/upload.
final class BotMobileCapabilityUITests: XCTestCase {
    private let app = XCUIApplication()
    override func setUpWithError() throws {
        continueAfterFailure = false; executionTimeAllowance = 180
        #if !targetEnvironment(simulator)
        throw XCTSkip("Closed mobile capability fixtures are simulator only")
        #endif
    }
    override func tearDownWithError() throws {
        // XCTest hasSucceeded is false until teardown completes, including a
        // passing case that intentionally terminates the app between launches.
        if let run = testRun, run.failureCount > 0 || run.unexpectedExceptionCount > 0 {
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = "bot-mobile-actual-hierarchy"; tree.lifetime = .keepAlways; add(tree)
            let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            screenshot.name = "bot-mobile-failure"; screenshot.lifetime = .keepAlways; add(screenshot)
        }
        app.terminate(); XCUIDevice.shared.orientation = .portrait
    }
    func testIncompleteFixtureCannotFallBackToApplication() {
        let base = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-UITestBotMobileCapabilities", "-UITestMode"]
        for suffix in [[], ["-UITestNamespace", "invalid"],
                       ["-UITestNamespace", UUID().uuidString, "-UITestBotMobileCapabilities"],
                       ["-UITestNamespace", UUID().uuidString, "-LiveModelUITest"]] {
            app.launchArguments = base + suffix
            app.launchEnvironment = [:]; app.launch()
            XCTAssertTrue(app.staticTexts["MOBILE_FIXTURE_DISABLED"].waitForExistence(timeout: 15))
            XCTAssertFalse(app.webViews.firstMatch.exists)
            XCTAssertFalse(app.buttons["bot.serviceSwitcher"].exists)
            app.terminate()
        }
    }
    func testWebsiteFilePickerCancellationPreservesDraftAndDocument() {
        launch(); compose()
        let identity = documentIdentity
        openFilePicker()
        nativeCancel.tap()
        XCTAssertTrue(text("FILE_NONE").waitForExistence(timeout: 15))
        assertDraftAndIdentity(identity)
        // A second real presentation detects a stuck picker owner after cancel.
        openFilePicker(); nativeCancel.tap()
        assertDraftAndIdentity(identity)
    }
    func testWebsiteFileSelectionDeliversExactBytesWithoutSubmitting() {
        launch(); compose()
        let identity = documentIdentity
        openFilePicker()
        selectSeed()
        XCTAssertTrue(text("FILE_EXACT_BYTES").waitForExistence(timeout: 20),
                      "The actual DOM File must contain the entire exact synthetic file")
        assertDraftAndIdentity(identity)
        XCTAssertEqual(app.staticTexts["mobile.download.receipt"].label, "DOWNLOAD_NONE")
    }
    func testWebsitePhotoPickerCancellationPreservesDraftAndDocument() {
        launch(); compose()
        let identity = documentIdentity
        tapInput("Choose fixture photo")
        let library = app.buttons.matching(NSPredicate(format: "label IN %@", ["Photo Library", "照片圖庫", "照片图库"])).firstMatch
        XCTAssertTrue(library.waitForExistence(timeout: 15), "WebKit must show the image source menu")
        library.tap()
        let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "取消"])).firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 30), "The actual system photo picker must open")
        cancel.tap()
        XCTAssertTrue(text("PHOTO_NONE").waitForExistence(timeout: 15))
        assertDraftAndIdentity(identity)
    }
    func testWebsiteBlobDownloadPreservesExactBytesAndDraft() {
        launch(); compose()
        let identity = documentIdentity
        tapWebButton("Download fixture bytes")
        let receipt = app.staticTexts["mobile.download.receipt"]
        expect(receipt, predicate: "label == 'DOWNLOAD_EXACT_BYTES'", timeout: 25)
        assertDraftAndIdentity(identity)
    }
    func testWebsiteGeneratedAudioReachesEndedAfterRealTap() {
        launch()
        tapWebButton("Play generated audio")
        XCTAssertTrue(text("AUDIO_ENDED").waitForExistence(timeout: 15),
                      "Requires a real HTMLAudioElement ended event, not presence of the media API; audibility is not claimed")
    }
    func testWebsiteBackgroundAndRotationKeepUnsentDraftAndDocument() {
        launch(); compose()
        let identity = documentIdentity
        XCUIDevice.shared.press(.home); app.activate()
        assertDraftAndIdentity(identity)
        XCUIDevice.shared.orientation = .landscapeLeft
        assertDraftAndIdentity(identity)
        XCUIDevice.shared.orientation = .portrait
        assertDraftAndIdentity(identity)
    }
    // G5 (Play BotWebGeolocationPermissions): the App asks first; declining never reaches the system prompt.
    func testWebsiteLocationConsentDeclineNeverAsksSystem() {
        app.resetAuthorizationStatus(for: .location)
        launch(); tapWebButton("Request location")
        let deny = app.buttons["mobile.location.deny"]
        expect(deny, predicate: "exists == true AND hittable == true", timeout: 20)
        XCTAssertTrue(text("LOCATION_PENDING").exists)
        deny.tap()
        XCTAssertTrue(text("LOCATION_ERROR_1").waitForExistence(timeout: 15))
        XCTAssertFalse(XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch.exists,
                       "Declining the website must not show the system location prompt")
    }
    func testWebsiteLocationSystemDenialReturnsPermissionError() {
        app.resetAuthorizationStatus(for: .location)
        launch(); tapWebButton("Request location")
        let allowSite = app.buttons["mobile.location.allow"]
        expect(allowSite, predicate: "exists == true AND hittable == true", timeout: 20)
        allowSite.tap()
        let alert = locationPermissionAlert()
        let deny = alert.buttons.matching(NSPredicate(format: "label IN %@", ["Don't Allow", "Don’t Allow", "不允許", "不允许"])).firstMatch
        XCTAssertTrue(deny.exists && deny.isHittable); deny.tap()
        XCTAssertTrue(text("LOCATION_ERROR_1").waitForExistence(timeout: 15),
                      "Timeout/unavailable is not permission-denied proof; no coordinates are logged")
    }
    func testWebsiteLocationApprovalDeliversApproximateCoordinateThroughOS() {
        app.resetAuthorizationStatus(for: .location)
        launch(); tapWebButton("Request location")
        let allowSite = app.buttons["mobile.location.allow"]
        expect(allowSite, predicate: "exists == true AND hittable == true", timeout: 20)
        allowSite.tap()
        let alert = locationPermissionAlert()
        let allow = alert.buttons.matching(NSPredicate(format: "label IN %@", [
            "Allow Once", "Allow While Using App", "Allow While Using the App", "Allow",
            "允許一次", "使用 App 期間允許", "使用App期間允許", "允許"])).firstMatch
        XCTAssertTrue(allow.exists && allow.isHittable); allow.tap()
        // Only approximate location, as Play's ACCESS_COARSE_LOCATION: CoreLocation's reduced accuracy (about 5 km).
        XCTAssertTrue(text("LOCATION_APPROXIMATE").waitForExistence(timeout: 30),
                      "Must receive a reduced-accuracy position from the simctl location through the App; never the exact point")
        XCTAssertFalse(text("LOCATION_FIXTURE_MATCH").exists)
    }
    private func locationPermissionAlert() -> XCUIElement {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let system = springboard.alerts.firstMatch
        let alert = system.waitForExistence(timeout: 10) ? system : app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10), "Location request must reach a real permission decision")
        XCTAssertTrue(alert.label.localizedCaseInsensitiveContains("location") || alert.staticTexts.allElementsBoundByIndex.contains {
            $0.label.localizedCaseInsensitiveContains("location") || $0.label.contains("位置")
        }, "Never answer an unrelated system prompt")
        return alert
    }
    func testWebsiteCameraRequestReachesNativeConsentAndDenial() {
        checkCaptureConsentDenial(button: "Request camera")
    }
    func testWebsiteMicrophoneRequestReachesNativeConsentAndDenial() {
        checkCaptureConsentDenial(button: "Request microphone")
    }
    func testProductQRScannerUnavailableKeepsWebsitePairingFallbackUsable() {
        // The actual product entry, without the local-HTML harness. Simulator
        // lacks VisionKit scanning hardware; this proves only its fallback UI.
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-UITestMode",
            "-UITestNamespace", UUID().uuidString, "-UITestResetStorage", "-WoowSkipOnboarding"]
        app.launchEnvironment = [:]; app.launch()
        openInbox(in: app)
        for identifier in ["bot.serviceSwitcher", "bot.services.add", "bot.webPair.scan"] {
            let button = app.buttons[identifier]
            expect(button, predicate: "exists == true AND hittable == true", timeout: 20)
            button.tap()
        }
        XCTAssertTrue(app.textFields["bot.webPair.address"].waitForExistence(timeout: 20))
        // Play bot_services_qr_failed, with camera access in place of Google Play services.
        XCTAssertTrue(app.staticTexts["無法掃描，請確認相機權限後重試。"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.secureTextFields["bot.webPair.link"].isEnabled)
        XCTAssertTrue(app.secureTextFields["bot.webPair.code"].isEnabled)
        XCTAssertFalse(app.webViews.firstMatch.exists)
        app.buttons["bot.webPair.close"].tap()
        XCTAssertTrue(app.buttons["bot.services.add"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bot.service.' AND identifier ENDSWITH '.open'")).count, 0)
    }
    private func checkCaptureConsentDenial(button: String) {
        launch(); tapWebButton(button)
        let deny = app.buttons["mobile.capture.deny"]
        expect(deny, predicate: "exists == true AND hittable == true", timeout: 20)
        // A missing API/device or an early WebKit refusal cannot satisfy this
        // assertion. No injected delegate/frame/system answer is used here.
        XCTAssertTrue(text("CAPTURE_PENDING").exists)
        deny.tap()
        XCTAssertTrue(text("CAPTURE_ERROR_NotAllowedError").waitForExistence(timeout: 15))
        XCTAssertFalse(deny.exists)
        XCTAssertFalse(text("CAPTURE_ACQUIRED_AND_STOP_REQUESTED").exists)
    }
    private func launch() {
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-UITestMode",
            "-UITestNamespace", UUID().uuidString, "-UITestBotMobileCapabilities"]
        app.launchEnvironment = [:]; app.launch()
        XCTAssertTrue(text("BOT_MOBILE_READY").waitForExistence(timeout: 75))
    }
    private var draft: XCUIElement { app.webViews.textViews["Website draft"].firstMatch }
    private var documentIdentity: String {
        let marker = app.webViews.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'DOCUMENT_' ")).firstMatch
        XCTAssertTrue(marker.exists); return marker.label
    }
    private func compose() {
        XCTAssertTrue(draft.exists); draft.tap(); draft.typeText("Unsent website mobile draft")
        app.buttons["mobile.keyboardDone"].tap()
    }
    private func assertDraftAndIdentity(_ identity: String) {
        XCTAssertTrue(draft.waitForExistence(timeout: 15))
        XCTAssertEqual(draft.value as? String, "Unsent website mobile draft")
        XCTAssertEqual(documentIdentity, identity, "Returning must keep the same actual document")
    }
    private func text(_ value: String) -> XCUIElement { app.webViews.staticTexts[value].firstMatch }
    private var nativeCancel: XCUIElement {
        app.navigationBars.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "取消"])).firstMatch
    }
    private func expect(_ element: XCUIElement, predicate: String, timeout: TimeInterval = 15) {
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: predicate), object: element)], timeout: timeout), .completed)
    }
    private func tapWebButton(_ label: String) {
        let button = app.webViews.buttons[label].firstMatch
        for _ in 0..<3 { if button.isHittable { break }; app.webViews.firstMatch.swipeUp() }
        XCTAssertTrue(button.exists && button.isHittable); button.tap()
    }
    private func tapInput(_ label: String) {
        let input = app.webViews.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 15)); XCTAssertTrue(input.isHittable)
        let frame = input.frame
        let offset = CGVector(dx: min(44, frame.width * 0.2), dy: frame.height / 2)
        let point = CGPoint(x: frame.minX + offset.dx, y: frame.minY + offset.dy)
        XCTAssertTrue(app.webViews.firstMatch.frame.intersection(app.frame).contains(point))
        input.coordinate(withNormalizedOffset: .zero).withOffset(offset).tap()
    }
    private func openFilePicker() {
        tapInput("Choose fixture file")
        expect(nativeCancel, predicate: "exists == true AND hittable == true", timeout: 45)
    }
    private func selectSeed() {
        // Known local Files destinations only. Each is attempted at most once.
        var used = Set<String>()
        for _ in 0..<7 {
            let file = app.cells.matching(NSPredicate(format: "identifier IN %@", ["BotMobileFixture, txt", "BotMobileFixture.txt"]))
                .firstMatch
            if file.exists && file.isHittable {
                // iPad Files exposes the filename as a separate StaticText.
                // In the recorded failure, tapping that label left the picker
                // open. Select the actual file cell's thumbnail instead.
                let offset = CGVector(dx: file.frame.width / 2, dy: file.frame.height / 4)
                let point = CGPoint(x: file.frame.minX + offset.dx, y: file.frame.minY + offset.dy)
                XCTAssertTrue(app.frame.contains(point))
                file.coordinate(withNormalizedOffset: .zero).withOffset(offset).tap()
                if text("FILE_EXACT_BYTES").waitForExistence(timeout: 5) { return }
                let open = app.buttons.matching(NSPredicate(format: "label IN %@", ["Open", "Done", "開啟", "完成"])).firstMatch
                if open.exists && open.isHittable { open.tap() }
                return
            }
            let destinations: [(String, [String])] = [
                ("app", ["woowtech agent", "woowtechagent", "渥屋助理", "WOOW Assistant"]),
                ("local", ["On My iPad", "On My iPhone", "我的 iPad", "我的 iPhone", "我的iPad", "我的iPhone"]),
                ("locations", ["Locations", "位置"]), ("browse", ["Browse", "瀏覽"])]
            var chosen: XCUIElement?
            for (key, labels) in destinations where !used.contains(key) {
                let e = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", labels)).allElementsBoundByIndex.first { $0.isHittable }
                if let e { used.insert(key); chosen = e; break }
            }
            guard let chosen else { XCTFail("The local app's synthetic file is not reachable in Files"); return }
            chosen.tap()
            // A real Files location transition is asynchronous. Wait for the
            // next concrete route element rather than toggling the sidebar
            // header while its destination is still appearing.
            let next = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                let labels = ["BotMobileFixture", "BotMobileFixture.txt"] + destinations
                    .filter { !used.contains($0.0) && $0.0 != "locations" && $0.0 != "browse" }
                    .flatMap { $0.1 }
                return self.app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", labels))
                    .allElementsBoundByIndex.contains { $0.exists && $0.isHittable }
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [next], timeout: 15), .completed,
                           "Files must expose the next local destination before navigation continues")
        }
        XCTFail("Files navigation exceeded its bounded local route")
    }
}

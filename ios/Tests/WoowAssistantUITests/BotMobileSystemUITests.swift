import XCTest

/// Real system UI reached from the product WK surface and a closed test page.
/// No receiving app, real service, personal clipboard, or actual camera data.
final class BotMobileSystemUITests: XCTestCase {
    private let app = XCUIApplication()
    override func setUpWithError() throws {
        continueAfterFailure = false; executionTimeAllowance = 180
        #if !targetEnvironment(simulator)
        throw XCTSkip("Closed mobile fixtures require a disposable simulator")
        #endif
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-UITestMode",
            "-UITestNamespace", UUID().uuidString, "-UITestBotMobileCapabilities"]
        app.launchEnvironment = [:]; app.launch()
        XCTAssertTrue(text("BOT_MOBILE_READY").waitForExistence(timeout: 75))
    }
    override func tearDownWithError() throws {
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "bot-mobile-system-final-hierarchy"; tree.lifetime = .keepAlways; add(tree)
        if testRun?.hasSucceeded == false {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "bot-mobile-system-failure"; shot.lifetime = .keepAlways; add(shot)
        }
        app.terminate()
    }
    func testWebsiteClipboardWritesAndReadsExactSyntheticText() {
        compose(); let identity = documentIdentity
        tap("Copy fixture text")
        XCTAssertTrue(text("CLIPBOARD_WRITTEN").waitForExistence(timeout: 15))
        tap("Read fixture text")
        XCTAssertTrue(text("CLIPBOARD_EXACT_MATCH").waitForExistence(timeout: 15),
                      "Actual async clipboard readback, not a mocked pasteboard; cross-app privacy is separate")
        assertDocument(identity)
    }
    func testWebsiteShareOpensRealActivitySheetAndCancelKeepsDraft() {
        compose(); let identity = documentIdentity
        tap("Share fixture link")
        let activity = app.otherElements["ActivityListView"].firstMatch
        XCTAssertTrue(activity.waitForExistence(timeout: 20), "navigator.share must open the real system sheet")
        let known = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", ["Copy", "拷貝", "複製", "AirDrop"]))
        XCTAssertTrue(known.allElementsBoundByIndex.contains { $0.isEnabled && $0.isHittable })
        let close = app.buttons["header.closeButton"].firstMatch
        if close.exists && close.isHittable { close.tap() }
        else {
            // The observed iPad presentation is a real popover, with a system
            // dismiss region instead of the iPhone sheet's header.closeButton.
            let popover = app.popovers.firstMatch
            let dismiss = app.otherElements["PopoverDismissRegion"].firstMatch
            XCTAssertTrue(popover.exists && dismiss.exists && dismiss.isHittable)
            let frame = dismiss.frame.insetBy(dx: 24, dy: 80)
            let candidates = [CGPoint(x: frame.minX, y: frame.minY), CGPoint(x: frame.maxX, y: frame.minY),
                              CGPoint(x: frame.minX, y: frame.maxY), CGPoint(x: frame.maxX, y: frame.maxY)]
            guard let point = candidates.first(where: { app.frame.contains($0) && !popover.frame.insetBy(dx: -8, dy: -8).contains($0) }) else {
                XCTFail("No verified system dismiss area outside the share popover"); return
            }
            dismiss.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: point.x - dismiss.frame.minX, dy: point.y - dismiss.frame.minY)).tap()
        }
        XCTAssertTrue(text("SHARE_ERROR_AbortError").waitForExistence(timeout: 15),
                      "Cancelling must settle the actual share promise without claiming delivery")
        XCTAssertFalse(activity.exists)
        assertDocument(identity)
    }
    func testWebsiteVideoEntersAndExitsNativeFullscreen() {
        compose(); let identity = documentIdentity
        // Product WebKit requires a playback gesture. A metadata preload can
        // remain deferred; use a real button gesture and await actual playback.
        tap("Prepare fixture video")
        XCTAssertTrue(text("VIDEO_PLAYED_AND_PAUSED").waitForExistence(timeout: 15))
        tap("Open fixture video fullscreen")
        XCTAssertTrue(text("VIDEO_FULLSCREEN_BEGAN").waitForExistence(timeout: 10),
                      "Require the real WebKit entry event before looking for native controls")
        let done = app.buttons.matching(NSPredicate(format: "label IN %@", ["Done", "完成", "Close", "關閉"])).firstMatch
        if !done.waitForExistence(timeout: 3) || !done.isHittable {
            // The failed iPad recording shows fullscreen video with its chrome
            // hidden. Reveal controls with one real tap in the native media view,
            // never by executing a JS exit or tapping the underlying WK page.
            let media = app.otherElements.matching(NSPredicate(format: "label IN %@", ["Media", "媒體"])).firstMatch
            XCTAssertTrue(media.exists)
            let frame = media.frame
            XCTAssertGreaterThanOrEqual(frame.width, app.frame.width - 2)
            XCTAssertGreaterThan(frame.height, 96)
            XCTAssertTrue(app.frame.contains(frame))
            // The full xcresult shows this visible native video surface is a
            // passive AX Other with hittable=false. Locate its actual window,
            // excluding the underlying webpage, then use that surface's center.
            let windows = app.windows.allElementsBoundByIndex.filter { window in
                window.otherElements.matching(NSPredicate(format: "label IN %@", ["Media", "媒體"])).count == 1
                    && window.webViews.count == 0 && window.frame.contains(frame)
            }
            XCTAssertEqual(windows.count, 1)
            guard let window = windows.first else { return }
            let point = CGPoint(x: frame.midX, y: frame.midY)
            window.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: point.x - window.frame.minX, dy: point.y - window.frame.minY)).tap()
        }
        let hierarchy = XCTAttachment(string: app.debugDescription)
        hierarchy.name = "native-fullscreen-controls"; hierarchy.lifetime = .keepAlways; add(hierarchy)
        XCTAssertTrue(done.waitForExistence(timeout: 10) && done.isHittable,
                      "Requires a real native fullscreen exit control")
        done.tap()
        XCTAssertTrue(text("VIDEO_FULLSCREEN_ENDED").waitForExistence(timeout: 15),
                      "Requires WebKit's actual fullscreen exit event")
        assertDocument(identity)
    }
    func testWebsitePhotoSelectionDecodesExactSyntheticPixels() {
        compose(); let identity = documentIdentity
        let input = app.webViews.descendants(matching: .any).matching(NSPredicate(format: "label == 'Choose fixture photo'")).firstMatch
        XCTAssertTrue(input.exists && input.isHittable)
        input.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 40, dy: input.frame.height / 2)).tap()
        let library = app.buttons.matching(NSPredicate(format: "label IN %@", ["Photo Library", "照片圖庫", "照片图库"])).firstMatch
        XCTAssertTrue(library.waitForExistence(timeout: 15)); library.tap()
        let photo = app.images.matching(NSPredicate(format: "label BEGINSWITH 'Photo' OR label BEGINSWITH '照片'")).firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 20), "The job seeds one known synthetic PNG into its owned Photos library")
        photo.tap()
        let add = app.buttons.matching(NSPredicate(format: "label IN %@", ["Add", "加入", "新增", "Done", "完成"])).firstMatch
        if !text("PHOTO_FIXTURE_PIXELS_MATCH").waitForExistence(timeout: 3), add.exists && add.isHittable { add.tap() }
        XCTAssertTrue(text("PHOTO_FIXTURE_PIXELS_MATCH").waitForExistence(timeout: 20),
                      "Requires the DOM File to decode to 37x19 and exact RGB; a wrong or missing image fails")
        assertDocument(identity)
    }
    private func text(_ value: String) -> XCUIElement { app.webViews.staticTexts[value].firstMatch }
    private var draft: XCUIElement { app.webViews.textViews["Website draft"].firstMatch }
    private var documentIdentity: String {
        let marker = app.webViews.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'DOCUMENT_' ")).firstMatch
        XCTAssertTrue(marker.exists); return marker.label
    }
    private func compose() {
        XCTAssertTrue(draft.exists); draft.tap(); draft.typeText("Unsent system feature draft")
        app.buttons["mobile.keyboardDone"].tap()
    }
    private func assertDocument(_ identity: String) {
        XCTAssertEqual(draft.value as? String, "Unsent system feature draft")
        XCTAssertEqual(documentIdentity, identity)
    }
    private func tap(_ label: String) {
        let button = app.webViews.buttons[label].firstMatch
        for _ in 0..<6 { if button.isHittable { break }; app.webViews.firstMatch.swipeUp() }
        XCTAssertTrue(button.exists && button.isHittable); button.tap()
    }
}

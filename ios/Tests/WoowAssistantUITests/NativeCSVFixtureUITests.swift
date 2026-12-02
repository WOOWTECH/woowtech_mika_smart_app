import XCTest

/// Requires the DEBUG app entry point to route -UITestNativeCSVFixture to
/// NativeCSVFixtureHarness. It never uses a saved service or credentials.
final class NativeCSVFixtureUITests: XCTestCase {
    private let app = XCUIApplication()
    private let namespace = UUID().uuidString

    override func setUpWithError() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("The native CSV fixture is simulator-only")
        #endif
        continueAfterFailure = false
        app.launchArguments = ["-UITestMode", "-UITestNativeCSVFixture", "-UITestNamespace", namespace,
                               "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"]
        app.launch()
        XCTAssertTrue(app.buttons["bot.native.csv.fixture.seed"].waitForExistence(timeout: 15),
                      "DEBUG WOOWTECHBOT simulator fixture did not open")
    }
    override func tearDownWithError() throws {
        if (testRun?.failureCount ?? 0) > 0 { capturePicker("failure") }
        app.terminate()
    }
    private func capturePicker(_ phase: String) {
        let tree = XCTAttachment(string: "state=\(app.state.rawValue)\n" + app.debugDescription)
        tree.name = "csv-picker-" + phase + "-hierarchy"; tree.lifetime = .keepAlways; add(tree)
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "csv-picker-" + phase; screenshot.lifetime = .keepAlways; add(screenshot)
    }

    private func row(_ index: Int) -> XCUIElement {
        app.descendants(matching: .any)["bot.native.csv.fixture.\(index)"].firstMatch
    }
    private func control(_ index: Int, _ action: String) -> XCUIElement {
        app.descendants(matching: .any)["bot.native.csv.fixture.\(index).\(action)"].firstMatch
    }
    private func preview(_ index: Int) {
        let button = control(index, "preview")
        for _ in 0..<4 {
            if button.exists && button.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(button.waitForExistence(timeout: 10), "fixture \(index) must expose its own preview button")
        XCTAssertTrue(button.isHittable, "fixture \(index) preview must be visible")
        button.tap()
    }
    private func assertSystemShareActivity() {
        // UIKit may expose activities as cells rather than buttons. Require a
        // real, hittable system activity; the app's own share button is not one.
        let labels = ["拷貝", "複製", "Copy", "儲存到檔案", "Save to Files", "AirDrop"]
        let predicate = NSPredicate(format: "label IN %@", labels)
        func activity() -> XCUIElement? {
            guard app.otherElements["ActivityListView"].exists else { return nil }
            for query in [app.cells, app.buttons] {
                if let item = query.matching(predicate).allElementsBoundByIndex.prefix(12)
                    .first(where: { $0.exists && $0.isHittable && $0.isEnabled }) { return item }
            }
            return nil
        }
        let initiallyReady = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in activity() != nil }, object: nil)
        if XCTWaiter.wait(for: [initiallyReady], timeout: 10) != .completed {
            app.swipeUp()
        }
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in activity() != nil }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed,
                       "the native share sheet must expose a usable system activity")
    }
    private func dismissSystemShareAndPreview() {
        let activity = app.otherElements["ActivityListView"].firstMatch
        let shareClose = app.buttons["header.closeButton"].firstMatch
        XCTAssertTrue(shareClose.waitForExistence(timeout: 10), "the real share sheet must expose its close button")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: shareClose)], timeout: 10), .completed)
        shareClose.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: activity)], timeout: 10), .completed,
                       "the system share sheet must actually dismiss")
        let previewClose = app.buttons["bot.native.csv.close"].firstMatch
        XCTAssertTrue(previewClose.waitForExistence(timeout: 10))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: previewClose)], timeout: 10), .completed)
        previewClose.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: previewClose)], timeout: 10), .completed,
                       "the CSV preview must actually dismiss")
    }
    private func assertCell(_ row: Int, _ column: Int, contains value: String) {
        let cell = app.descendants(matching: .any)["bot.native.csv.cell.\(row).\(column)"].firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 10))
        XCTAssertTrue(cell.label.contains(value), "cell \(row),\(column) must contain the parsed value")
    }

    func testStructuredPreviewParsesValuesAndPresentsRealShareSheet() {
        preview(0)
        assertCell(0, 0, contains: "姓名")
        assertCell(1, 0, contains: "測試甲")
        assertCell(1, 1, contains: "含,逗號")
        assertCell(2, 1, contains: "他說\"你好\"")
        assertCell(3, 1, contains: "第一行")
        assertCell(3, 1, contains: "第二行")
        let share = app.buttons["bot.native.csv.share"].firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 10)); share.tap()
        assertSystemShareActivity()
        dismissSystemShareAndPreview()
        XCTAssertTrue(row(0).waitForExistence(timeout: 10))
        let previewAgain = control(0, "preview")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: previewAgain)], timeout: 10), .completed,
                       "the original fixture must be interactive after dismissal")
    }

    func testInvalidCSVFailedDownloadAndCancelShowTheirRealStates() {
        preview(1)
        XCTAssertTrue(control(1, "error").waitForExistence(timeout: 10))
        XCTAssertTrue(control(1, "error").label.contains("CSV"))
        XCTAssertFalse(app.descendants(matching: .any)["bot.native.csv.table"].exists)
        preview(2)
        XCTAssertTrue(control(2, "error").waitForExistence(timeout: 10))
        XCTAssertTrue(control(2, "error").label.contains("無法取得"))
        preview(3)
        let cancel = control(3, "cancelPreview")
        XCTAssertTrue(cancel.waitForExistence(timeout: 10)); cancel.tap()
        XCTAssertFalse(app.descendants(matching: .any)["bot.native.csv.table"].exists)
        XCTAssertTrue(control(3, "preview").waitForExistence(timeout: 10))
    }

    func testActualFilesPickerCancellationReturnsToFixture() {
        let choose = app.buttons["bot.native.csv.chooseLocal"].firstMatch
        XCTAssertTrue(choose.waitForExistence(timeout: 10)); choose.tap()
        let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["取消", "Cancel"])).firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 10)); cancel.tap()
        XCTAssertTrue(row(0).waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["bot.native.csv.table"].exists)
    }

    func testSeededCSVIsSelectedInFilesAndActuallyPreviewed() throws {
        app.buttons["bot.native.csv.fixture.seed"].tap()
        let status = app.staticTexts["bot.native.csv.fixture.seedStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        XCTAssertEqual(status.label, "seed ready", "the isolated synthetic seed must be created")
        let fileStatus = app.staticTexts["bot.native.csv.fixture.seedFileStatus"]
        XCTAssertTrue(fileStatus.waitForExistence(timeout: 10))
        XCTAssertEqual(fileStatus.label, "seed file present")
        let choose = app.buttons["bot.native.csv.chooseLocal"].firstMatch
        XCTAssertTrue(choose.waitForExistence(timeout: 10)); choose.tap()
        selectIsolatedSeedFromFiles()
        assertCell(0, 0, contains: "姓名")
        assertCell(1, 1, contains: "含,逗號")
        assertCell(2, 1, contains: "他說\"你好\"")
        assertCell(3, 1, contains: "第一行")
        assertCell(3, 1, contains: "第二行")
        let share = app.buttons["bot.native.csv.share"].firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 10)); share.tap()
        assertSystemShareActivity()
        dismissSystemShareAndPreview()
        let clean = app.buttons["bot.native.csv.fixture.clean"]
        XCTAssertTrue(clean.waitForExistence(timeout: 10))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: clean)], timeout: 10), .completed,
                       "the preview must dismiss before the actual cleanup tap")
        clean.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "seed removed"), object: status)], timeout: 10), .completed)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "seed file absent"), object: fileStatus)], timeout: 10), .completed,
                       "the exact fixture file must be confirmed absent")
    }

    private func selectIsolatedSeedFromFiles() {
        // Do not select a similarly named file from Recents: enter our UUID folder first.
        let folder = "NativeCSVFixture-" + namespace
        let appLabels = ["渥屋助理", "渥屋助理 Bot", "WoowAssistant", "woowtech agent", "woowtechagent"]
        var visited = Set<String>()
        var enteredFolder = false
        for _ in 0..<9 {
            let deadline = Date().addingTimeInterval(12)
            var action: (String, XCUIElement)?
            while Date() < deadline && action == nil {
                if enteredFolder, let file = knownItem(containing: "中文驗收") { action = ("file", file); break }
                if !enteredFolder, let item = knownItem(containing: folder) { action = ("folder", item); break }
                for (step, labels) in [
                    ("app", appLabels),
                    ("local", ["我的 iPhone", "在我的 iPhone 上", "On My iPhone", "我的 iPad", "On My iPad", "我的iPhone", "我的iPad"]),
                    ("locations", ["位置", "Locations"]),
                    ("browse", ["瀏覽", "Browse"])
                ] where !visited.contains(step) {
                    if let element = knownItem(labels: labels) { action = (step, element); break }
                }
                if action == nil { Thread.sleep(forTimeInterval: 0.2) }
            }
            guard let (step, element) = action else {
                XCTFail("Files did not expose the isolated seed path. Test build must enable UIFileSharingEnabled and LSSupportsOpeningDocumentsInPlace; no provider fallback.")
                return
            }
            visited.insert(step)
            if step == "folder" { capturePicker("before-folder-tap") }
            if (step == "folder" || step == "file"), element.elementType == .cell {
                // Files' filename label can enter editing instead of opening.
                // Use the measured thumbnail within the exact UUID/file cell.
                let frame = element.frame
                let offset = CGVector(dx: frame.width / 2, dy: frame.height / 4)
                XCTAssertFalse(frame.isEmpty)
                XCTAssertTrue(app.frame.contains(CGPoint(x: frame.minX + offset.dx, y: frame.minY + offset.dy)))
                element.coordinate(withNormalizedOffset: .zero).withOffset(offset).tap()
            } else {
                element.tap()
            }
            if step == "folder" { enteredFolder = true }
            if step == "file" {
                let cell = app.descendants(matching: .any)["bot.native.csv.cell.0.0"].firstMatch
                if !cell.waitForExistence(timeout: 3), let open = knownItem(labels: ["開啟", "Open", "完成", "Done"]) { open.tap() }
                XCTAssertTrue(cell.waitForExistence(timeout: 15), "fileImporter must actually deliver the selected CSV")
                return
            }
            let next = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                if step == "folder" { return self.knownItem(containing: "中文驗收") != nil }
                if self.knownItem(containing: folder) != nil { return true }
                if step != "app", self.knownItem(labels: appLabels) != nil { return true }
                if step == "browse" || step == "locations" {
                    return self.knownItem(labels: ["我的 iPhone", "在我的 iPhone 上", "On My iPhone", "我的 iPad", "On My iPad", "我的iPhone", "我的iPad"]) != nil ||
                        (step == "browse" && self.knownItem(labels: ["位置", "Locations"]) != nil)
                }
                return false
            }, object: nil)
            guard XCTWaiter.wait(for: [next], timeout: 12) == .completed else {
                XCTFail("Files did not advance after \(step) toward the isolated fixture")
                return
            }
        }
        XCTFail("Files navigation exceeded its bounded route")
    }

    private func knownItem(containing text: String) -> XCUIElement? {
        knownItem(predicate: NSPredicate(format: "label CONTAINS %@", text))
    }
    private func knownItem(labels: [String]) -> XCUIElement? {
        knownItem(predicate: NSPredicate(format: "label IN %@", labels))
    }
    private func knownItem(predicate: NSPredicate) -> XCUIElement? {
        for query in [app.cells, app.buttons, app.staticTexts] {
            if let item = query.matching(predicate).allElementsBoundByIndex.prefix(6).first(where: { $0.exists && $0.isHittable && $0.isEnabled }) { return item }
        }
        return nil
    }
}

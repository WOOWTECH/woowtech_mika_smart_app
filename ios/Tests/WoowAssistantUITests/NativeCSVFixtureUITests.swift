import XCTest

/// Requires the DEBUG app entry point to route -UITestNativeCSVFixture to
/// NativeCSVFixtureHarness. It never uses a saved service or credentials.
final class NativeCSVFixtureUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["WOOW_NATIVE_CSV_UI_FIXTURE"] == "1",
                          "Requires the explicitly integrated DEBUG CSV fixture entry point")
        continueAfterFailure = false
        app.launchArguments = ["-UITestMode", "-UITestNativeCSVFixture", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"]
        app.launch()
    }
    override func tearDownWithError() throws { app.terminate() }

    private func row(_ index: Int) -> XCUIElement {
        app.descendants(matching: .any)["bot.native.csv.fixture.\(index)"].firstMatch
    }
    private func preview(_ index: Int) {
        let button = row(index).buttons["bot.native.attachment.preview"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10)); button.tap()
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
        let activity = app.buttons.matching(NSPredicate(format: "label IN %@", ["拷貝", "Copy", "儲存到檔案", "Save to Files", "AirDrop"])).firstMatch
        XCTAssertTrue(activity.waitForExistence(timeout: 15), "a system share activity must actually appear")
        app.swipeDown()
        XCTAssertTrue(app.buttons["bot.native.csv.close"].waitForExistence(timeout: 10))
        app.buttons["bot.native.csv.close"].tap()
        XCTAssertTrue(row(0).waitForExistence(timeout: 10))
    }

    func testInvalidCSVFailedDownloadAndCancelShowTheirRealStates() {
        preview(1)
        XCTAssertTrue(row(1).staticTexts["bot.native.attachment.error"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["bot.native.csv.table"].exists)
        preview(2)
        XCTAssertTrue(row(2).staticTexts["bot.native.attachment.error"].waitForExistence(timeout: 10))
        preview(3)
        let cancel = row(3).buttons["bot.native.attachment.cancelPreview"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 10)); cancel.tap()
        XCTAssertFalse(app.descendants(matching: .any)["bot.native.csv.table"].exists)
        XCTAssertTrue(row(3).buttons["bot.native.attachment.preview"].waitForExistence(timeout: 10))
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
        try XCTSkipUnless(ProcessInfo.processInfo.environment["WOOW_NATIVE_CSV_SEEDED_FILE"] == "1",
                          "Requires the golden 中文驗收.csv in the simulator Files picker")
        let choose = app.buttons["bot.native.csv.chooseLocal"].firstMatch
        XCTAssertTrue(choose.waitForExistence(timeout: 10)); choose.tap()
        let file = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "中文驗收.csv")).firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 15), "the seeded file must appear in the real Files picker")
        file.tap()
        assertCell(0, 0, contains: "姓名")
        assertCell(1, 1, contains: "含,逗號")
        assertCell(2, 1, contains: "他說\"你好\"")
        assertCell(3, 1, contains: "第一行")
        assertCell(3, 1, contains: "第二行")
        let share = app.buttons["bot.native.csv.share"].firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 10)); share.tap()
        let activity = app.buttons.matching(NSPredicate(format: "label IN %@", ["拷貝", "Copy", "儲存到檔案", "Save to Files", "AirDrop"])).firstMatch
        XCTAssertTrue(activity.waitForExistence(timeout: 15), "the selected local CSV must open the system share sheet")
        app.swipeDown()
        XCTAssertTrue(app.buttons["bot.native.csv.close"].waitForExistence(timeout: 10))
    }
}

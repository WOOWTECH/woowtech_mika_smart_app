import XCTest
@testable import AssistantModels

/// Android UsageCopyTest.tokensUseWanAndYiWithThreeSignificantDigits, in Traditional Chinese, and the English units.
final class TokenAmountTests: XCTestCase {
    func testChineseUsesWanAndYiWithThreeSignificantDigits() {
        let cases: [(Int64, String)] = [
            (0, "0"), (9_999, "9999"), (10_000, "1 萬"), (12_345, "1.23 萬"), (12_350, "1.24 萬"), (123_456, "12.3 萬"),
            (1_234_567, "123 萬"), (12_345_678, "1235 萬"), (99_999, "10 萬"), (99_999_999, "1 億"),
            (150_000_000, "1.5 億"), (1_234_567_890, "12.3 億"),
        ]
        for (count, text) in cases { XCTAssertEqual(TokenAmount.text(count, chinese: true), text, "\(count)") }
    }

    func testEnglishUsesThousandsMillionsAndBillions() {
        let cases: [(Int64, String)] = [
            (8_765, "8765"), (10_000, "10K"), (12_345, "12.3K"), (123_456, "123K"), (999_999, "1M"),
            (1_234_567, "1.23M"), (150_000_000, "150M"), (1_234_567_890, "1.23B"), (999_999_999_999, "1000B"),
        ]
        for (count, text) in cases { XCTAssertEqual(TokenAmount.text(count, chinese: false), text, "\(count)") }
    }

    func testNegativeAndHugeCountsStayReadable() {
        XCTAssertEqual(TokenAmount.text(-5, chinese: true), "0")
        XCTAssertEqual(TokenAmount.text(.max, chinese: true), "92233720369 億")
        XCTAssertEqual(TokenAmount.text(.max, chinese: false), "9223372037B")
    }
}

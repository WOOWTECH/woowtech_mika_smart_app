import XCTest
@testable import AssistantModels

/// Android core ContextLimitsTest and TokenEstimateTest, with the same numbers.
final class ModelContextLimitsTests: XCTestCase {
    func testSmallLocalWindow32k() {
        let limits = ModelContextLimits.of(window: 32_000)
        // 8K kept for the reply (a quarter of the window), a 6K margin (a quarter of usable).
        XCTAssertEqual(limits.usable, 24_000)
        XCTAssertEqual(limits.margin, 6_000)
        XCTAssertEqual(limits.trigger, 18_000)
        XCTAssertEqual(limits.target, 12_000)
        XCTAssertEqual(limits.minTrigger, 16_000)
    }

    func testCommonWindow128k() {
        let limits = ModelContextLimits.of(window: 128_000)
        XCTAssertEqual(limits.usable, 108_000)
        XCTAssertEqual(limits.trigger, 95_000)
        XCTAssertEqual(limits.target, 54_000)
        XCTAssertEqual(limits.minTrigger, 64_000, "the dialog's range starts at half the window")
    }

    func testHugeWindow1m() {
        let limits = ModelContextLimits.of(window: 1_000_000)
        XCTAssertEqual(limits.usable, 980_000)
        XCTAssertEqual(limits.trigger, 967_000)
        XCTAssertEqual(limits.target, 490_000)
    }

    func testTriggerNeverBelowFloorNorAboveUsable() {
        for window in [100, 1_000, 4_096, 8_192, 32_000, 128_000, 1_000_000] {
            let limits = ModelContextLimits.of(window: window)
            XCTAssertTrue(Double(limits.trigger) >= Double(window) * ModelContextLimits.minimumTriggerShare && limits.trigger <= limits.usable, "\(window)")
            XCTAssertLessThan(limits.target, limits.trigger, "\(window)")
        }
        // A model's own trigger stays between the floor and usable; the target follows it down.
        XCTAssertEqual(ModelContextLimits.of(window: 32_000, triggerOverride: 1_000).trigger, 16_000)
        XCTAssertEqual(ModelContextLimits.of(window: 32_000, triggerOverride: 99_999).trigger, 24_000)
        let low = ModelContextLimits.of(window: 1_000_000, triggerOverride: 600_000)
        XCTAssertEqual(low.trigger, 600_000)
        XCTAssertEqual(low.target, 490_000)
        XCTAssertEqual(ModelContextLimits.of(window: 0).trigger, 0)
    }

    /// Android ModelContextSettings.limits and validFor (the 上下文與壓縮 dialog).
    func testSettingsUseTheModelWindowAndOnlyAcceptATriggerInRange() {
        XCTAssertEqual(ModelContextLimits.of(modelWindow: 128_000, windowTokens: nil, triggerTokens: nil), .of(window: 128_000))
        XCTAssertEqual(ModelContextLimits.of(modelWindow: 128_000, windowTokens: 32_000, triggerTokens: 20_000).trigger, 20_000)
        XCTAssertTrue(ModelContextLimits.accepts(modelWindow: 128_000, windowTokens: nil, triggerTokens: nil), "blank is automatic")
        XCTAssertTrue(ModelContextLimits.accepts(modelWindow: 128_000, windowTokens: 200_000, triggerTokens: nil))
        XCTAssertTrue(ModelContextLimits.accepts(modelWindow: 128_000, windowTokens: nil, triggerTokens: 64_000), "the floor itself")
        XCTAssertTrue(ModelContextLimits.accepts(modelWindow: 128_000, windowTokens: nil, triggerTokens: 108_000), "usable itself")
        XCTAssertFalse(ModelContextLimits.accepts(modelWindow: 128_000, windowTokens: nil, triggerTokens: 63_999), "under half the window")
        XCTAssertFalse(ModelContextLimits.accepts(modelWindow: 128_000, windowTokens: nil, triggerTokens: 108_001), "over usable")
        XCTAssertTrue(ModelContextLimits.accepts(modelWindow: 128_000, windowTokens: 32_000, triggerTokens: 16_000), "the range follows the typed window")
        XCTAssertFalse(ModelContextLimits.accepts(modelWindow: 128_000, windowTokens: 32_000, triggerTokens: 64_000))
        XCTAssertFalse(ModelContextLimits.accepts(modelWindow: 128_000, windowTokens: 0, triggerTokens: nil))
        XCTAssertFalse(ModelContextLimits.accepts(modelWindow: 128_000, windowTokens: nil, triggerTokens: 0))
    }

    // MARK: Token estimate

    func testHanAndLatin() {
        // 8 other characters / 4 = 2; 4 Han × 0.75 = 3.
        XCTAssertEqual(ModelTokenEstimate.of([ModelMessage(role: "user", content: "abcdefgh打开设置")]), 5)
        XCTAssertEqual(ModelTokenEstimate.of([ModelMessage]()), 0)
        XCTAssertEqual(ModelTokenEstimate.of("abcd"), 1)
        XCTAssertEqual(ModelTokenEstimate.of("abcde"), 2, "rounded up")
    }

    func testCJKPunctuationFullWidthKanaHangulCountAsWide() {
        // 「。」「，」「Ａ」, kana and hangul, 0.75 each: 8 → 6.
        XCTAssertEqual(ModelTokenEstimate.of("。，Ａあアカ한글"), 6)
        // The prolonged sound mark and the middle dot are shared marks, as in Android's scripts.
        XCTAssertEqual(ModelTokenEstimate.characters("ー・"), 0.5)
        XCTAssertEqual(ModelTokenEstimate.of("😀"), 1, "an emoji is one other character")
    }

    func testImagesCountFixedOrByPixels() throws {
        let png = Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 1])
        let image = try ModelAttachment.image(data: png, mimeType: "image/png")
        let text = try ModelAttachment.text(utf8: Data("abcdefgh".utf8))
        XCTAssertEqual(ModelTokenEstimate.of([ModelMessage(userText: "abcd", attachments: [image, text, image])]), 2003)
        XCTAssertEqual(ModelTokenEstimate.image(width: 1224, height: 2700), 4407)
        XCTAssertEqual(ModelTokenEstimate.image(width: 580, height: 1280), 990)
        XCTAssertEqual(ModelTokenEstimate.image(width: 0, height: 10), 1000)
    }

    func testClipKeepsTheLongestStartThatFits() {
        XCTAssertEqual(ModelTokenEstimate.clip("abcdefgh", maxTokens: 2), "abcdefgh")
        XCTAssertEqual(ModelTokenEstimate.clip("abcdefghij", maxTokens: 2), "abcd…", "one token kept for the hint")
        XCTAssertEqual(ModelTokenEstimate.clip("茶茶茶茶", maxTokens: 2), "茶…")
        XCTAssertEqual(ModelTokenEstimate.clip("abc", maxTokens: 0), "")
    }

    func testCalibrationBlendsAndStaysInRange() {
        XCTAssertEqual(ModelTokenEstimate.calibrated(previous: nil, estimated: 100, actual: 150), 1.5)
        XCTAssertEqual(ModelTokenEstimate.calibrated(previous: 1.5, estimated: 100, actual: 100), 1.35, accuracy: 1e-9)
        XCTAssertEqual(ModelTokenEstimate.calibrated(previous: nil, estimated: 100, actual: 1000), 3)
        XCTAssertEqual(ModelTokenEstimate.calibrated(previous: 1.2, estimated: 0, actual: 10), 1.2)
    }
}

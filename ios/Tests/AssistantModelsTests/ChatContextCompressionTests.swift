import XCTest
@testable import AssistantModels

/// Android core ContextCompressorTest, for the chat's text turns (a turn is
/// the user's message and the reply).
final class ChatContextCompressionTests: XCTestCase {
    private static func pair(_ user: String, _ reply: String) -> [ModelMessage] {
        [ModelMessage(role: "user", content: user), ModelMessage(role: "assistant", content: reply)]
    }

    /// About 48 + 500 tokens a turn.
    private static func history(_ count: Int) -> [ModelMessage] {
        (0..<count).flatMap { pair("question \($0) " + String(repeating: "q", count: 180),
                                    "answer \($0) " + String(repeating: "a", count: 1990)) }
    }

    private static let prompt = "next"
    private static var current: [ModelMessage] { [ModelMessage(role: "user", content: prompt)] }

    /// A sent request's estimate, the whole of it.
    private static func size(_ messages: [ModelMessage], overhead: Int = 0) -> Int {
        ChatContextCompressor.scaled(ModelTokenEstimate.of(messages) + overhead)
    }

    /// The estimate ChatContextWindow compares with the trigger: the history, then the current turn.
    private static func request(_ history: [ModelMessage], overhead: Int = 0) -> Int {
        ChatContextCompressor.scaled(ModelTokenEstimate.of(history) + ModelTokenEstimate.of(current) + overhead)
    }

    /// Android's windowFor: the smallest window whose trigger is at least `trigger`.
    private static func window(for trigger: Int) -> Int {
        var low = 1, high = 100_000_000
        while low < high {
            let middle = (low + high) / 2
            if ModelContextLimits.of(window: middle).trigger >= trigger { high = middle } else { low = middle + 1 }
        }
        return low
    }

    private static func budget(_ window: Int, overhead: Int = 0) -> ChatContextBudget {
        ChatContextBudget(limits: .of(window: window), overheadTokens: overhead)
    }

    private static func summary(_ window: ChatContextWindow) -> [String]? {
        guard let first = window.messages.first, first.content.hasPrefix(ChatContextCompressor.header) else { return nil }
        return first.content.components(separatedBy: "\n")
    }

    func testUnderTheTriggerTheHistoryIsSentAsItIs() throws {
        let history = Self.history(20)
        let window = try ChatContextWindow(history: history, context: [], prompt: Self.prompt, budget: Self.budget(128_000), previous: nil)
        XCTAssertEqual(window.messages, history + Self.current)
        XCTAssertNil(window.compaction)
        XCTAssertFalse(window.compacted)
        XCTAssertEqual(window.retainedTurns, 20)
        XCTAssertEqual(window.foldedTurns + window.omittedTurns, 0)
    }

    func testFoldsTheOldestTurnsAndKeepsTheLatestTwelve() throws {
        let history = Self.history(40)
        let window = try ChatContextWindow(history: history, context: [], prompt: Self.prompt,
                                           budget: Self.budget(Self.window(for: Self.request(history)) - 1), previous: nil)
        XCTAssertTrue(window.compacted)
        XCTAssertEqual(window.foldedTurns, 28)
        XCTAssertEqual(window.retainedTurns, 12)
        XCTAssertEqual(window.omittedTurns, 0)
        let lines = try XCTUnwrap(Self.summary(window))
        XCTAssertEqual(Array(lines.prefix(2)), [ChatContextCompressor.header, ChatContextCompressor.reminder])
        XCTAssertEqual(lines.count, 2 + 28)
        XCTAssertTrue(lines[2].hasPrefix("Turn 1 · user: question 0 qqq") && lines[2].contains("… → reply: answer 0 aaa") && lines[2].hasSuffix("…"),
                      lines[2])
        XCTAssertTrue(lines[29].hasPrefix("Turn 28 · user: question 27 "))
        XCTAssertEqual(window.messages[0].role, "user")
        XCTAssertEqual(Array(window.messages[1...24]), Array(history.suffix(24)), "the latest twelve turns go as they were")
        XCTAssertEqual(window.messages.last, Self.current[0])
        XCTAssertEqual(history, Self.history(40), "the full history is not changed")
    }

    func testAppendOnlyBetweenCompressions() throws {
        let all = Self.history(80)
        let budget = Self.budget(32_000)
        var previous: ChatContextCompaction?
        var last: [ModelMessage]?
        var compressions: [Int] = []
        for count in 1...80 {
            let history = Array(all.prefix(2 * count))
            let window = try ChatContextWindow(history: history, context: [], prompt: Self.prompt, budget: budget, previous: previous)
            let sent = Array(window.messages.dropLast())
            if window.compacted { compressions.append(count) }
            else if let last { XCTAssertTrue(sent.starts(with: last), "turn \(count) only appends") }
            XCTAssertLessThanOrEqual(Self.size(window.messages), budget.limits.usable, "turn \(count) fits")
            previous = window.compaction
            last = sent
        }
        XCTAssertFalse(compressions.isEmpty)
        XCTAssertLessThanOrEqual(compressions.count, 10, "\(compressions)")
        for (earlier, later) in zip(compressions, compressions.dropFirst()) {
            XCTAssertGreaterThan(later - earlier, 1, "a compression is followed by appends: \(compressions)")
        }
    }

    func testOldLongRepliesAreCutBeforeTheLatestTwelveFirst() throws {
        let old = (0..<8).flatMap { Self.pair("old \($0)", "日誌" + String(repeating: "x", count: 7998)) }
        let recent = (8..<20).flatMap { Self.pair("recent \($0)", String(repeating: "r", count: 400)) }
        let history = old + recent
        let window = try ChatContextWindow(history: history, context: [], prompt: Self.prompt,
                                           budget: Self.budget(Self.window(for: Self.request(history)) - 1), previous: nil)
        XCTAssertTrue(window.compacted)
        XCTAssertEqual(window.foldedTurns, 0, "cutting the old replies is enough")
        XCTAssertEqual(window.retainedTurns, 20)
        XCTAssertNil(Self.summary(window))
        for index in 0..<8 {
            let reply = window.messages[2 * index + 1].content
            XCTAssertTrue(reply.hasPrefix("日誌xxx") && reply.hasSuffix(ChatContextCompressor.shortened), reply)
            XCTAssertEqual(window.messages[2 * index], history[2 * index], "the user's words are not cut")
        }
        XCTAssertEqual(Array(window.messages[16..<40]), recent)
    }

    func testAnOversizedNewestReplyIsCutToFitTheWindow() throws {
        let huge = Self.pair("show the log", String(repeating: "日志", count: 40_000))
        let history = Self.pair("a", "b") + Self.pair("c", "d") + Self.pair("e", "f") + huge
        let budget = Self.budget(16_000, overhead: 1000)
        let window = try ChatContextWindow(history: history, context: [], prompt: Self.prompt, budget: budget, previous: nil)
        XCTAssertLessThanOrEqual(Self.size(window.messages, overhead: 1000), budget.limits.usable)
        let reply = try XCTUnwrap(window.messages.dropLast().last)
        XCTAssertTrue(reply.role == "assistant" && reply.content.hasPrefix("日志日志") && reply.content.hasSuffix(ChatContextCompressor.shortened))
        XCTAssertTrue(window.messages.contains(ModelMessage(role: "user", content: "show the log")))
        XCTAssertEqual(window.omittedTurns, 0)
    }

    func testTheUsersOwnLongWordsAreLeftOutRatherThanCut() throws {
        let long = String(repeating: "請幫我整理", count: 4000)
        let history = Self.pair("hello", "hi") + Self.pair(long, "done")
        let budget = Self.budget(16_000)
        let window = try ChatContextWindow(history: history, context: [], prompt: Self.prompt, budget: budget, previous: nil)
        XCTAssertLessThanOrEqual(Self.size(window.messages), budget.limits.usable)
        XCTAssertFalse(window.messages.contains { $0.content.hasPrefix("請幫我整理") && $0.content.count < long.count },
                       "never sent cut short")
        XCTAssertGreaterThan(window.omittedTurns, 0)
    }

    func testAVeryLongConversationStillFitsByLeavingOutTheOldestSummaryLines() throws {
        let history = Self.history(400)
        let budget = Self.budget(8_000)
        let window = try ChatContextWindow(history: history, context: [], prompt: Self.prompt, budget: budget, previous: nil)
        XCTAssertLessThanOrEqual(Self.size(window.messages), budget.limits.usable)
        XCTAssertGreaterThan(window.omittedTurns, 0)
        XCTAssertEqual(window.omittedTurns + window.foldedTurns + window.retainedTurns, 400)
        let lines = try XCTUnwrap(Self.summary(window))
        XCTAssertTrue(lines.last?.hasPrefix("Turn \(400 - window.retainedTurns) · ") == true, "the newest summary lines stay")
        XCTAssertFalse(lines.contains { $0.hasPrefix("Turn 1 · ") })
    }

    func testTheOverheadCountsAgainstTheBudget() throws {
        let history = Self.history(20)
        let window = Self.window(for: Self.request(history))
        XCTAssertFalse(try ChatContextWindow(history: history, context: [], prompt: Self.prompt, budget: Self.budget(window), previous: nil).compacted)
        XCTAssertTrue(try ChatContextWindow(history: history, context: [], prompt: Self.prompt,
                                            budget: Self.budget(window, overhead: 100), previous: nil).compacted)
    }

    func testOtherLinesOrAnEditedHistoryStartAgain() throws {
        let history = Self.history(40)
        let small = Self.budget(32_000)
        let first = try ChatContextWindow(history: history, context: [], prompt: Self.prompt, budget: small, previous: nil)
        let compaction = try XCTUnwrap(first.compaction)
        let again = try ChatContextWindow(history: history, context: [], prompt: Self.prompt, budget: small, previous: compaction)
        XCTAssertFalse(again.compacted)
        XCTAssertEqual(again.messages, first.messages, "the same compression is sent again")
        let large = try ChatContextWindow(history: history, context: [], prompt: Self.prompt, budget: Self.budget(1_000_000), previous: compaction)
        XCTAssertEqual(large.messages, history + Self.current, "a larger window sends everything again")
        XCTAssertNil(large.compaction)
        var edited = history
        edited[0] = ModelMessage(role: "user", content: "changed")
        let rebuilt = try ChatContextWindow(history: edited, context: [], prompt: Self.prompt, budget: small, previous: compaction)
        XCTAssertTrue(rebuilt.compacted)
        XCTAssertTrue(Self.summary(rebuilt)?[2].hasPrefix("Turn 1 · user: changed → reply: answer 0") == true)
    }

    func testTheCurrentTurnAndContextAlwaysGoWholeOrAreRefused() throws {
        let context = [ModelMessage(role: "user", content: "參考資料")]
        let window = try ChatContextWindow(history: Self.history(40), context: context, prompt: Self.prompt,
                                           budget: Self.budget(16_000), previous: nil)
        XCTAssertEqual(Array(window.messages.suffix(2)), context + Self.current)
        let tooLong = String(repeating: "x", count: 200_000)
        XCTAssertThrowsError(try ChatContextWindow(history: [], context: [], prompt: tooLong, budget: Self.budget(64_000), previous: nil)) {
            XCTAssertEqual($0 as? ChatContextWindowError, .currentTurnTooLarge)
        }
        XCTAssertThrowsError(try ChatContextWindow(history: [], context: [], prompt: "hi", budget: Self.budget(64_000, overhead: 60_000), previous: nil)) {
            XCTAssertEqual($0 as? ChatContextWindowError, .currentTurnTooLarge, "the overhead counts too")
        }
        XCTAssertThrowsError(try ChatContextWindow(history: [ModelMessage(role: "user", content: "u")], context: [], prompt: "x",
                                                   budget: Self.budget(64_000), previous: nil)) {
            XCTAssertEqual($0 as? ChatContextWindowError, .invalidHistory)
        }
    }

    func testNoMessageCountLimit() throws {
        let history = (0..<100).flatMap { Self.pair("u\($0)", "a\($0)") }
        let window = try ChatContextWindow(history: history, context: [], prompt: Self.prompt, budget: Self.budget(64_000), previous: nil)
        XCTAssertEqual(window.messages.count, 201, "the 32-message cap is gone (owner, 11/29)")
        XCTAssertEqual(window.retainedTurns, 100)
    }
}

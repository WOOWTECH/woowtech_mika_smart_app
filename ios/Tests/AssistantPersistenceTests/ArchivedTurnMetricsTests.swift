import AssistantPersistence
import XCTest

/// A turn's elapsed time and tokens in the archive (v7), and the conversation's total (Android ConversationTokens).
final class ArchivedTurnMetricsTests: XCTestCase {
    private func destination() throws -> ConversationDestination {
        try ConversationDestination(baseURL: "https://archive.example.invalid/v1", model: "fixture", credentialAccount: UUID())
    }

    private func metrics(_ milliseconds: Int64 = 12_000, input: Int64 = 12_000, output: Int64 = 345, cached: Int64 = 8_000,
                         replies: Int = 2, unreported: Int = 0) throws -> ArchivedTurnMetrics {
        try ArchivedTurnMetrics(elapsedMilliseconds: milliseconds, inputTokens: input, outputTokens: output, cachedTokens: cached,
                                replies: replies, unreported: unreported)
    }

    private func json(_ value: some Encodable) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
    }

    func testMetricsAreCheckedAndAnEmptyReportShowsNoTokens() throws {
        XCTAssertThrowsError(try metrics(-1))
        XCTAssertThrowsError(try metrics(input: -1))
        XCTAssertThrowsError(try metrics(input: 10, cached: 11), "cache hits are part of input")
        XCTAssertThrowsError(try metrics(replies: 1, unreported: 2))
        XCTAssertEqual(try metrics().tokens, 12_345)
        XCTAssertNil(try metrics(input: 0, output: 0, cached: 0, replies: 0).tokens, "never 0 Token")
    }

    func testATurnEncodesItsMetricsWithShortKeysAndRowsWithoutThemKeepTheirEncoding() throws {
        let plain = try ArchivedConversationTurn(userText: "Q", assistantText: "A")
        XCTAssertNil(try json(plain)["metrics"])
        let measured = try ArchivedConversationTurn(userText: "Q", assistantText: "A", metrics: metrics())
        let encoded = try XCTUnwrap(try json(measured)["metrics"] as? [String: Int])
        XCTAssertEqual(encoded, ["elapsedMs": 12_000, "input": 12_000, "output": 345, "cached": 8_000, "replies": 2, "unreported": 0])
        let back = try JSONDecoder().decode(ArchivedConversationTurn.self, from: JSONEncoder().encode(measured))
        XCTAssertEqual(back, measured)
        var forged = try json(measured)
        forged["metrics"] = ["elapsedMs": 1, "input": 1, "output": 1, "cached": 2, "replies": 1, "unreported": 0]
        XCTAssertThrowsError(try JSONDecoder().decode(ArchivedConversationTurn.self, from: JSONSerialization.data(withJSONObject: forged)))
    }

    func testMetricsNeedTheV7ArchiveWhichNeverDowngrades() throws {
        let dest = try destination()
        var plain = ConversationArchive()
        try plain.save(ArchivedConversation(id: UUID(), destination: dest, updatedAt: Date(timeIntervalSince1970: 100),
                                            turns: [ArchivedConversationTurn(userText: "Q", assistantText: "A")]))
        XCTAssertEqual(try json(plain)["version"] as? Int, 2, "answers without metrics keep the v2 encoding")

        let record = try ArchivedConversation(id: UUID(), destination: dest, updatedAt: Date(timeIntervalSince1970: 100), turns: [
            ArchivedConversationTurn(userText: "Q", assistantText: "A", metrics: metrics()),
            ArchivedConversationTurn(userText: "Stopped", assistantText: "已取消", outcome: .cancelled, metrics: metrics(replies: 0, unreported: 0)),
        ])
        var archive = ConversationArchive()
        try archive.save(record)
        let bytes = try JSONEncoder().encode(archive)
        XCTAssertEqual(try json(archive)["version"] as? Int, 7)
        XCTAssertEqual(try JSONDecoder().decode(ConversationArchive.self, from: bytes), archive)
        XCTAssertEqual(archive.conversations[0].turns.map(\.metrics), record.turns.map(\.metrics))

        var forged = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        forged["version"] = 6
        XCTAssertThrowsError(try JSONDecoder().decode(ConversationArchive.self, from: JSONSerialization.data(withJSONObject: forged)),
                             "v6 cannot carry metrics")
        forged["version"] = 8
        XCTAssertThrowsError(try JSONDecoder().decode(ConversationArchive.self, from: JSONSerialization.data(withJSONObject: forged)))

        try archive.delete(id: record.id)
        XCTAssertEqual(try json(archive)["version"] as? Int, 7, "v7 never downgrades")
    }

    func testABranchKeepsItsTurnsMetrics() throws {
        let dest = try destination()
        let turns = [try ArchivedConversationTurn(userText: "Q1", assistantText: "A1", metrics: metrics()),
                     try ArchivedConversationTurn(userText: "Q2", assistantText: "A2", metrics: metrics(5_000, input: 10, output: 1, cached: 0))]
        let record = try ArchivedConversation(id: UUID(), destination: dest, updatedAt: Date(timeIntervalSince1970: 100), turns: turns)
        var archive = ConversationArchive()
        try archive.save(record)
        let plan = try ConversationBranchPlan.prepare(in: archive, source: record, assistantID: turns[1].assistantID, targetID: UUID(),
                                                      title: "Branch", at: Date(timeIntervalSince1970: 200), isBusy: false,
                                                      hasUnfinishedOrUnsavedTurn: false)
        XCTAssertEqual(plan.branch.turns.map(\.metrics), turns.map(\.metrics))
        let branched = try plan.applying(to: archive, isBusy: false, hasUnfinishedOrUnsavedTurn: false)
        XCTAssertEqual(try json(branched)["version"] as? Int, 7)
    }

    /// The host rebuilds every turn when it saves the next one: an earlier turn whose metrics were not carried back
    /// is a different turn, so the save is refused rather than wiping them.
    func testSavingTheNextTurnWithoutAnEarlierTurnsMetricsIsStale() throws {
        let dest = try destination(), id = UUID()
        let first = try ArchivedConversationTurn(userText: "Q1", assistantText: "A1", metrics: metrics())
        var archive = ConversationArchive()
        try archive.save(ArchivedConversation(id: id, destination: dest, updatedAt: Date(timeIntervalSince1970: 100), turns: [first]))
        let lost = try ArchivedConversationTurn(userID: first.userID, assistantID: first.assistantID, userText: "Q1", assistantText: "A1")
        let next = try ArchivedConversationTurn(userText: "Q2", assistantText: "A2", metrics: metrics())
        XCTAssertThrowsError(try archive.save(ArchivedConversation(id: id, destination: dest, updatedAt: Date(timeIntervalSince1970: 200),
                                                                   turns: [lost, next]))) { error in
            XCTAssertEqual(error as? ConversationArchiveError, .staleConversation)
        }
        try archive.save(ArchivedConversation(id: id, destination: dest, updatedAt: Date(timeIntervalSince1970: 200), turns: [first, next]))
        XCTAssertEqual(archive.conversations[0].turns.map(\.metrics), [first.metrics, next.metrics])
    }

    func testTheConversationTotalIsAtLeastWhenATurnIsMissingOrUnreported() throws {
        XCTAssertNil(ConversationTokenTotal.of([]))
        XCTAssertNil(ConversationTokenTotal.of([try metrics(input: 0, output: 0, cached: 0, replies: 1, unreported: 1), nil]),
                     "nothing reported: no line at all")
        XCTAssertEqual(ConversationTokenTotal.of([try metrics(), try metrics(input: 100, output: 0, cached: 0)]),
                       ConversationTokenTotal(tokens: 12_445, turns: 2, missing: 0))
        let partial = try XCTUnwrap(ConversationTokenTotal.of([try metrics(), nil, try metrics(input: 5, output: 5, cached: 0, replies: 2, unreported: 1)]))
        XCTAssertEqual(partial, ConversationTokenTotal(tokens: 12_355, turns: 3, missing: 2))
        XCTAssertTrue(partial.partial)
    }
}

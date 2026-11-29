import Foundation

/// How long one turn took and what its model replies reported, kept with the turn (Android keeps a run's
/// RunMetrics in its own file under the turn's runId). Display metadata only: never part of what a model is sent.
/// Every validated reply of the turn counts, side calls included (vision, MCP, web tasks; owner 11/29); input
/// includes cache hits and output includes reasoning.
public struct ArchivedTurnMetrics: Codable, Equatable, Sendable {
    /// From sending the question to the end of the turn, waits for the person included.
    public let elapsedMilliseconds: Int64
    public let inputTokens: Int64
    public let outputTokens: Int64
    public let cachedTokens: Int64
    /// Validated model replies, and how many of them brought no usable report.
    public let replies: Int
    public let unreported: Int

    public init(elapsedMilliseconds: Int64, inputTokens: Int64 = 0, outputTokens: Int64 = 0, cachedTokens: Int64 = 0,
                replies: Int = 0, unreported: Int = 0) throws {
        guard elapsedMilliseconds >= 0, inputTokens >= 0, outputTokens >= 0, cachedTokens >= 0, cachedTokens <= inputTokens,
              replies >= 0, (0...replies).contains(unreported)
        else { throw ConversationArchiveError.invalidData }
        self.elapsedMilliseconds = elapsedMilliseconds
        self.inputTokens = inputTokens; self.outputTokens = outputTokens; self.cachedTokens = cachedTokens
        self.replies = replies; self.unreported = unreported
    }

    /// Input and output, or nil when nothing was reported: the turn never shows "0 Token" (Android ConversationTokens.turn).
    public var tokens: Int64? {
        let (sum, overflow) = inputTokens.addingReportingOverflow(outputTokens)
        let total = overflow ? Int64.max : sum
        return total > 0 ? total : nil
    }

    private enum CodingKeys: String, CodingKey {
        case elapsedMilliseconds = "elapsedMs", inputTokens = "input", outputTokens = "output", cachedTokens = "cached",
             replies, unreported
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(elapsedMilliseconds: c.decode(Int64.self, forKey: .elapsedMilliseconds),
                      inputTokens: c.decode(Int64.self, forKey: .inputTokens), outputTokens: c.decode(Int64.self, forKey: .outputTokens),
                      cachedTokens: c.decode(Int64.self, forKey: .cachedTokens),
                      replies: c.decode(Int.self, forKey: .replies), unreported: c.decode(Int.self, forKey: .unreported))
    }
}

/// What a conversation's turns add up to (Android ConversationTokens): a turn without metrics (saved before they
/// existed, or left unfinished when the app closed) or with a reply that reported nothing makes it "at least";
/// nil when no turn reported anything, so the chat never says "0 Token".
public struct ConversationTokenTotal: Equatable, Sendable {
    public let tokens: Int64
    public let turns: Int
    public let missing: Int
    public var partial: Bool { missing > 0 }

    public init(tokens: Int64, turns: Int, missing: Int) {
        self.tokens = tokens; self.turns = turns; self.missing = missing
    }

    /// One entry per finished turn, nil for a turn without metrics.
    public static func of(_ turns: [ArchivedTurnMetrics?]) -> ConversationTokenTotal? {
        var sum: Int64 = 0, missing = 0
        for metrics in turns {
            guard let metrics else { missing += 1; continue }
            let (next, overflow) = sum.addingReportingOverflow(metrics.tokens ?? 0)
            sum = overflow ? .max : next
            if metrics.unreported > 0 { missing += 1 }
        }
        return sum > 0 ? ConversationTokenTotal(tokens: sum, turns: turns.count, missing: missing) : nil
    }
}

import Foundation

/// What the chat sends besides the conversation, and the model's lines
/// (ModelContextLimits). `overheadTokens` is the estimate, not yet scaled, of
/// the system prompt and offers every request carries; the current turn is
/// counted by ChatContextWindow itself.
public struct ChatContextBudget: Equatable, Sendable {
    public let limits: ModelContextLimits
    public let overheadTokens: Int

    public init(limits: ModelContextLimits, overheadTokens: Int = 0) {
        self.limits = limits; self.overheadTokens = max(overheadTokens, 0)
    }
}

/// One compression of a conversation (Android ContextCompressor's view): the
/// complete turns it was made from, and what is sent for them from then on.
/// Later requests send `base` and the turns after it unchanged, append-only,
/// until the trigger is crossed again; the provider's prefix cache survives.
/// Kept by the host for the conversation it belongs to; it is only valid while
/// the conversation still starts with the covered turns and for the same lines.
public struct ChatContextCompaction: Equatable, Sendable {
    let covered: [ModelMessage]
    let base: [ModelMessage]
    let limits: ModelContextLimits
    /// Complete turns sent as they were, those in the summary, those left out.
    let keptTurns: Int
    public let foldedTurns: Int
    public let omittedTurns: Int
    let estimate: Int
}

/// Android's ContextCompressor for the chat's text turns. On iOS a turn is the
/// user's message and the reply (tools, skills, MCP and web tasks run in their
/// own steps and never enter the history), so a turn is what Android calls a
/// round. Nothing calls a model; the full history is never changed.
///
/// A request whose estimate crosses the trigger is compressed once, lightest
/// first, taking the first level under the target (or the smallest):
/// 1. replies over 1000 tokens before the latest 12 turns are cut short;
/// 2. the turns before the latest 12 fold into one fixed summary;
/// 3. the same with every reply but the latest cut short, keeping 12, 6, then 1.
/// When even that is over the usable window, long kept replies are cut from the
/// newest; then (iOS only) the oldest summary lines and kept turns are left out.
/// The user's own words are never cut, only clipped in a summary line.
enum ChatContextCompressor {
    static let keepRecent = 12
    static let aggressiveKeep = 6
    /// Android ContextCompressor.UNCALIBRATED_SCALE: the estimate runs low for
    /// English and JSON, so compress a little early rather than overflow.
    static let scale = 1.2
    /// Android HistoryPruner.BIG_RESULT_TOKENS.
    static let bigReplyTokens = 1_000
    /// Android HistoryPruner.LONG_TEXT: what a cut reply keeps.
    static let shortReplyCharacters = 300
    /// Android ContextCompressor.GOAL_LIMIT: the user's words in a summary line.
    static let userClipCharacters = 120
    static let replyClipCharacters = 60
    static let header = "Earlier conversation (compressed):"
    static let reminder = "Only the latest user message is the current request; the earlier turns are for reference only."
    static let shortened = "(the rest of this earlier reply was left out to save space)"

    struct Turn: Equatable {
        let user: ModelMessage
        let reply: ModelMessage
    }

    struct Outcome {
        let messages: [ModelMessage]
        let compaction: ChatContextCompaction?
        let compacted: Bool
        let retainedTurns: Int
        let foldedTurns: Int
        let omittedTurns: Int
    }

    /// One compression level: the summary's lines, then the turns kept whole.
    private struct Candidate {
        var lines: [String]
        var kept: [Turn]
        var folded: Int
        var omitted = 0

        var messages: [ModelMessage] {
            let summary = lines.isEmpty ? [] : [ModelMessage(role: "user", content: ([header, reminder] + lines).joined(separator: "\n"))]
            return summary + kept.flatMap { [$0.user, $0.reply] }
        }
    }

    /// `history` is complete turns (user, then assistant); `fixedTokens` the
    /// unscaled estimate of everything else this request sends.
    static func send(history: [ModelMessage], fixedTokens: Int, limits: ModelContextLimits,
                     previous: ChatContextCompaction?) -> Outcome {
        let view = previous.flatMap { valid($0, history: history, limits: limits) }
        let sent = view.map { $0.base + history[$0.covered.count...] } ?? history
        let newTurns = view.map { (history.count - $0.covered.count) / 2 } ?? history.count / 2
        let size = scaled(ModelTokenEstimate.of(sent) + fixedTokens)
        // After a compression the request grows at least a margin before the next one, but never past usable.
        let trigger = view.map { min(max(limits.trigger, scaled($0.estimate + fixedTokens) + limits.margin), limits.usable) }
            ?? limits.trigger
        if size <= trigger {
            return Outcome(messages: sent, compaction: view, compacted: false,
                           retainedTurns: (view?.keptTurns ?? 0) + newTurns,
                           foldedTurns: view?.foldedTurns ?? 0, omittedTurns: view?.omittedTurns ?? 0)
        }
        let next = compact(history, limits: limits, fixedTokens: fixedTokens)
        return Outcome(messages: next.base, compaction: next, compacted: true, retainedTurns: next.keptTurns,
                       foldedTurns: next.foldedTurns, omittedTurns: next.omittedTurns)
    }

    private static func valid(_ view: ChatContextCompaction, history: [ModelMessage],
                              limits: ModelContextLimits) -> ChatContextCompaction? {
        guard view.limits == limits, view.covered.count <= history.count,
              history[..<view.covered.count].elementsEqual(view.covered) else { return nil }
        return view
    }

    private static func compact(_ history: [ModelMessage], limits: ModelContextLimits,
                                fixedTokens: Int) -> ChatContextCompaction {
        let turns = stride(from: 0, to: history.count - 1, by: 2).map { Turn(user: history[$0], reply: history[$0 + 1]) }
        let overhead = Double(scaled(fixedTokens))
        let target = Double(limits.target) - overhead
        let window = Double(limits.usable) - overhead
        let pruned = prune(turns, keep: keepRecent)
        let last = prune(turns, keep: 1)
        let ladder = [Candidate(lines: [], kept: pruned, folded: 0), fold(pruned, keep: keepRecent)]
            + [keepRecent, aggressiveKeep, 1].map { fold(last, keep: $0) }
        // Android takes the heaviest level when none reaches the target; short turns can
        // make a summary line longer than its turn, so the smallest level is taken here.
        let sizes = ladder.map { tokens($0.messages) }
        var chosen = ladder[sizes.firstIndex { $0 <= target } ?? sizes.indices.min { sizes[$0] < sizes[$1] } ?? 0]
        if tokens(chosen.messages) > window { chosen = fitted(chosen, window: window) }
        let base = chosen.messages
        return ChatContextCompaction(covered: history, base: base, limits: limits, keptTurns: chosen.kept.count,
                                     foldedTurns: chosen.folded, omittedTurns: chosen.omitted,
                                     estimate: ModelTokenEstimate.of(base))
    }

    /// Android HistoryPruner.prune: before the latest `keep` turns, a reply over
    /// 1000 tokens keeps its start and a note; the user's words stay as they are.
    private static func prune(_ turns: [Turn], keep: Int) -> [Turn] {
        let line = max(turns.count - keep, 0)
        return turns.enumerated().map { index, turn in index < line ? shrunk(turn) : turn }
    }

    private static func shrunk(_ turn: Turn) -> Turn {
        guard ModelTokenEstimate.of(turn.reply.content) > bigReplyTokens else { return turn }
        let start = String(turn.reply.content.prefix(shortReplyCharacters))
        return Turn(user: turn.user, reply: ModelMessage(role: turn.reply.role, content: start + "…\n" + shortened))
    }

    /// The turns before the latest `keep` become one summary line each.
    private static func fold(_ turns: [Turn], keep: Int) -> Candidate {
        let cut = max(turns.count - keep, 0)
        let lines = turns[..<cut].enumerated().map { index, turn in
            "Turn \(index + 1) · user: \(clip(turn.user.content, userClipCharacters)) → reply: \(clip(turn.reply.content, replyClipCharacters))"
        }
        return Candidate(lines: lines, kept: Array(turns[cut...]), folded: cut)
    }

    /// Android HistoryPruner.shrinkOversized, then what iOS adds so a request
    /// always fits: the oldest summary lines, then the oldest kept turns, are left out.
    /// Counted as it goes (the summary joins its lines with one newline each), so a
    /// conversation of hundreds of turns is not measured again for every line.
    private static func fitted(_ candidate: Candidate, window: Double) -> Candidate {
        var out = candidate
        let newline = ModelTokenEstimate.characters("\n")
        let frame = ModelTokenEstimate.characters(header) + newline + ModelTokenEstimate.characters(reminder)
        var lineCosts = out.lines.map { ModelTokenEstimate.characters($0) + newline }
        var keptCosts = out.kept.map(characters)
        var lines = lineCosts.reduce(0, +), kept = keptCosts.reduce(0, +)
        func fits() -> Bool { (kept + (lineCosts.isEmpty ? 0 : frame + lines)).rounded(.up) * scale <= window }
        for index in out.kept.indices.reversed() where !fits() {
            out.kept[index] = shrunk(out.kept[index])
            kept += characters(out.kept[index]) - keptCosts[index]
            keptCosts[index] = characters(out.kept[index])
        }
        var dropped = 0
        while !fits(), dropped < lineCosts.count {
            lines -= lineCosts[dropped]; dropped += 1
            if dropped == lineCosts.count { lineCosts = [] }
        }
        if dropped > 0 {
            out.lines.removeFirst(min(dropped, out.lines.count)); out.folded -= dropped; out.omitted += dropped
        }
        var left = 0
        while !fits(), left < keptCosts.count {
            kept -= keptCosts[left]; left += 1
        }
        if left > 0 { out.kept.removeFirst(left); out.omitted += left }
        return out
    }

    private static func characters(_ turn: Turn) -> Double {
        ModelTokenEstimate.characters(turn.user.content) + ModelTokenEstimate.characters(turn.reply.content)
    }

    private static func clip(_ text: String, _ limit: Int) -> String {
        let one = text.replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
        return one.count <= limit ? one : String(one.prefix(limit)) + "…"
    }

    private static func tokens(_ messages: [ModelMessage]) -> Double { Double(ModelTokenEstimate.of(messages)) * scale }

    static func scaled(_ tokens: Int) -> Int { Int((Double(tokens) * scale).rounded(.up)) }
}

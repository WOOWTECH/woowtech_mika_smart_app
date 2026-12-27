import AssistantBrowser
import AssistantMCP
import AssistantPersistence
import Foundation

/// One chat turn as Play's run record keeps it (RunStore with RunEvent, read by RunTimelineViewModel and
/// SourceViewModel): its goal, how it ended, its steps with their times, and the pages its answer used. Kept on this
/// device only, the latest 30 like Play's RunStore(keep = 30); never sent to a model or a server. Keyed by the turn's
/// assistant entry, so 查看執行過程 and 來源 under an answer open its own record.
struct RunTimelineRecord: Codable, Equatable, Identifiable {
    /// Play's outcome labels: 辦成了, 沒有完成, 已取消.
    enum Outcome: String, Codable, Equatable { case succeeded, failed, cancelled }

    struct Step: Codable, Equatable {
        enum Kind: String, Codable, Equatable { case web, mcpTool, mcpResource }
        var kind: Kind
        /// ChatWebStep.Kind of a web step.
        var webKind: String?
        var site: String
        /// A web step's page title, or the control or question it names.
        var title: String
        /// An MCP step's tool or resource, and the server's name.
        var target: String?
        var server: String?
        var succeeded: Bool
        var outward: Bool
        var modelMilliseconds: Int?
        var toolMilliseconds: Int?
        var retryMilliseconds: Int

        init(kind: Kind, webKind: String? = nil, site: String = "", title: String = "", target: String? = nil,
             server: String? = nil, succeeded: Bool, outward: Bool = false, modelMilliseconds: Int? = nil,
             toolMilliseconds: Int? = nil, retryMilliseconds: Int = 0) {
            self.kind = kind; self.webKind = webKind; self.site = site
            self.title = String(RunTimelineRecord.redacted(title).prefix(120))
            self.target = target; self.server = server; self.succeeded = succeeded; self.outward = outward
            self.modelMilliseconds = modelMilliseconds; self.toolMilliseconds = toolMilliseconds
            self.retryMilliseconds = max(0, retryMilliseconds)
        }

        init(web step: ChatWebStep) {
            self.init(kind: .web, webKind: step.kind.rawValue, site: step.site, title: step.title, succeeded: step.succeeded,
                      outward: step.outward, modelMilliseconds: step.modelMilliseconds, toolMilliseconds: step.toolMilliseconds,
                      retryMilliseconds: step.retryMilliseconds)
        }
    }

    /// A page the answer used (Play's Sources event): the step that read it, and what it read there, which is the
    /// only evidence on iOS because no screen is saved (Play shows its text when it has no screenshot).
    struct Source: Codable, Equatable {
        var step: Int?
        var site: String
        var title: String
        var url: URL
        var excerpt: String?
    }

    var id: UUID
    var goal: String
    var startedAt: Date
    var endedAt: Date?
    var outcome: Outcome?
    var modelCalls: Int
    /// The 每個任務的步數上限 the turn read when it started; nil is 不限制.
    var stepLimit: Int?
    var steps: [Step]
    var sources: [Source]
    /// The turn's tokens and model replies (ArchivedTurnMetrics) for Play's 運行小結 and 匯出用量記錄; nil while it runs
    /// and on records kept before it was saved.
    var usage: Usage? = nil
    /// The main model the turn asked (Play's TaskStarted.model, in the usage log).
    var model: String? = nil
    /// The answers of branches that copied this turn (從這裡分支, 從這裡重新問). Play copies the turn with its runId, so
    /// both answers open this one record; it stays while any of them does.
    var branchAnswers: [UUID]? = nil

    struct Usage: Codable, Equatable {
        var inputTokens: Int64
        var outputTokens: Int64
        var cachedTokens: Int64
        /// Model replies that brought no usable report.
        var unreported: Int
    }

    static let maximumGoalCharacters = 2_000

    /// Play's Redactor.text, which every text of its run record goes through (the goal in RunStore.open, page titles
    /// and read text in ActivityRecord): strings shaped like an API key or a bearer token are kept as ***.
    static func redacted(_ text: String) -> String {
        var out = text
        for pattern in redactedPatterns {
            let range = NSRange(out.startIndex..., in: out)
            out = pattern.regex.stringByReplacingMatches(in: out, range: range, withTemplate: pattern.template)
        }
        return out
    }

    private static let redactedPatterns: [(regex: NSRegularExpression, template: String)] = {
        let patterns: [(String, String)] = [
            (#"\bsk-[A-Za-z0-9_\-]{16,}"#, "***"),
            (#"\bAIza[0-9A-Za-z_\-]{30,}"#, "***"),
            (#"\bAQ\.[0-9A-Za-z_\-]{20,}"#, "***"),
            (#"\bgh[pousr]_[A-Za-z0-9]{20,}"#, "***"),
            (#"\bBearer\s+[A-Za-z0-9._~+/=\-]{8,}"#, "Bearer ***"),
        ]
        // Fixed, valid patterns; RunTimelineTests runs every one.
        return patterns.map { (regex: try! NSRegularExpression(pattern: $0.0), template: $0.1) }
    }()

    /// Every answer that opens this record: its own, then the branches'.
    var answers: [UUID] { [id] + (branchAnswers ?? []) }

    /// Play RunStore.usageLog: one JSON object a line, in order. iOS keeps no event per model reply, so the log has
    /// the start (with the model), the turn's model calls and tokens, and the end.
    func usageLog() -> String {
        var lines = [Self.line([("type", .text("task_started")), ("atMs", .number(Self.ms(startedAt))),
                                ("model", model.map { LogValue.text($0) })])]
        if let usage, let endedAt {
            lines.append(Self.line([("type", .text("model_calls")), ("atMs", .number(Self.ms(endedAt))),
                                    ("calls", .number(Int64(modelCalls))), ("unreported", .number(Int64(usage.unreported))),
                                    ("inputTokens", .number(usage.inputTokens)), ("cachedTokens", .number(usage.cachedTokens)),
                                    ("outputTokens", .number(usage.outputTokens))]))
        }
        if let endedAt, let outcome {
            lines.append(Self.line([("type", .text("task_ended")), ("atMs", .number(Self.ms(endedAt))),
                                    ("outcome", .text(outcome.rawValue))]))
        }
        return lines.map { $0 + "\n" }.joined()
    }

    private enum LogValue { case text(String), number(Int64) }

    private static func line(_ fields: [(String, LogValue?)]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let body = fields.compactMap { key, value -> String? in
            guard let value else { return nil }
            switch value {
            case .number(let number): return "\"\(key)\":\(number)"
            case .text(let text):
                let quoted = (try? encoder.encode(text)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
                return "\"\(key)\":" + quoted
            }
        }
        return "{" + body.joined(separator: ",") + "}"
    }

    private static func ms(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }

    /// 檢視過程 while a web task runs: what it has done so far.
    static func live(goal: String, startedAt: Date, steps: [ChatWebStep], stepLimit: Int?) -> RunTimelineRecord {
        RunTimelineRecord(id: UUID(), goal: String(redacted(goal).prefix(maximumGoalCharacters)), startedAt: startedAt, endedAt: nil,
                          outcome: nil, modelCalls: 0, stepLimit: stepLimit, steps: steps.map(Step.init(web:)), sources: [])
    }
}

/// What the chat needs to know of a record without reading it: that 查看執行過程 opens one, and the 來源 chip.
struct RunTimelineSummary: Equatable {
    /// Where the answer's last source is, as the chip names it (Play EvidenceSource.place); nil without sources.
    let sourcePlace: String?
    let sourceCount: Int

    init(_ record: RunTimelineRecord) {
        sourcePlace = record.sources.last.map { $0.site.isEmpty ? ($0.url.host ?? $0.url.absoluteString) : $0.site }
        sourceCount = record.sources.count
    }
}

/// The record of the turn on its way. Steps arrive as they happen (MCP) or all at once when a web task ends; the
/// turn's end turns it into a record under its assistant entry.
struct RunTimelineDraft {
    private(set) var record: RunTimelineRecord
    private var webStatus: ChatWebTaskResult.Status?
    private var modelRequestedAt: Date?
    private var toolStartedAt: Date?
    private var modelMilliseconds: Int?

    init(goal: String, startedAt: Date, stepLimit: Int?, model: String? = nil) {
        record = RunTimelineRecord(id: UUID(), goal: String(RunTimelineRecord.redacted(goal).prefix(RunTimelineRecord.maximumGoalCharacters)),
                                   startedAt: startedAt, endedAt: nil, outcome: nil, modelCalls: 0, stepLimit: stepLimit,
                                   steps: [], sources: [])
        let model = model?.trimmingCharacters(in: .whitespacesAndNewlines)
        record.model = model?.isEmpty == false ? model : nil
    }

    /// 查看執行過程 while the turn runs (Play reads the record again every second while the run goes): what it has
    /// done so far, with the steps of a web task still on its way.
    func live(webSteps: [ChatWebStep] = []) -> RunTimelineRecord {
        var live = record
        live.steps += webSteps.map(RunTimelineRecord.Step.init(web:))
        return live
    }

    /// The MCP step asked the model for its next command.
    mutating func modelRequested(at date: Date = Date()) {
        modelRequestedAt = date
    }

    /// The command the model gave is being carried out. The reply that gave it counts as a model call already, so the
    /// page shows the calls while the turn runs; the turn's own tally replaces the count when it ends.
    mutating func toolStarted(at date: Date = Date()) {
        record.modelCalls += 1
        modelMilliseconds = modelRequestedAt.map { Self.milliseconds(from: $0, to: date) }
        modelRequestedAt = nil
        toolStartedAt = date
    }

    /// An MCP call or resource read came back. The first command, which the chat reply gave, has no model time.
    mutating func addMCP(_ step: MCPConversationStep, owner: MCPStepOwner?, at date: Date = Date()) {
        let kind: RunTimelineRecord.Step.Kind
        let name: String
        switch step.proposal.action {
        case .callTool(let tool, _): kind = .mcpTool; name = tool
        case .readResource(let uri): kind = .mcpResource; name = uri
        }
        let server = owner?.server.trimmingCharacters(in: .whitespacesAndNewlines)
        record.steps.append(.init(kind: kind, target: owner?.target ?? name, server: server?.isEmpty == false ? server : nil,
                                  succeeded: !step.isError, modelMilliseconds: modelMilliseconds,
                                  toolMilliseconds: toolStartedAt.map { Self.milliseconds(from: $0, to: date) }))
        modelMilliseconds = nil; toolStartedAt = nil
    }

    /// A web task ended: its steps, and the pages its answer used with what it read on each.
    mutating func addWeb(_ result: ChatWebTaskResult) {
        let offset = record.steps.count
        record.steps += result.steps.map(RunTimelineRecord.Step.init(web:))
        record.modelCalls += result.modelCalls
        webStatus = result.status
        record.sources = result.sources.map { source in
            let reader = result.steps.last { $0.url == source.url && ($0.kind == .read || $0.kind == .find) }
                ?? result.steps.last { $0.url == source.url }
            let excerpt = reader.flatMap { result.evidence[$0.id] }.map(RunTimelineRecord.redacted)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return RunTimelineRecord.Source(step: reader.map { offset + $0.id }, site: source.site,
                                            title: RunTimelineRecord.redacted(source.title),
                                            url: source.url, excerpt: excerpt?.isEmpty == false ? excerpt : nil)
        }
    }

    /// The turn ended as `outcome` (nil: an answer). `modelCalls` is the turn's tally of model replies, side calls
    /// included, when it has one; `usage` is the turn's metrics, for 運行小結 and the usage log.
    func finished(id: UUID, outcome: ArchivedConversationTurn.Outcome?, modelCalls: Int?,
                  usage: ArchivedTurnMetrics? = nil, at date: Date = Date()) -> RunTimelineRecord {
        var ended = record
        ended.id = id
        ended.endedAt = date
        switch outcome {
        case .failed?: ended.outcome = .failed
        case .cancelled?: ended.outcome = .cancelled
        case nil:
            switch webStatus {
            case .notDone?, .failed?: ended.outcome = .failed
            case .stopped?: ended.outcome = .cancelled
            case .succeeded?, nil: ended.outcome = .succeeded
            }
        }
        if let modelCalls { ended.modelCalls = max(modelCalls, ended.modelCalls) }
        if let usage {
            ended.usage = .init(inputTokens: usage.inputTokens, outputTokens: usage.outputTokens, cachedTokens: usage.cachedTokens,
                                unreported: usage.unreported)
        }
        return ended
    }

    static func milliseconds(from start: Date, to end: Date) -> Int {
        Int(clamping: Int64((max(0, end.timeIntervalSince(start)) * 1000).rounded()))
    }
}

/// The records on this device: one small JSON file a turn, the latest `keep` by start time (Play keeps 30 runs).
final class RunTimelineStore {
    static let keep = 30
    let root: URL
    let keep: Int

    init(root: URL, keep: Int = RunTimelineStore.keep) {
        precondition(keep > 0)
        self.root = root
        self.keep = keep
    }

    /// Same scope as the conversation archive ("personal", or an isolated UI test namespace), like the attachments.
    @MainActor static func live(arguments: [String] = ProcessInfo.processInfo.arguments) -> RunTimelineStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let location = try? ConversationArchiveStore.location(arguments: arguments)
        let scope = location?.url.deletingLastPathComponent().lastPathComponent ?? "personal"
        let store = RunTimelineStore(root: base.appendingPathComponent("RunTimelines/" + scope, isDirectory: true))
        if location?.reset == true { try? FileManager.default.removeItem(at: store.root) }
        return store
    }

    private func url(for id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString.lowercased() + ".json", isDirectory: false)
    }

    /// The record that answer `id` opens: its own, or the one a branch copied it from.
    func load(_ id: UUID) -> RunTimelineRecord? {
        if let data = try? Data(contentsOf: url(for: id)), let record = try? Self.decoder.decode(RunTimelineRecord.self, from: data) {
            return record
        }
        return all().first { $0.branchAnswers?.contains(id) == true }
    }

    /// Play turns backup off for the whole app (allowBackup="false"), so its run records never leave the phone. The
    /// records hold goals and page text, so they stay out of iCloud and computer backups here too, like the
    /// conversations.
    private func write(_ record: RunTimelineRecord) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var folder = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        try Self.encoder.encode(record).write(to: url(for: record.id), options: [.atomic])
    }

    func all() -> [RunTimelineRecord] {
        let files = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? Data(contentsOf: $0) }
            .compactMap { try? Self.decoder.decode(RunTimelineRecord.self, from: $0) }
            .sorted { $0.startedAt < $1.startedAt }
    }

    /// Saves the record, removes the oldest past `keep`, and returns what is left.
    @discardableResult func save(_ record: RunTimelineRecord) throws -> [UUID: RunTimelineSummary] {
        try write(record)
        let records = all()
        for old in records.dropLast(keep) { try? FileManager.default.removeItem(at: url(for: old.id)) }
        return Self.index(records.suffix(keep))
    }

    /// Removes the records of deleted turns and returns what is left. A record a branch still opens stays, under
    /// the branch's answer.
    @discardableResult func delete(_ ids: [UUID]) -> [UUID: RunTimelineSummary] {
        let gone = Set(ids)
        for record in all() where !gone.isDisjoint(with: record.answers) {
            let left = record.answers.filter { !gone.contains($0) }
            try? FileManager.default.removeItem(at: url(for: record.id))
            guard let first = left.first else { continue }
            var kept = record
            kept.id = first
            kept.branchAnswers = left.count > 1 ? Array(left.dropFirst()) : nil
            try? write(kept)
        }
        return index()
    }

    /// A branch copied turns: each new answer opens the record of the answer it copies (Play's copied runId). The
    /// record is not copied, so it still counts once toward the latest 30.
    @discardableResult func link(_ copies: [(source: UUID, copy: UUID)]) -> [UUID: RunTimelineSummary] {
        guard !copies.isEmpty else { return index() }
        for var record in all() {
            let answers = Set(record.answers)
            let added = copies.filter { answers.contains($0.source) && !answers.contains($0.copy) }.map { $0.copy }
            guard !added.isEmpty else { continue }
            record.branchAnswers = (record.branchAnswers ?? []) + added
            try? write(record)
        }
        return index()
    }

    func index() -> [UUID: RunTimelineSummary] { Self.index(all()) }

    private static func index<S: Sequence>(_ records: S) -> [UUID: RunTimelineSummary] where S.Element == RunTimelineRecord {
        var index: [UUID: RunTimelineSummary] = [:]
        for record in records {
            let summary = RunTimelineSummary(record)
            for answer in record.answers { index[answer] = summary }
        }
        return index
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }()
}

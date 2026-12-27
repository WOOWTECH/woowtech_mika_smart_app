import AssistantBrowser
import AssistantModels
import SwiftUI

/// What 查看執行過程 or the 來源 chip under an answer opens, or 查看執行過程 under a turn still running.
enum RunTimelineRoute: Identifiable, Equatable {
    case timeline(UUID)
    case sources(UUID)
    case live(UUID)

    var id: String {
        switch self {
        case .timeline(let id): return "timeline-" + id.uuidString
        case .sources(let id): return "sources-" + id.uuidString
        case .live(let id): return "live-" + id.uuidString
        }
    }
}

/// Play RunTimelineScreen opened while the run goes: 進行中 and the steps so far, growing as they come; when the turn
/// ends the page goes on with its saved record (Play stops reading again once the run has ended).
struct RunTimelineLiveView: View {
    @ObservedObject var session: ChatSession
    let id: UUID
    let localizer: AppLocalizer

    var body: some View {
        if let task = session.webTask, session.runDraft?.record.id == id {
            WithWebTask(session: session, task: task, id: id, localizer: localizer)
        } else {
            page
        }
    }

    private var page: some View {
        let now = session.runTimelineRecord(live: id)
        return RunTimelineView(record: now.record, running: now.running, localizer: localizer)
    }

    /// A web task's steps are its own; the page follows them too.
    private struct WithWebTask: View {
        @ObservedObject var session: ChatSession
        @ObservedObject var task: ChatWebTaskSession
        let id: UUID
        let localizer: AppLocalizer

        var body: some View {
            let now = session.runTimelineRecord(live: id)
            RunTimelineView(record: now.record, running: now.running, localizer: localizer)
        }
    }
}

/// Play RunTimelineScreen, read only: the goal, the step count against the limit, the outcome (進行中 while it runs),
/// the time taken, 更多詳情 with the model calls; then each step with what it did, how it ended, its time and tags.
/// A record that is gone (only the latest 30 are kept) says so.
struct RunTimelineView: View {
    let record: RunTimelineRecord?
    var running = false
    let localizer: AppLocalizer
    var listIdentifier = "run.timeline"
    var doneIdentifier = "run.timeline.done"
    @Environment(\.dismiss) private var dismiss
    @State private var showsMore = false
    @State private var showsMetrics = false
    @State private var exportFile: RunUsageLogFile?
    @State private var exportStatus: AppText?

    private var copy: RunTimelineCopy { RunTimelineCopy(localizer: localizer) }

    var body: some View {
        NavigationStack {
            Group {
                if let record {
                    content(record)
                } else {
                    Text(verbatim: localizer.text(.runTimelineExpired))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityIdentifier("run.timeline.expired")
                }
            }
            .navigationTitle(localizer.text(.runTimelineTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(localizer.text(.chatWebProcessDone)) { dismiss() }
                        .accessibilityIdentifier(doneIdentifier)
                }
            }
        }
    }

    private func content(_ record: RunTimelineRecord) -> some View {
        List {
            Section {
                Text(verbatim: record.goal)
                    .font(.headline)
                    .accessibilityIdentifier("run.timeline.goal")
                metricsRows(record)
                if let limit = copy.stepLimit(record) {
                    valueRow(localizer.text(.runTimelineStepLimit), limit, identifier: "run.timeline.stepLimit")
                }
                valueRow(localizer.text(.runTimelineOutcome),
                         running ? localizer.text(.runTimelineRunning) : copy.outcome(record),
                         tint: !running && record.outcome == .succeeded ? .green : .secondary,
                         identifier: "run.timeline.outcome")
                // The summary line already says how long it took.
                if !running, copy.summaryLine(record) == nil, let duration = copy.duration(record) {
                    valueRow(localizer.text(.runTimelineDuration), duration, identifier: "run.timeline.duration")
                }
                exportRows(record)
                Button { showsMore.toggle() } label: {
                    HStack {
                        Text(verbatim: localizer.text(.runTimelineMore)).foregroundStyle(.primary)
                        Spacer()
                        Text(verbatim: showsMore ? localizer.text(.runTimelineCollapse) : localizer.text(.runTimelineExpand))
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(showsMore ? 90 : 0))
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityIdentifier("run.timeline.more")
                if showsMore {
                    valueRow(localizer.text(.runTimelineModelCalls), localizer.text(.runTimelineTimes(count: record.modelCalls)),
                             identifier: "run.timeline.modelCalls")
                    Text(verbatim: localizer.text(.runTimelineTimingNote))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if !record.steps.isEmpty {
                Section {
                    ForEach(Array(record.steps.enumerated()), id: \.offset) { index, step in
                        stepRow(number: index + 1, step: step)
                    }
                } header: {
                    Text(verbatim: localizer.text(.runTimelineTotalSteps(count: record.steps.count)))
                }
            }
        }
        .accessibilityIdentifier(listIdentifier)
        .sheet(item: $exportFile, onDismiss: { if let file = exportFile { Self.discard(file) } }) { file in
            DocumentSavePicker(url: file.url) { saved in
                // Play: a toast when saved; nothing when the person backs out.
                if saved { exportStatus = .runTimelineExported }
                Self.discard(file)
                exportFile = nil
            }
        }
    }

    /// Play RunMetricsSummary: one line, tap for the details (only once the turn has ended on iOS).
    @ViewBuilder private func metricsRows(_ record: RunTimelineRecord) -> some View {
        if !running, let summary = copy.summaryLine(record) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: summary).font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("run.timeline.summary")
                Button { showsMetrics.toggle() } label: {
                    Text(verbatim: showsMetrics ? localizer.text(.runTimelineCollapse)
                                                : localizer.text(.runTimelineSummaryWhereTime))
                        .font(.caption2).foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("run.timeline.metrics")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if showsMetrics {
                ForEach(Array(copy.breakdown(record).enumerated()), id: \.offset) { index, row in
                    valueRow(row.label, row.value, identifier: "run.timeline.metrics.\(index)")
                }
            }
        }
    }

    /// Play's 匯出用量記錄 row, once the turn has ended, and how the last export went.
    @ViewBuilder private func exportRows(_ record: RunTimelineRecord) -> some View {
        if !running, record.endedAt != nil {
            Button { export(record) } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: localizer.text(.runTimelineExport)).foregroundStyle(.primary)
                        Text(verbatim: localizer.text(.runTimelineExportHint)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityIdentifier("run.timeline.export")
            if let exportStatus {
                Text(verbatim: localizer.text(exportStatus))
                    .font(.footnote).foregroundStyle(exportStatus == .runTimelineExported ? Color.secondary : Color.red)
                    .accessibilityIdentifier("run.timeline.exportStatus")
            }
        }
    }

    /// Play's 匯出用量記錄: the usage log as mika-usage-<run>.jsonl, saved where the person picks.
    private func export(_ record: RunTimelineRecord) {
        exportStatus = nil
        do { exportFile = try RunUsageLogFile.write(record) } catch { exportStatus = .runTimelineExportFailed }
    }

    private static func discard(_ file: RunUsageLogFile) {
        try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent())
    }

    private func valueRow(_ title: String, _ value: String, tint: Color = .secondary, identifier: String) -> some View {
        HStack {
            Text(verbatim: title)
            Spacer()
            Text(verbatim: value).foregroundStyle(tint).multilineTextAlignment(.trailing)
                .accessibilityIdentifier(identifier)
        }
    }

    private func stepRow(number: Int, step: RunTimelineRecord.Step) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: localizer.text(.chatWebStepNumber(number: number)))
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(verbatim: copy.text(step))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("run.timeline.step.\(number)")
                Text(verbatim: copy.result(step))
                    .font(.caption).lineLimit(1)
                    .foregroundStyle(step.succeeded ? Color.secondary : Color.red)
                    .accessibilityIdentifier("run.timeline.step.\(number).result")
            }
            Text(verbatim: copy.timing(step))
                .font(.caption2).foregroundStyle(.secondary)
                .accessibilityIdentifier("run.timeline.step.\(number).timing")
            let tags = copy.tags(step)
            if !tags.isEmpty {
                HStack(spacing: 6) {
                    ForEach(Array(tags.enumerated()), id: \.offset) { _, tag in RunTimelineTagChip(tag: tag) }
                }
                .padding(.top, 3)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Play TagChip: a small pill in the tone's soft colour.
private struct RunTimelineTagChip: View {
    let tag: RunTimelineCopy.Tag

    private var tint: Color {
        switch tag.tone {
        case .ok: return .green
        case .warn: return .orange
        case .bad: return .red
        }
    }

    var body: some View {
        Text(verbatim: tag.text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(tint.opacity(0.14), in: Capsule())
    }
}

/// Play SourceScreen: each page the answer used, 第 N 步 · place · title, with what was read there (iOS saves no
/// screen, so the text is the evidence, as Play shows it when it has no screenshot).
struct RunSourceView: View {
    let record: RunTimelineRecord?
    let localizer: AppLocalizer
    @Environment(\.dismiss) private var dismiss

    private var copy: RunTimelineCopy { RunTimelineCopy(localizer: localizer) }

    var body: some View {
        NavigationStack {
            List {
                let sources = record?.sources ?? []
                if sources.isEmpty {
                    Text(verbatim: localizer.text(.runTimelineSourceNone))
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("run.sources.none")
                }
                ForEach(Array(sources.enumerated()), id: \.offset) { index, source in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: copy.sourceHeading(source))
                            .font(.body.weight(.semibold))
                            .accessibilityIdentifier("run.sources.\(index)")
                        if let excerpt = source.excerpt {
                            Text(verbatim: excerpt)
                                .font(.caption).foregroundStyle(.secondary)
                                .accessibilityIdentifier("run.sources.\(index).text")
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .accessibilityIdentifier("run.sources")
            .navigationTitle(localizer.text(.runTimelineSourceTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(localizer.text(.chatWebProcessDone)) { dismiss() }
                        .accessibilityIdentifier("run.sources.done")
                }
            }
        }
    }
}

/// Play SiteChatDoneLine's 查看執行過程: the accent words after the turn's time and tokens.
struct RunTimelineTraceLink: View {
    let localizer: AppLocalizer
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(verbatim: localizer.text(.runTimelineViewTrace))
                .scaledFont(size: 12, weight: .medium)
                .foregroundStyle(tint)
                .lineLimit(1)
                .frame(minHeight: 28)
        }
        .buttonStyle(.plain)
    }
}

/// Play SourceChip: the 來源 pill under an answer whose task read pages; the pages are on their own page.
struct RunTimelineSourceChip: View {
    let text: String
    let localizer: AppLocalizer
    let ink: Color
    let fill: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "link").font(.system(size: 13)).accessibilityHidden(true)
                Text(verbatim: text).scaledFont(size: 13).lineLimit(1).truncationMode(.tail)
            }
            .foregroundStyle(ink)
            .padding(.horizontal, 12)
            .frame(minHeight: 30)
            .background(fill, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityHint(localizer.text(.runTimelineViewSource))
    }
}

/// Play RunTimelineViewModel's wording for a record, in the interface language.
struct RunTimelineCopy {
    enum Tone: Equatable { case ok, warn, bad }
    struct Tag: Equatable {
        let text: String
        let tone: Tone
    }

    let localizer: AppLocalizer

    func outcome(_ record: RunTimelineRecord) -> String {
        switch record.outcome {
        case .succeeded?: return localizer.text(.runTimelineOutcomeSucceeded)
        case .failed?: return localizer.text(.runTimelineOutcomeFailed)
        case .cancelled?: return localizer.text(.runTimelineOutcomeCancelled)
        case nil: return localizer.text(.runTimelineOutcomeUnfinished)
        }
    }

    /// 用時: from sending to the end, when it ended.
    func duration(_ record: RunTimelineRecord) -> String? {
        record.endedAt.map { duration(RunTimelineDraft.milliseconds(from: record.startedAt, to: $0)) }
    }

    /// 步數 used / limit; the steps never pass the limit.
    func stepLimit(_ record: RunTimelineRecord) -> String? {
        record.stepLimit.map { localizer.text(.runTimelineStepLimitValue(used: min(record.steps.count, $0), limit: $0)) }
    }

    /// The step's tool and what it worked on (Play's "tool · detail").
    func text(_ step: RunTimelineRecord.Step) -> String {
        switch step.kind {
        case .web:
            let kind = step.webKind.flatMap(ChatWebStep.Kind.init(rawValue:)) ?? .read
            let web = ChatWebStep(id: 0, kind: kind, site: step.site, title: step.title, url: nil, succeeded: step.succeeded,
                                  outward: step.outward)
            let label = ChatWebTaskText(localizer: localizer).label(web)
            return step.title.isEmpty || ChatWebTaskText.namesTitle(kind) ? label : label + " · " + step.title
        case .mcpTool, .mcpResource:
            return [step.target, step.server].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }

    /// Play's result column: 出錯了 or 完成.
    func result(_ step: RunTimelineRecord.Step) -> String {
        step.succeeded ? localizer.text(.runTimelineResultCompleted) : localizer.text(.runTimelineResultError)
    }

    /// 你同意了 / 你沒同意 on an OK asked for, 請你接手 on a hand-over (Play's Confirmation and Takeover tags).
    func tags(_ step: RunTimelineRecord.Step) -> [Tag] {
        guard step.kind == .web, let kind = step.webKind.flatMap(ChatWebStep.Kind.init(rawValue:)) else { return [] }
        switch kind {
        case .confirm:
            return [step.succeeded ? Tag(text: localizer.text(.runTimelineTagApproved), tone: .ok)
                                   : Tag(text: localizer.text(.runTimelineTagDeclined), tone: .bad)]
        case .handover: return [Tag(text: localizer.text(.runTimelineTagTakeover), tone: .warn)]
        default: return []
        }
    }

    /// Play timingLabel: 約 total · 模型 · 操作 · 含重試, or 耗時未記錄.
    func timing(_ step: RunTimelineRecord.Step) -> String {
        if step.modelMilliseconds == nil && step.toolMilliseconds == nil { return localizer.text(.runTimelineTimingUnrecorded) }
        var parts: [String] = []
        if let model = step.modelMilliseconds, let tool = step.toolMilliseconds {
            parts.append(localizer.text(.runTimelineTimingTotal(time: shortDuration(model + tool))))
        }
        if let model = step.modelMilliseconds { parts.append(localizer.text(.runTimelineTimingModel(time: shortDuration(model)))) }
        if let tool = step.toolMilliseconds { parts.append(localizer.text(.runTimelineTimingTool(time: shortDuration(tool)))) }
        if step.retryMilliseconds > 0 { parts.append(localizer.text(.runTimelineTimingRetry(time: shortDuration(step.retryMilliseconds)))) }
        return parts.joined(separator: " · ")
    }

    func shortDuration(_ milliseconds: Int) -> String {
        if milliseconds < 1_000 { return localizer.text(.runTimelineDurationMilliseconds(milliseconds: max(0, milliseconds))) }
        if milliseconds < 60_000 {
            return localizer.text(.runTimelineDurationSecondsDecimal(seconds: String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"),
                                                                                     Double(milliseconds) / 1_000)))
        }
        return duration(milliseconds)
    }

    func duration(_ milliseconds: Int) -> String {
        let seconds = max(0, milliseconds / 1_000)
        return seconds < 60 ? localizer.text(.runTimelineDurationSeconds(seconds: seconds))
            : localizer.text(.runTimelineDurationMinutesSeconds(minutes: seconds / 60, seconds: seconds % 60))
    }

    /// Play RunMetricsSummary's line: 共 time · 和模型來回 N 次 · tokens. iOS has no 第一次回報 (it is not measured),
    /// so that part is left out as Play leaves it out when a run has none. Nil until the turn ended with its usage.
    func summaryLine(_ record: RunTimelineRecord) -> String? {
        guard let usage = record.usage, let end = record.endedAt else { return nil }
        let total = Int64(RunTimelineDraft.milliseconds(from: record.startedAt, to: end))
        return [localizer.text(.runTimelineSummaryTotal(time: metricsDuration(total))),
                localizer.text(.runTimelineSummaryRoundTrips(count: record.modelCalls)),
                localizer.text(.usageTokenAmount(amount: tokens(Self.add(usage.inputTokens, usage.outputTokens))))]
            .joined(separator: " · ")
    }

    /// Play RunMetricsCopy.breakdown, the rows iOS has data for: tokens in, out and from the cache, replies without a
    /// report, and the steps. The time split (模型思考, 讀取螢幕, 操作, 其他) needs every model reply's time, which iOS
    /// does not measure for the chat reply itself, so it is not shown.
    func breakdown(_ record: RunTimelineRecord) -> [(label: String, value: String)] {
        guard let usage = record.usage else { return [] }
        var rows: [(label: String, value: String)] = [
            (localizer.text(.runTimelineMetricsInputTokens), tokens(usage.inputTokens)),
            (localizer.text(.runTimelineMetricsOutputTokens), tokens(usage.outputTokens)),
            (localizer.text(.runTimelineMetricsCachedTokens), tokens(usage.cachedTokens)),
        ]
        if usage.unreported > 0 {
            rows.append((localizer.text(.runTimelineMetricsNoUsage), localizer.text(.runTimelineTimes(count: usage.unreported))))
        }
        rows.append((localizer.text(.runTimelineMetricsSteps), localizer.text(.chatStepsCount(count: record.steps.count))))
        return rows
    }

    /// Play RunMetricsCopy.duration: to a tenth of a second under a minute (「3.2 秒」「45 秒」), then 「2 分 13 秒」, and
    /// 「1 小時 5 分」 from an hour.
    func metricsDuration(_ milliseconds: Int64) -> String {
        let t = max(0, milliseconds)
        if t < 59_950 {
            let tenths = Int64((Double(t) / 100).rounded())
            let seconds = tenths % 10 == 0 ? String(tenths / 10)
                : String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), Double(tenths) / 10)
            return localizer.text(.runTimelineDurationSecondsDecimal(seconds: seconds))
        }
        let s = Int(clamping: Int64((Double(t) / 1000).rounded()))
        if s < 3_600 { return localizer.text(.runTimelineDurationMinutesSeconds(minutes: s / 60, seconds: s % 60)) }
        return localizer.text(.runTimelineDurationHoursMinutes(hours: s / 3_600, minutes: s % 3_600 / 60))
    }

    /// The Token usage page's way of writing a count (「8.6 萬」, 「86K」).
    func tokens(_ count: Int64) -> String { TokenAmount.text(count, chinese: localizer.language != .english) }

    private static func add(_ a: Int64, _ b: Int64) -> Int64 {
        let (sum, overflow) = a.addingReportingOverflow(b)
        return overflow ? .max : sum
    }

    /// Play SourceScreen's heading of an entry: 第 N 步 · place · title.
    func sourceHeading(_ source: RunTimelineRecord.Source) -> String {
        let place = source.site.isEmpty ? (source.url.host ?? source.url.absoluteString) : source.site
        let title = source.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return ([source.step.map { localizer.text(.chatWebStepNumber(number: $0)) }, place, title.isEmpty ? nil : title] as [String?])
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// Play sourceLabel: 來源 · place (no screenshots on iOS).
    func sourceChip(_ summary: RunTimelineSummary) -> String {
        ([localizer.text(.runTimelineSourceTitle), summary.sourcePlace] as [String?]).compactMap { $0 }.joined(separator: " · ")
    }
}

/// The usage log written for the save sheet, in a folder of its own that goes when the sheet closes.
struct RunUsageLogFile: Identifiable {
    let url: URL
    var id: URL { url }

    /// Play's file name, mika-usage-<run>.jsonl.
    static func fileName(_ record: RunTimelineRecord) -> String { "mika-usage-" + record.id.uuidString.lowercased() + ".jsonl" }

    static func write(_ record: RunTimelineRecord) throws -> RunUsageLogFile {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("RunUsageLog-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(fileName(record), isDirectory: false)
        try Data(record.usageLog().utf8).write(to: url, options: [.atomic])
        return RunUsageLogFile(url: url)
    }
}

import AssistantBrowser
import SwiftUI

/// What 查看執行過程 or the 來源 chip under an answer opens.
enum RunTimelineRoute: Identifiable, Equatable {
    case timeline(UUID)
    case sources(UUID)

    var id: String {
        switch self {
        case .timeline(let id): return "timeline-" + id.uuidString
        case .sources(let id): return "sources-" + id.uuidString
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
                if let limit = copy.stepLimit(record) {
                    valueRow(localizer.text(.runTimelineStepLimit), limit, identifier: "run.timeline.stepLimit")
                }
                valueRow(localizer.text(.runTimelineOutcome),
                         running ? localizer.text(.runTimelineRunning) : copy.outcome(record),
                         tint: !running && record.outcome == .succeeded ? .green : .secondary,
                         identifier: "run.timeline.outcome")
                if !running, let duration = copy.duration(record) {
                    valueRow(localizer.text(.runTimelineDuration), duration, identifier: "run.timeline.duration")
                }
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

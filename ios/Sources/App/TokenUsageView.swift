#if WOOWTECHBOT
import AssistantModels
import Charts
import Combine
import SwiftUI

/// The range choices on top of the page (Android UsagePreset): four fixed ranges, and 自訂, which opens the dates.
enum TokenUsagePreset: String, CaseIterable, Identifiable {
    case day, week, month, quarter, custom
    var id: String { rawValue }

    var title: AppText {
        switch self {
        case .day: return .usageRangeDay
        case .week: return .usageRangeWeek
        case .month: return .usageRangeMonth
        case .quarter: return .usageRangeQuarter
        case .custom: return .usageRangeCustom
        }
    }

    /// 自訂 without dates yet shows the last 7 days, as Android.
    func range(from: Date?, to: Date?) -> ModelUsageRange {
        switch self {
        case .day: return .last24Hours
        case .week: return .lastDays(7)
        case .month: return .lastDays(30)
        case .quarter: return .lastDays(90)
        case .custom:
            guard let from, let to else { return .lastDays(7) }
            return .custom(from: from, to: to)
        }
    }
}

/// Settings › 模型 › Token 用量 (Android ui/UsageScreen.kt): the range on top with what it covers, then the total and
/// three charts: the trend stacked by provider, the providers ranked (tap one to pick it, again to drop it) and the
/// models ranked (all providers, or the picked one). The pick only changes what the charts light up and which models
/// are listed; the total is always everything. The page counts again on every record of the ledger.
struct TokenUsageView: View {
    let ledger: ModelUsageLedger
    /// The connected providers in the order they were connected: the charts' colours follow it.
    let providers: [ModelProvider]
    let localizer: AppLocalizer
    @State private var preset = TokenUsagePreset.week
    @State private var customFrom: Date?
    @State private var customTo: Date?
    @State private var picking = false
    @State private var pickedFrom = Date()
    @State private var pickedTo = Date()
    @State private var selected: String?
    @State private var report: ModelUsageReport?
    @State private var version = 0
    @Environment(\.colorScheme) private var scheme

    private var palette: MikaSettingsPalette { MikaSettingsPalette(scheme: scheme) }
    private var chinese: Bool { localizer.language != .english }

    private struct Request: Equatable {
        let range: ModelUsageRange
        let live: [String]
        let version: Int
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                presets
                if let report { content(report) }
            }
            .padding(.horizontal, 16).padding(.bottom, 28)
        }
        .mikaReadableColumn()
        .mikaPageCanvas(palette.page)
        .navigationTitle(localizer.text(.usageTitle))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: Request(range: preset.range(from: customFrom, to: customTo),
                          live: providers.map { $0.id.uuidString + "\n" + $0.name }, version: version)) { await count() }
        .onReceive(NotificationCenter.default.publisher(for: ModelUsageLedger.didChange, object: ledger).receive(on: RunLoop.main)) { _ in
            version &+= 1
        }
        .botDialog(isPresented: picking, dismiss: { picking = false }) { rangeDialog }
    }

    /// Off the main thread, from one snapshot; a pick no longer in the new range goes back to all providers.
    @MainActor private func count() async {
        let snapshot = ledger.snapshot(), range = preset.range(from: customFrom, to: customTo)
        let live = providers.map { (id: $0.id.uuidString, name: $0.name) }, calendar = Calendar.current, now = Date()
        let next = await Task.detached(priority: .userInitiated) {
            ModelUsageQuery.report(snapshot, range: range, now: now, calendar: calendar, live: live)
        }.value
        report = next
        if let picked = selected, next.provider(picked) == nil { selected = nil }
    }

    // MARK: Range

    /// Android SegmentedControl (32 high, 13.5 medium, 10 / 8 corners, 2 inside), as on the memory page.
    private var presets: some View {
        HStack(spacing: 0) {
            ForEach(TokenUsagePreset.allCases) { item in
                Button {
                    if item == .custom { openDates() } else { preset = item }
                } label: {
                    Text(verbatim: localizer.text(item.title))
                        .scaledFont(size: 13.5, weight: .medium).lineLimit(1).minimumScaleFactor(0.8)
                        .foregroundStyle(preset == item ? palette.ink : palette.secondary)
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .background {
                            if preset == item {
                                RoundedRectangle(cornerRadius: 8).fill(palette.surface)
                                    .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.08), radius: 1, y: 0.5)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(preset == item ? .isSelected : [])
                .accessibilityIdentifier("usage.range." + item.rawValue)
            }
        }
        .padding(2)
        .background(palette.fill, in: RoundedRectangle(cornerRadius: 10))
        .padding(.top, 8)
    }

    private func openDates() {
        let today = Date()
        pickedFrom = customFrom ?? Calendar.current.date(byAdding: .day, value: -6, to: today) ?? today
        pickedTo = customTo ?? today
        picking = true
    }

    /// Android's date range dialog: only the days the ledger still keeps, up to today; 檢視 shows them.
    private var rangeDialog: some View {
        let today = Date()
        let earliest = Calendar.current.date(byAdding: .day, value: -ModelUsageLedger.keepDays, to: today) ?? today
        return BotDialogSurface {
            BotDialogTitle(text: localizer.text(.usageRangeCustom))
            VStack(spacing: 12) {
                DatePicker(localizer.text(.usageRangeFrom), selection: $pickedFrom, in: earliest...today, displayedComponents: .date)
                    .accessibilityIdentifier("usage.dates.from")
                DatePicker(localizer.text(.usageRangeTo), selection: $pickedTo, in: earliest...today, displayedComponents: .date)
                    .accessibilityIdentifier("usage.dates.to")
            }
            .scaledFont(size: 15).foregroundStyle(palette.ink).padding(.top, 16)
            HStack(spacing: 8) {
                BotDialogButton(title: localizer.text(.commonCancel), identifier: "usage.dates.cancel") { picking = false }
                BotDialogButton(title: localizer.text(.usageView), kind: .confirm, identifier: "usage.dates.view") {
                    customFrom = pickedFrom; customTo = pickedTo
                    preset = .custom
                    picking = false
                }
            }
            .padding(.top, 24)
        }
    }

    // MARK: Content

    @ViewBuilder private func content(_ report: ModelUsageReport) -> some View {
        rangeLine(report)
        if report.providers.isEmpty {
            emptyCard
        } else {
            let pick = selected.flatMap { report.provider($0) }?.id
            totals(report.totals)
            card(localizer.text(.usageTrend), hint: localizer.text(stepTitle(report.step))) {
                TokenUsageTrend(report: report, selected: pick, localizer: localizer)
            }
            card(localizer.text(.usageByProvider), hint: localizer.text(.usageByProviderHint)) {
                let top = max(1, report.providers.map(\.totals.tokens).max() ?? 1)
                VStack(spacing: 0) {
                    ForEach(report.providers, id: \.id) { provider in
                        Button {
                            selected = pick == provider.id ? nil : provider.id
                        } label: {
                            TokenUsageRankRow(name: name(provider), monospaced: false, muted: provider.deleted,
                                              color: TokenUsageColors.series(provider, scheme: scheme),
                                              fraction: Double(provider.totals.tokens) / Double(top),
                                              tokens: TokenAmount.text(provider.totals.tokens, chinese: chinese),
                                              share: ModelUsageQuery.percent(provider.share),
                                              dim: pick != nil && pick != provider.id, bold: pick == provider.id)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(pick == provider.id ? .isSelected : [])
                        .accessibilityIdentifier("usage.rank.provider." + provider.id)
                    }
                }
                .padding(.top, 6)
            }
            card(localizer.text(.usageByModel), hint: pick.flatMap { report.provider($0) }.map(name) ?? localizer.text(.usageAllProviders)) {
                modelRanking(report, pick: pick)
            }
            if report.totals.callsWithoutUsage > 0 {
                footnote(localizer.text(.usageMissing(count: Int(clamping: report.totals.callsWithoutUsage))), identifier: "usage.missing")
                    .padding(.top, 14)
            }
            footnote(localizer.text(.usageNote), identifier: "usage.note")
                .padding(.top, report.totals.callsWithoutUsage > 0 ? 4 : 14)
        }
    }

    private func rangeLine(_ report: ModelUsageReport) -> some View {
        HStack(spacing: 0) {
            Text(verbatim: TokenUsageDates(localizer: localizer).range(report.range)).accessibilityIdentifier("usage.rangeText")
            if preset == .custom {
                Text(verbatim: " · ")
                Button(localizer.text(.usageChangeDates), action: openDates)
                    .buttonStyle(.plain).fontWeight(.medium).foregroundStyle(MikaVisualPalette(scheme).accent)
                    .accessibilityIdentifier("usage.changeDates")
            }
        }
        .scaledFont(size: 12).foregroundStyle(palette.hint)
        .frame(maxWidth: .infinity).padding(.top, 8).padding(.bottom, 12)
    }

    private var emptyCard: some View {
        MikaSettingsCard {
            VStack(spacing: 0) {
                MikaSettingsIconTile(icon: .chart)
                Text(verbatim: localizer.text(.usageEmptyTitle)).font(.body.weight(.semibold)).foregroundStyle(palette.ink)
                    .padding(.top, 12)
                Text(verbatim: localizer.text(.usageEmptyBody)).scaledFont(size: 13).foregroundStyle(palette.hint)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            }
            .frame(maxWidth: .infinity).padding(.horizontal, 18).padding(.vertical, 40)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("usage.empty")
    }

    /// The total in large type (input and output; cache hits are part of input), then input, output, cache hits, calls.
    private func totals(_ counts: ModelUsageCounts) -> some View {
        MikaSettingsCard {
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: localizer.text(.usageTotal)).scaledFont(size: 13).foregroundStyle(palette.hint)
                HStack(alignment: .lastTextBaseline, spacing: 4) {
                    Text(verbatim: TokenAmount.text(counts.tokens, chinese: chinese)).scaledFont(size: 34, weight: .bold)
                        .foregroundStyle(palette.ink).lineLimit(1).minimumScaleFactor(0.6)
                        .accessibilityIdentifier("usage.total")
                    Text(verbatim: localizer.text(.usageTokenUnit)).scaledFont(size: 15, weight: .medium).foregroundStyle(palette.secondary)
                }
                .padding(.top, 2)
                HStack(alignment: .top, spacing: 6) {
                    stat(.usageInput, TokenAmount.text(counts.input, chinese: chinese), identifier: "usage.total.input")
                    stat(.usageOutput, TokenAmount.text(counts.output, chinese: chinese), identifier: "usage.total.output")
                    stat(.usageCached, TokenAmount.text(counts.cached, chinese: chinese), identifier: "usage.total.cached")
                    stat(.usageCalls, localizer.text(.usageCallCount(count: Int(clamping: counts.calls))), identifier: "usage.total.calls")
                }
                .padding(.top, 14)
            }
            .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 16)
        }
    }

    private func stat(_ label: AppText, _ value: String, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: localizer.text(label)).scaledFont(size: 12).foregroundStyle(palette.hint).lineLimit(1)
            Text(verbatim: value).scaledFont(size: 15, weight: .semibold).foregroundStyle(palette.ink).lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }

    /// One chart's card: the title on the left, a short note on the right.
    private func card<Content: View>(_ title: String, hint: String, @ViewBuilder content: () -> Content) -> some View {
        MikaSettingsCard {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Text(verbatim: title).scaledFont(size: 15, weight: .semibold).foregroundStyle(palette.ink)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    Text(verbatim: hint).scaledFont(size: 12).foregroundStyle(palette.hint).lineLimit(1)
                }
                content()
            }
            .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 14)
        }
        .padding(.top, 12)
    }

    /// Chips for all providers and each one (connection order), then that ranking's models.
    @ViewBuilder private func modelRanking(_ report: ModelUsageReport, pick: String?) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                TokenUsageChip(text: localizer.text(.usageAll), selected: pick == nil, deleted: false,
                               identifier: "usage.chip.all") { selected = nil }
                ForEach(report.providers.sorted { $0.order < $1.order }, id: \.id) { provider in
                    TokenUsageChip(text: name(provider), selected: pick == provider.id, deleted: provider.deleted,
                                   identifier: "usage.chip." + provider.id) { selected = provider.id }
                }
            }
        }
        .padding(.top, 10).padding(.bottom, 4)
        let models = ModelUsageQuery.modelRanking(report, providerID: pick)
        let top = max(1, models.map(\.model.totals.tokens).max() ?? 1)
        ForEach(models, id: \.id) { rank in
            TokenUsageRankRow(name: rank.model.model, monospaced: true, muted: false,
                              color: TokenUsageColors.series(rank.provider, scheme: scheme),
                              fraction: Double(rank.model.totals.tokens) / Double(top),
                              tokens: TokenAmount.text(rank.model.totals.tokens, chinese: chinese),
                              share: ModelUsageQuery.percent(rank.share))
                .accessibilityIdentifier("usage.rank.model." + rank.provider.id + "." + rank.model.model)
        }
    }

    private func footnote(_ text: String, identifier: String) -> some View {
        Text(verbatim: text).font(.footnote).foregroundStyle(palette.hint)
            .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 16)
            .accessibilityIdentifier(identifier)
    }

    private func name(_ provider: ModelUsageProvider) -> String {
        provider.deleted ? localizer.text(.usageDeletedName(name: provider.name)) : provider.name
    }

    private func stepTitle(_ step: ModelUsageStep) -> AppText {
        switch step {
        case .hour: return .usageHourly
        case .day: return .usageDaily
        case .week: return .usageWeekly
        }
    }
}

/// Android's chart colours (MikaColors.series, seriesOther, grid): the first three providers by connection have
/// their own; the others are grey.
enum TokenUsageColors {
    static func slot(_ slot: Int?, scheme: ColorScheme) -> Color {
        let dark = scheme == .dark
        switch slot {
        case 0?: return dark ? rgb(0x3987E5) : rgb(0x2A78D6)
        case 1?: return dark ? rgb(0xD95926) : rgb(0xEB6834)
        case 2?: return dark ? rgb(0x199E70) : rgb(0x1BAF7A)
        default: return dark ? rgb(0x5A5B62) : rgb(0xB4B5BC)
        }
    }

    static func series(_ provider: ModelUsageProvider, scheme: ColorScheme) -> Color {
        slot(ModelUsageQuery.colorSlot(provider), scheme: scheme)
    }

    static func grid(_ scheme: ColorScheme) -> Color { scheme == .dark ? .white.opacity(0x12 / 255.0) : .black.opacity(0x0F / 255.0) }

    private static func rgb(_ value: Int) -> Color {
        Color(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }
}

/// How the page writes days and hours (Android UsageCopy.date, rangeText, axis and period): 「10 月 27 日」 this year,
/// 「2025 年 10 月 27 日」 before; 「Oct 27」 in English.
struct TokenUsageDates {
    let localizer: AppLocalizer
    var calendar = Calendar.current
    var now = Date()

    func date(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let year = parts.year ?? 0, month = parts.month ?? 1, day = parts.day ?? 1
        let monthText: String
        if localizer.language == .english {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            monthText = formatter.shortMonthSymbols[max(0, min(11, month - 1))]
        } else {
            monthText = String(month)
        }
        return year == calendar.component(.year, from: now)
            ? localizer.text(.usageDateMonthDay(month: monthText, day: day))
            : localizer.text(.usageDateYearMonthDay(year: year, month: monthText, day: day))
    }

    /// What a range covers, under the range choice.
    func range(_ range: ModelUsageRange) -> String {
        switch range {
        case .last24Hours: return localizer.text(.usagePast24Hours)
        case .lastDays:
            return localizer.text(.usageUntilToday(from: date(ModelUsageQuery.days(range, today: now, calendar: calendar).from)))
        case .custom:
            let days = ModelUsageQuery.days(range, today: now, calendar: calendar)
            return days.from == days.to ? date(days.from) : date(days.from) + " – " + date(days.to)
        }
    }

    /// The trend's axis: 「18:00」 by the hour (the current one is 現在), 「10/27」 by the day or week (today is 今天).
    func axis(_ bucket: ModelUsageBucket, step: ModelUsageStep, last: Bool) -> String {
        if step == .hour { return last ? localizer.text(.usageNow) : clock(bucket.start) }
        if calendar.isDate(bucket.start, inSameDayAs: now) { return localizer.text(.usageToday) }
        let parts = calendar.dateComponents([.month, .day], from: bucket.start)
        return "\(parts.month ?? 1)/\(parts.day ?? 1)"
    }

    /// Which time a tapped bar is.
    func period(_ bucket: ModelUsageBucket, step: ModelUsageStep) -> String {
        switch step {
        case .hour: return clock(bucket.start)
        case .day: return date(bucket.start)
        case .week:
            let last = bucket.lastDay ?? bucket.start
            return calendar.isDate(bucket.start, inSameDayAs: last) ? date(bucket.start) : date(bucket.start) + " – " + date(last)
        }
    }

    private func clock(_ date: Date) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }
}

/// A ranking row (Android RankRow): the name in a 118-point column, a bar in the provider's colour, the tokens and the
/// share. A dimmed row belongs to another provider than the picked one; a muted name is a deleted provider's.
struct TokenUsageRankRow: View {
    let name: String
    let monospaced: Bool
    let muted: Bool
    let color: Color
    let fraction: Double
    let tokens: String
    let share: String
    var dim = false
    var bold = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = MikaSettingsPalette(scheme: scheme)
        HStack(spacing: 10) {
            Text(verbatim: name)
                .scaledFont(size: monospaced ? 12.5 : 13.5, weight: bold ? .semibold : (monospaced ? .medium : .regular),
                            design: monospaced ? .monospaced : .default)
                .foregroundStyle(muted ? palette.hint : palette.ink).lineLimit(1).truncationMode(.tail)
                .frame(width: 118, alignment: .leading)
            GeometryReader { proxy in
                let width = max(2, proxy.size.width * min(1, max(0, fraction)))
                UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 0, bottomTrailingRadius: min(4, width / 2),
                                       topTrailingRadius: min(4, width / 2))
                    .fill(color).frame(width: width)
            }
            .frame(height: 14)
            .accessibilityHidden(true)
            VStack(alignment: .trailing, spacing: 0) {
                Text(verbatim: tokens).scaledFont(size: 13).foregroundStyle(palette.ink).lineLimit(1)
                Text(verbatim: share).scaledFont(size: 11).foregroundStyle(palette.hint).lineLimit(1)
            }
            .frame(width: 74, alignment: .trailing)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .opacity(dim ? 0.4 : 1)
        .accessibilityElement(children: .combine)
    }
}

/// A provider chip (Android UsageChip): 34 points, the accent filled when picked, otherwise the card colour.
struct TokenUsageChip: View {
    let text: String
    let selected: Bool
    let deleted: Bool
    let identifier: String
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = MikaSettingsPalette(scheme: scheme), visual = MikaVisualPalette(scheme)
        Button(action: action) {
            Text(verbatim: text).scaledFont(size: 14, weight: .medium).lineLimit(1)
                .foregroundStyle(selected ? visual.onAccent : deleted ? palette.hint : palette.ink)
                .padding(.horizontal, 14).frame(height: 34)
                .background(selected ? visual.accent : palette.surface, in: Capsule())
                .overlay { if !selected { Capsule().strokeBorder(palette.border, lineWidth: 0.5) } }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }
}

/// The trend (Android TrendChart): a bar per hour, day or week, stacked by provider (coloured ones from the bottom,
/// 其他 on top), 2 points between segments, the top one rounded; dashed lines at the top and the middle with their
/// values on the right. Tap a bar for its time, total and providers; tap it again to close. With a provider picked,
/// the others fade to a quarter.
struct TokenUsageTrend: View {
    let report: ModelUsageReport
    let selected: String?
    let localizer: AppLocalizer
    @State private var tapped: Int?
    @Environment(\.colorScheme) private var scheme
    private static let height: CGFloat = 132

    private struct Part: Identifiable {
        let bar: Int
        let slot: Int?
        let start: Double
        let end: Double
        let top: Bool
        var id: String { "\(bar)-\(slot ?? -1)" }
    }

    var body: some View {
        let palette = MikaSettingsPalette(scheme: scheme)
        let top = ModelUsageQuery.niceMax(report.series.map(\.tokens).max() ?? 0)
        let dates = TokenUsageDates(localizer: localizer)
        VStack(alignment: .leading, spacing: 0) {
            legend.padding(.top, 8)
            chart(top: top)
                .frame(height: Self.height).padding(.top, 12)
                .accessibilityLabel(localizer.text(.usageTrendDescription(step: localizer.text(stepTitle))))
                .accessibilityIdentifier("usage.chart")
            HStack(spacing: 0) {
                if let first = report.series.first {
                    Text(verbatim: dates.axis(first, step: report.step, last: report.series.count == 1))
                }
                Spacer(minLength: 4)
                if report.series.count > 2 {
                    Text(verbatim: dates.axis(report.series[report.series.count / 2], step: report.step, last: false))
                    Spacer(minLength: 4)
                }
                if report.series.count > 1, let last = report.series.last {
                    Text(verbatim: dates.axis(last, step: report.step, last: true))
                }
            }
            .scaledFont(size: 12).foregroundStyle(palette.hint).lineLimit(1)
            .padding(.top, 6).padding(.trailing, 38)
            .accessibilityHidden(true)
        }
        .onChange(of: report.series) { _, _ in tapped = nil }
    }

    private var stepTitle: AppText {
        switch report.step {
        case .hour: return .usageHourly
        case .day: return .usageDaily
        case .week: return .usageWeekly
        }
    }

    private var coloured: [ModelUsageProvider] {
        report.providers.filter { ModelUsageQuery.colorSlot($0) != nil }.sorted { $0.order < $1.order }
    }

    private var hasOthers: Bool {
        report.providers.contains { ModelUsageQuery.colorSlot($0) == nil && $0.totals.tokens > 0 }
    }

    private var legend: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { legendItems }
            VStack(alignment: .leading, spacing: 4) { legendItems }
        }
    }

    @ViewBuilder private var legendItems: some View {
        ForEach(coloured, id: \.id) { provider in
            legendItem(TokenUsageColors.series(provider, scheme: scheme), name(provider))
        }
        if hasOthers { legendItem(TokenUsageColors.slot(nil, scheme: scheme), localizer.text(.usageOthers)) }
    }

    private func legendItem(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 9, height: 9)
            Text(verbatim: text).scaledFont(size: 12).foregroundStyle(MikaSettingsPalette(scheme: scheme).secondary).lineLimit(1)
        }
    }

    private func name(_ provider: ModelUsageProvider) -> String {
        provider.deleted ? localizer.text(.usageDeletedName(name: provider.name)) : provider.name
    }

    /// The segments of every bar, from the bottom; each below the top one ends 2 points short.
    private func parts(top: Int64) -> [Part] {
        let byID = Dictionary(report.providers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let order: [Int] = coloured.compactMap(ModelUsageQuery.colorSlot) + (hasOthers ? [-1] : [])
        let unit = Double(top) / Double(Self.height)
        var parts: [Part] = []
        for (bar, bucket) in report.series.enumerated() {
            var bySlot: [Int: Int64] = [:]
            for (id, tokens) in bucket.byProvider {
                let slot = byID[id].flatMap(ModelUsageQuery.colorSlot) ?? -1
                bySlot[slot] = (bySlot[slot] ?? 0) + tokens
            }
            let present = order.filter { (bySlot[$0] ?? 0) > 0 }
            var bottom = 0.0
            for (index, slot) in present.enumerated() {
                let value = Double(bySlot[slot] ?? 0), isTop = index == present.count - 1
                let drawn = isTop ? value : max(value - 2 * unit, 0.5 * unit)
                parts.append(Part(bar: bar, slot: slot < 0 ? nil : slot, start: bottom, end: bottom + drawn, top: isTop))
                bottom += value
            }
        }
        return parts
    }

    private func chart(top: Int64) -> some View {
        let selectedSlot: Int? = selected.flatMap { id in report.provider(id) }.map { ModelUsageQuery.colorSlot($0) ?? -1 }
        let bars = report.series.indices.map { String($0) }
        let palette = MikaSettingsPalette(scheme: scheme)
        return Chart {
            ForEach(parts(top: top)) { part in
                BarMark(x: .value("bar", String(part.bar)), yStart: .value("from", part.start), yEnd: .value("to", part.end),
                        width: .ratio(0.86))
                    .foregroundStyle(TokenUsageColors.slot(part.slot, scheme: scheme)
                        .opacity(selectedSlot != nil && selectedSlot != (part.slot ?? -1) ? 0.25 : 1))
                    .cornerRadius(part.top ? 4 : 0)
            }
            if let tapped, report.series.indices.contains(tapped) {
                RuleMark(x: .value("bar", String(tapped)))
                    .foregroundStyle(.clear)
                    .annotation(position: .overlay, alignment: .top, spacing: 0,
                                overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) { tip(report.series[tapped]) }
            }
        }
        .chartXScale(domain: bars)
        .chartYScale(domain: 0...Double(top))
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(position: .trailing, values: [0, Double(top) / 2, Double(top)]) { value in
                let base = (value.as(Double.self) ?? 0) == 0
                AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: base ? [] : [3, 3])).foregroundStyle(TokenUsageColors.grid(scheme))
                AxisValueLabel {
                    if let amount = value.as(Double.self), amount > 0 {
                        Text(verbatim: TokenAmount.text(Int64(amount), chinese: localizer.language != .english))
                            .scaledFont(size: 10.5).foregroundStyle(palette.hint)
                    }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onTapGesture { location in
                        guard let plot = proxy.plotFrame else { return }
                        let x = location.x - geometry[plot].origin.x
                        guard let key: String = proxy.value(atX: x), let bar = Int(key) else { return }
                        tapped = tapped == bar ? nil : bar
                    }
            }
        }
    }

    /// The tapped bar's time and total, then each provider in it, from most tokens.
    private func tip(_ bucket: ModelUsageBucket) -> some View {
        let palette = MikaSettingsPalette(scheme: scheme)
        let chinese = localizer.language != .english
        let rows = bucket.byProvider.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        return VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: TokenUsageDates(localizer: localizer).period(bucket, step: report.step) + " · "
                 + TokenAmount.text(bucket.tokens, chinese: chinese)).fontWeight(.semibold)
            ForEach(rows, id: \.key) { row in
                Text(verbatim: (report.provider(row.key).map(name) ?? row.key) + "　" + TokenAmount.text(row.value, chinese: chinese))
            }
        }
        .scaledFont(size: 11.5).foregroundStyle(palette.page).lineLimit(1)
        .padding(.horizontal, 9).padding(.vertical, 6)
        .background(palette.ink, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("usage.chart.tip")
    }
}

/// The model page's entry (Android ModelSetupScreen): one card after the providers.
struct TokenUsageEntry: View {
    let session: ChatSession
    let localizer: AppLocalizer

    var body: some View {
        MikaSettingsCard {
            NavigationLink {
                TokenUsageView(ledger: session.usageLedger, providers: session.providerDocument.providers, localizer: localizer)
            } label: {
                MikaSettingsRow(icon: .chart, title: localizer.text(.usageTitle))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("usage.entry")
        }
        .padding(.bottom, 28)
    }
}
#endif

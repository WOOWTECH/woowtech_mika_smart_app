import Foundation

/// Which time the Token usage page looks at (Android UsageRange). `last24Hours` is the rolling 24 hours, the
/// current one included, by the hour; `lastDays` is that many local days with today, and `custom` the local days
/// from…to (both included, any time within each); those go by the day, by the week past
/// `ModelUsageQuery.maximumDailyBars` days.
public enum ModelUsageRange: Equatable, Sendable {
    case last24Hours
    case lastDays(Int)
    case custom(from: Date, to: Date)
}

/// How long one bar of the trend is.
public enum ModelUsageStep: Sendable { case hour, day, week }

/// One bar: `start` is its first local hour, or its first day's local midnight; `lastDay` is a week's last day
/// (the last week may be short), nil otherwise. `byProvider` holds the providers with tokens in it.
public struct ModelUsageBucket: Equatable, Sendable {
    public let start: Date
    public let tokens: Int64
    public let byProvider: [String: Int64]
    public let lastDay: Date?
}

/// One model of a provider; `share` is its part of the provider's tokens.
public struct ModelUsageModel: Equatable, Sendable {
    public let model: String
    public let totals: ModelUsageCounts
    public let share: Double
}

/// One provider's usage; `share` is its part of all tokens. `name` is its current name, or the one kept at its
/// last record once it is deleted. `order` is fixed by connection (deleted ones after, by first record), so its
/// colour stays when the range changes.
public struct ModelUsageProvider: Equatable, Sendable {
    public let id: String
    public let name: String
    public let deleted: Bool
    public let totals: ModelUsageCounts
    public let share: Double
    public let models: [ModelUsageModel]
    public let order: Int
}

/// A model in the by-model ranking; `share` is its part of the ranking's tokens.
public struct ModelUsageRank: Equatable, Sendable, Identifiable {
    public let provider: ModelUsageProvider
    public let model: ModelUsageModel
    public let share: Double
    public var id: String { provider.id + "\n" + model.model }
}

/// One range's statistics: the totals, the trend and the breakdown by provider › model, each from most tokens.
public struct ModelUsageReport: Equatable, Sendable {
    public let range: ModelUsageRange
    public let step: ModelUsageStep
    public let totals: ModelUsageCounts
    public let series: [ModelUsageBucket]
    public let providers: [ModelUsageProvider]

    public func provider(_ id: String) -> ModelUsageProvider? { providers.first { $0.id == id } }
}

/// The ledger's numbers for one range (Android UsageQuery and the rules of UsageCopy). The ledger keeps UTC hours;
/// local time comes in here: an hour falls on the local day it starts in (DST days of 23 or 25 hours split at
/// local midnight; where the offset has half hours, the hour across midnight counts for the day it starts in).
public enum ModelUsageQuery {
    /// Past this many days the trend goes by the week, from the first day.
    public static let maximumDailyBars = 45
    /// Providers with a colour of their own in the charts; the others are 其他 in the trend.
    public static let coloredProviders = 3

    /// `live` is the connected providers in the order they were connected; any other id is a deleted one.
    public static func report(_ snapshot: ModelUsageSnapshot, range: ModelUsageRange, now: Date, calendar: Calendar,
                              live: [(id: String, name: String)]) -> ModelUsageReport {
        let nowHour = ModelUsageLedger.hour(of: now)
        let step: ModelUsageStep
        let starts: [Date]
        let lastDays: [Date?]
        let slot: (Int64) -> Int?
        switch range {
        case .last24Hours:
            let first = nowHour - 23
            step = .hour
            starts = (0..<24).map { Date(timeIntervalSince1970: TimeInterval((first + Int64($0)) * ModelUsageLedger.hourSeconds)) }
            lastDays = Array(repeating: nil, count: 24)
            slot = { hour in (0...23).contains(hour - first) ? Int(hour - first) : nil }
        case .lastDays, .custom:
            let (from, to) = days(range, today: now, calendar: calendar)
            let count = dayCount(from, to, calendar) + 1
            let daysPerBar = count > maximumDailyBars ? 7 : 1
            step = daysPerBar == 7 ? .week : .day
            let bars = (count + daysPerBar - 1) / daysPerBar
            starts = (0..<bars).map { day(from, plus: $0 * daysPerBar, calendar) }
            lastDays = (0..<bars).map { index -> Date? in daysPerBar == 1 ? nil : min(day(from, plus: index * 7 + 6, calendar), to) }
            // Rows of one hour share a cell per purpose and model: find each hour's day once.
            var known: [Int64: Int?] = [:]
            slot = { hour in
                if let index = known[hour] { return index }
                let date = calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(hour * ModelUsageLedger.hourSeconds)))
                let index = date < from || date > to ? nil : dayCount(from, date, calendar) / daysPerBar
                known.updateValue(index, forKey: hour)
                return index
            }
        }

        var bars = [Int64](repeating: 0, count: starts.count)
        var perBar = [[String: Int64]](repeating: [:], count: starts.count)
        var byKey: [ModelUsageKey: ModelUsageCounts] = [:]
        var firstSeen: [String: Int64] = [:]
        var total = ModelUsageCounts()
        for row in snapshot.rows {
            firstSeen[row.key.providerID] = min(firstSeen[row.key.providerID] ?? row.hour, row.hour)
            guard let index = slot(row.hour) else { continue }
            let tokens = row.counts.tokens
            bars[index] = ModelUsageCounts.add(bars[index], tokens)
            if tokens > 0 { perBar[index][row.key.providerID] = ModelUsageCounts.add(perBar[index][row.key.providerID] ?? 0, tokens) }
            byKey[row.key] = (byKey[row.key] ?? ModelUsageCounts()) + row.counts
            total = total + row.counts
        }

        // Fixed order: connected ones as connected, deleted ones after them by their first record.
        var liveOrder: [String: Int] = [:], liveNames: [String: String] = [:]
        for (index, provider) in live.enumerated() where liveOrder[provider.id] == nil {
            liveOrder[provider.id] = index; liveNames[provider.id] = provider.name
        }
        let gone = firstSeen.keys.filter { liveOrder[$0] == nil }.sorted { (lhs: String, rhs: String) -> Bool in
            let left = firstSeen[lhs] ?? 0, right = firstSeen[rhs] ?? 0
            return left != right ? left < right : lhs < rhs
        }
        var goneOrder: [String: Int] = [:]
        for (index, id) in gone.enumerated() { goneOrder[id] = liveOrder.count + index }

        var cellsByProvider: [String: [ModelUsageKey: ModelUsageCounts]] = [:]
        for (key, counts) in byKey { cellsByProvider[key.providerID, default: [:]][key] = counts }
        var providers: [ModelUsageProvider] = []
        for (id, cells) in cellsByProvider {
            providers.append(provider(id, name: liveNames[id] ?? snapshot.providerNames[id] ?? id, deleted: liveOrder[id] == nil,
                                      order: liveOrder[id] ?? goneOrder[id] ?? Int.max, cells: cells, of: total))
        }
        providers.sort(by: providerFirst)
        return ModelUsageReport(range: range, step: step, totals: total,
                                series: starts.indices.map { ModelUsageBucket(start: starts[$0], tokens: bars[$0],
                                                                                byProvider: perBar[$0], lastDay: lastDays[$0]) },
                                providers: providers)
    }

    /// The local days a day range covers, as their midnights (both included); custom ends given the wrong way
    /// round are swapped.
    public static func days(_ range: ModelUsageRange, today: Date, calendar: Calendar) -> (from: Date, to: Date) {
        let today = calendar.startOfDay(for: today)
        switch range {
        case .lastDays(let count): return (day(today, plus: -(max(count, 1) - 1), calendar), today)
        case let .custom(from, to):
            let first = calendar.startOfDay(for: from), last = calendar.startOfDay(for: to)
            return first <= last ? (first, last) : (last, first)
        case .last24Hours: return (day(today, plus: -1, calendar), today)
        }
    }

    /// The colour a provider has in the charts; past `coloredProviders` it is grey, and 其他 in the trend.
    public static func colorSlot(_ provider: ModelUsageProvider) -> Int? {
        provider.order < coloredProviders ? provider.order : nil
    }

    /// The top grid line: the smallest 1, 2, 4, 6, 8 or 10 times a power of ten not under `maximum`, so the half
    /// line is a whole number too.
    public static func niceMax(_ maximum: Int64) -> Int64 {
        guard maximum > 0 else { return 1 }
        var scale: Int64 = 1
        while scale <= Int64.max / 100, scale * 10 < maximum { scale *= 10 }
        return ([1, 2, 4, 6, 8, 10] as [Int64]).map { $0 * scale }.first { $0 >= maximum } ?? maximum
    }

    /// A share as a whole percent; under 1 % but not none is "<1%".
    public static func percent(_ share: Double) -> String {
        let value = Int((share * 100).rounded())
        return value == 0 && share > 0 ? "<1%" : "\(value)%"
    }

    /// The by-model ranking: one provider's models, or every provider's; from most tokens, then most calls, each
    /// share of this ranking's tokens.
    public static func modelRanking(_ report: ModelUsageReport, providerID: String?) -> [ModelUsageRank] {
        let from: [ModelUsageProvider]
        if let providerID { from = report.provider(providerID).map { [$0] } ?? [] } else { from = report.providers }
        var rows: [(provider: ModelUsageProvider, model: ModelUsageModel)] = []
        for provider in from { for model in provider.models { rows.append((provider, model)) } }
        // Ties keep the providers' and models' own order.
        let ordered = rows.indices.sorted { (lhs: Int, rhs: Int) -> Bool in
            let left = rows[lhs].model.totals, right = rows[rhs].model.totals
            if left.tokens != right.tokens { return left.tokens > right.tokens }
            if left.calls != right.calls { return left.calls > right.calls }
            return lhs < rhs
        }
        var total: Int64 = 0
        for row in rows { total = ModelUsageCounts.add(total, row.model.totals.tokens) }
        return ordered.map { (index: Int) -> ModelUsageRank in
            let row = rows[index]
            return ModelUsageRank(provider: row.provider, model: row.model,
                                  share: total <= 0 ? 0 : Double(row.model.totals.tokens) / Double(total))
        }
    }

    /// One provider's models, each from most tokens, then most calls, then by name.
    private static func provider(_ id: String, name: String, deleted: Bool, order: Int,
                                 cells: [ModelUsageKey: ModelUsageCounts], of whole: ModelUsageCounts) -> ModelUsageProvider {
        var byModel: [String: ModelUsageCounts] = [:]
        for (key, counts) in cells { byModel[key.model] = (byModel[key.model] ?? ModelUsageCounts()) + counts }
        var total = ModelUsageCounts()
        for counts in byModel.values { total = total + counts }
        var models: [ModelUsageModel] = []
        for (model, counts) in byModel { models.append(ModelUsageModel(model: model, totals: counts, share: share(counts, of: total))) }
        models.sort(by: modelFirst)
        return ModelUsageProvider(id: id, name: name, deleted: deleted, totals: total, share: share(total, of: whole),
                                  models: models, order: order)
    }

    private static func modelFirst(_ lhs: ModelUsageModel, _ rhs: ModelUsageModel) -> Bool {
        if lhs.totals.tokens != rhs.totals.tokens { return lhs.totals.tokens > rhs.totals.tokens }
        if lhs.totals.calls != rhs.totals.calls { return lhs.totals.calls > rhs.totals.calls }
        return lhs.model < rhs.model
    }

    private static func providerFirst(_ lhs: ModelUsageProvider, _ rhs: ModelUsageProvider) -> Bool {
        if lhs.totals.tokens != rhs.totals.tokens { return lhs.totals.tokens > rhs.totals.tokens }
        if lhs.totals.calls != rhs.totals.calls { return lhs.totals.calls > rhs.totals.calls }
        return lhs.order < rhs.order
    }

    private static func share(_ part: ModelUsageCounts, of whole: ModelUsageCounts) -> Double {
        whole.tokens <= 0 ? 0 : Double(part.tokens) / Double(whole.tokens)
    }

    private static func day(_ date: Date, plus days: Int, _ calendar: Calendar) -> Date {
        calendar.date(byAdding: .day, value: days, to: date) ?? date
    }

    private static func dayCount(_ from: Date, _ to: Date, _ calendar: Calendar) -> Int {
        calendar.dateComponents([.day], from: from, to: to).day ?? 0
    }
}

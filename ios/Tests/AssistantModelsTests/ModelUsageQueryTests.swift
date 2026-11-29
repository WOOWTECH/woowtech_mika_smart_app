import XCTest
@testable import AssistantModels

/// Android UsageQueryTest and the chart rules of UsageCopyTest, with the same rows and time zones.
final class ModelUsageQueryTests: XCTestCase {
    private func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }
    private lazy var utc = calendar("UTC")
    private lazy var shanghai = calendar("Asia/Shanghai")
    private lazy var newYork = calendar("America/New_York")

    private func instant(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
    private func local(_ calendar: Calendar, _ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }
    private func hour(_ date: Date) -> Int64 { ModelUsageLedger.hour(of: date) }

    private func row(_ hour: Int64, _ provider: String = "p1", _ model: String = "m1", _ purpose: ModelUsagePurpose = .chat,
                     input: Int64 = 0, output: Int64 = 0, cached: Int64 = 0, calls: Int64 = 1, missing: Int64 = 0) -> ModelUsageRow {
        ModelUsageRow(hour: hour, key: ModelUsageKey(providerID: provider, model: model, purpose: purpose),
                      counts: ModelUsageCounts(input: input, output: output, cached: cached, calls: calls, callsWithoutUsage: missing))
    }
    private func snapshot(_ rows: ModelUsageRow..., names: [String: String] = [:]) -> ModelUsageSnapshot {
        ModelUsageSnapshot(rows: rows, providerNames: names)
    }

    func testLast24HoursIsRollingAndHourly() {
        let now = instant("2026-10-27T10:20:00Z"), h = hour(now)
        let s = snapshot(row(h, input: 1), row(h - 23, input: 10), row(h - 24, input: 100), row(h + 1, input: 1_000))
        let r = ModelUsageQuery.report(s, range: .last24Hours, now: now, calendar: shanghai, live: [("p1", "甲")])
        XCTAssertEqual(r.step, .hour)
        XCTAssertEqual(r.series.count, 24)
        XCTAssertEqual(r.totals.tokens, 11)
        XCTAssertEqual(r.series.first?.tokens, 10)
        XCTAssertEqual(r.series.last?.tokens, 1)
        XCTAssertEqual(r.series.last?.start, local(shanghai, 2026, 10, 27, 18), "the last bar is the current hour, in local time")
    }

    func testLastDaysCountTodayAndUseLocalDays() {
        let now = instant("2026-10-27T03:00:00Z") // Shanghai 10-27 11:00
        // UTC 10-26 17:00 is Shanghai 10-27 01:00.
        let s = snapshot(row(hour(instant("2026-10-26T17:00:00Z")), input: 5))
        let sh = ModelUsageQuery.report(s, range: .lastDays(7), now: now, calendar: shanghai, live: [])
        XCTAssertEqual(sh.step, .day)
        XCTAssertEqual(sh.series.count, 7)
        XCTAssertEqual(sh.series.first?.start, local(shanghai, 2026, 10, 21))
        XCTAssertEqual(sh.series.last?.start, local(shanghai, 2026, 10, 27))
        XCTAssertEqual(sh.series.last?.tokens, 5)
        let u = ModelUsageQuery.report(s, range: .lastDays(7), now: now, calendar: utc, live: [])
        XCTAssertEqual(u.series[5].tokens, 5, "in UTC the same record is the day before")
        XCTAssertEqual(u.series.last?.tokens, 0)
    }

    func testRangeStartsAtLocalMidnightOfTheFirstDay() {
        let now = instant("2026-10-27T03:00:00Z"), first = hour(local(shanghai, 2026, 10, 21))
        let s = snapshot(row(first, input: 1), row(first - 1, input: 100))
        XCTAssertEqual(ModelUsageQuery.report(s, range: .lastDays(7), now: now, calendar: shanghai, live: []).totals.tokens, 1)
    }

    func testDSTDaysStillSplitAtLocalMidnight() {
        // New York goes to daylight time at 2 a.m. on 2026-03-08 (a 23-hour day) and back on 11-01 (25 hours).
        let now = local(newYork, 2026, 3, 9, 12)
        let s = snapshot(row(hour(local(newYork, 2026, 3, 6, 23)), input: 1_000), row(hour(local(newYork, 2026, 3, 8)), input: 1),
                         row(hour(local(newYork, 2026, 3, 8, 23)), input: 2), row(hour(local(newYork, 2026, 3, 9)), input: 4))
        let r = ModelUsageQuery.report(s, range: .lastDays(3), now: now, calendar: newYork, live: [])
        XCTAssertEqual(r.series.map(\.tokens), [0, 3, 4])
        XCTAssertEqual(r.totals.tokens, 7)

        let fallNow = local(newYork, 2026, 11, 2, 12)
        let start = hour(local(newYork, 2026, 11, 1)), end = hour(local(newYork, 2026, 11, 2))
        XCTAssertEqual(end - start, 25)
        let rows = (start - 1...end).map { row($0, input: 1) }
        let fall = ModelUsageQuery.report(ModelUsageSnapshot(rows: rows, providerNames: [:]), range: .lastDays(2), now: fallNow,
                                          calendar: newYork, live: [])
        XCTAssertEqual(fall.series.map(\.tokens), [25, 1], "all 25 hours of 11-01 count for it; the next midnight's hour for the next day")
    }

    func testHalfHourOffsetsCountTheHourAcrossMidnightForTheDayItStarts() {
        let kolkata = calendar("Asia/Kolkata")
        // UTC 18:00 is 23:30 in Kolkata: that hour starts on 10-26.
        let now = instant("2026-10-27T06:00:00Z")
        let s = snapshot(row(hour(instant("2026-10-26T18:00:00Z")), input: 3))
        let r = ModelUsageQuery.report(s, range: .lastDays(2), now: now, calendar: kolkata, live: [])
        XCTAssertEqual(r.series.map(\.tokens), [3, 0])
    }

    func testCustomRangeIsInclusiveAndSwapsReversedEnds() {
        let now = instant("2026-10-27T03:00:00Z")
        let s = snapshot(row(hour(local(utc, 2026, 10, 1)), input: 1), row(hour(local(utc, 2026, 10, 3, 23)), input: 2),
                         row(hour(local(utc, 2026, 10, 4)), input: 4))
        let range = ModelUsageRange.custom(from: local(utc, 2026, 10, 3, 15), to: local(utc, 2026, 10, 1, 9))
        let r = ModelUsageQuery.report(s, range: range, now: now, calendar: utc, live: [])
        XCTAssertEqual(r.series.count, 3)
        XCTAssertEqual(r.series.map(\.tokens), [1, 0, 2])
        let days = ModelUsageQuery.days(range, today: local(utc, 2026, 10, 27), calendar: utc)
        XCTAssertEqual(days.from, local(utc, 2026, 10, 1))
        XCTAssertEqual(days.to, local(utc, 2026, 10, 3))
    }

    func testTotalsSortingSharesAndBreakdown() {
        let now = instant("2026-10-27T10:00:00Z"), h = hour(now)
        let s = snapshot(
            row(h, "p1", "a", .chat, input: 300, output: 100, cached: 200, calls: 4, missing: 1),
            row(h - 1, "p1", "a", .memory, input: 50, output: 50, calls: 2),
            row(h, "p1", "b", .browser, input: 100, calls: 1),
            row(h, "p2", "x", .chat, input: 1_000, output: 400, calls: 3),
            row(h, "gone", "y", .other, input: 0, calls: 2, missing: 2),
            names: ["gone": "舊服務商", "p1": "舊名字"])
        let r = ModelUsageQuery.report(s, range: .lastDays(1), now: now, calendar: utc, live: [("p1", "甲"), ("p2", "乙")])
        XCTAssertEqual(r.totals, ModelUsageCounts(input: 1_450, output: 550, cached: 200, calls: 12, callsWithoutUsage: 3))
        XCTAssertEqual(r.totals.tokens, 2_000)
        XCTAssertEqual(r.providers.map(\.id), ["p2", "p1", "gone"])
        XCTAssertEqual(r.providers[0].share, 0.7, accuracy: 1e-9)
        XCTAssertEqual(r.providers[1].share, 0.3, accuracy: 1e-9)

        let p1 = r.provider("p1")!
        XCTAssertEqual(p1.name, "甲", "the current name wins")
        XCTAssertFalse(p1.deleted)
        XCTAssertEqual(p1.models.map(\.model), ["a", "b"])
        XCTAssertEqual(p1.models[0].share, 500.0 / 600, accuracy: 1e-9)
        XCTAssertEqual(p1.models[0].totals, ModelUsageCounts(input: 350, output: 150, cached: 200, calls: 6, callsWithoutUsage: 1),
                       "a model adds up its purposes")

        let gone = r.provider("gone")!
        XCTAssertTrue(gone.deleted)
        XCTAssertEqual(gone.name, "舊服務商", "a deleted one keeps its name from the ledger")
        XCTAssertEqual(gone.share, 0)
        XCTAssertEqual(gone.totals.callsWithoutUsage, 2)
    }

    func testBarsSplitByProvider() {
        let now = instant("2026-10-27T10:00:00Z"), h = hour(now)
        let s = snapshot(row(h, "p1", input: 30), row(h, "p1", "b", input: 5), row(h, "p2", input: 10), row(h, "p3", calls: 1, missing: 1))
        let r = ModelUsageQuery.report(s, range: .last24Hours, now: now, calendar: utc, live: [])
        XCTAssertEqual(r.step, .hour)
        XCTAssertEqual(r.series.last?.byProvider, ["p1": 35, "p2": 10])
        XCTAssertEqual(r.series.last?.tokens, 45)
    }

    func testLongRangesGoWeeklyFromTheFirstDay() {
        let now = instant("2026-10-27T10:00:00Z"), today = local(utc, 2026, 10, 27)
        func daysBefore(_ count: Int) -> Date { utc.date(byAdding: .day, value: -count, to: today)! }
        let s = snapshot(row(hour(daysBefore(89)), input: 1), row(hour(daysBefore(83)), input: 2),
                         row(hour(daysBefore(82)), input: 4), row(hour(today), input: 8))
        let r = ModelUsageQuery.report(s, range: .lastDays(90), now: now, calendar: utc, live: [])
        XCTAssertEqual(r.step, .week)
        XCTAssertEqual(r.series.count, 13)
        XCTAssertEqual(r.series[0].tokens, 3)
        XCTAssertEqual(r.series[0].lastDay, daysBefore(83))
        XCTAssertEqual(r.series[1].tokens, 4)
        XCTAssertEqual(r.series.last?.lastDay, today, "the last week is short, up to today")
        XCTAssertEqual(r.series.last?.tokens, 8)
        XCTAssertEqual(r.totals.tokens, 15)
        XCTAssertEqual(ModelUsageQuery.report(s, range: .custom(from: daysBefore(44), to: today), now: now, calendar: utc, live: []).step,
                       .day, "45 days are still daily")
        XCTAssertEqual(ModelUsageQuery.report(s, range: .custom(from: daysBefore(45), to: today), now: now, calendar: utc, live: []).step, .week)
        XCTAssertEqual(ModelUsageQuery.report(s, range: .lastDays(30), now: now, calendar: utc, live: []).step, .day)
    }

    func testProviderOrderIsLiveOrderThenDeletedByFirstUse() {
        let now = instant("2026-10-27T10:00:00Z"), h = hour(now)
        let s = snapshot(row(h, "b", input: 1), row(h, "a", input: 100), row(h - 50, "gone2", input: 5),
                         row(h - 1_000, "gone1", input: 5), row(h, "gone1", input: 1))
        let live: [(id: String, name: String)] = [("b", "乙"), ("a", "甲")]
        let r = ModelUsageQuery.report(s, range: .last24Hours, now: now, calendar: utc, live: live)
        XCTAssertEqual(r.providers.map(\.id), ["a", "b", "gone1"])
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: r.providers.map { ($0.id, $0.order) }), ["b": 0, "a": 1, "gone1": 2])
        let wider = ModelUsageQuery.report(s, range: .lastDays(90), now: now, calendar: utc, live: live)
        XCTAssertEqual(wider.provider("gone1")?.order, 2, "a wider range keeps the colours")
        XCTAssertEqual(wider.provider("gone2")?.order, 3)
    }

    func testAnEmptyLedgerGivesZeroBars() {
        let r = ModelUsageQuery.report(.empty, range: .lastDays(30), now: instant("2026-10-27T03:00:00Z"), calendar: shanghai, live: [])
        XCTAssertEqual(r.series.count, 30)
        XCTAssertEqual(r.totals, ModelUsageCounts())
        XCTAssertTrue(r.providers.isEmpty)
    }

    // MARK: Chart rules (Android UsageCopyTest)

    func testModelRankingIsByTokensWithSharesOfTheRanking() {
        let now = instant("2026-10-27T10:00:00Z"), h = hour(now)
        let s = snapshot(row(h, "p1", "a", input: 100), row(h, "p1", "b", .memory, input: 10), row(h, "p2", "c", input: 50),
                         row(h, "p3", "d", input: 40), row(h, "p4", "e", input: 1), names: ["p2": "舊服務商"])
        let report = ModelUsageQuery.report(s, range: .lastDays(7), now: now, calendar: utc, live: [("p1", "甲"), ("p3", "丙"), ("p4", "丁")])
        let all = ModelUsageQuery.modelRanking(report, providerID: nil)
        XCTAssertEqual(all.map(\.model.model), ["a", "c", "d", "b", "e"])
        XCTAssertEqual(all.map(\.provider.id), ["p1", "p2", "p3", "p1", "p4"])
        XCTAssertEqual(all[0].share, 100.0 / 201, accuracy: 1e-9)
        let p1 = ModelUsageQuery.modelRanking(report, providerID: "p1")
        XCTAssertEqual(p1.map(\.model.model), ["a", "b"])
        XCTAssertEqual(p1[0].share, 100.0 / 110, accuracy: 1e-9, "shares are of this ranking")
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: report.providers.map { ($0.id, ModelUsageQuery.colorSlot($0)) }),
                       ["p1": 0, "p3": 1, "p4": 2, "p2": nil])
    }

    func testNiceMaxAndPercent() {
        XCTAssertEqual(([0, 1, 9, 11, 312_345, 812_345, 1_000_000] as [Int64]).map(ModelUsageQuery.niceMax),
                       [1, 1, 10, 20, 400_000, 1_000_000, 1_000_000])
        XCTAssertEqual(ModelUsageQuery.percent(0), "0%")
        XCTAssertEqual(ModelUsageQuery.percent(0.004), "<1%")
        XCTAssertEqual(ModelUsageQuery.percent(0.125), "13%")
        XCTAssertEqual(ModelUsageQuery.percent(1), "100%")
    }
}

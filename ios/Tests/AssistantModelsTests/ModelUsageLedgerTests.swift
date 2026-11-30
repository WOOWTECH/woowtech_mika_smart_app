import XCTest
@testable import AssistantModels

/// Android UsageLedgerTest, against a temporary folder and a fixed clock.
final class ModelUsageLedgerTests: XCTestCase {
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value = Date(timeIntervalSince1970: 1_000 * 3_600 + 123)
        var now: Date { lock.lock(); defer { lock.unlock() }; return value }
        func advance(hours: Double) { lock.lock(); value += hours * 3_600; lock.unlock() }
    }

    private var folder: URL!
    private let clock = Clock()
    private var file: URL { folder.appendingPathComponent("usage/usage-v1.json") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ModelUsageLedgerTests-" + UUID().uuidString)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Written only by flush(), never by the queue, unless a test asks for a short delay.
    private func makeLedger(flushDelay: TimeInterval = 60, keepDays: Int = ModelUsageLedger.keepDays) -> ModelUsageLedger {
        let clock = self.clock
        return ModelUsageLedger(fileURL: file, now: { clock.now }, flushDelay: flushDelay, keepDays: keepDays)
    }

    private func usage(_ input: Int, _ output: Int, cached: Int? = nil) -> ModelTokenUsage? {
        ModelTokenUsage(inputTokens: input, outputTokens: output, cachedInputTokens: cached)
    }

    private func record(_ ledger: ModelUsageLedger, _ usage: ModelTokenUsage?, provider: String = "p1", name: String = "服務商甲",
                        model: String = "m1", purpose: ModelUsagePurpose = .chat, dispatched: Bool = true) {
        ledger.record(providerID: provider, providerName: name, model: model, purpose: purpose, usage: usage,
                      dispatched: dispatched, at: clock.now)
    }

    private func counts(_ ledger: ModelUsageLedger, hour: Int64, provider: String = "p1", model: String = "m1",
                        purpose: ModelUsagePurpose = .chat) -> ModelUsageCounts? {
        ledger.snapshot().rows.first { $0.hour == hour && $0.key == ModelUsageKey(providerID: provider, model: model, purpose: purpose) }?.counts
    }

    func testSameHourAndKeyAddsUp() {
        let ledger = makeLedger()
        record(ledger, usage(100, 10, cached: 40))
        record(ledger, usage(50, 5))
        record(ledger, nil)
        XCTAssertEqual(counts(ledger, hour: 1_000), ModelUsageCounts(input: 150, output: 15, cached: 40, calls: 3, callsWithoutUsage: 1))
    }

    func testARequestNeverHandedOverIsNotCounted() {
        let ledger = makeLedger()
        record(ledger, nil, dispatched: false)
        XCTAssertTrue(ledger.snapshot().rows.isEmpty)
    }

    func testAReportWithoutInputCountsAsACallWithoutUsage() {
        let ledger = makeLedger()
        // Android parseUsage: only an input count makes a report.
        record(ledger, ModelTokenUsage(outputTokens: 9, totalTokens: 9))
        XCTAssertEqual(counts(ledger, hour: 1_000), ModelUsageCounts(calls: 1, callsWithoutUsage: 1))
    }

    func testDifferentPurposeHourOrProviderAreSeparateCells() {
        let ledger = makeLedger()
        record(ledger, usage(1, 1))
        record(ledger, usage(2, 2), purpose: .memory)
        record(ledger, usage(3, 3), provider: "p2", name: "服務商乙", model: "m9")
        clock.advance(hours: 1)
        record(ledger, usage(4, 4))
        XCTAssertEqual(ledger.snapshot().rows.count, 4)
        XCTAssertEqual(counts(ledger, hour: 1_000, purpose: .memory), ModelUsageCounts(input: 2, output: 2, calls: 1))
        XCTAssertEqual(counts(ledger, hour: 1_001), ModelUsageCounts(input: 4, output: 4, calls: 1))
        XCTAssertEqual(ledger.snapshot().providerNames, ["p1": "服務商甲", "p2": "服務商乙"])
    }

    func testVersionMovesAndChangesArePostedOnEveryRecord() {
        let ledger = makeLedger()
        let before = ledger.version
        let posted = expectation(forNotification: ModelUsageLedger.didChange, object: ledger)
        posted.expectedFulfillmentCount = 2
        record(ledger, nil)
        record(ledger, nil)
        wait(for: [posted], timeout: 2)
        XCTAssertEqual(ledger.version, before + 2)
    }

    func testPersistsAcrossInstances() throws {
        let ledger = makeLedger()
        record(ledger, usage(100, 10, cached: 40))
        record(ledger, nil, provider: "p2", name: "服務商乙", model: "m9", purpose: .browser)
        clock.advance(hours: 1)
        record(ledger, usage(7, 3), purpose: .skill)
        try ledger.flush()
        let back = makeLedger()
        XCTAssertEqual(back.snapshot(), ledger.snapshot())
        XCTAssertEqual(back.snapshot().rows.count, 3)
        let files = try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)
        XCTAssertEqual(files, ["usage-v1.json"], "no temporary file is left")
    }

    func testTheFileKeepsAndroidsLayout() throws {
        let ledger = makeLedger()
        record(ledger, usage(100, 10, cached: 40))
        try ledger.flush()
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertEqual(object["version"] as? Int, 1)
        XCTAssertEqual(object["names"] as? [String: String], ["p1": "服務商甲"])
        XCTAssertEqual(object["keys"] as? [[String: String]], [["provider": "p1", "model": "m1", "purpose": "chat"]])
        XCTAssertEqual(object["rows"] as? [[Int]], [[1_000, 0, 100, 10, 40, 1, 0]])
    }

    func testFlushWritesInTheBackgroundAfterTheDelay() throws {
        let ledger = makeLedger(flushDelay: 0.01)
        record(ledger, usage(1, 2))
        let deadline = Date().addingTimeInterval(5)
        while !FileManager.default.fileExists(atPath: file.path) && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        XCTAssertEqual(counts(makeLedger(), hour: 1_000), ModelUsageCounts(input: 1, output: 2, calls: 1))
    }

    func testPrunesOlderThanKeepDays() throws {
        let ledger = makeLedger(keepDays: 2)
        record(ledger, usage(1, 1))
        clock.advance(hours: 49)
        record(ledger, usage(2, 2))
        try ledger.flush()
        XCTAssertEqual(ledger.snapshot().rows.map(\.hour), [1_049], "writing drops what is two days older")
        clock.advance(hours: 49)
        XCTAssertTrue(makeLedger(keepDays: 2).snapshot().rows.isEmpty, "reading drops it too")
    }

    func testACorruptFileStartsEmpty() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: file)
        let ledger = makeLedger()
        XCTAssertTrue(ledger.snapshot().rows.isEmpty)
        record(ledger, usage(1, 1))
        try ledger.flush()
        XCTAssertEqual(makeLedger().snapshot().rows.count, 1)
    }

    func testMalformedRowsAreSkippedAndUnknownPurposesReadAsOther() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let text = """
        {"version":1,"names":{"p1":"甲"},"keys":[{"provider":"p1","model":"m1","purpose":"summarize"}],
         "rows":[[1000,0,5,1,0,1,0],[1000,3,5,1,0,1,0],[1000,0,-5,1,0,1,0],[1000,0,5,1]]}
        """
        try Data(text.utf8).write(to: file)
        let rows = makeLedger().snapshot().rows
        XCTAssertEqual(rows, [ModelUsageRow(hour: 1_000, key: ModelUsageKey(providerID: "p1", model: "m1", purpose: .other),
                                            counts: ModelUsageCounts(input: 5, output: 1, calls: 1))])
    }

    func testTheSinkFilesARequestUnderItsProviderOrElseItsHost() {
        let ledger = makeLedger(), address = URL(string: "https://openrouter.ai/api/v1")!
        ledger.record(ModelUsageEvent(baseURL: address, model: "m1", purpose: .chat, usage: usage(3, 4), dispatched: true,
                                      at: clock.now, source: ModelUsageSource(providerID: "p1", providerName: "OpenRouter")))
        ledger.record(ModelUsageEvent(baseURL: address, model: "m1", purpose: .chat, usage: usage(5, 6), dispatched: true, at: clock.now))
        XCTAssertEqual(counts(ledger, hour: 1_000), ModelUsageCounts(input: 3, output: 4, calls: 1))
        XCTAssertEqual(counts(ledger, hour: 1_000, provider: "openrouter.ai"), ModelUsageCounts(input: 5, output: 6, calls: 1))
        XCTAssertEqual(ledger.snapshot().providerNames, ["p1": "OpenRouter", "openrouter.ai": "openrouter.ai"])
    }

    /// The real transport: a metered request through HTTPChatModelClient lands under the configuration's source.
    func testAMeteredRequestReachesTheLedgerWithItsSource() async throws {
        let ledger = makeLedger()
        let body = #"{"choices":[{"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}],"usage":{"prompt_tokens":12,"completion_tokens":3,"prompt_tokens_details":{"cached_tokens":4}}}"#
        let base = ModelProtocolFixture.register(.init(chunks: [Data(body.utf8)]))
        defer { ModelProtocolFixture.remove(base) }
        let client = HTTPChatModelClient(session: ModelProtocolFixture.session(), usageSink: ledger)
        let configuration = ModelConfiguration(baseURL: base, model: "m1",
                                               usageSource: ModelUsageSource(providerID: "p1", providerName: "甲"))
        _ = try await client.complete(messages: [ModelMessage(role: "user", content: "hi")], configuration: configuration, apiKey: "k")
        let rows = ledger.snapshot().rows
        XCTAssertEqual(rows.map(\.key.providerID), ["p1"])
        XCTAssertEqual(rows.first?.counts, ModelUsageCounts(input: 12, output: 3, cached: 4, calls: 1))
    }

    func testAMemoryLedgerNeverWrites() throws {
        let clock = self.clock
        let ledger = ModelUsageLedger(fileURL: nil, now: { clock.now })
        ledger.record(providerID: "p1", providerName: "甲", model: "m1", purpose: .chat, usage: usage(1, 1), dispatched: true, at: clock.now)
        try ledger.flush()
        XCTAssertEqual(ledger.snapshot().rows.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testConcurrentRecordsAreAllCounted() throws {
        let ledger = makeLedger()
        let threads = 8, each = 2_000
        DispatchQueue.concurrentPerform(iterations: threads) { thread in
            for index in 0..<each {
                ledger.record(providerID: "p1", providerName: "甲", model: "m1", purpose: thread % 2 == 0 ? .chat : .memory,
                              usage: index % 4 == 0 ? nil : ModelTokenUsage(inputTokens: 10, outputTokens: 1, cachedInputTokens: 2),
                              dispatched: true, at: clock.now)
                if index % 500 == 0 { try? ledger.flush() }
            }
        }
        let rows = ledger.snapshot().rows
        XCTAssertEqual(rows.reduce(0) { $0 + $1.counts.calls }, Int64(threads * each))
        XCTAssertEqual(rows.reduce(0) { $0 + $1.counts.callsWithoutUsage }, Int64(threads * each / 4))
        XCTAssertEqual(rows.reduce(0) { $0 + $1.counts.input }, Int64(threads * each * 3 / 4 * 10))
        try ledger.flush()
        XCTAssertEqual(makeLedger().snapshot(), ledger.snapshot())
    }
}

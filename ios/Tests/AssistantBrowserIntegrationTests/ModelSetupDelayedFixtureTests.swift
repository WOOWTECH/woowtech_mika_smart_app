#if DEBUG && targetEnvironment(simulator)
import XCTest
import AssistantModels
@testable import WoowAssistant

/// The real setup/probe and generation path, with a manually released client.
/// No UI driver, network, Keychain, credentials or provider persistence.
@MainActor final class ModelSetupDelayedFixtureTests: XCTestCase {
    private static let key = "fixture-only-not-a-real-key"
    private static let base = URL(string: "https://model.example.invalid/v1")!
    private var configuration: ModelConfiguration {
        ModelConfiguration(baseURL: Self.base, model: "ui-test-model")
    }
    private var request: ModelSetupRequest {
        let base = Self.base
        return ModelSetupRequest(configuration: { ModelConfiguration(baseURL: base, model: $0) },
                                 apiKey: Self.key, typed: "ui-test-model", familyTokens: [], custom: true)
    }
    private var lister: @Sendable () async throws -> [ListedModel] {
        ModelSetupTester.lister(base: Self.base, key: Self.key, sessionHeader: nil, uiTest: true)
    }
    private var expected: ModelSetupResult {
        .saved(ModelSetupSave(models: [], main: "ui-test-model", verified: ["ui-test-model"],
                              typed: "ui-test-model", rejected: []))
    }

    func testOnlyCompleteOptInSelectsDelayedClientAndExtendedDeadline() {
        let flag = ModelConnectionUITestFixture.flag
        let args = ["-UITestMode", "-UITestNamespace", UUID().uuidString, flag]
        XCTAssertTrue(ModelConnectionUITestFixture.valid(arguments: args, simulator: true))
        XCTAssertFalse(ModelConnectionUITestFixture.valid(arguments: args, simulator: false))
        var invalid: [[String]] = []
        invalid.append([flag])
        invalid.append(args.filter { $0 != "-UITestMode" })
        invalid.append(args + [flag])
        invalid.append(args + ["-UITestMode"])
        invalid.append(args + ["-UITestNamespace", UUID().uuidString])
        invalid.append(args + ["-LiveModelUITest"])
        invalid.append(args + ["-UITestChatStreaming"])
        invalid.append(args + ["-UITestResetStorage", "-UITestResetStorage"])
        invalid.append(["-UITestMode", "-UITestNamespace", "not-a-uuid", flag])
        invalid.append(["-UITestMode", "-UITestNamespace", UUID().uuidString, flag + "Suffix"])
        for arguments in invalid {
            XCTAssertFalse(ModelConnectionUITestFixture.valid(arguments: arguments, simulator: true))
        }
        let base = RecordingBase()
        let production = ModelSetupTester.client(base, uiTest: false, arguments: [])
        let ordinary = ModelSetupTester.client(base, uiTest: true, arguments: [])
        let delayed = ModelSetupTester.client(base, uiTest: true, arguments: args)
        XCTAssertTrue(production is RecordingBase)
        XCTAssertTrue(ordinary is ModelSetupProbeFixture.Client)
        XCTAssertTrue(delayed is DelayedModelSetupUITestClient)
        XCTAssertEqual(ModelSetupTester.timeoutNanoseconds(for: production), 20_000_000_000)
        XCTAssertEqual(ModelSetupTester.timeoutNanoseconds(for: ordinary), 20_000_000_000)
        XCTAssertEqual(ModelSetupTester.timeoutNanoseconds(for: delayed), 120_000_000_000)
        XCTAssertEqual(ModelSetupProbe.timeoutSeconds, 20)
    }

    func testSetupWaitsForReleaseAndPublishesOneToolPass() async throws {
        let fixture = ModelConnectionUITestFixture()
        let tester = ModelSetupTester()
        defer { tester.reset(); fixture.releaseNext() }
        var results: [ModelSetupResult] = []
        tester.setup(request, client: DelayedModelSetupUITestClient(fixture: fixture), lister: lister) { results.append($0) }
        try await wait { fixture.started == 1 }
        XCTAssertTrue(tester.running)
        XCTAssertTrue(results.isEmpty)
        counts(fixture, [1, 0, 0, 0])
        fixture.releaseNext()
        try await wait { results.count == 1 && !tester.running }
        XCTAssertEqual(results, [expected], "The actual tool command passes the real probe parser")
        counts(fixture, [1, 0, 1, 1])
        fixture.releaseNext()
        counts(fixture, [1, 0, 1, 1])
    }

    func testResetDoesNotSettleUntilReleaseAndLaterProbeCanPass() async throws {
        let fixture = ModelConnectionUITestFixture()
        let client = DelayedModelSetupUITestClient(fixture: fixture)
        let tester = ModelSetupTester()
        defer { tester.reset(); fixture.releaseNext(); fixture.releaseNext() }
        var stale: [ModelSetupResult] = [], current: [ModelProbeOutcome] = []
        tester.setup(request, client: client, lister: lister) { stale.append($0) }
        try await wait { fixture.started == 1 }
        tester.reset()
        try await wait { fixture.cancelled == 1 }
        XCTAssertFalse(tester.running)
        counts(fixture, [1, 1, 0, 0])
        fixture.releaseNext()
        try await wait { fixture.settled == 1 }
        XCTAssertTrue(stale.isEmpty)
        tester.probe(configuration, apiKey: Self.key, client: client) { current.append($0) }
        try await wait { fixture.started == 2 }
        fixture.releaseNext()
        try await wait { current.count == 1 && !tester.running }
        XCTAssertEqual(current, [.passed])
        XCTAssertTrue(stale.isEmpty)
        counts(fixture, [2, 1, 2, 2])
    }

    func testOldReleaseCannotFinishOrPublishIntoNewGeneration() async throws {
        let fixture = ModelConnectionUITestFixture()
        let client = DelayedModelSetupUITestClient(fixture: fixture)
        let tester = ModelSetupTester()
        defer { tester.reset(); fixture.releaseNext(); fixture.releaseNext() }
        var old: [ModelSetupResult] = [], fresh: [ModelSetupResult] = []
        tester.setup(request, client: client, lister: lister) { old.append($0) }
        try await wait { fixture.started == 1 }
        tester.setup(request, client: client, lister: lister) { fresh.append($0) }
        try await wait { fixture.started == 2 && fixture.cancelled == 1 }
        fixture.releaseNext()
        try await wait { fixture.settled == 1 }
        XCTAssertTrue(tester.running, "The new run still owns the tester")
        XCTAssertTrue(old.isEmpty && fresh.isEmpty)
        counts(fixture, [2, 1, 1, 1])
        fixture.releaseNext()
        try await wait { fresh.count == 1 && !tester.running }
        XCTAssertTrue(old.isEmpty)
        XCTAssertEqual(fresh, [expected])
        counts(fixture, [2, 1, 2, 2])
    }

    func testWorkerSettlementSurvivesResetAndTesterDeallocation() async throws {
        let fixture = ModelConnectionUITestFixture()
        var tester: ModelSetupTester? = ModelSetupTester()
        weak var releasedTester = tester
        defer { tester?.reset(); fixture.releaseNext() }
        var results: [ModelSetupResult] = []
        tester?.setup(request, client: DelayedModelSetupUITestClient(fixture: fixture), lister: lister) { results.append($0) }
        try await wait { fixture.started == 1 }
        tester?.reset()
        tester = nil
        try await wait { fixture.cancelled == 1 }
        XCTAssertNil(releasedTester)
        counts(fixture, [1, 1, 0, 0])
        fixture.releaseNext()
        try await wait { fixture.settled == 1 }
        XCTAssertTrue(results.isEmpty)
        counts(fixture, [1, 1, 1, 1])
    }

    func testReleaseThenResetBeforeWorkerResumesCannotPublish() async throws {
        let fixture = ModelConnectionUITestFixture()
        let tester = ModelSetupTester()
        defer { tester.reset(); fixture.releaseNext() }
        var results: [ModelSetupResult] = []
        tester.setup(request, client: DelayedModelSetupUITestClient(fixture: fixture), lister: lister) { results.append($0) }
        try await wait { fixture.started == 1 }
        // No await: the released MainActor worker cannot resume before reset.
        fixture.releaseNext()
        tester.reset()
        try await wait { fixture.settled == 1 && fixture.cancelled == 1 }
        XCTAssertFalse(tester.running)
        XCTAssertTrue(results.isEmpty)
        counts(fixture, [1, 1, 1, 1])
    }

    func testMalformedSetupRequestsNeverReachBaseOrStartDelayedWorker() async throws {
        let args = ["-UITestMode", "-UITestNamespace", UUID().uuidString, ModelConnectionUITestFixture.flag]
        let base = RecordingBase()
        let client = try XCTUnwrap(ModelSetupTester.client(base, uiTest: true, arguments: args) as? DelayedModelSetupUITestClient)
        let fixture = client.fixture
        let before = snapshot(fixture)
        var cases: [([ModelMessage], ModelConfiguration, String)] = []
        cases.append(([ModelMessage(role: "user", content: "This is a connection test. Reply briefly.")], configuration, Self.key))
        cases.append((ModelSetupProbe.messages, configuration, "other-synthetic-key"))
        cases.append((ModelSetupProbe.messages, ModelConfiguration(baseURL: URL(string: "https://other.example.invalid/v1")!, model: "ui-test-model"), Self.key))
        cases.append((ModelSetupProbe.messages, ModelConfiguration(baseURL: Self.base, model: "different-model"), Self.key))
        cases.append((ModelSetupProbe.messages, configuration.withMaxOutputTokens(32), Self.key))
        cases.append((ModelSetupProbe.messages, ModelConfiguration(baseURL: Self.base, model: "ui-test-model", requiresKey: false), Self.key))
        cases.append((ModelSetupProbe.messages, ModelConfiguration(baseURL: Self.base, model: "ui-test-model", api: .responses), Self.key))
        let header = try XCTUnwrap(ModelSessionHeader.fresh(name: "x-fixture-session"))
        cases.append((ModelSetupProbe.messages, ModelConfiguration(baseURL: Self.base, model: "ui-test-model",
                                                                 sessionHeader: header), Self.key))
        for (messages, configuration, key) in cases {
            var rejected: Bool?
            let started = fixture.started
            let worker = Task {
                do {
                    _ = try await client.complete(messages: messages, configuration: configuration, apiKey: key)
                    rejected = false
                } catch HTTPChatModelError.invalidConfiguration {
                    rejected = true
                } catch {
                    rejected = false
                }
            }
            defer { worker.cancel(); fixture.releaseNext() }
            // If a future regression admits a bad request, release it and fail
            // explicitly instead of hanging this negative test indefinitely.
            try await wait { rejected != nil || fixture.started != started }
            if rejected == nil { fixture.releaseNext() }
            try await wait { rejected != nil }
            XCTAssertEqual(rejected, true, "Expected fixed configuration rejection")
        }
        let baseCalls = await base.calls
        XCTAssertEqual(baseCalls, 0)
        XCTAssertEqual(snapshot(fixture), before)
    }

    func testSetupAndLegacyRetestEachCountExactlyOneWorker() async throws {
        let fixture = ModelConnectionUITestFixture()
        let tester = ModelSetupTester()
        let legacy = ModelConnectionCheck()
        legacy.onFixtureAttemptSettled = { fixture.attemptSettled() }
        defer { tester.reset(); legacy.reset(); fixture.releaseNext(); fixture.releaseNext() }
        var results: [ModelSetupResult] = []
        tester.setup(request, client: DelayedModelSetupUITestClient(fixture: fixture), lister: lister) { results.append($0) }
        try await wait { fixture.started == 1 }
        fixture.releaseNext()
        try await wait { results.count == 1 }
        XCTAssertEqual(results, [expected])
        counts(fixture, [1, 0, 1, 1])
        legacy.start(client: DelayedModelConnectionUITestClient(fixture: fixture), configuration: configuration, apiKey: Self.key)
        try await wait { fixture.started == 2 }
        counts(fixture, [2, 0, 1, 1])
        fixture.releaseNext()
        try await wait { legacy.state == .passed && fixture.settled == 2 }
        counts(fixture, [2, 0, 2, 2])
        XCTAssertEqual(results.count, 1)
    }

    func testProbeDeadlineCancelsWithoutPretendingWorkerSettled() async throws {
        let fixture = ModelConnectionUITestFixture()
        defer { fixture.releaseNext() }
        let outcome = try await ModelSetupProbe.probe(configuration: configuration, apiKey: Self.key,
            client: DelayedModelSetupUITestClient(fixture: fixture), accepts: { ModelSetupTester.accepts($0) },
            timeoutNanoseconds: 1_000_000_000)
        XCTAssertEqual(outcome, .failed(.timeout))
        try await wait { fixture.cancelled == 1 }
        counts(fixture, [1, 1, 0, 0])
        fixture.releaseNext()
        try await wait { fixture.settled == 1 }
        counts(fixture, [1, 1, 1, 1])
    }

    private func snapshot(_ fixture: ModelConnectionUITestFixture) -> [Int] {
        [fixture.started, fixture.cancelled, fixture.released, fixture.settled]
    }
    private func counts(_ fixture: ModelConnectionUITestFixture, _ expected: [Int],
                        file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(snapshot(fixture), expected, file: file, line: line)
    }
    private func wait(_ condition: () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while !condition() {
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw WaitFailure.expired }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
    }
    private enum WaitFailure: Error { case expired }
    private actor RecordingBase: ChatModelClient {
        private(set) var calls = 0
        func complete(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String) async throws -> String {
            calls += 1
            throw HTTPChatModelError.transportFailure
        }
    }
}
#endif

import XCTest
@testable import AssistantModels

/// "測試並儲存" as Android's ModelSetupViewModel.testAndSave runs it
/// (app/src/test/.../ui/ModelSetupViewModelTest.kt, woow.33), with a fake list
/// and a fake model client: nothing reaches a network.
final class ModelSetupProbeTests: XCTestCase {
    /// Scripted answers by model name, and what each test call sent.
    private final class FakeModels: ChatModelClient, @unchecked Sendable {
        enum Answer {
            case reply(String)
            case error(Error)
            /// Answers after this long, cooperatively cancelled.
            case slow(UInt64)
        }

        struct Call {
            let model: String
            let messages: [ModelMessage]
            let maxOutputTokens: Int?
            let apiKey: String
            let metered: Bool
        }

        private let lock = NSLock()
        private let answers: [String: Answer]
        private var recorded: [Call] = []

        init(_ answers: [String: Answer]) { self.answers = answers }

        var calls: [Call] { lock.lock(); defer { lock.unlock() }; return recorded }
        var asked: [String] { calls.map(\.model) }

        private func record(_ call: Call) {
            lock.lock(); defer { lock.unlock() }
            recorded.append(call)
        }

        func complete(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String) async throws -> String {
            record(Call(model: configuration.model, messages: messages, maxOutputTokens: configuration.maxOutputTokens,
                        apiKey: apiKey, metered: ModelUsageScope.metered))
            switch answers[configuration.model] ?? .error(HTTPChatModelError.httpStatus(404)) {
            case .reply(let text): return text
            case .error(let error): throw error
            case .slow(let nanoseconds):
                try await Task.sleep(nanoseconds: nanoseconds)
                return ModelSetupProbe.command
            }
        }
    }

    /// Ignores cancellation until released, like a client stuck in a read.
    private actor Stuck {
        private var waiting: [CheckedContinuation<Void, Never>] = []
        func wait() async { await withCheckedContinuation { waiting.append($0) } }
        func release() { waiting.forEach { $0.resume() }; waiting = [] }
    }

    private struct StuckClient: ChatModelClient {
        let stuck: Stuck
        func complete(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String) async throws -> String {
            await stuck.wait()
            return ModelSetupProbe.command
        }
    }

    private static let base = URL(string: "https://model.example.invalid/v1")!
    private static let key = "fixture-key-not-real"
    private static let pass = FakeModels.Answer.reply(ModelSetupProbe.command)
    private static let text = FakeModels.Answer.reply("It is 12:00.")
    private static func status(_ code: Int) -> FakeModels.Answer { .error(HTTPChatModelError.httpStatus(code)) }

    private static let accepts: @Sendable (String) -> Bool = { reply in
        ModelSetupProbe.callsTestTool(reply.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func request(typed: String = "", family: [String] = [], custom: Bool = false) -> ModelSetupRequest {
        ModelSetupRequest(configuration: { ModelConfiguration(baseURL: Self.base, model: $0) }, apiKey: Self.key, typed: typed,
                          familyTokens: family, custom: custom)
    }

    private func run(_ client: any ChatModelClient, listed: [ListedModel]? = nil, failure: AccountModelList.Failure? = nil,
                     typed: String = "", family: [String] = [], custom: Bool = false,
                     timeout: UInt64 = 5_000_000_000) async throws -> ModelSetupResult {
        try await ModelSetupProbe.run(request(typed: typed, family: family, custom: custom), client: client, lister: {
            if let failure { throw failure }
            return listed ?? []
        }, accepts: Self.accepts, timeoutNanoseconds: timeout)
    }

    private static func models(_ names: String...) -> [ListedModel] { names.map { ListedModel(id: $0) } }

    private static func rejected(_ model: String, _ outcome: ModelProbeOutcome) -> ModelProbeRejection {
        ModelProbeRejection(model: model, outcome: outcome)
    }

    func testTheLikeliestModelPassesFirstAndBecomesTheMainModel() async throws {
        let listed = [ListedModel(id: "mistral-small-2402"), ListedModel(id: "codestral-latest", tools: true),
                      ListedModel(id: "mistral-large-2411"), ListedModel(id: "mistral-embed")]
        let client = FakeModels(["mistral-large-2411": Self.pass])
        let result = try await run(client, listed: listed, family: ["mistral"])
        XCTAssertEqual(result, .saved(ModelSetupSave(models: listed, main: "mistral-large-2411", verified: ["mistral-large-2411"],
                                                     typed: nil, rejected: [])))
        XCTAssertEqual(client.asked, ["mistral-large-2411"], "the provider's newest own model goes first")
        let call = try XCTUnwrap(client.calls.first)
        XCTAssertEqual(call.messages, ModelSetupProbe.messages, "only the fixed test request")
        XCTAssertNil(call.maxOutputTokens, "no reply limit: a reasoning model cut short would fail")
        XCTAssertEqual(call.apiKey, Self.key)
        XCTAssertFalse(call.metered, "test calls are not usage")
        XCTAssertFalse(call.messages.contains { $0.content.contains(Self.key) })
        if case .saved(let save) = result { XCTAssertFalse(save.noneUsable); XCTAssertFalse(save.typedWithoutTools) }
    }

    func testModelSideFailuresTryTheNextCandidate() async throws {
        let listed = Self.models("a", "b", "c", "d")
        let client = FakeModels(["a": Self.status(404), "b": Self.text, "c": Self.pass])
        let result = try await run(client, listed: listed)
        XCTAssertEqual(result, .saved(ModelSetupSave(models: listed, main: "c", verified: ["c"], typed: nil,
                                                     rejected: [Self.rejected("a", .failed(.notFound)), Self.rejected("b", .noToolCall)])))
        XCTAssertEqual(client.asked, ["a", "b", "c"])
    }

    func testAServerErrorOrARefusalFirstStillLetsALaterModelPass() async throws {
        let listed = Self.models("a", "b", "c")
        let client = FakeModels(["a": Self.status(503), "b": Self.status(400), "c": Self.pass])
        let result = try await run(client, listed: listed)
        XCTAssertEqual(result, .saved(ModelSetupSave(models: listed, main: "c", verified: ["c"], typed: nil, rejected: [
            Self.rejected("a", .failed(.server(503))), Self.rejected("b", .failed(.refused(400))),
        ])))
    }

    func testAtMostThreeCandidatesAndNoneUsableStillSaves() async throws {
        let listed = Self.models("a", "b", "c", "d")
        let client = FakeModels(["a": Self.text, "b": Self.status(404), "c": Self.text, "d": Self.pass])
        let result = try await run(client, listed: listed)
        let save = ModelSetupSave(models: listed, main: nil, verified: [], typed: nil, rejected: [
            Self.rejected("a", .noToolCall), Self.rejected("b", .failed(.notFound)), Self.rejected("c", .noToolCall),
        ])
        XCTAssertEqual(result, .saved(save))
        XCTAssertTrue(save.noneUsable)
        XCTAssertFalse(save.typedWithoutTools)
        XCTAssertEqual(client.asked, ["a", "b", "c"], "d is never tried")
    }

    func testAllServerErrorsSaveNothing() async throws {
        let client = FakeModels(["a": Self.status(503), "b": Self.status(502), "c": Self.status(500)])
        let result = try await run(client, listed: Self.models("a", "b", "c"))
        XCTAssertEqual(result, .blocked(.model("a", .server(503), listMissing: false, tried: []), expandManual: false))
        XCTAssertEqual(client.asked, ["a", "b", "c"])
    }

    /// WOOWTECH fork: refusals like a gateway's credit or route errors count as the model's;
    /// all refused (or refused and server errors) saves nothing and asks for a model name.
    func testAllRefusedSaveNothingAndAskForAModel() async throws {
        let client = FakeModels(["a": Self.status(400), "b": Self.status(402), "c": Self.status(503)])
        let result = try await run(client, listed: Self.models("a", "b", "c"))
        XCTAssertEqual(result, .blocked(.model("a", .refused(400), listMissing: false, tried: ["a", "b", "c"]), expandManual: true))
        let single = try await run(FakeModels(["only": Self.status(400)]), listed: Self.models("only"))
        XCTAssertEqual(single, .blocked(.model("only", .refused(400), listMissing: false, tried: []), expandManual: true))
    }

    func testTheKeyOrTheNetworkOnTheFirstTrySavesNothing() async throws {
        for (answer, failure) in [(Self.status(401), ModelProbeFailure.authentication), (Self.status(403), .authentication),
                                  (Self.status(429), .rateLimited), (.error(HTTPChatModelError.transportFailure), .network),
                                  (.error(HTTPChatModelError.invalidResponse), .unreadable)] {
            let client = FakeModels(["a": answer, "b": Self.pass])
            let result = try await run(client, listed: Self.models("a", "b"))
            XCTAssertEqual(result, .blocked(.model("a", failure, listMissing: false, tried: []), expandManual: false))
            XCTAssertEqual(client.asked, ["a"])
        }
        // After only server errors the key is not proven either.
        let afterServer = try await run(FakeModels(["a": Self.status(500), "b": Self.status(401), "c": Self.pass]),
                                        listed: Self.models("a", "b", "c"))
        XCTAssertEqual(afterServer, .blocked(.model("b", .authentication, listMissing: false, tried: []), expandManual: false))
    }

    /// A later failure for another reason stops the tries (the key is proven) and saves without a main model.
    func testALaterFailureForAnotherReasonStopsAndSaves() async throws {
        let listed = Self.models("a", "b", "c")
        let client = FakeModels(["a": Self.status(404), "b": .error(HTTPChatModelError.transportFailure), "c": Self.pass])
        let result = try await run(client, listed: listed)
        XCTAssertEqual(result, .saved(ModelSetupSave(models: listed, main: nil, verified: [], typed: nil, rejected: [
            Self.rejected("a", .failed(.notFound)), Self.rejected("b", .failed(.network)),
        ])))
        XCTAssertEqual(client.asked, ["a", "b"])
    }

    func testAModelThatAnswersTooSlowlyTimesOut() async throws {
        let started = Date()
        let result = try await run(FakeModels(["slow": .slow(30_000_000_000)]), listed: Self.models("slow"), timeout: 50_000_000)
        XCTAssertEqual(result, .blocked(.model("slow", .timeout, listMissing: false, tried: []), expandManual: false))
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
    }

    func testTheDeadlineDoesNotWaitForAClientThatIgnoresCancellation() async throws {
        let stuck = Stuck()
        let outcome = try await ModelSetupProbe.probe(configuration: ModelConfiguration(baseURL: Self.base, model: "m"),
                                                      apiKey: Self.key, client: StuckClient(stuck: stuck), accepts: Self.accepts,
                                                      timeoutNanoseconds: 50_000_000)
        XCTAssertEqual(outcome, .failed(.timeout))
        await stuck.release()
    }

    func testNoListAsksForAModelName() async throws {
        let client = FakeModels([:])
        let empty = try await run(client, listed: [])
        XCTAssertEqual(empty, .noList)
        let unsupported = try await run(client, failure: .notSupported)
        XCTAssertEqual(unsupported, .noList)
        // An address with no list answers 404, 405 or 501 (Android ListFailure.NotSupported).
        for status in [404, 405, 501] { XCTAssertEqual(AccountModelList.failure(status: status, body: Data()), .notSupported) }
        XCTAssertEqual(client.asked, [], "nothing to try")
    }

    func testAListThatFailsSavesNothingAndOpensTheManualField() async throws {
        let client = FakeModels(["a": Self.pass])
        for failure in [AccountModelList.Failure.auth, .server(500), .network, .unreadable, .quota, .rateLimited] {
            let result = try await run(client, failure: failure)
            XCTAssertEqual(result, .blocked(.list(failure), expandManual: true))
        }
        XCTAssertEqual(client.asked, [])
    }

    func testATypedModelIsTheOnlyOneTried() async throws {
        let listed = Self.models("a", "b")
        let client = FakeModels(["mine": Self.pass, "a": Self.pass])
        let notListed = try await run(client, listed: listed, typed: "mine")
        XCTAssertEqual(notListed, .saved(ModelSetupSave(models: listed, main: "mine", verified: ["mine"], typed: "mine", rejected: [])))
        XCTAssertEqual(client.asked, ["mine"])
        let fromList = try await run(client, listed: listed, typed: " a ")
        XCTAssertEqual(fromList, .saved(ModelSetupSave(models: listed, main: "a", verified: ["a"], typed: nil, rejected: [])))
        // A list that fails does not stand in the way; the test call decides.
        let listFailed = try await run(client, failure: .auth, typed: "mine")
        XCTAssertEqual(listFailed, .saved(ModelSetupSave(models: [], main: "mine", verified: ["mine"], typed: "mine", rejected: [])))
    }

    func testATypedModelThatOnlyAnswersIsSavedButNotMadeMain() async throws {
        let result = try await run(FakeModels(["mine": Self.text]), listed: Self.models("a"), typed: "mine")
        let save = ModelSetupSave(models: Self.models("a"), main: nil, verified: ["mine"], typed: "mine", rejected: [])
        XCTAssertEqual(result, .saved(save))
        XCTAssertTrue(save.typedWithoutTools)
        XCTAssertFalse(save.noneUsable)
    }

    func testATypedModelThatFailsSavesNothing() async throws {
        let client = FakeModels(["mine": Self.status(404)])
        let custom = try await run(client, listed: [], typed: "mine", custom: true)
        XCTAssertEqual(custom, .blocked(.model("mine", .notFound, listMissing: true, tried: []), expandManual: false))
        let preset = try await run(client, listed: [], typed: "mine")
        XCTAssertEqual(preset, .blocked(.model("mine", .notFound, listMissing: false, tried: []), expandManual: false))
        let listed = try await run(client, listed: Self.models("a"), typed: "mine", custom: true)
        XCTAssertEqual(listed, .blocked(.model("mine", .notFound, listMissing: false, tried: []), expandManual: false))
        let server = try await run(FakeModels(["mine": Self.status(502)]), listed: Self.models("a"), typed: "mine")
        XCTAssertEqual(server, .blocked(.model("mine", .server(502), listMissing: false, tried: []), expandManual: false))
    }

    func testNoCandidateStillTriesTheFirstModel() async throws {
        let listed = [ListedModel(id: "text-embedding-3-small"), ListedModel(id: "whisper-1")]
        let client = FakeModels(["text-embedding-3-small": Self.text])
        let result = try await run(client, listed: listed)
        XCTAssertEqual(result, .saved(ModelSetupSave(models: listed, main: nil, verified: [], typed: nil,
                                                     rejected: [Self.rejected("text-embedding-3-small", .noToolCall)])))
        XCTAssertEqual(client.asked, ["text-embedding-3-small"])
    }

    func testCancellingTheRunThrows() async {
        let client = FakeModels(["slow": .slow(30_000_000_000)])
        let setup = request()
        let task = Task {
            try await ModelSetupProbe.run(setup, client: client, lister: { Self.models("slow") }, accepts: Self.accepts)
        }
        while client.asked.isEmpty { try? await Task.sleep(nanoseconds: 5_000_000) }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("a cancelled run returns nothing")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testOnlyTheTestToolCommandPasses() {
        XCTAssertTrue(ModelSetupProbe.callsTestTool(ModelSetupProbe.command))
        XCTAssertTrue(ModelSetupProbe.callsTestTool(#"{ "name": "get_time", "action": "call_tool", "arguments": {} }"#))
        XCTAssertFalse(ModelSetupProbe.callsTestTool(#"{"action":"call_tool","name":"other","arguments":{}}"#))
        XCTAssertFalse(ModelSetupProbe.callsTestTool(#"{"action":"finish","answer":"12:00"}"#))
        XCTAssertFalse(ModelSetupProbe.callsTestTool(#"{"action":"call_tool","action":"call_tool","name":"get_time","arguments":{}}"#))
        XCTAssertFalse(ModelSetupProbe.callsTestTool("It is 12:00."))
        XCTAssertTrue(ModelSetupProbe.messages[0].content.contains(ModelSetupProbe.command), "the request shows the exact command")
    }

    func testFailureCategoriesKeepOnlyTheStatus() {
        XCTAssertEqual(ModelProbeFailure(HTTPChatModelError.httpStatus(404)), .notFound)
        XCTAssertEqual(ModelProbeFailure(HTTPChatModelError.httpStatus(503)), .server(503))
        XCTAssertEqual(ModelProbeFailure(HTTPChatModelError.httpStatus(400)), .refused(400))
        XCTAssertEqual(ModelProbeFailure(HTTPChatModelError.httpStatus(402)), .refused(402))
        XCTAssertEqual(ModelProbeFailure(HTTPChatModelError.httpStatus(401)), .authentication)
        XCTAssertEqual(ModelProbeFailure(HTTPChatModelError.httpStatus(429)), .rateLimited)
        XCTAssertEqual(ModelProbeFailure(HTTPChatModelError.redirectRejected), .redirect)
        XCTAssertEqual(ModelProbeFailure(HTTPChatModelError.truncatedResponse), .unreadable)
        XCTAssertEqual(ModelProbeFailure(HTTPChatModelError.invalidConfiguration), .configuration)
        XCTAssertEqual(ModelProbeFailure(ModelAccountError.signInExpired(.chatGPT)), .authentication)
        XCTAssertEqual(ModelProbeFailure(ModelAccountError.planLimitReached), .rateLimited)
        XCTAssertEqual(ModelProbeFailure(ModelAccountError.contentRefused), .declined)
        XCTAssertEqual(ModelProbeFailure(CancellationError()), .network)
        XCTAssertTrue(ModelProbeFailure.notFound.modelSide && ModelProbeFailure.server(500).modelSide && ModelProbeFailure.refused(400).modelSide)
        XCTAssertFalse(ModelProbeFailure.authentication.modelSide || ModelProbeFailure.timeout.modelSide)
    }

    /// Android buildModel: only Messages and generateContent, which count thinking in their limit, get PROBE_MAX_TOKENS.
    func testOnlyMessagesAndGenerateContentGetAReplyLimit() async throws {
        XCTAssertNil(ModelSetupProbe.limited(ModelConfiguration(baseURL: Self.base, model: "m")).maxOutputTokens)
        XCTAssertNil(ModelSetupProbe.limited(ModelConfiguration(baseURL: Self.base, model: "m", api: .responses)).maxOutputTokens)
        for api in [ModelAPI.anthropicMessages, .geminiGenerateContent] {
            let limited = ModelSetupProbe.limited(ModelConfiguration(baseURL: Self.base, model: "m", api: api))
            XCTAssertEqual(limited.maxOutputTokens, ModelSetupProbe.replyLimit)
            XCTAssertEqual(limited.api, api)
        }
        let account = ModelConfiguration(baseURL: Self.base, model: "m", account: ModelAccountRoute(kind: .chatGPT, providerID: UUID()),
                                         api: .anthropicMessages)
        XCTAssertNil(ModelSetupProbe.limited(account).maxOutputTokens, "an account always speaks Responses")
        let client = FakeModels(["m": Self.pass])
        let request = ModelSetupRequest(configuration: { ModelConfiguration(baseURL: Self.base, model: $0, api: .anthropicMessages) },
                                        apiKey: Self.key, typed: "m", familyTokens: [], custom: false)
        _ = try await ModelSetupProbe.run(request, client: client, lister: { [] }, accepts: Self.accepts)
        XCTAssertEqual(client.calls.map(\.maxOutputTokens), [ModelSetupProbe.replyLimit])
    }

    private func draft(_ save: ModelSetupSave) -> ModelProviderDraft {
        ModelProviderDraft(name: "Relay", baseURL: Self.base, sessionHeader: nil, keyRequired: true, hasNewKey: true,
                           model: nil, tested: true, probe: save)
    }

    /// Android connect after testAndSave: the list just read, the model that passed (also the main model, after the
    /// consent), no typed name for a listed one, and not "saved without a test".
    func testASaveAfterTheProbeKeepsTheListAndMakesThePassedModelMain() throws {
        let listed = Self.models("a", "b")
        let save = ModelSetupSave(models: listed, main: "b", verified: ["b"], typed: nil,
                                  rejected: [Self.rejected("a", .failed(.notFound))])
        let empty = ModelProvidersDocument()
        XCTAssertEqual(draft(save).mainModel, "b")
        XCTAssertEqual(empty.consentRequirement(forAdding: draft(save)), .firstTime)
        XCTAssertThrowsError(try empty.addingProvider(draft(save), consentedAt: nil), "no main model without the consent")
        let added = try empty.addingProvider(draft(save), consentedAt: Date())
        XCTAssertTrue(added.becameMain)
        XCTAssertEqual(added.provider.models, listed)
        XCTAssertEqual(added.provider.verifiedModels, ["b"])
        XCTAssertEqual(added.provider.typedModels, [])
        XCTAssertFalse(added.provider.savedUntested)
        XCTAssertEqual(added.document.roles.main, ModelRef(providerID: added.provider.id, model: "b"))
        XCTAssertEqual(try ModelProvidersDocument.decoded(from: added.document.encoded()), added.document)
        // Saved again: the same provider gets the new list and keeps what passed before.
        let again = try added.document.addingProvider(draft(ModelSetupSave(models: Self.models("c"), main: "c", verified: ["c"],
                                                                           typed: nil, rejected: [])), consentedAt: nil)
        XCTAssertTrue(again.updatedExisting)
        XCTAssertEqual(again.provider.models?.map(\.id), ["c"])
        XCTAssertEqual(again.provider.verifiedModels, ["b", "c"])
        XCTAssertEqual(again.document.roles.main?.model, "b", "a main model already chosen stays")
    }

    func testASaveWhereNoModelPassedChoosesNoMainModel() throws {
        let none = ModelSetupSave(models: Self.models("a"), main: nil, verified: [], typed: nil, rejected: [Self.rejected("a", .noToolCall)])
        XCTAssertNil(draft(none).mainModel)
        XCTAssertNil(ModelProvidersDocument().consentRequirement(forAdding: draft(none)), "nothing becomes main, so nothing to agree to yet")
        let added = try ModelProvidersDocument().addingProvider(draft(none), consentedAt: nil)
        XCTAssertFalse(added.becameMain)
        XCTAssertNil(added.document.roles.main)
        XCTAssertEqual(added.provider.models?.map(\.id), ["a"])
        XCTAssertFalse(added.provider.savedUntested)
        // A typed name that only answered in words: verified and typed, not the main model.
        let words = ModelSetupSave(models: [], main: nil, verified: ["mine"], typed: "mine", rejected: [])
        let typed = try ModelProvidersDocument().addingProvider(draft(words), consentedAt: nil)
        XCTAssertNil(typed.document.roles.main)
        XCTAssertEqual(typed.provider.models, [], "it lists none")
        XCTAssertEqual(typed.provider.typedModels, ["mine"])
        XCTAssertEqual(typed.provider.verifiedModels, ["mine"])
        XCTAssertFalse(typed.provider.savedUntested)
        // The single connection test's save is unchanged: the typed model, verified when tested.
        let single = ModelProviderDraft(name: "Relay", baseURL: Self.base, sessionHeader: nil, keyRequired: true, hasNewKey: true,
                                        model: "x", tested: true)
        XCTAssertNil(single.probe)
        XCTAssertEqual(single.mainModel, "x")
        let untested = ModelProviderDraft(name: "Relay", baseURL: Self.base, sessionHeader: nil, keyRequired: true, hasNewKey: true,
                                          model: "x", tested: false)
        XCTAssertNil(untested.mainModel)
        XCTAssertTrue(try ModelProvidersDocument().addingProvider(untested, consentedAt: nil).provider.savedUntested)
    }
}

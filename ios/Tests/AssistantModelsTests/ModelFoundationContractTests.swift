import XCTest
@testable import AssistantModels

/// The fields and routing the 11/29 lanes code against: a settings file the current app wrote reads and
/// writes the same bytes, the new fields are written only when set and survive a round trip, a role
/// forgets its 思考強度 when its choice changes, and ModelProviderClient picks a client by the interface.
final class ModelFoundationContractTests: XCTestCase {
    private static let provider = UUID(uuidString: "7E57C0DE-0000-4000-8000-000000000001")!
    private static let account = UUID(uuidString: "7E57C0DE-0000-4000-8000-000000000002")!

    /// As the app at 429f71c4 writes it (sorted keys, empty fields left out).
    private static let currentFormat = #"{"legacySettings":"imported","providers":[{"baseURL":"https:\/\/openrouter.ai\/api\/v1","credentialAccount":"7E57C0DE-0000-4000-8000-000000000002","id":"7E57C0DE-0000-4000-8000-000000000001","kind":"openAICompatible","models":[{"contextTokens":128000,"id":"vendor\/model-a","tools":true,"vision":false},{"id":"vendor\/model-b"}],"name":"OpenRouter","savedUntested":true,"sessionHeader":"x-opencode-session","typedModels":["typed-a","typed-z"],"verifiedModels":["vendor\/model-a"],"visionOverrides":{"vendor\/model-b":true}}],"roles":{"light":{"model":"vendor\/model-b","providerID":"7E57C0DE-0000-4000-8000-000000000001","use":"model"},"main":{"model":"vendor\/model-a","providerID":"7E57C0DE-0000-4000-8000-000000000001"},"vision":{"use":"sameAsMain"}},"version":2}"#

    private static let newKeys = [#""contextSettings""#, #""signIn""#, #""reasoningEfforts""#, #""displayName""#,
                                  #""chat""#, #""reasoning""#, #""thinkingTypes""#]

    // MARK: Settings file

    func testAFileTheCurrentAppWroteReadsAndWritesTheSameBytes() throws {
        let document = try ModelProvidersDocument.decoded(from: Data(Self.currentFormat.utf8))
        XCTAssertEqual(String(decoding: try document.encoded(), as: UTF8.self), Self.currentFormat)
        let provider = try XCTUnwrap(document.provider(id: Self.provider))
        XCTAssertEqual(provider.kind, .openAICompatible)
        XCTAssertEqual(provider.contextSettings, [:])
        XCTAssertNil(provider.signIn)
        XCTAssertEqual(provider.models?.first, ListedModel(id: "vendor/model-a", contextTokens: 128000, vision: false, tools: true))
        XCTAssertEqual(document.roles.reasoningEfforts, [:])
        // A document built in code without the new fields writes none of their keys.
        let text = String(decoding: try ModelProvidersDocument(providers: [provider], roles: document.roles).encoded(), as: UTF8.self)
        for key in Self.newKeys { XCTAssertFalse(text.contains(key), key) }
    }

    func testTheNewFieldsRoundTripAndAreWrittenOnlyWhenSet() throws {
        let anthropic = UUID(), openRouter = UUID()
        let listed = ListedModel(id: "claude-x", contextTokens: 200_000, vision: true, tools: nil, displayName: "Claude X",
                                 chat: true, reasoning: true, reasoningEfforts: ["none", "low", "high", "max"],
                                 thinkingTypes: ["adaptive", "disabled"])
        var document = ModelProvidersDocument(providers: [
            ModelProvider(id: anthropic, name: "Anthropic", kind: .anthropic, baseURL: URL(string: "https://api.anthropic.com")!,
                          credentialAccount: UUID(), models: [listed],
                          contextSettings: ["claude-x": ModelContextSettings(windowTokens: 150_000, triggerTokens: 120_000),
                                            "claude-y": ModelContextSettings(triggerTokens: 90_000)]),
            ModelProvider(id: openRouter, name: "OpenRouter", baseURL: URL(string: "https://openrouter.ai/api/v1")!,
                          credentialAccount: UUID(), signIn: .openRouter),
        ], roles: ModelRoles(main: ModelRef(providerID: anthropic, model: "claude-x"),
                             light: .model(ModelRef(providerID: openRouter, model: "vendor/cheap")),
                             reasoningEfforts: [.main: "high", .light: "xhigh"]))
        let data = try document.encoded()
        let text = String(decoding: data, as: UTF8.self)
        for key in [#""kind":"anthropic""#, #""signIn":"openRouter""#, #""reasoningEfforts":{"light":"xhigh","main":"high"}"#,
                    #""contextSettings":{"claude-x":{"triggerTokens":120000,"windowTokens":150000},"claude-y":{"triggerTokens":90000}}"#,
                    #""displayName":"Claude X""#, #""thinkingTypes":["adaptive","disabled"]"#] {
            XCTAssertTrue(text.contains(key), key)
        }
        let read = try ModelProvidersDocument.decoded(from: data)
        XCTAssertEqual(read, document)
        XCTAssertEqual(try read.encoded(), data)
        XCTAssertEqual(read.provider(id: anthropic)?.models?.first, listed)
        XCTAssertEqual(read.provider(id: anthropic)?.kind.api, .anthropicMessages)
        // Every kind reads back.
        for kind in [ModelProviderKind.gemini, .openAIResponses] {
            document.providers[1] = ModelProvider(id: openRouter, name: "Other", kind: kind,
                                                  baseURL: URL(string: "https://example.invalid/v1")!, credentialAccount: UUID())
            XCTAssertEqual(try ModelProvidersDocument.decoded(from: try document.encoded()).providers[1].kind, kind)
        }
    }

    func testRolesAndLevelsThisBuildCannotReadAreLeftOut() throws {
        let json = #"{"light":{"use":"sameAsMain"},"reasoningEfforts":{"later":"low","main":"high","vision":"two words"},"vision":{"use":"off"}}"#
        let roles = try JSONDecoder().decode(ModelRoles.self, from: Data(json.utf8))
        XCTAssertEqual(roles.reasoningEfforts, [.main: "high"])
        var document = ModelProvidersDocument()
        document.roles.reasoningEfforts[.vision] = "two words"
        XCTAssertThrowsError(try document.encoded())
    }

    func testBadContextSettingsAreRefused() {
        for settings in [ModelContextSettings(windowTokens: 0), ModelContextSettings(triggerTokens: -1)] {
            let document = ModelProvidersDocument(providers: [
                ModelProvider(name: "P", baseURL: URL(string: "https://example.invalid/v1")!, credentialAccount: UUID(),
                              contextSettings: ["m": settings]),
            ])
            XCTAssertThrowsError(try document.encoded())
        }
        let unnamed = ModelProvidersDocument(providers: [
            ModelProvider(name: "P", baseURL: URL(string: "https://example.invalid/v1")!, credentialAccount: UUID(),
                          contextSettings: [" padded ": ModelContextSettings(windowTokens: 1000)]),
        ])
        XCTAssertThrowsError(try unnamed.encoded())
    }

    // MARK: 思考強度 by role

    func testARoleForgetsItsLevelWhenItsChoiceChanges() throws {
        let a = ModelRef(providerID: UUID(), model: "a"), b = ModelRef(providerID: UUID(), model: "b")
        var roles = ModelRoles(main: a, vision: .model(b), light: .sameAsMain,
                               reasoningEfforts: [.main: "high", .vision: "low"])
        XCTAssertEqual(roles.reasoningEffort(.main), "high")
        XCTAssertEqual(roles.reasoningEffort(.vision), "low")
        // 用主模型 follows the main model's level (Android RoleChoices.reasoningEffort).
        XCTAssertEqual(roles.reasoningEffort(.light), "high")
        roles.vision = .model(b)
        roles.main = a
        XCTAssertEqual(roles.reasoningEfforts, [.main: "high", .vision: "low"])
        roles.vision = .off
        XCTAssertNil(roles.reasoningEffort(.vision))
        XCTAssertEqual(roles.reasoningEfforts, [.main: "high"])
        roles.main = b
        XCTAssertNil(roles.reasoningEffort(.main))
        XCTAssertNil(roles.reasoningEffort(.light))
        XCTAssertEqual(roles.reasoningEfforts, [:])
        roles.reasoningEfforts[.main] = "low"
        roles.main = nil
        XCTAssertNil(roles.reasoningEffort(.light))
        XCTAssertEqual(roles.reasoningEfforts, [:])
        XCTAssertEqual(ModelRole(ModelSideRole.vision), .vision)
        XCTAssertEqual(ModelRole(ModelSideRole.light), .light)
    }

    func testDocumentChangesToARoleClearItsLevel() throws {
        let first = UUID(), second = UUID()
        var document = ModelProvidersDocument(providers: [
            ModelProvider(id: first, name: "A", baseURL: URL(string: "https://a.invalid/v1")!, credentialAccount: UUID()),
            ModelProvider(id: second, name: "B", baseURL: URL(string: "https://b.invalid/v1")!, credentialAccount: UUID()),
        ], roles: ModelRoles(main: ModelRef(providerID: first, model: "m"), vision: .model(ModelRef(providerID: second, model: "v")),
                             reasoningEfforts: [.main: "medium", .vision: "high"]),
           consent: ModelConsentRecord(providerID: first, origin: "https://a.invalid", consentedAt: Date()),
           roleConsents: [ModelConsentRecord(providerID: second, origin: "https://b.invalid", consentedAt: Date())])
        try document.chooseRole(.vision, .model(ModelRef(providerID: second, model: "v")), consentedAt: nil)
        XCTAssertEqual(document.roles.reasoningEffort(.vision), "high")
        _ = try document.removeProvider(id: second)
        XCTAssertEqual(document.roles.vision, .off)
        XCTAssertEqual(document.roles.reasoningEfforts, [.main: "medium"])
        let next = try document.choosingMain(ModelRef(providerID: first, model: "other"), typed: true, verified: false, consentedAt: nil)
        XCTAssertEqual(next.roles.reasoningEfforts, [:])
    }

    // MARK: Kinds, configurations and drafts

    func testKindsSpeakTheirInterfaceAndAccountsAlwaysSpeakResponses() {
        XCTAssertEqual(ModelProviderKind.openAICompatible.api, .chatCompletions)
        XCTAssertEqual(ModelProviderKind.anthropic.api, .anthropicMessages)
        XCTAssertEqual(ModelProviderKind.gemini.api, .geminiGenerateContent)
        XCTAssertEqual(ModelProviderKind.openAIResponses.api, .responses)
        XCTAssertEqual(ModelProviderKind.chatGPTAccount.api, .responses)
        XCTAssertEqual(ModelProviderKind.xaiAccount.api, .responses)
        for kind in [ModelProviderKind.anthropic, .gemini, .openAIResponses] { XCTAssertNil(kind.account) }
        let url = URL(string: "https://example.invalid/v1")!
        XCTAssertEqual(ModelConfiguration(baseURL: url, model: "m").api, .chatCompletions)
        let route = ModelAccountRoute(kind: .chatGPT, providerID: UUID())
        XCTAssertEqual(ModelConfiguration(baseURL: url, model: "m", account: route, api: .chatCompletions).api, .responses)
        let source = ModelUsageSource(providerID: "p", providerName: "Provider")
        let provider = UUID()
        let full = ModelConfiguration(baseURL: url, model: "m", api: .geminiGenerateContent, reasoningEffort: "low",
                                      thinkingTypes: ["adaptive"], providerID: provider, usageSource: source)
        let copy = full.withMaxOutputTokens(64)
        XCTAssertEqual(copy.maxOutputTokens, 64)
        XCTAssertEqual(copy.api, .geminiGenerateContent)
        XCTAssertEqual(copy.reasoningEffort, "low")
        XCTAssertEqual(copy.thinkingTypes, ["adaptive"])
        XCTAssertEqual(copy.providerID, provider)
        XCTAssertEqual(copy.usageSource, source)
    }

    func testPresetsFollowAndroidAndDraftsKeepTheirKind() throws {
        // Android settings/ProviderPresets.kt (woow.33), in its order; 自訂 is the form's own chip.
        let presets = ModelProviderPresets.all
        XCTAssertEqual(presets.map(\.name), ["OpenRouter", "Requesty", "OpenCode Go", "Anthropic", "Gemini", "OpenAI", "xAI",
                                             "Mistral", "Groq", "Ollama", "LM Studio"])
        XCTAssertEqual(presets.map(\.kind), [.openAICompatible, .openAICompatible, .openAICompatible, .anthropic, .gemini,
                                             .openAIResponses, .openAICompatible, .openAICompatible, .openAICompatible,
                                             .openAICompatible, .openAICompatible])
        XCTAssertEqual(presets.map(\.contextTokens), [64_000, 64_000, 64_000, 200_000, 128_000, 400_000, 256_000, 128_000, 128_000,
                                                      64_000, 64_000])
        XCTAssertEqual(presets.filter(\.seesImages).map(\.name), ["Anthropic", "Gemini", "OpenAI", "xAI", "Mistral"])
        XCTAssertEqual(presets.filter(\.selfHosted).map(\.baseURL.absoluteString), ["http://127.0.0.1:11434/v1", "http://127.0.0.1:1234/v1"])
        XCTAssertEqual(presets.map(\.familyTokens), [[], [], [], ["claude"], ["gemini"], ["gpt"], ["grok"], ["mistral"], [], [], []])
        XCTAssertEqual(ModelProviderKind.withAPIKey, [.openAICompatible, .anthropic, .gemini, .openAIResponses])
        XCTAssertEqual(ModelProviderPresets.preset(forHost: URL(string: "https://API.anthropic.com/v1/messages")!)?.name, "Anthropic")
        // Android forHost: a service on the user's own machine is never suggested.
        XCTAssertNil(ModelProviderPresets.preset(forHost: URL(string: "http://127.0.0.1:8080/v1")!))
        XCTAssertEqual(ModelProviderPresets.preset(at: URL(string: "http://127.0.0.1:11434/v1/")!)?.name, "Ollama")
        // The OpenAI-compatible addresses of Anthropic and Gemini keep their names without being presets.
        XCTAssertNil(ModelProviderPresets.preset(at: URL(string: "https://api.anthropic.com/v1")!))
        XCTAssertEqual(ModelProviderPresets.displayName(for: URL(string: "https://api.anthropic.com/v1")!), "Anthropic")
        XCTAssertEqual(ModelProviderPresets.displayName(for: URL(string: "https://generativelanguage.googleapis.com/v1beta/openai")!), "Gemini")
        let url = URL(string: "https://api.anthropic.com")!
        let draft = ModelProviderDraft(name: "Anthropic", baseURL: url, sessionHeader: nil, keyRequired: true, hasNewKey: true,
                                       model: nil, tested: false, kind: .anthropic)
        let added = try ModelProvidersDocument().addingProvider(draft, consentedAt: nil)
        XCTAssertEqual(added.provider.kind, .anthropic)
        // Another kind at the same address and name is another provider; the same kind is the same one.
        let again = try added.document.addingProvider(draft, consentedAt: nil)
        XCTAssertTrue(again.updatedExisting)
        let compat = ModelProviderDraft(name: "Anthropic", baseURL: url, sessionHeader: nil, keyRequired: true, hasNewKey: true,
                                        model: nil, tested: false)
        let other = try added.document.addingProvider(compat, consentedAt: nil)
        XCTAssertFalse(other.updatedExisting)
        XCTAssertEqual(other.document.providers.map(\.kind), [.anthropic, .openAICompatible])
        // A signed-in key is not the typed one at the same address.
        var signedIn = other.document
        signedIn.providers[1].signIn = .openRouter
        XCTAssertNil(signedIn.sameProvider(name: "Anthropic", baseURL: url))
        XCTAssertEqual(signedIn.sameProvider(name: "Anthropic", baseURL: url, signIn: .openRouter)?.id, signedIn.providers[1].id)
    }

    // MARK: Routing and usage

    func testTheProviderClientRoutesByTheInterface() async throws {
        let completions = AccountProtocolFixture.register([.json(200, #"{"choices":[{"message":{"role":"assistant","content":"compat"},"finish_reason":"stop"}]}"#)])
        let responses = AccountProtocolFixture.register([.events([
            "data: " + #"{"type":"response.output_text.delta","delta":"account"}"# + "\n\n",
            "data: " + #"{"type":"response.completed","response":{"status":"completed"}}"# + "\n\n",
        ])])
        let session = AccountProtocolFixture.session()
        let client = ModelProviderClient(http: HTTPChatModelClient(session: session),
                                         responses: ResponsesModelClient(session: session, accounts: FakeAccountTokens()),
                                         anthropic: AnthropicModelClient(session: session), gemini: GeminiModelClient(session: session))
        let hi = [ModelMessage(role: "user", content: "Hi")]
        let compat = try await client.complete(messages: hi, configuration: ModelConfiguration(
            baseURL: completions.base.appendingPathComponent("v1"), model: "m"), apiKey: "fixture-key-not-real")
        XCTAssertEqual(compat, "compat")
        XCTAssertEqual(completions.requests.first?.url.path, "/v1/chat/completions")
        let account = try await client.complete(messages: hi, configuration: ModelConfiguration(
            baseURL: responses.base.appendingPathComponent("v1"), model: "m",
            account: ModelAccountRoute(kind: .chatGPT, providerID: UUID())), apiKey: "")
        XCTAssertEqual(account, "account")
        XCTAssertEqual(responses.requests.first?.url.path, "/v1/responses")
        // The API-key interfaces reach their own endpoints (the clients lane, ModelProviderRoutingTests), and a
        // refused request still finishes the stream's producer.
        for (api, path) in [(ModelAPI.anthropicMessages, "/v1/messages"), (.geminiGenerateContent, "/v1beta/models/m:streamGenerateContent"),
                            (.responses, "/v1/responses")] {
            let refusing = AccountProtocolFixture.register([])
            let configuration = ModelConfiguration(baseURL: refusing.base, model: "m", api: api)
            do {
                _ = try await client.complete(messages: hi, configuration: configuration, apiKey: "fixture-key-not-real")
                XCTFail("\(api): the fake server refuses")
            } catch {
                XCTAssertEqual(error as? HTTPChatModelError, .httpStatus(599), "\(api)")
            }
            let finished = expectation(description: "producer finished")
            let stream = client.stream(messages: hi, configuration: configuration, apiKey: "fixture-key-not-real",
                                       onDispatch: {}, onProducerFinished: { finished.fulfill() })
            do {
                for try await _ in stream { XCTFail("no text") }
                XCTFail("\(api): the fake server refuses")
            } catch {
                XCTAssertEqual(error as? HTTPChatModelError, .httpStatus(599), "\(api)")
            }
            await fulfillment(of: [finished], timeout: 5)
            XCTAssertEqual(refusing.requests.map(\.url.path), [path, path], "\(api)")
        }
    }

    func testListingFollowsTheKind() async throws {
        for kind in [ModelProviderKind.openAICompatible, .openAIResponses, .anthropic, .gemini] { XCTAssertTrue(ModelListing.canList(kind)) }
        for kind in [ModelProviderKind.chatGPTAccount, .xaiAccount] { XCTAssertFalse(ModelListing.canList(kind)) }
        let server = AccountProtocolFixture.register([.json(200, #"{"data":[{"id":"gpt-x"},{"id":"gpt-y"}]}"#)])
        let models = try await ModelListing.fetch(kind: .openAIResponses, base: server.base.appendingPathComponent("v1"),
                                                  key: "fixture-key-not-real", http: AccountProtocolFixture.http())
        XCTAssertEqual(models.map(\.id), ["gpt-x", "gpt-y"])
        XCTAssertEqual(server.requests.first?.url.path, "/v1/models")
        XCTAssertEqual(server.requests.first?.header("Authorization"), "Bearer fixture-key-not-real")
        let anthropic = AccountProtocolFixture.register([.json(200, #"{"data":[{"id":"claude-fixture"}],"has_more":false}"#)])
        let anthropicModels = try await ModelListing.fetch(kind: .anthropic, base: anthropic.base, key: "fixture-key-not-real",
                                                            http: AccountProtocolFixture.http())
        XCTAssertEqual(anthropicModels.map(\.id), ["claude-fixture"])
        XCTAssertEqual(anthropic.requests.first?.header("x-api-key"), "fixture-key-not-real")
        let gemini = AccountProtocolFixture.register([.json(200, #"{"models":[{"name":"models/gemini-fixture"}]}"#)])
        let geminiModels = try await ModelListing.fetch(kind: .gemini, base: gemini.base, key: "fixture-key-not-real",
                                                         http: AccountProtocolFixture.http())
        XCTAssertEqual(geminiModels.map(\.id), ["gemini-fixture"])
        XCTAssertEqual(gemini.requests.first?.header("x-goog-api-key"), "fixture-key-not-real")
        let unused = AccountProtocolFixture.register([])
        do {
            _ = try await ModelListing.fetch(kind: .chatGPTAccount, base: unused.base, key: "fixture-key-not-real",
                                             http: AccountProtocolFixture.http())
            XCTFail("Account providers use the account listing flow")
        } catch {
            XCTAssertEqual(error as? AccountModelList.Failure, .notSupported)
        }
        XCTAssertEqual(unused.requests.count, 0)
    }

    func testUsageEventsCarryTheConfigurationsSource() async throws {
        let server = AccountProtocolFixture.register([.json(200, #"{"choices":[{"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}],"usage":{"prompt_tokens":3,"completion_tokens":1}}"#)])
        let sink = RecordingUsageSink()
        let client = HTTPChatModelClient(session: AccountProtocolFixture.session(), usageSink: sink)
        let source = ModelUsageSource(providerID: UUID().uuidString, providerName: "OpenRouter")
        _ = try await client.complete(messages: [ModelMessage(role: "user", content: "Hi")],
                                      configuration: ModelConfiguration(baseURL: server.base.appendingPathComponent("v1"), model: "m",
                                                                        usageSource: source),
                                      apiKey: "fixture-key-not-real")
        XCTAssertEqual(sink.events.map(\.source), [source])
        XCTAssertEqual(sink.events.first?.usage?.inputTokens, 3)
    }
}

private final class RecordingUsageSink: ModelUsageSink, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [ModelUsageEvent] = []
    var events: [ModelUsageEvent] { lock.lock(); defer { lock.unlock() }; return recorded }
    func record(_ event: ModelUsageEvent) { lock.lock(); recorded.append(event); lock.unlock() }
}

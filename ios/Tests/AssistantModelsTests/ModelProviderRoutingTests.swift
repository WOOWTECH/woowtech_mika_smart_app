import XCTest
@testable import AssistantModels

/// The App's client with every interface (b5), each against its own local fake.
final class ModelProviderRoutingTests: XCTestCase {
    private final class Sink: ModelUsageSink, @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [ModelUsageEvent] = []
        var events: [ModelUsageEvent] { lock.lock(); defer { lock.unlock() }; return seen }
        func record(_ event: ModelUsageEvent) { lock.lock(); seen.append(event); lock.unlock() }
    }

    private let hi = [ModelMessage(role: "user", content: "Hi")]
    private static let messages = [
        "data: " + #"{"type":"message_start","message":{"usage":{"input_tokens":4,"output_tokens":1}}}"# + "\n\n",
        "data: " + #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Claude"}}"# + "\n\n",
        "data: " + #"{"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":2}}"# + "\n\n",
        "data: " + #"{"type":"message_stop"}"# + "\n\n",
    ]
    private static let generate = [
        "data: " + #"{"candidates":[{"content":{"parts":[{"text":"Gemini"}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":5,"candidatesTokenCount":1}}"# + "\n\n",
    ]
    private static let responses = [
        "data: " + #"{"type":"response.output_text.delta","delta":"OpenAI"}"# + "\n\n",
        "data: " + #"{"type":"response.completed","response":{"status":"completed","usage":{"input_tokens":6,"output_tokens":1}}}"# + "\n\n",
    ]

    private func makeClient(_ session: URLSession, accounts: (any ModelAccountTokenProviding)? = nil, sink: Sink? = nil) -> ModelProviderClient {
        ModelProviderClient(http: HTTPChatModelClient(session: session, usageSink: sink),
                            responses: ResponsesModelClient(session: session, accounts: accounts, usageSink: sink),
                            anthropic: AnthropicModelClient(session: session, usageSink: sink),
                            gemini: GeminiModelClient(session: session, usageSink: sink))
    }

    func testEachInterfaceReachesItsOwnEndpointWithTheKey() async throws {
        let anthropic = AccountProtocolFixture.register([.events(Self.messages)])
        let gemini = AccountProtocolFixture.register([.events(Self.generate)])
        let openAI = AccountProtocolFixture.register([.events(Self.responses)])
        let sink = Sink()
        let source = ModelUsageSource(providerID: UUID().uuidString, providerName: "Anthropic")
        let client = makeClient(AccountProtocolFixture.session(), sink: sink)
        let claude = try await client.complete(messages: hi, configuration: ModelConfiguration(
            baseURL: anthropic.base, model: "claude-m", api: .anthropicMessages, usageSource: source), apiKey: "fixture-key-not-real")
        XCTAssertEqual(claude, "Claude")
        XCTAssertEqual(anthropic.requests.first?.url.path, "/v1/messages")
        XCTAssertEqual(anthropic.requests.first?.header("x-api-key"), "fixture-key-not-real")
        XCTAssertEqual(sink.events.last?.source, source, "the usage ledger files it under its provider")
        XCTAssertEqual(sink.events.last?.usage?.outputTokens, 2)
        var text = ""
        for try await delta in client.stream(messages: hi, configuration: ModelConfiguration(
            baseURL: gemini.base, model: "gemini-m", api: .geminiGenerateContent), apiKey: "fixture-key-not-real") { text += delta }
        XCTAssertEqual(text, "Gemini")
        XCTAssertEqual(gemini.requests.first?.url.path, "/v1beta/models/gemini-m:streamGenerateContent")
        XCTAssertEqual(gemini.requests.first?.header("x-goog-api-key"), "fixture-key-not-real")
        let gpt = try await client.complete(messages: hi, configuration: ModelConfiguration(
            baseURL: openAI.base.appendingPathComponent("v1"), model: "gpt-m", api: .responses), apiKey: "fixture-key-not-real")
        XCTAssertEqual(gpt, "OpenAI", "the OpenAI preset needs no account client")
        XCTAssertEqual(openAI.requests.first?.url.path, "/v1/responses")
        XCTAssertEqual(openAI.requests.first?.header("Authorization"), "Bearer fixture-key-not-real")
    }

    func testAnAccountAlwaysSpeaksResponsesWithItsToken() async throws {
        let server = AccountProtocolFixture.register([.events(Self.responses)])
        let tokens = FakeAccountTokens()
        let client = makeClient(AccountProtocolFixture.session(), accounts: tokens)
        let text = try await client.complete(messages: hi, configuration: ModelConfiguration(
            baseURL: server.base.appendingPathComponent("v1"), model: "gpt-m",
            account: ModelAccountRoute(kind: .chatGPT, providerID: UUID()), api: .anthropicMessages), apiKey: "fixture-key-not-real")
        XCTAssertEqual(text, "OpenAI")
        XCTAssertEqual(server.requests.first?.url.path, "/v1/responses")
        XCTAssertEqual(server.requests.first?.header("Authorization"), "Bearer token-1", "the account's token, never the key")
        XCTAssertNil(server.requests.first?.header("x-api-key"))

        let unsigned = AccountProtocolFixture.register([.events(Self.responses)])
        do {
            _ = try await makeClient(AccountProtocolFixture.session()).complete(messages: hi, configuration: ModelConfiguration(
                baseURL: unsigned.base.appendingPathComponent("v1"), model: "gpt-m",
                account: ModelAccountRoute(kind: .xai, providerID: UUID())), apiKey: "fixture-key-not-real")
            XCTFail("an account's call needs the account client")
        } catch {
            XCTAssertEqual(error as? HTTPChatModelError, .invalidConfiguration)
        }
        XCTAssertTrue(unsigned.requests.isEmpty, "the key is never sent in an account's place")
    }

    func testTheRolesThinkingReachesTheRequest() async throws {
        let anthropic = AccountProtocolFixture.register([.events(Self.messages), .events(Self.messages)])
        let gemini = AccountProtocolFixture.register([.events(Self.generate)])
        let client = makeClient(AccountProtocolFixture.session())
        _ = try await client.complete(messages: hi, configuration: ModelConfiguration(
            baseURL: anthropic.base, model: "claude-m", api: .anthropicMessages, reasoningEffort: "high",
            thinkingTypes: ["adaptive", "disabled"]), apiKey: "k")
        let adaptive = try XCTUnwrap(anthropic.requests.first?.json)
        XCTAssertEqual(adaptive["thinking"] as? [String: String], ["type": "adaptive", "display": "summarized"])
        XCTAssertEqual(adaptive["output_config"] as? [String: String], ["effort": "high"])
        _ = try await client.complete(messages: hi, configuration: ModelConfiguration(
            baseURL: anthropic.base, model: "claude-m", api: .anthropicMessages, reasoningEffort: "none",
            thinkingTypes: ["adaptive"]), apiKey: "k")
        XCTAssertNil(anthropic.requests.last?.json["thinking"], "a model that can't turn thinking off gets nothing")
        _ = try await client.complete(messages: hi, configuration: ModelConfiguration(
            baseURL: gemini.base, model: "gemini-m", maxOutputTokens: 512, api: .geminiGenerateContent, reasoningEffort: "low"), apiKey: "k")
        let generation = try XCTUnwrap(gemini.requests.first?.json["generationConfig"] as? [String: Any])
        XCTAssertEqual(generation["maxOutputTokens"] as? Int, 512)
        XCTAssertEqual((generation["thinkingConfig"] as? [String: Any])?["thinkingLevel"] as? String, "LOW")
    }

    func testListsFollowTheInterfaceAndKeepWhatTheySaid() async throws {
        let anthropic = AccountProtocolFixture.register([.json(200, #"{"data":[{"id":"claude-m","display_name":"Claude M","capabilities":{"thinking":{"supported":true,"types":{"adaptive":{"supported":true}}},"effort":{"supported":true,"high":{"supported":true}}}}],"has_more":false}"#)])
        let listed = try await ModelCatalog.fetch(api: .anthropicMessages, base: anthropic.base, apiKey: "k", http: AccountProtocolFixture.http())
        XCTAssertEqual(listed, [ListedModel(id: "claude-m", displayName: "Claude M", reasoning: true, reasoningEfforts: ["high"],
                                            thinkingTypes: ["adaptive"])])
        let gemini = AccountProtocolFixture.register([.json(200, #"{"models":[{"name":"models/gemini-m","inputTokenLimit":1000}]}"#)])
        let generate = try await ModelCatalog.fetch(api: .geminiGenerateContent, base: gemini.base, apiKey: "k", http: AccountProtocolFixture.http())
        XCTAssertEqual(generate, [ListedModel(id: "gemini-m", contextTokens: 1000)], "no name is no displayName")
        XCTAssertEqual(gemini.requests.first?.url.path, "/v1beta/models")
        let openAI = AccountProtocolFixture.register([.json(200, #"{"data":[{"id":"gpt-m"},{"id":"embed-m","type":"embedding"}]}"#)])
        let responses = try await ModelCatalog.fetch(api: .responses, base: openAI.base.appendingPathComponent("v1"), apiKey: "k",
                                                     http: AccountProtocolFixture.http())
        XCTAssertEqual(responses, [ListedModel(id: "gpt-m"), ListedModel(id: "embed-m", chat: false)])
        XCTAssertEqual(openAI.requests.first?.header("Authorization"), "Bearer k")
        let compatible = AccountProtocolFixture.register([.json(200, #"{"data":[{"id":"m"}]}"#)])
        let chat = try await ModelCatalog.fetch(api: .chatCompletions, base: compatible.base, apiKey: "k", http: AccountProtocolFixture.http())
        XCTAssertEqual(chat.map(\.id), ["m"], "chat/completions keeps AccountModelList")
    }
}

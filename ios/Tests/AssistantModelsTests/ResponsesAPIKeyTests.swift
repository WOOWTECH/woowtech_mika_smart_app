import XCTest
@testable import AssistantModels

/// An OpenAI Responses provider with an API key (Play Kind.OpenAiResponses), against local fakes only.
final class ResponsesAPIKeyTests: XCTestCase {
    private static func event(_ json: String) -> String { "data: " + json + "\n\n" }
    private static let hello = [event(#"{"type":"response.output_text.delta","delta":"Hel"}"#),
                                event(#"{"type":"response.output_text.delta","delta":"lo"}"#),
                                event(#"{"type":"response.completed","response":{"status":"completed","usage":{"input_tokens":8,"input_tokens_details":{"cached_tokens":3},"output_tokens":2}}}"#)]

    private func configuration(_ base: URL, requiresKey: Bool = true) -> ModelConfiguration {
        ModelConfiguration(baseURL: base.appendingPathComponent("v1"), model: " gpt-fixture ", maxOutputTokens: 32, requiresKey: requiresKey)
    }

    private func collect(_ stream: AsyncThrowingStream<String, Error>) async -> (text: String, error: Error?) {
        var text = ""
        do {
            for try await delta in stream { text += delta }
            return (text, nil)
        } catch {
            return (text, error)
        }
    }

    func testTheKeyIsTheBearerTokenWithChatCompletionsAddressRules() throws {
        let key = try ResponsesRequest.urlRequest(configuration: configuration(URL(string: "https://fixture.invalid")!),
                                                  token: " fixture-key-not-real ", body: Data("{}".utf8))
        XCTAssertEqual(key.url?.absoluteString, "https://fixture.invalid/v1/responses")
        XCTAssertEqual(key.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-key-not-real")
        let local = try ResponsesRequest.urlRequest(configuration: configuration(URL(string: "http://localhost:1234")!, requiresKey: false),
                                                    token: "", body: Data())
        XCTAssertEqual(local.url?.absoluteString, "http://localhost:1234/v1/responses", "plain HTTP to this device")
        XCTAssertNil(local.value(forHTTPHeaderField: "Authorization"), "a custom service saved without a key sends none")
        for (base, token, requiresKey) in [("http://fixture.invalid", "k", true), ("https://fixture.invalid", "", true),
                                           ("https://fixture.invalid", "two words", true), ("https://fixture.invalid?x=1", "k", true)] {
            XCTAssertThrowsError(try ResponsesRequest.urlRequest(configuration: configuration(URL(string: base)!, requiresKey: requiresKey),
                                                                 token: token, body: Data()), base + " " + token)
        }
        let account = ModelConfiguration(baseURL: URL(string: "http://localhost:1234/v1")!, model: "m",
                                         account: ModelAccountRoute(kind: .chatGPT, providerID: UUID()))
        XCTAssertThrowsError(try ResponsesRequest.urlRequest(configuration: account, token: "t", body: Data()), "an account's token only over HTTPS")
        let keylessAccount = ModelConfiguration(baseURL: URL(string: "https://fixture.invalid/v1")!, model: "m", requiresKey: false,
                                                account: ModelAccountRoute(kind: .xai, providerID: UUID()))
        XCTAssertThrowsError(try ResponsesRequest.urlRequest(configuration: keylessAccount, token: "", body: Data()), "an account always has a token")
    }

    func testStreamsWithTheKeyAndMetersTheUsage() async throws {
        let server = AccountProtocolFixture.register([.events(Self.hello)])
        let client = ResponsesModelClient(session: AccountProtocolFixture.session(), accounts: nil)
        let tally = ModelUsageTally()
        let result = await ModelUsageScope.$tally.withValue(tally) {
            await collect(client.stream(messages: [ModelMessage(role: "system", content: "Be brief."), ModelMessage(role: "user", content: "Hi")],
                                        configuration: configuration(server.base), apiKey: "fixture-key-not-real"))
        }
        XCTAssertNil(result.error)
        XCTAssertEqual(result.text, "Hello")
        XCTAssertEqual(tally.seal(), ModelUsageTally.Snapshot(replies: 1, unreported: 0, input: 8, output: 2, cached: 3))
        let sent = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(sent.url.path, "/v1/responses")
        XCTAssertEqual(sent.header("Authorization"), "Bearer fixture-key-not-real")
        XCTAssertEqual(sent.json["model"] as? String, "gpt-fixture")
        XCTAssertEqual(sent.json["instructions"] as? String, "Be brief.")
        XCTAssertNil(sent.json["max_output_tokens"])
    }

    func testARefusedKeyIsNeverTriedAgain() async throws {
        let tokens = FakeAccountTokens()
        let server = AccountProtocolFixture.register([.json(401, #"{"error":{"code":"invalid_api_key"}}"#), .events(Self.hello)])
        let client = ResponsesModelClient(session: AccountProtocolFixture.session(), accounts: tokens)
        do {
            _ = try await client.complete(messages: [ModelMessage(role: "user", content: "Hi")], configuration: configuration(server.base),
                                          apiKey: "fixture-key-not-real")
            XCTFail("a refused key fails")
        } catch {
            XCTAssertEqual(error as? HTTPChatModelError, .httpStatus(401), "the key's, not a sign-in's")
        }
        XCTAssertEqual(server.requests.count, 1, "no second try")
        XCTAssertEqual(tokens.rejections, [], "an API key never asks the account tokens")
    }

    func testFailuresReadAsChatCompletionsDo() async throws {
        func failure(_ status: Int, _ body: String) async -> Error? {
            let server = AccountProtocolFixture.register([.json(status, body)])
            let client = ResponsesModelClient(session: AccountProtocolFixture.session(), accounts: nil)
            return await collect(client.stream(messages: [ModelMessage(role: "user", content: "Hi")],
                                               configuration: configuration(server.base), apiKey: "k")).error
        }
        let forbidden = await failure(403, #"{"error":{"message":"no access"}}"#)
        XCTAssertEqual(forbidden as? HTTPChatModelError, .httpStatus(403), "not a plan that can't be used")
        let limited = await failure(429, #"{"error":{"code":"rate_limit_exceeded"}}"#)
        XCTAssertEqual(limited as? HTTPChatModelError, .httpStatus(429), "a rate limit, not the ChatGPT plan's limit")
        let quota = await failure(429, #"{"error":{"code":"insufficient_quota","type":"insufficient_quota"}}"#)
        XCTAssertEqual(quota as? HTTPChatModelError, .httpStatus(402))
        let long = await failure(400, #"{"error":{"message":"Your input exceeds the context window of this model.","code":null}}"#)
        XCTAssertEqual(long as? ModelAccountError, .contextTooLong)
        let missing = await failure(404, #"{"error":{"code":"model_not_found"}}"#)
        XCTAssertEqual(missing as? HTTPChatModelError, .httpStatus(404))
        let other = await failure(400, #"{"error":{"message":"bad"}}"#)
        XCTAssertEqual(other as? HTTPChatModelError, .httpStatus(400))
    }

    func testAnAccountCallNeedsTheAccountClient() async {
        let server = AccountProtocolFixture.register([.events(Self.hello)])
        let client = ResponsesModelClient(session: AccountProtocolFixture.session(), accounts: nil)
        let account = ModelConfiguration(baseURL: server.base.appendingPathComponent("v1"), model: "m",
                                         account: ModelAccountRoute(kind: .chatGPT, providerID: UUID()))
        let result = await collect(client.stream(messages: [ModelMessage(role: "user", content: "Hi")], configuration: account, apiKey: "key"))
        XCTAssertEqual(result.error as? HTTPChatModelError, .invalidConfiguration)
        XCTAssertTrue(server.requests.isEmpty, "the key is never sent in an account's place")
    }
}

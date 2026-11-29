import XCTest
@testable import AssistantModels

/// Model lists of the Anthropic, Gemini and OpenAI Responses providers, against local fakes only.
final class ModelCatalogTests: XCTestCase {
    private func query(_ seen: AccountProtocolFixture.Seen) -> [String: String] {
        var items: [String: String] = [:]
        for item in URLComponents(url: seen.url, resolvingAgainstBaseURL: false)?.queryItems ?? [] { items[item.name] = item.value }
        return items
    }

    // MARK: Anthropic

    private static let sonnet = #"{"type":"model","id":"claude-fixture-5","display_name":"Claude Fixture 5","max_input_tokens":200000,"capabilities":{"image_input":{"supported":true},"thinking":{"supported":true,"types":{"adaptive":{"supported":true},"enabled":{"supported":true},"disabled":{"supported":true}}},"effort":{"supported":true,"max":{"supported":true},"high":{"supported":true},"low":{"supported":true},"medium":{"supported":false},"turbo":{"supported":true}}}}"#

    func testAnthropicPagesByTheLastIDAndReadsTheCapabilities() async throws {
        let server = AccountProtocolFixture.register([
            .json(200, #"{"data":[\#(Self.sonnet),{"type":"model","id":"claude-old","display_name":"Claude Old","created_at":"2024-01-01T00:00:00Z"}],"has_more":true,"first_id":"claude-fixture-5","last_id":"claude-old"}"#),
            .json(200, #"{"data":[{"type":"model","id":"claude-budget","capabilities":{"thinking":{"supported":true,"types":{"enabled":{"supported":true}}},"effort":{"supported":true,"high":{"supported":true}}}},{"id":"claude-old"}],"has_more":false,"last_id":"claude-budget"}"#),
        ])
        let entries = try await ModelCatalog.anthropicEntries(base: server.base.appendingPathComponent("/"), apiKey: "fixture-key-not-real",
                                                              headers: ["x-opencode-session": "s-1"], http: AccountProtocolFixture.http())
        XCTAssertEqual(server.requests.count, 2)
        XCTAssertEqual(server.requests.map(\.url.path), ["/v1/models", "/v1/models"])
        XCTAssertEqual(query(server.requests[0]), ["limit": "1000"])
        XCTAssertEqual(query(server.requests[1]), ["limit": "1000", "after_id": "claude-old"])
        XCTAssertEqual(server.requests[0].header("x-api-key"), "fixture-key-not-real")
        XCTAssertEqual(server.requests[0].header("anthropic-version"), "2023-06-01")
        XCTAssertEqual(server.requests[0].header("x-opencode-session"), "s-1")
        XCTAssertNil(server.requests[0].header("Authorization"))
        let first = try XCTUnwrap(entries.first)
        XCTAssertEqual(first.id, "claude-fixture-5")
        XCTAssertEqual(first.displayName, "Claude Fixture 5")
        XCTAssertEqual(first.contextTokens, 200_000)
        XCTAssertEqual(first.vision, true)
        XCTAssertEqual(first.reasoning, true)
        XCTAssertNil(first.tools, "the list says nothing about tools")
        XCTAssertEqual(first.thinkingTypes, ["adaptive", "disabled", "enabled"])
        XCTAssertEqual(first.reasoningEfforts, ["none", "low", "high", "max", "turbo"],
                       "light to deep after none, unknown levels last, unsupported ones left out")
        let old = entries[1]
        XCTAssertNil(old.reasoningEfforts, "no thinking types: the levels are unknown")
        XCTAssertNil(old.vision)
        XCTAssertEqual(entries[2].reasoningEfforts, [], "a model that thinks only on a budget has no levels")
        let listed = ModelCatalog.listed(entries)
        XCTAssertEqual(listed.map(\.id), ["claude-fixture-5", "claude-old", "claude-budget"], "each model once, in the server's order")
    }

    func testAnthropicStopsAfterTenPages() async throws {
        let server = AccountProtocolFixture.register { _ in
            .json(200, #"{"data":[{"id":"m-\#(UUID().uuidString)"}],"has_more":true,"last_id":"next"}"#)
        }
        let entries = try await ModelCatalog.anthropicEntries(base: server.base, apiKey: "k", headers: [:], http: AccountProtocolFixture.http())
        XCTAssertEqual(server.requests.count, 10, "a server that never stops paging")
        XCTAssertEqual(entries.count, 10)
    }

    // MARK: Gemini

    func testGeminiPagesByTokenAndKeepsGenerateContentModels() async throws {
        let server = AccountProtocolFixture.register([
            .json(200, #"{"models":[{"name":"models/gemini-fixture-pro","displayName":"Gemini Fixture Pro","inputTokenLimit":1048576,"outputTokenLimit":65536,"supportedGenerationMethods":["generateContent","countTokens"],"thinking":true},{"name":"models/text-embedding-fixture","supportedGenerationMethods":["embedContent"]}],"nextPageToken":"a+b/c="}"#),
            .json(200, #"{"models":[{"name":"models/gemini-fixture-lite","displayName":"Lite"},{"name":"models/"}]}"#),
        ])
        let entries = try await ModelCatalog.geminiEntries(base: server.base, apiKey: "fixture-key-not-real", headers: [:],
                                                           http: AccountProtocolFixture.http())
        XCTAssertEqual(server.requests.map(\.url.path), ["/v1beta/models", "/v1beta/models"])
        XCTAssertEqual(query(server.requests[0]), ["pageSize": "1000"])
        XCTAssertEqual(query(server.requests[1]), ["pageSize": "1000", "pageToken": "a+b/c="])
        XCTAssertTrue(server.requests[1].url.absoluteString.contains("pageToken=a%2Bb%2Fc%3D"), "a + in the token is not a space")
        XCTAssertEqual(server.requests[0].header("x-goog-api-key"), "fixture-key-not-real")
        XCTAssertEqual(entries.map(\.id), ["gemini-fixture-pro", "gemini-fixture-lite"],
                       "models/ is not part of the name; models that can't generateContent are left out")
        XCTAssertEqual(entries[0].displayName, "Gemini Fixture Pro")
        XCTAssertEqual(entries[0].contextTokens, 1_048_576)
        XCTAssertEqual(entries[0].reasoning, true)
        XCTAssertNil(entries[0].vision)
        XCTAssertNil(entries[0].reasoningEfforts, "Gemini lists no levels")

        let empty = AccountProtocolFixture.register([.json(200, "{}")])
        let none = try await ModelCatalog.gemini(base: empty.base, apiKey: "k", http: AccountProtocolFixture.http())
        XCTAssertEqual(none, [], "a page without models lists none")
    }

    // MARK: OpenAI

    func testOpenAIReadsAnyCompatibleListWithTheKey() async throws {
        let server = AccountProtocolFixture.register([.json(200, #"""
        {"object":"list","data":[
          {"id":"gpt-fixture","object":"model","owned_by":"openai"},
          {"id":"text-embedding-fixture","type":"embedding"},
          {"id":"fixture-image","architecture":{"modality":"text->image"}},
          {"id":"fixture-vision","name":"Fixture Vision","architecture":{"input_modalities":["text","image"],"output_modalities":["text"]},"supported_parameters":["tools","reasoning"],"context_length":128000},
          {"id":"fixture-levels","supported_reasoning_levels":[{"effort":"low"},"high","high"],"limit":{"context":64000},"capabilities":{"vision":false}},
          {"slug":"plan-model","display_name":"Plan Model","visibility":"list"},
          {"slug":"hidden-model","visibility":"hide"},
          {"id":"gpt-fixture"}
        ]}
        """#)])
        let entries = try await ModelCatalog.openAIEntries(base: server.base.appendingPathComponent("v1"), apiKey: "fixture-key-not-real",
                                                           headers: [:], http: AccountProtocolFixture.http())
        XCTAssertEqual(server.requests.first?.url.path, "/v1/models")
        XCTAssertEqual(server.requests.first?.header("Authorization"), "Bearer fixture-key-not-real")
        let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        XCTAssertNil(byID["gpt-fixture"]?.chat, "a plain list says nothing")
        XCTAssertEqual(byID["text-embedding-fixture"]?.chat, false)
        XCTAssertEqual(byID["fixture-image"]?.chat, false, "outputs without text")
        XCTAssertEqual(byID["fixture-image"]?.vision, false)
        let vision = try XCTUnwrap(byID["fixture-vision"])
        XCTAssertEqual(vision.displayName, "Fixture Vision")
        XCTAssertEqual(vision.vision, true)
        XCTAssertEqual(vision.tools, true)
        XCTAssertEqual(vision.reasoning, true)
        XCTAssertEqual(vision.contextTokens, 128_000)
        XCTAssertNil(vision.chat)
        let levels = try XCTUnwrap(byID["fixture-levels"])
        XCTAssertEqual(levels.reasoningEfforts, ["low", "high"])
        XCTAssertEqual(levels.reasoning, true)
        XCTAssertEqual(levels.contextTokens, 64_000)
        XCTAssertEqual(levels.vision, false)
        XCTAssertEqual(byID["plan-model"]?.displayName, "Plan Model")
        XCTAssertNil(byID["hidden-model"])
        XCTAssertEqual(ModelCatalog.listed(entries).filter { $0.id == "gpt-fixture" }.count, 1, "each model once")

        let keyless = AccountProtocolFixture.register([.json(200, #"{"data":[]}"#)])
        _ = try await ModelCatalog.openAI(base: keyless.base, apiKey: "", http: AccountProtocolFixture.http())
        XCTAssertNil(keyless.requests.first?.header("Authorization"), "a custom service saved without a key")
    }

    // MARK: Failures

    func testFailuresReadAsTheOtherModelLists() async {
        func failure(_ reply: AccountProtocolFixture.Reply, gemini: Bool = false) async -> AccountModelList.Failure? {
            let server = AccountProtocolFixture.register([reply])
            do {
                if gemini { _ = try await ModelCatalog.gemini(base: server.base, apiKey: "k", http: AccountProtocolFixture.http()) }
                else { _ = try await ModelCatalog.anthropic(base: server.base, apiKey: "k", http: AccountProtocolFixture.http()) }
                return nil
            } catch {
                return error as? AccountModelList.Failure
            }
        }
        let invalid = await failure(.json(401, #"{"type":"error","error":{"type":"authentication_error"}}"#))
        XCTAssertEqual(invalid, .auth)
        let googleKey = await failure(.json(400, #"{"error":{"code":400,"message":"API key not valid.","details":[{"reason":"API_KEY_INVALID"}]}}"#), gemini: true)
        XCTAssertEqual(googleKey, .auth)
        let limited = await failure(.json(429, "{}"))
        XCTAssertEqual(limited, .rateLimited)
        let none = await failure(.json(404, "{}"))
        XCTAssertEqual(none, .notSupported)
        let broken = await failure(.json(502, "{}"))
        XCTAssertEqual(broken, .server(502))
        let unreadable = await failure(.json(200, "<html>"))
        XCTAssertEqual(unreadable, .unreadable)
        let noData = await failure(.json(200, #"{"models":[]}"#))
        XCTAssertEqual(noData, .unreadable, "Anthropic's list is under data")
        do {
            _ = try await ModelCatalog.anthropic(base: URL(string: "https://unregistered.invalid")!, apiKey: "k", http: AccountProtocolFixture.http())
            XCTFail("no server")
        } catch {
            XCTAssertEqual(error as? AccountModelList.Failure, .network)
        }
    }
}

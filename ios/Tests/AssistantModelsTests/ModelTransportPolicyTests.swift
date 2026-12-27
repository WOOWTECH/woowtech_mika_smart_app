import XCTest
@testable import AssistantModels

/// C3 (owner 12/27, Play parity): with local-network HTTP off, as in the App Store app, model services take HTTPS
/// anywhere and plain HTTP only to this device by `localhost` or `127.0.0.1`, exactly as Play's PlayTransportPolicy and
/// its PlayTransportPolicyTest. On (the default, and the Bot app) plain HTTP also reaches the local network (Q3).
final class ModelTransportPolicyTests: XCTestCase {
    private func url(_ text: String) throws -> URL { try XCTUnwrap(URL(string: text)) }

    private func configuration(_ base: String, requiresKey: Bool = false) throws -> ModelConfiguration {
        ModelConfiguration(baseURL: try url(base), model: "m", requiresKey: requiresKey)
    }

    /// Runs `body` with the process-wide switch set, then puts it back for the other tests.
    private func with(localNetworkHTTP: Bool, _ body: () throws -> Void) rethrows {
        let saved = ModelTransportPolicy.allowsLocalNetworkHTTP
        ModelTransportPolicy.allowsLocalNetworkHTTP = localNetworkHTTP
        defer { ModelTransportPolicy.allowsLocalNetworkHTTP = saved }
        try body()
    }

    func testOffAllowsHTTPSAndThisDeviceOnlyAsPlay() throws {
        for allowed in ["https://example.com/v1", "https://192.168.1.10:11434/v1", "http://127.0.0.1:11434/v1",
                        "http://localhost:11434/v1", "http://LOCALHOST:1234/v1"] {
            XCTAssertTrue(ModelTransportPolicy.allowsScheme(of: try url(allowed), localNetworkHTTP: false), allowed)
        }
        for refused in ["http://192.168.1.10:11434/v1", "http://10.0.0.2/v1", "http://172.16.0.5:8080/v1",
                        "http://169.254.1.1/v1", "http://[fd00::1]:8080/v1", "http://[::1]:11434/v1",
                        "http://127.0.0.2:11434/v1", "http://studio.local:1234/v1", "http://router.home.arpa/v1",
                        "http://nas/v1", "http://example.com/v1", "ftp://127.0.0.1/v1"] {
            XCTAssertFalse(ModelTransportPolicy.allowsScheme(of: try url(refused), localNetworkHTTP: false), refused)
        }
        XCTAssertFalse(ModelTransportPolicy.allowsHTTP("not-a-url", localNetworkHTTP: false))
        XCTAssertFalse(ModelTransportPolicy.allowsHTTP("https://127.0.0.1/v1", localNetworkHTTP: false),
                       "allowsHTTP is about plain HTTP only")
    }

    func testOnKeepsTheLocalNetworkRule() throws {
        for allowed in ["https://example.com/v1", "http://192.168.1.10:11434/v1", "http://10.0.0.2/v1",
                        "http://[::1]:11434/v1", "http://studio.local:1234/v1", "http://localhost:11434/v1"] {
            XCTAssertTrue(ModelTransportPolicy.allowsScheme(of: try url(allowed), localNetworkHTTP: true), allowed)
        }
        for refused in ["http://example.com/v1", "http://8.8.8.8/v1", "ftp://192.168.1.10/v1"] {
            XCTAssertFalse(ModelTransportPolicy.allowsScheme(of: try url(refused), localNetworkHTTP: true), refused)
        }
    }

    func testTheSwitchDefaultsToOnAndDrivesTheDefaultArgument() throws {
        // Nothing in the package turns it off: only the App does, at launch, from WoowFeatureLANModelHTTP.
        XCTAssertTrue(ModelTransportPolicy.allowsLocalNetworkHTTP)
        let lan = try url("http://192.168.1.10:11434/v1")
        with(localNetworkHTTP: false) { XCTAssertFalse(ModelTransportPolicy.allowsScheme(of: lan)) }
        with(localNetworkHTTP: true) { XCTAssertTrue(ModelTransportPolicy.allowsScheme(of: lan)) }
        XCTAssertTrue(ModelTransportPolicy.allowsLocalNetworkHTTP, "put back")
    }

    /// Every model interface refuses local-network HTTP while the switch is off, and still takes HTTPS and this device.
    func testEveryModelClientRefusesLocalNetworkHTTPWhenOff() throws {
        let lan = try configuration("http://192.168.1.20:8080")
        let secure = try configuration("https://models.example.com", requiresKey: true)
        let device = try configuration("http://127.0.0.1:8080")
        let messages = [ModelMessage(role: "user", content: "hi")]
        try with(localNetworkHTTP: false) {
            XCTAssertThrowsError(try HTTPChatModelClient.request(messages: messages, configuration: lan, apiKey: "", stream: false))
            XCTAssertEqual(try HTTPChatModelClient.request(messages: messages, configuration: device, apiKey: "", stream: false)
                .url?.absoluteString, "http://127.0.0.1:8080/v1/chat/completions")
            XCTAssertThrowsError(try AnthropicMessages.urlRequest(configuration: lan, apiKey: ""))
            XCTAssertThrowsError(try GeminiGenerateContent.urlRequest(configuration: lan, model: "m", apiKey: ""))
            XCTAssertThrowsError(try ResponsesRequest.urlRequest(configuration: lan, token: "", body: Data("{}".utf8)))
            XCTAssertEqual(try AnthropicMessages.urlRequest(configuration: secure, apiKey: "k").url?.absoluteString,
                           "https://models.example.com/v1/messages")
            XCTAssertEqual(try AnthropicMessages.urlRequest(configuration: device, apiKey: "").url?.absoluteString,
                           "http://127.0.0.1:8080/v1/messages")
            XCTAssertEqual(try ResponsesRequest.urlRequest(configuration: device, token: "", body: Data("{}".utf8)).url?.absoluteString,
                           "http://127.0.0.1:8080/v1/responses")
            XCTAssertEqual(try GeminiGenerateContent.urlRequest(configuration: device, model: "m", apiKey: "").url?.host,
                           "127.0.0.1")
        }
        try with(localNetworkHTTP: true) {
            XCTAssertEqual(try HTTPChatModelClient.request(messages: messages, configuration: lan, apiKey: "", stream: false)
                .url?.absoluteString, "http://192.168.1.20:8080/v1/chat/completions")
            XCTAssertEqual(try AnthropicMessages.urlRequest(configuration: lan, apiKey: "").url?.absoluteString,
                           "http://192.168.1.20:8080/v1/messages")
            XCTAssertEqual(try GeminiGenerateContent.urlRequest(configuration: lan, model: "m", apiKey: "").url?.host,
                           "192.168.1.20")
        }
    }

    /// A provider can no longer be added at a local-network HTTP address, but a document saved while it could still
    /// opens, so the user can see and remove that provider.
    func testANewProviderNeedsAnAllowedAddressButASavedOneStillOpens() throws {
        let lan = try url("http://192.168.1.20:11434/v1")
        try with(localNetworkHTTP: false) {
            XCTAssertTrue(ModelProviderAddress.isValid(lan), "the saved-document rule does not change")
            XCTAssertFalse(ModelProviderAddress.isAllowed(lan))
            XCTAssertTrue(ModelProviderAddress.isAllowed(try url("http://127.0.0.1:11434/v1")))
            XCTAssertTrue(ModelProviderAddress.isAllowed(try url("https://api.example.com/v1")))
            let draft = ModelProviderDraft(name: "Home", baseURL: lan, sessionHeader: nil, keyRequired: false,
                                           hasNewKey: false, model: "m", tested: false)
            XCTAssertThrowsError(try ModelProvidersDocument().addingProvider(draft, consentedAt: nil))
        }
        try with(localNetworkHTTP: true) {
            XCTAssertTrue(ModelProviderAddress.isAllowed(lan))
        }
    }

    /// Records what would be sent; answers every request with an empty OpenAI-style list.
    private final class RecordingHTTP: AccountHTTP, @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [URL] = []
        var urls: [URL] { lock.lock(); defer { lock.unlock() }; return seen }
        func send(_ request: URLRequest) async throws -> (status: Int, body: Data) {
            lock.lock(); seen.append(request.url!); lock.unlock()
            return (200, Data(#"{"data":[],"has_more":false}"#.utf8))
        }
    }

    /// A provider saved at a local-network HTTP address while that was allowed: with the switch off its model list
    /// is not fetched at all, so its key never goes out over plain HTTP; this device and HTTPS still list.
    func testTheModelListFollowsTheSwitch() async throws {
        let lan = try url("http://192.168.1.20:11434/v1")
        let saved = ModelTransportPolicy.allowsLocalNetworkHTTP
        defer { ModelTransportPolicy.allowsLocalNetworkHTTP = saved }
        ModelTransportPolicy.allowsLocalNetworkHTTP = false
        let refused = RecordingHTTP()
        for api in [ModelAPI.chatCompletions, .responses, .anthropicMessages, .geminiGenerateContent] {
            do {
                _ = try await ModelCatalog.fetch(api: api, base: lan, apiKey: "fixture-key-not-real", http: refused)
                XCTFail("\(api) listed over local-network HTTP")
            } catch let failure as AccountModelList.Failure {
                XCTAssertEqual(failure, .network, "\(api)")
            }
        }
        do {
            _ = try await ModelListing.fetch(kind: .openAICompatible, base: lan, key: "fixture-key-not-real", http: refused)
            XCTFail("ModelListing listed over local-network HTTP")
        } catch let failure as AccountModelList.Failure {
            XCTAssertEqual(failure, .network)
        }
        XCTAssertTrue(refused.urls.isEmpty, "nothing was sent")
        let allowed = RecordingHTTP()
        _ = try await ModelCatalog.fetch(api: .chatCompletions, base: try url("http://127.0.0.1:11434/v1"), apiKey: "", http: allowed)
        _ = try await ModelCatalog.fetch(api: .anthropicMessages, base: try url("https://models.example.invalid"), apiKey: "k", http: allowed)
        XCTAssertEqual(allowed.urls.map { $0.host ?? "" }, ["127.0.0.1", "models.example.invalid"])
        ModelTransportPolicy.allowsLocalNetworkHTTP = true
        let lanAllowed = RecordingHTTP()
        _ = try await ModelCatalog.fetch(api: .chatCompletions, base: lan, apiKey: "", http: lanAllowed)
        XCTAssertEqual(lanAllowed.urls.first?.host, "192.168.1.20")
    }
}

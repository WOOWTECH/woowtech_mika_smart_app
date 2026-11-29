import Foundation

/// The client a configuration's interface (`configuration.api`) chooses: HTTPChatModelClient
/// (chat/completions with the API key) for OpenAI-compatible providers, ResponsesModelClient with
/// the account's token for a configuration that names a signed-in account and with the API key for
/// the OpenAI preset, AnthropicModelClient and GeminiModelClient for those kinds. An account
/// configuration always speaks Responses (ModelConfiguration), so it never reaches chat/completions,
/// and an API-key configuration never reaches an account's token.
public struct ModelProviderClient: StructuredStreamingChatModelClient, ReferenceDispatchBoundStreamingChatModelClient {
    private let http: HTTPChatModelClient
    private let responses: ResponsesModelClient?
    private let anthropic: AnthropicModelClient
    private let gemini: GeminiModelClient

    public init(accounts: (any ModelAccountTokenProviding)?, usageSink: (any ModelUsageSink)? = nil) {
        http = HTTPChatModelClient(usageSink: usageSink)
        // Without the account client, an account's call is refused and an API key's still works.
        responses = ResponsesModelClient(accounts: accounts, usageSink: usageSink)
        anthropic = AnthropicModelClient(usageSink: usageSink)
        gemini = GeminiModelClient(usageSink: usageSink)
    }

    public init(http: HTTPChatModelClient, responses: ResponsesModelClient?,
                anthropic: AnthropicModelClient = AnthropicModelClient(), gemini: GeminiModelClient = GeminiModelClient()) {
        self.http = http; self.responses = responses; self.anthropic = anthropic; self.gemini = gemini
    }

    /// Nil when there is no client for it: a test's Responses left out.
    private func client(for configuration: ModelConfiguration) -> (any ReferenceDispatchBoundStreamingChatModelClient)? {
        switch configuration.api {
        case .chatCompletions: return http
        case .responses: return responses
        case .anthropicMessages: return anthropic
        case .geminiGenerateContent: return gemini
        }
    }

    public func complete(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String) async throws -> String {
        guard let client = client(for: configuration) else { throw HTTPChatModelError.invalidConfiguration }
        return try await client.complete(messages: messages, configuration: configuration, apiKey: apiKey)
    }

    public func complete(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String,
                         onDispatch: @escaping @Sendable () -> Void) async throws -> String {
        guard let client = client(for: configuration) else { throw HTTPChatModelError.invalidConfiguration }
        return try await client.complete(messages: messages, configuration: configuration, apiKey: apiKey, onDispatch: onDispatch)
    }

    public func stream(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String) -> AsyncThrowingStream<String, Error> {
        guard let client = client(for: configuration) else { return Self.refused() }
        return client.stream(messages: messages, configuration: configuration, apiKey: apiKey)
    }

    public func stream(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String,
                       onDispatch: @escaping @Sendable () -> Void,
                       onProducerFinished: @escaping @Sendable () -> Void) -> AsyncThrowingStream<String, Error> {
        guard let client = client(for: configuration) else {
            onProducerFinished()
            return Self.refused()
        }
        return client.stream(messages: messages, configuration: configuration, apiKey: apiKey,
                             onDispatch: onDispatch, onProducerFinished: onProducerFinished)
    }

    static func refused() -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { $0.finish(throwing: HTTPChatModelError.invalidConfiguration) }
    }
}

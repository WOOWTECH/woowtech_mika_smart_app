import Foundation

/// Gemini generateContent (Android core/model/GeminiModel.kt) for the Gemini preset and a custom
/// service of that kind: GeminiGenerateContent builds the request and reads its events, and
/// ModelEventStreamClient makes the exchange with ResponsesModelClient's behavior. Meters every call
/// exactly once, like HTTPChatModelClient.
public struct GeminiModelClient: StructuredStreamingChatModelClient, ReferenceDispatchBoundStreamingChatModelClient {
    private let client: ModelEventStreamClient<GeminiGenerateContent.Wire>

    public init(usageSink: (any ModelUsageSink)? = nil) {
        self.init(session: ModelEventStream.session(), usageSink: usageSink)
    }

    public init(session: URLSession, usageSink: (any ModelUsageSink)? = nil) {
        client = ModelEventStreamClient(session: session, usageSink: usageSink)
    }

    /// Shorter deadlines let tests exercise timeouts; never more than 10 minutes.
    init(session: URLSession, timeoutNanoseconds: UInt64, usageSink: (any ModelUsageSink)? = nil,
         observeHTTPFailure: @escaping @Sendable (ModelHTTPFailureDiagnostic) -> Void = { $0.log() }) {
        client = ModelEventStreamClient(session: session, timeoutNanoseconds: timeoutNanoseconds, usageSink: usageSink,
                                        observeHTTPFailure: observeHTTPFailure)
    }

    public func complete(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String) async throws -> String {
        try await client.complete(messages: messages, configuration: configuration, apiKey: apiKey, onDispatch: {})
    }

    public func complete(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String,
                         onDispatch: @escaping @Sendable () -> Void) async throws -> String {
        try await client.complete(messages: messages, configuration: configuration, apiKey: apiKey, onDispatch: onDispatch)
    }

    /// Yields text deltas, like HTTPChatModelClient.stream.
    public func stream(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String) -> AsyncThrowingStream<String, Error> {
        client.stream(messages: messages, configuration: configuration, apiKey: apiKey, onDispatch: {}, onProducerFinished: {})
    }

    public func stream(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String,
                       onDispatch: @escaping @Sendable () -> Void,
                       onProducerFinished: @escaping @Sendable () -> Void) -> AsyncThrowingStream<String, Error> {
        client.stream(messages: messages, configuration: configuration, apiKey: apiKey,
                      onDispatch: onDispatch, onProducerFinished: onProducerFinished)
    }
}

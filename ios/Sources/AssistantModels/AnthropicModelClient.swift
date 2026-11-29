import Foundation

/// Anthropic Messages (Android core/model/AnthropicModel.kt) for the Anthropic preset and a custom
/// service of that kind. Not written yet: every call ends with invalidConfiguration before anything
/// is sent, as ModelProviderClient does for an interface it has no client for.
public struct AnthropicModelClient: StructuredStreamingChatModelClient, ReferenceDispatchBoundStreamingChatModelClient {
    private let usageSink: (any ModelUsageSink)?

    public init(usageSink: (any ModelUsageSink)? = nil) {
        self.usageSink = usageSink
    }

    public func complete(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String) async throws -> String {
        throw HTTPChatModelError.invalidConfiguration
    }

    public func complete(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String,
                         onDispatch: @escaping @Sendable () -> Void) async throws -> String {
        throw HTTPChatModelError.invalidConfiguration
    }

    public func stream(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String) -> AsyncThrowingStream<String, Error> {
        ModelProviderClient.refused()
    }

    public func stream(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String,
                       onDispatch: @escaping @Sendable () -> Void,
                       onProducerFinished: @escaping @Sendable () -> Void) -> AsyncThrowingStream<String, Error> {
        onProducerFinished()
        return ModelProviderClient.refused()
    }
}

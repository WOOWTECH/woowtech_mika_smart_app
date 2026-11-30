#if DEBUG && os(iOS)
import AssistantModels
import Foundation

/// DEBUG-only stand-in for "測試並儲存" in UI test mode (-UITestMode): no
/// model list is read and no test call leaves the App. The key the test types
/// picks a closed scenario, so one launch can show each result:
/// - `fixture-probe-fallback`: fixture-old (HTTP 404), then fixture-new passes.
/// - `fixture-probe-none`: fixture-a, -b and -c only answer in words.
/// - `fixture-probe-blocked`: fixture-a's key is refused (HTTP 401).
/// - `fixture-probe-slow`: fixture-a would answer after 60 s, so the 20 s test
///   times out (and any edit cancels it while it runs).
/// - any other key: no list; a typed `ui-test-model` or `fixture-typed` passes,
///   other typed names only answer in words.
/// Keys are dummy strings; replies never contain one.
enum ModelSetupProbeFixture {
    enum Scenario: String {
        case fallback = "fixture-probe-fallback"
        case none = "fixture-probe-none"
        case blocked = "fixture-probe-blocked"
        case slow = "fixture-probe-slow"
    }

    static func scenario(_ key: String) -> Scenario? { Scenario(rawValue: key.trimmingCharacters(in: .whitespacesAndNewlines)) }

    static func lister(key: String) -> @Sendable () async throws -> [ListedModel] {
        let scenario = scenario(key)
        return {
            switch scenario {
            case .fallback?: return [ListedModel(id: "fixture-old"), ListedModel(id: "fixture-new"), ListedModel(id: "fixture-other")]
            case .none?: return [ListedModel(id: "fixture-a"), ListedModel(id: "fixture-b"), ListedModel(id: "fixture-c")]
            case .blocked?, .slow?: return [ListedModel(id: "fixture-a")]
            case nil: throw AccountModelList.Failure.notSupported
            }
        }
    }

    /// Answers the test request by scenario; any other request goes to `base`.
    struct Client: ChatModelClient {
        let base: any ChatModelClient

        func complete(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String) async throws -> String {
            guard messages == ModelSetupProbe.messages else {
                return try await base.complete(messages: messages, configuration: configuration, apiKey: apiKey)
            }
            switch (ModelSetupProbeFixture.scenario(apiKey), configuration.model) {
            case (.fallback?, "fixture-old"): throw HTTPChatModelError.httpStatus(404)
            case (.fallback?, _): return ModelSetupProbe.command
            case (.none?, _): return "It is noon."
            case (.blocked?, _): throw HTTPChatModelError.httpStatus(401)
            case (.slow?, _):
                try await Task.sleep(nanoseconds: 60_000_000_000)
                return ModelSetupProbe.command
            case (nil, "ui-test-model"), (nil, "fixture-typed"): return "```json\n" + ModelSetupProbe.command + "\n```"
            case (nil, _): return "fixture reply"
            }
        }
    }
}
#endif

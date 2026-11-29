#if os(iOS)
import AssistantMCP
import AssistantModels
import Foundation

/// "測試並儲存", 「重新測試」 and a typed model on the role pages, with one
/// probe (AssistantModels ModelSetupProbe, Android ModelSetupViewModel
/// testAndSave and probeModel). One run at a time: a newer start or a reset
/// drops whatever an older run would still report, even from a client that
/// ignores cancellation. In UI test mode a closed fixture stands in for the
/// list and the model (ModelSetupProbeFixture); nothing reaches a network.
@MainActor
final class ModelSetupTester: ObservableObject {
    @Published private(set) var running = false
    private var task: Task<Void, Never>?
    private var generation: UInt64 = 0

    /// A task reads a reply the same way: the whole reply is one command.
    nonisolated static func accepts(_ reply: String) -> Bool {
        MCPConversationEntry.command(in: reply).map(ModelSetupProbe.callsTestTool) ?? false
    }

    /// "測試並儲存" for the add form: list the models, then try the likeliest.
    func setup(_ request: ModelSetupRequest, client: any ChatModelClient,
               lister: @escaping @Sendable () async throws -> [ListedModel],
               done: @escaping @MainActor (ModelSetupResult) -> Void) {
        let current = begin()
        task = Task { [weak self] in
            let result = try? await ModelSetupProbe.run(request, client: client, lister: lister, accepts: { Self.accepts($0) })
            guard let self, self.end(current), let result else { return }
            done(result)
        }
    }

    /// One test call to a model of a saved provider.
    func probe(_ configuration: ModelConfiguration, apiKey: String, client: any ChatModelClient,
               done: @escaping @MainActor (ModelProbeOutcome) -> Void) {
        let current = begin()
        task = Task { [weak self] in
            let outcome = try? await ModelSetupProbe.probe(configuration: configuration, apiKey: apiKey, client: client,
                                                          accepts: { Self.accepts($0) })
            guard let self, self.end(current), let outcome else { return }
            done(outcome)
        }
    }

    /// Stops a run; it reports nothing afterwards.
    func reset() {
        generation &+= 1
        task?.cancel()
        task = nil
        if running { running = false }
    }

    private func begin() -> UInt64 {
        reset()
        running = true
        return generation
    }

    /// Whether the run that started as `current` is still the one that counts.
    private func end(_ current: UInt64) -> Bool {
        guard generation == current else { return false }
        task = nil
        running = false
        return true
    }

    /// Android ProviderStore.listModels for a provider being added or saved:
    /// `GET {base}/models` with its key and a fresh session header value.
    /// Anthropic's and Gemini's own lists come with their clients; until then
    /// they list nothing, so a typed name is what gets tried.
    static func lister(api: ModelAPI = .chatCompletions, base: URL, key: String, sessionHeader: String?,
                       uiTest: Bool) -> @Sendable () async throws -> [ListedModel] {
        #if DEBUG
        if uiTest { return ModelSetupProbeFixture.lister(key: key) }
        #endif
        switch api {
        case .chatCompletions, .responses:
            var headers: [String: String] = [:]
            if let name = sessionHeader, let header = ModelSessionHeader.fresh(name: name) { headers[header.name] = header.value }
            return { [headers] in try await AccountModelList.fetch(base: base, accessToken: key, headers: headers) }
        case .anthropicMessages, .geminiGenerateContent:
            return { throw AccountModelList.Failure.notSupported }
        }
    }

    /// The client test calls go to: the session's (the UI test fixture in UI test
    /// mode, HTTPS otherwise), wrapped by the probe fixture in UI test mode.
    static func client(_ base: any ChatModelClient, uiTest: Bool) -> any ChatModelClient {
        #if DEBUG
        if uiTest { return ModelSetupProbeFixture.Client(base: base) }
        #endif
        return base
    }
}
#endif

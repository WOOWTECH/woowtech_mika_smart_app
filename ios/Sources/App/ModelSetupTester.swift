#if os(iOS)
import AssistantMCP
import AssistantModels
import Foundation

/// "測試並儲存", 「重新測試」 and a typed model on the role pages, with one
/// probe (AssistantModels ModelSetupProbe, Android ModelSetupViewModel
/// testAndSave and probeModel). One run at a time: a newer start or a reset
/// drops whatever an older run would still report, even from a client that
/// ignores cancellation. In UI test mode a closed fixture stands in for the
/// list and the model (ModelSetupProbeFixture). The stricter delayed fixture
/// holds the real probe client until manual release; neither uses a network.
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
        let timeout = Self.timeoutNanoseconds(for: client)
        task = Task { [weak self] in
            let result = try? await ModelSetupProbe.run(request, client: client, lister: lister,
                                                       accepts: { Self.accepts($0) }, timeoutNanoseconds: timeout)
            guard let self, self.end(current), let result else { return }
            done(result)
        }
    }

    /// One test call to a model of a saved provider.
    func probe(_ configuration: ModelConfiguration, apiKey: String, client: any ChatModelClient,
               done: @escaping @MainActor (ModelProbeOutcome) -> Void) {
        let current = begin()
        let timeout = Self.timeoutNanoseconds(for: client)
        task = Task { [weak self] in
            let outcome = try? await ModelSetupProbe.probe(configuration: configuration, apiKey: apiKey, client: client,
                                                          accepts: { Self.accepts($0) }, timeoutNanoseconds: timeout)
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

    /// Only the closed delayed simulator client needs time for UI gestures.
    /// The probe's cancellation race and the production 20-second limit stay intact.
    static func timeoutNanoseconds(for client: any ChatModelClient) -> UInt64 {
        #if DEBUG
        if client is DelayedModelSetupUITestClient { return 120_000_000_000 }
        #endif
        return UInt64(ModelSetupProbe.timeoutSeconds) * 1_000_000_000
    }

    /// Android ProviderStore.listModels for a provider being added or saved:
    /// Each provider lists models using its interface and a fresh session header value.
    static func lister(api: ModelAPI = .chatCompletions, base: URL, key: String, sessionHeader: String?,
                       uiTest: Bool) -> @Sendable () async throws -> [ListedModel] {
        #if DEBUG
        if ModelConnectionUITestFixture.selected(arguments: ProcessInfo.processInfo.arguments) != nil {
            precondition(uiTest, "Delayed setup requires isolated UI test mode")
            // A typed synthetic model is required. Even a mismatched address/key
            // cannot fall through to a real catalog; the delayed client rejects it.
            return { throw AccountModelList.Failure.notSupported }
        }
        if uiTest { return ModelSetupProbeFixture.lister(key: key) }
        #endif
        var headers: [String: String] = [:]
        if let name = sessionHeader, let header = ModelSessionHeader.fresh(name: name) { headers[header.name] = header.value }
        return { [headers] in try await ModelCatalog.fetch(api: api, base: base, apiKey: key, headers: headers) }
    }

    /// The client test calls go to: the session's (the UI test fixture in UI test
    /// mode, HTTPS otherwise), wrapped by the probe fixture in UI test mode.
    static func client(_ base: any ChatModelClient, uiTest: Bool) -> any ChatModelClient {
        #if DEBUG
        return client(base, uiTest: uiTest, arguments: ProcessInfo.processInfo.arguments)
        #else
        return base
        #endif
    }

    #if DEBUG
    /// The same factory as the UI path, with explicit arguments for isolated
    /// tests. `selected` still enforces the simulator and complete opt-in flags.
    static func client(_ base: any ChatModelClient, uiTest: Bool, arguments: [String]) -> any ChatModelClient {
        if let fixture = ModelConnectionUITestFixture.selected(arguments: arguments) {
            precondition(uiTest, "Delayed setup requires isolated UI test mode")
            return DelayedModelSetupUITestClient(fixture: fixture)
        }
        if uiTest { return ModelSetupProbeFixture.Client(base: base) }
        return base
    }
    #endif
}
#endif

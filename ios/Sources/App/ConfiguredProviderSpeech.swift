import AssistantModels
import Foundation

/// The provider route of 語音轉文字 (b12, Android Transcriber): one provider
/// picked on the speech page, bound by its id, address and Keychain item, so
/// the choice outlives a restart and other settings changes. A trial or a
/// recording is sent only while that provider is still the same: a new key,
/// its removal or a cancellation stops a request before dispatch. The owner
/// still cancels it on settings, scene and gesture changes; its transport may
/// already have received bytes when canceled.
@MainActor
final class ConfiguredProviderSpeech {
    enum Failure: Error, Equatable { case unavailable, stale, invalidAttempt }
    typealias DispatchGate = (@escaping @MainActor () throws -> Void) throws -> Void

    /// The provider as a trial or recording found it. Its address never
    /// changes and a new key gets a new account, so a change cannot come back.
    private struct Binding: Equatable {
        let providerID: UUID
        let baseURL: String
        let account: UUID?
        let kind: SpeechProviderKind
    }
    private struct Bound {
        let binding: Binding
        let endpoint: SpeechProviderEndpoint
        let selection: SpeechProviderSelection
    }
    /// The trial running now; its transport dispatches through it.
    private struct Trial {
        let id: UUID
        let binding: Binding
        let key: String
        let generation: UUID
        let gate: DispatchGate?
    }
    /// The detector's requests go out through this flow's dispatch boundary.
    private struct TrialTransport: SpeechProviderTransport {
        let flow: ConfiguredProviderSpeech
        let trial: UUID
        func send(_ request: URLRequest) async throws -> (Data, Int) {
            try await flow.dispatchTrial(request, trial: trial)
        }
    }
    private let repository: ModelSettingsRepository
    private let transport: any AuthorizedSpeechProviderTransport
    private let sleep: @Sendable (Duration) async throws -> Void
    private var generation = UUID()
    private var bound: Bound?
    private var attempt: UUID?
    private var trial: Trial?
    private var pending: (id: UUID, task: Task<(Data, Int), Error>)?

    init(repository: ModelSettingsRepository, transport: any AuthorizedSpeechProviderTransport,
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.repository = repository
        self.transport = transport
        self.sleep = sleep
    }

    private func current(_ providerID: UUID) throws -> (ModelProvider, Binding) {
        guard let provider = try repository.document()?.provider(id: providerID),
              let kind = SpeechProviderKind(provider: provider) else { throw Failure.unavailable }
        return (provider, Binding(providerID: provider.id, baseURL: provider.baseURL.absoluteString,
                                  account: provider.credentialAccount, kind: kind))
    }
    private func check(_ binding: Binding, generation: UUID) throws {
        try Task.checkCancellation()
        guard self.generation == generation, let (_, now) = try? current(binding.providerID), now == binding else {
            throw Failure.stale
        }
    }

    /// Inside the repository's lock, at the dispatch operation itself: the
    /// provider is unchanged and still holds the key the request carries.
    private func dispatch(_ request: URLRequest, binding: Binding, key: String, generation: UUID,
                          dispatchGate: DispatchGate?) async throws -> (Data, Int) {
        let id = UUID()
        let repository = self.repository
        let permit = SpeechDispatchPermit { [weak self] dispatch in
            guard let self else { throw Failure.stale }
            try ModelSettingsRepository.withSpeechDispatchLock {
                try self.check(binding, generation: generation)
                guard (try? repository.storedKey(forProvider: binding.providerID)) == key else { throw Failure.stale }
                if let dispatchGate { try dispatchGate(dispatch) }
                else { try dispatch() }
            }
        }
        let transport = self.transport
        let task = Task {
            try await withTaskCancellationHandler {
                let reply = try await transport.send(request, permit: permit)
                try Task.checkCancellation()
                return reply
            } onCancel: { permit.cancellation.cancel() }
        }
        pending = (id, task)
        defer { if pending?.id == id { pending = nil } }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
    }

    fileprivate func dispatchTrial(_ request: URLRequest, trial id: UUID) async throws -> (Data, Int) {
        guard let trial, trial.id == id else { throw Failure.stale }
        return try await dispatch(request, binding: trial.binding, key: trial.key, generation: trial.generation,
                                  dispatchGate: trial.gate)
    }

    /// Call only when the user picks this provider's model on the speech page.
    /// The one-second silence can use provider quota. No request is made on init.
    func probe(providerID: UUID, model: String, dispatchGate: DispatchGate? = nil) async throws -> SpeechProviderMethod {
        // As on Android, a failed trial leaves the previous choice in place.
        pending?.task.cancel()
        generation = UUID()
        attempt = nil
        let operation = generation
        let (provider, binding) = try current(providerID)
        let endpoint = try SpeechProviderEndpoint.saved(provider)
        let key = try repository.storedKey(forProvider: providerID)
        let id = UUID()
        trial = Trial(id: id, binding: binding, key: key, generation: operation, gate: dispatchGate)
        defer { if trial?.id == id { trial = nil } }
        let detector = SpeechMethodDetector(transport: TrialTransport(flow: self, trial: id), sleep: sleep)
        let method = try await detector.detect(endpoint: endpoint, model: model, apiKey: key.isEmpty ? nil : key)
        try check(binding, generation: operation)
        return method
    }

    /// One token per explicit recording gesture, bound to the chosen provider as
    /// it is now; a token is consumed before sending and cannot authorize
    /// another recording or an automatic retry.
    func beginRecording(_ choice: SpeechProviderSelection) throws -> UUID {
        guard let providerID = UUID(uuidString: choice.providerID) else { throw Failure.unavailable }
        let (provider, binding) = try current(providerID)
        let endpoint = try SpeechProviderEndpoint.saved(provider)
        // A Gemini choice belongs to a Gemini provider only, as its request form does.
        guard (binding.kind == .gemini) == (choice.method == .geminiInline) else { throw Failure.unavailable }
        let selection = try SpeechProviderSelection(providerID: endpoint.providerID, model: choice.model, method: choice.method)
        // A newer gesture supersedes any older response still in flight.
        pending?.task.cancel()
        generation = UUID()
        bound = Bound(binding: binding, endpoint: endpoint, selection: selection)
        let id = UUID()
        attempt = id
        return id
    }

    /// Live snapshot check for permission and recording gates. A host must
    /// still call invalidate when settings or scene notifications arrive.
    func isCurrentSelection() -> Bool {
        guard let bound else { return false }
        return (try? check(bound.binding, generation: generation)) != nil
    }

    /// Abandon an unsent recording without discarding the chosen provider.
    /// A stale recording must never revoke a newer gesture's authorization.
    func discardUnsentRecording(_ id: UUID) {
        guard attempt == id else { return }
        attempt = nil
        generation = UUID()
    }

    func transcribe(recording id: UUID, samples: [Int16], dispatchGate: DispatchGate? = nil) async throws -> String {
        guard let bound, attempt == id else { throw Failure.invalidAttempt }
        attempt = nil
        let operation = generation
        try check(bound.binding, generation: operation)
        // Match Android: accidental sub-500 ms recordings are not uploaded.
        if samples.count < SpeechWAV.sampleRate / 2 { return "" }
        let key = try repository.storedKey(forProvider: bound.binding.providerID)
        let wav = try SpeechWAV.encode(samples)
        let request = try SpeechProviderRequest.make(endpoint: bound.endpoint, selection: bound.selection,
                                                     apiKey: key.isEmpty ? nil : key, wav: wav)
        try check(bound.binding, generation: operation)
        let (data, status) = try await dispatch(request, binding: bound.binding, key: key, generation: operation,
                                                dispatchGate: dispatchGate)
        try check(bound.binding, generation: operation)
        return try SpeechProviderRequest.parse(data, status: status, method: bound.selection.method)
    }

    func invalidate() {
        pending?.task.cancel()
        generation = UUID()
        bound = nil
        attempt = nil
        trial = nil
    }
}

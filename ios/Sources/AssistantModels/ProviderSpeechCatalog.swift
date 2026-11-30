import Foundation

/// Android Transcriber.looksLikeSpeech. Model lists say whether a model chats,
/// never that it transcribes, so the 語音轉文字 page goes by the name: split into
/// runs of letters and digits, one run starts with a speech word (whisper-1,
/// qwen3-asr-flash, gpt-4o-transcribe, paraformer-v2).
public enum SpeechModelNames {
    /// Android SPEECH_TOKENS.
    static let tokens = ["asr", "transcribe", "whisper", "paraformer", "sensevoice", "stt", "speech"]

    public static func looksLikeSpeech(_ id: String) -> Bool {
        let letters: ClosedRange<Unicode.Scalar> = "a"..."z", digits: ClosedRange<Unicode.Scalar> = "0"..."9"
        var segments: [String] = [], current = ""
        for scalar in id.lowercased().unicodeScalars {
            if letters.contains(scalar) || digits.contains(scalar) { current.unicodeScalars.append(scalar) }
            else if !current.isEmpty { segments.append(current); current = "" }
        }
        if !current.isEmpty { segments.append(current) }
        return segments.contains { segment in tokens.contains { segment.hasPrefix($0) } }
    }
}

extension SpeechProviderKind {
    /// Android Transcriber.supports: a provider with its own API key that speaks
    /// OpenAI-compatible, Responses or Gemini. Account sign-ins, Anthropic and a
    /// key that came from a sign-in (OpenRouter's) have no speech group: nil.
    public init?(provider: ModelProvider) {
        guard provider.signIn == nil else { return nil }
        switch provider.kind {
        case .openAICompatible: self = .openAICompatible
        case .openAIResponses: self = .openAIResponses
        case .gemini: self = .gemini
        case .anthropic, .chatGPTAccount, .xaiAccount: return nil
        }
    }
}

extension SpeechProviderEndpoint {
    /// A saved provider's own address, where its chat already goes, so nothing
    /// is typed again (Android uses the provider's baseUrl). Recordings go only
    /// over HTTPS: a provider on plain HTTP in the local network has no route.
    public static func saved(_ provider: ModelProvider) throws -> Self {
        guard let kind = SpeechProviderKind(provider: provider) else { throw SpeechProviderError.invalidConfiguration }
        return try reviewNew(providerID: provider.id.uuidString, kind: kind, rawBaseURL: provider.baseURL.absoluteString)
    }
}

/// One group of the 語音轉文字 page (Android SpeechOptions.Group): a provider
/// that can transcribe and its listed models that look like speech models. The
/// page gives every group a row to type a name too, so a provider without a
/// list still has one.
public struct SpeechProviderGroup: Equatable, Sendable {
    public let provider: ModelProvider
    public let models: [String]
}

extension ModelProvidersDocument {
    /// Android SpeechOptions.groups, in the providers' order.
    public var speechGroups: [SpeechProviderGroup] {
        providers.filter { (try? SpeechProviderEndpoint.saved($0)) != nil }.map { provider in
            SpeechProviderGroup(provider: provider,
                                models: (provider.models ?? []).map(\.id).filter(SpeechModelNames.looksLikeSpeech))
        }
    }
}

/// Android Transcriber.detect inside pickSpeechModel's withTimeout: a
/// one-second silent clip in each request form in turn; the first that answers
/// is the one recordings use. Only "this is not how the interface works" (not
/// found, a bad request, a reply in another format) moves on; a key, quota or
/// server problem stops at once. The whole trial, all forms together, gets
/// `timeout`; the sleep is injected so tests need not wait.
public struct SpeechMethodDetector: Sendable {
    /// Android ModelSetupViewModel.PROBE_TIMEOUT_MS.
    public static let timeout: Duration = .seconds(20)
    private let transport: any SpeechProviderTransport
    private let sleep: @Sendable (Duration) async throws -> Void

    public init(transport: any SpeechProviderTransport,
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.transport = transport
        self.sleep = sleep
    }

    /// Android's order. Gemini has its one form; elsewhere the audio-only chat
    /// form goes last, since a chat model answers it too, with a reply.
    public static func methods(for kind: SpeechProviderKind) -> [SpeechProviderMethod] {
        kind == .gemini ? [.geminiInline]
            : [.audioTranscriptions, .chatInputAudio, .chatInputAudioURI, .chatInputAudioOnly]
    }

    public func detect(endpoint: SpeechProviderEndpoint, model: String, apiKey: String?,
                       timeout: Duration = SpeechMethodDetector.timeout) async throws -> SpeechProviderMethod {
        let selections = try Self.methods(for: endpoint.kind).map {
            try SpeechProviderSelection(providerID: endpoint.providerID, model: model, method: $0)
        }
        let silence = try SpeechWAV.encode([Int16](repeating: 0, count: SpeechWAV.sampleRate))
        let client = ProviderSpeechClient(transport: transport)
        return try await SpeechDeadline.first(within: timeout, sleep: sleep) {
            var last = SpeechProviderError.unsupported
            for selection in selections {
                do {
                    _ = try await client.transcribe(endpoint: endpoint, selection: selection, apiKey: apiKey, wav: silence)
                    return selection.method
                } catch let error as SpeechProviderError where error == .unsupported || error == .invalidResponse {
                    last = error
                }
            }
            throw last
        }
    }
}

/// The first of an operation and its deadline wins. The loser is cancelled but
/// not waited for, so a transport slow to notice cannot hold the answer back.
enum SpeechDeadline {
    static func first<T: Sendable>(within timeout: Duration, sleep: @escaping @Sendable (Duration) async throws -> Void,
                                   _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        let race = SpeechRace<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                race.install(continuation)
                race.hold(Task {
                    do { race.finish(.success(try await operation())) } catch { race.finish(.failure(error)) }
                })
                race.hold(Task {
                    do { try await sleep(timeout) } catch { return }
                    race.finish(.failure(SpeechProviderError.timedOut))
                })
            }
        } onCancel: { race.finish(.failure(CancellationError())) }
    }
}

/// One answer, from whichever side finishes first; cancellation may arrive
/// before the continuation is installed.
private final class SpeechRace<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var outcome: Result<T, Error>?
    private var tasks: [Task<Void, Never>] = []

    func install(_ waiting: CheckedContinuation<T, Error>) {
        lock.lock()
        guard let outcome else { continuation = waiting; lock.unlock(); return }
        lock.unlock()
        waiting.resume(with: outcome)
    }
    func hold(_ task: Task<Void, Never>) {
        lock.lock()
        guard outcome == nil else { lock.unlock(); task.cancel(); return }
        tasks.append(task)
        lock.unlock()
    }
    func finish(_ result: Result<T, Error>) {
        lock.lock()
        guard outcome == nil else { lock.unlock(); return }
        outcome = result
        let waiting = continuation, losers = tasks
        continuation = nil; tasks = []
        lock.unlock()
        waiting?.resume(with: result)
        losers.forEach { $0.cancel() }
    }
}

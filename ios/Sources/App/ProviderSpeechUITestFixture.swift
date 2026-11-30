#if DEBUG && os(iOS) && canImport(AVFoundation)
import AssistantModels
import Foundation

/// DEBUG-only simulator fixture for 語音轉文字 with a provider (b12):
/// -UITestProviderSpeech with -UITestMode and its namespace. It adds one
/// API-key provider, Speech Fixture, listing whisper-fixture, broken-asr and a
/// chat model, and replaces the speech transport and the microphone: no request
/// leaves the App and nothing is recorded. whisper-fixture turns every clip
/// into 「語音測試」; broken-asr answers 404 to every request form.
@MainActor
final class ProviderSpeechUITestFixture {
    static let flag = "-UITestProviderSpeech"
    static let providerName = "Speech Fixture"
    static let transcript = "語音測試"
    private static var shared: ProviderSpeechUITestFixture?
    private let transport = ProviderSpeechFixtureTransport()
    private let lease = ProviderSpeechFixtureLease()

    static func valid(arguments: [String], simulator: Bool) -> Bool {
        let allowed = [flag, "-UITestMode", "-UITestNamespace", "-UITestResetStorage"]
        guard simulator, arguments.filter({ $0 == flag }).count == 1,
              arguments.filter({ $0 == "-UITestMode" }).count == 1,
              arguments.filter({ $0 == "-UITestNamespace" }).count == 1,
              arguments.filter({ $0 == "-UITestResetStorage" }).count <= 1,
              !arguments.contains(where: { $0.hasPrefix("-Live") }),
              !arguments.contains(where: { $0.hasPrefix("-UITest") && !allowed.contains($0) }),
              let index = arguments.firstIndex(of: "-UITestNamespace"), arguments.indices.contains(index + 1),
              let uuid = UUID(uuidString: arguments[index + 1]),
              uuid.uuidString.lowercased() == arguments[index + 1].lowercased() else { return false }
        return true
    }

    static func selected(arguments: [String] = ProcessInfo.processInfo.arguments) -> ProviderSpeechUITestFixture? {
        guard arguments.contains(where: { $0.hasPrefix(flag) }) else { return nil }
        #if targetEnvironment(simulator)
        let simulator = true
        #else
        let simulator = false
        #endif
        precondition(valid(arguments: arguments, simulator: simulator), "Invalid isolated provider speech fixture")
        if let shared { return shared }
        let made = ProviderSpeechUITestFixture()
        shared = made
        return made
    }

    /// Adds the provider once per namespace, into the test's own repository.
    func prepare(_ session: ChatSession) {
        let repository = session.voiceModelRepository
        guard (try? repository.document())?.providers.contains(where: { $0.name == Self.providerName }) != true else { return }
        do {
            let saved = try repository.addProvider(name: Self.providerName, baseURL: "https://speech.fixture.invalid/v1",
                                                   sessionHeader: nil, keyRequired: true, key: "fixture-not-a-key",
                                                   model: nil, tested: false, consentedAt: nil)
            try repository.updateListedModels(providerID: saved.providerID, models: [
                ListedModel(id: "gpt-fixture"), ListedModel(id: "whisper-fixture"), ListedModel(id: "broken-asr"),
            ])
        } catch { preconditionFailure("Cannot prepare the isolated provider speech fixture") }
        session.reloadProviders()
    }

    func router(repository: ModelSettingsRepository, defaults: UserDefaults) -> CandidateSpeechRouter {
        let lease = self.lease
        return CandidateSpeechRouter(flow: ConfiguredProviderSpeech(repository: repository, transport: transport),
            store: SpeechChoiceStore(defaults: defaults), providerSpeech: AppEditionFeatures.providerSpeech,
            systemFactory: { AppleMixedVoiceRuntime.makeDriver() },
            providerFactory: { mayFinish, onEnd, transcribe in
                ProviderPCMVoiceDriver(source: ProviderSpeechFixtureSource(), coordinator: lease,
                                       mayFinish: mayFinish, onEnd: onEnd, transcribe: transcribe)
            })
    }
}

/// Answers in-process, by the model a request names and the form its path says.
@MainActor
private final class ProviderSpeechFixtureTransport: AuthorizedSpeechProviderTransport {
    func send(_ request: URLRequest, permit: SpeechDispatchPermit) async throws -> (Data, Int) {
        try permit.dispatch {}
        let body = request.httpBody ?? Data()
        if body.range(of: Data("broken-asr".utf8)) != nil { return (Data(), 404) }
        let text = ProviderSpeechUITestFixture.transcript
        let reply: [String: Any]
        let path = request.url?.path ?? ""
        if path.hasSuffix("/audio/transcriptions") { reply = ["text": text] }
        else if path.hasSuffix(":generateContent") { reply = ["candidates": [["content": ["parts": [["text": text]]]]]] }
        else { reply = ["choices": [["message": ["content": text]]]] }
        return (try JSONSerialization.data(withJSONObject: reply), 200)
    }
}

/// Grants the microphone and hands over one second of a quiet tone at once.
@MainActor
private final class ProviderSpeechFixtureSource: ProviderPCMSource {
    func requestPermission(_ completion: @escaping @MainActor (Bool) -> Void) { completion(true) }
    func start(buffer: ProviderPCMBuffer, activate: @escaping @MainActor () -> Bool,
               mayStart: @escaping @MainActor () -> Bool, onFailure: @escaping @MainActor () -> Void) throws {
        guard mayStart(), activate(), mayStart() else { return }
        // Match the bounded chunks delivered by the real audio callback.
        let chunk = [Float](repeating: 0.25, count: SpeechWAV.sampleRate / 2)
        guard buffer.append(chunk, sampleRate: SpeechWAV.sampleRate, channels: 1) == .accepted,
              buffer.append(chunk, sampleRate: SpeechWAV.sampleRate, channels: 1) == .accepted else {
            onFailure()
            return
        }
    }
    func stop() {}
}

/// One recording at a time, without the device's audio session.
@MainActor
private final class ProviderSpeechFixtureLease: VoiceAudioLease, VoiceAudioCoordinating {
    private var held = false
    func acquire(onRevoked: @escaping VoiceAudioRevocation) -> (any VoiceAudioLease)? {
        guard !held else { return nil }
        held = true
        return self
    }
    func activateForRecording() -> Bool { held }
    func release() { held = false }
}
#endif

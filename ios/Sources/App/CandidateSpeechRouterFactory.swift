#if os(iOS) && canImport(AVFoundation)
import AssistantModels
import Foundation

/// The chat's voice route and the speech page's trials. A provider choice is
/// offered and used only while AppEditionFeatures.providerSpeech is on (both
/// apps since 12/27, C6: Play has it and the iOS privacy page names recordings).
@MainActor
enum CandidateSpeechRouterFactory {
    static func make(repository: ModelSettingsRepository, defaults: UserDefaults) -> CandidateSpeechRouter {
        #if DEBUG
        if let fixture = ProviderSpeechUITestFixture.selected() { return fixture.router(repository: repository, defaults: defaults) }
        #endif
        let flow = ConfiguredProviderSpeech(repository: repository, transport: URLSessionSpeechTransport())
        return CandidateSpeechRouter(flow: flow, store: SpeechChoiceStore(defaults: defaults),
            providerSpeech: AppEditionFeatures.providerSpeech, systemFactory: { AppleMixedVoiceRuntime.makeDriver() },
            providerFactory: { mayFinish, onEnd, transcribe in
                AppleMixedVoiceRuntime.makeProviderPCMDriver(mayFinish: mayFinish, onEnd: onEnd, transcribe: transcribe)
            })
    }
}
#endif

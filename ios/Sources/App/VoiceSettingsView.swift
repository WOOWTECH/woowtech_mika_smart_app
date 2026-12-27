#if os(iOS)
import AssistantModels
import SwiftUI
#if canImport(Speech)
import Speech
#endif

/// Android SpeechModelScreen (Play edition): a short explanation, then the
/// built-in recognizer with its state, and 不用. With provider speech on (b12,
/// the Bot app), one group per provider that can transcribe follows, as on the
/// direct-download edition; otherwise the page offers only those two.
@MainActor
struct VoiceSettingsView: View {
    @ObservedObject var session: ChatSession
    @ObservedObject var languages: AppLanguageStore
    @ObservedObject private var preferences = VoicePreferences.shared
    @ObservedObject private var signIn = ModelAccountSignIn.shared
    @StateObject private var picker: SpeechProviderPicker
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var deviceRecognition = VoiceSettingsView.deviceRecognitionAvailable()
    @State private var consent: ModelConsentRequest?
    init(session: ChatSession, languages: AppLanguageStore) {
        self.session = session; self.languages = languages
        let repository = session.voiceModelRepository, defaults = VoicePreferences.shared.routingDefaults
        _picker = StateObject(wrappedValue: SpeechProviderPicker(makeRouter: {
            CandidateSpeechRouterFactory.make(repository: repository, defaults: defaults)
        }))
    }
    private var localizer: AppLocalizer { AppLocalizer(language: languages.resolved) }
    private var palette: MikaSettingsPalette { MikaSettingsPalette(scheme: colorScheme) }
    /// The provider groups exist in the Bot app's interface, and only while
    /// this edition offers provider speech; otherwise the page is as before.
    private var providerSpeech: Bool {
        #if WOOWTECHBOT
        return AppEditionFeatures.providerSpeech
        #else
        return false
        #endif
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: localizer.text(providerSpeech ? .voiceChoiceHintProvider : .voiceChoiceHint))
                    .font(.subheadline).foregroundStyle(palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4).padding(.bottom, 12)
                    .accessibilityIdentifier("settings.voice.hint")
                MikaSettingsCard {
                    VStack(spacing: 0) {
                        MikaSettingsRadioRow(
                            title: localizer.text(.voiceChoiceSystem),
                            subtitle: localizer.text(deviceRecognition ? .voiceChoiceSystemNote : .voiceChoiceSystemNone),
                            selected: preferences.choice == .system || preferences.choice == .automatic,
                            action: { preferences.select(.system) }
                        ) {
                            MikaSettingsPill(text: localizer.text(deviceRecognition ? .voiceChoiceAvailable : .voiceChoiceMissing),
                                             tone: deviceRecognition ? .ok : .plain)
                                .padding(.top, 2)
                        }
                        .accessibilityIdentifier("settings.voice.system")
                        Divider().padding(.leading, 50)
                        MikaSettingsRadioRow(title: localizer.text(.voiceChoiceOff),
                                             subtitle: localizer.text(.voiceChoiceOffNote),
                                             selected: preferences.choice == .off,
                                             action: { preferences.select(.off) })
                            .accessibilityIdentifier("settings.voice.off")
                    }
                }
                .disabled(picker.testing != nil)
                if preferences.choice == .unavailable {
                    Text(verbatim: localizer.text(.voiceChoiceUnknown))
                        .font(.footnote).foregroundStyle(palette.hint)
                        .padding(.horizontal, 16).padding(.top, 8)
                }
                if preferences.saveFailed {
                    Text(verbatim: localizer.text(.voiceChoiceSaveFailed))
                        .font(.footnote).foregroundStyle(palette.bad)
                        .padding(.horizontal, 16).padding(.top, 8)
                        .accessibilityIdentifier("settings.voice.saveFailed")
                }
                // 中文朗讀 (C7) is iOS's own; the App Store app leaves it out like Play (AppEditionFeatures.localAudio).
                if AppEditionFeatures.localAudio {
                    NavigationLink { AudioSpeechCreationView() } label: {
                        Label(localizer.text(.audioSpeechTitle), systemImage: "waveform")
                    }
                    .padding(.vertical, 16)
                    .accessibilityIdentifier("settings.voice.chineseSpeech")
                }
                #if WOOWTECHBOT
                if providerSpeech {
                    ForEach(session.providerDocument.speechGroups, id: \.provider.id) { group in
                        SpeechProviderGroupView(group: group, picker: picker, choice: preferences.choice,
                                                localizer: localizer, pick: pick)
                    }
                    Text(verbatim: localizer.text(.voiceChoiceFooter))
                        .font(.footnote).foregroundStyle(palette.hint)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 16).padding(.top, 16)
                        .accessibilityIdentifier("speech.footer")
                }
                #endif
            }
            .padding(.horizontal, 16).padding(.bottom, 20)
        }
        .background(palette.page)
        .navigationTitle(localizer.text(.voiceChoiceTitle))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            preferences.refresh()
            deviceRecognition = Self.deviceRecognitionAvailable()
            guard providerSpeech else { return }
            // Android: the page lists the providers not listed yet, and forgets the last trial.
            session.reloadProviders()
            signIn.ensureListed(session: session)
            picker.opened()
        }
        .onDisappear { picker.cancel() }
        .onChange(of: scenePhase) { _, phase in if phase != .active { picker.cancel() } }
        .sheet(item: $consent) { request in
            ModelConsentSheet(prompt: request.prompt, localizer: localizer,
                              agree: { consent = nil; request.agree() },
                              decline: { consent = nil; request.decline() })
        }
    }

    /// The recordings would go to this provider: unless it is the one chosen
    /// already, its consent comes first (App Review 5.1.2(i)), then the trial.
    private func pick(_ provider: ModelProvider, _ model: String) {
        guard picker.testing == nil, !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if case .provider(let id, _) = preferences.choice, id == provider.id {
            picker.pick(provider.id, model: model)
            return
        }
        consent = ModelConsentRequest(prompt: ModelConsentPrompt(provider: provider, purpose: .speech),
                                      agree: { picker.pick(provider.id, model: model) }, decline: {})
    }

    /// The same test the device driver makes before it records: on-device
    /// recognition for the current locale. Asks for no permission. The model
    /// page's speech card shows it too.
    nonisolated static func deviceRecognitionAvailable() -> Bool {
        #if canImport(Speech)
        guard let recognizer = SFSpeechRecognizer(locale: .current) else { return false }
        return recognizer.isAvailable && recognizer.supportsOnDeviceRecognition
        #else
        return false
        #endif
    }
}
#endif

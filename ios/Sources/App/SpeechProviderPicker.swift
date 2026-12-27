import AssistantModels
import Foundation
#if os(iOS)
import SwiftUI
#endif

/// The provider half of the 語音轉文字 page (Android ModelSetupViewModel's
/// speech part): which provider's model is being tried, why a trial failed,
/// and the names typed per provider. A pick goes through a router of its own,
/// whose trial and save the chat's router then reads (VoiceChoiceChanges).
@MainActor
final class SpeechProviderPicker: ObservableObject {
    /// Why a pick did not switch, shown under its provider's group.
    enum Problem: Equatable {
        case failed(ModelConnectionCheck.Failure)
        case timedOut(model: String)
    }
    /// Android speechTesting: the provider whose model is being tried.
    @Published private(set) var testing: UUID?
    /// Android speechProbe: the last failed trial of each provider.
    @Published private(set) var problems: [UUID: Problem] = [:]
    /// What the 模型名 row of each provider holds.
    @Published var typed: [UUID: String] = [:]
    private let makeRouter: @MainActor () -> CandidateSpeechRouter
    private var router: CandidateSpeechRouter?
    private var task: Task<Void, Never>?
    private var attempt = UUID()

    init(makeRouter: @escaping @MainActor () -> CandidateSpeechRouter) { self.makeRouter = makeRouter }

    /// Android clearSpeechProbe: an earlier trial's result is void when the page opens.
    func opened() { problems = [:] }

    /// Android pickSpeechModel: a short silent clip first; only if it is
    /// transcribed does the choice switch. One trial at a time.
    func pick(_ providerID: UUID, model raw: String) {
        let model = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty, testing == nil else { return }
        problems[providerID] = nil
        testing = providerID
        let attempt = UUID()
        self.attempt = attempt
        let router = self.router ?? makeRouter()
        self.router = router
        task = Task { [weak self] in
            var problem: Problem?
            do { try await router.selectProvider(providerID: providerID, model: model) }
            catch { problem = Self.problem(error, model: model) }
            guard let self, self.attempt == attempt else { return }
            self.task = nil
            self.testing = nil
            if let problem { self.problems[providerID] = problem }
            else {
                self.typed[providerID] = nil
                // The settings and the chat read the saved choice now.
                VoiceChoiceChanges.subject.send(())
            }
        }
    }

    /// Leaving the page or the App stops a trial, which then changes nothing.
    func cancel() {
        attempt = UUID()
        task?.cancel(); task = nil
        router?.invalidate()
        testing = nil
    }

    /// Android speechFailure without the provider's own words: iOS never shows
    /// a provider's text, so the reason comes from the failure alone. A trial
    /// that was cancelled or overtaken says nothing.
    nonisolated static func problem(_ error: Error, model: String) -> Problem? {
        switch error {
        case is CancellationError: return nil
        case let speech as SpeechProviderError:
            switch speech {
            case .timedOut: return .timedOut(model: model)
            case .unauthorized: return .failed(.authentication)
            case .rateLimited: return .failed(.rateLimited)
            case .unsupported: return .failed(.notFound)
            case .invalidResponse, .responseTooLarge: return .failed(.response)
            case .redirectRejected: return .failed(.redirect)
            case .provider(let status): return .failed((500...599).contains(status) ? .server : .rejected)
            case .transport: return .failed(.network)
            case .proxy(let failure): return .failed(.proxy(failure))
            case .invalidConfiguration, .invalidAudio: return .failed(.configuration)
            }
        case let failure as ConfiguredProviderSpeech.Failure:
            return failure == .unavailable ? .failed(.configuration) : nil
        case let selection as CandidateSpeechRouter.SelectionError:
            return selection == .unavailable ? .failed(.configuration) : nil
        case is ModelSettingsError: return .failed(.credentials)
        default: return .failed(.network)
        }
    }
}

#if os(iOS)
/// One provider's group on the 語音轉文字 page (Android SpeechModelContent):
/// its speech models, each tagged 語音, and a row to type a name the list
/// lacks. A typed choice that is not listed gets a row of its own, selected.
@MainActor
struct SpeechProviderGroupView: View {
    let group: SpeechProviderGroup
    @ObservedObject var picker: SpeechProviderPicker
    let choice: VoiceChoice
    let localizer: AppLocalizer
    let pick: (ModelProvider, String) -> Void
    @Environment(\.colorScheme) private var colorScheme

    private var palette: MikaSettingsPalette { MikaSettingsPalette(scheme: colorScheme) }
    private var provider: ModelProvider { group.provider }
    private var picked: String? {
        guard case .provider(let id, let model) = choice, id == provider.id else { return nil }
        return model
    }

    var body: some View {
        let rows = picked.map { group.models.contains($0) ? group.models : group.models + [$0] } ?? group.models
        let testing = picker.testing == provider.id
        VStack(alignment: .leading, spacing: 0) {
            MikaSettingsGroupLabel(title: provider.name).padding(.top, 8)
                .accessibilityIdentifier("speech.group." + provider.name)
            MikaSettingsCard {
                VStack(spacing: 0) {
                    ForEach(rows, id: \.self) { model in
                        MikaSettingsRadioRow(title: model, selected: model == picked, action: { pick(provider, model) }) {
                            MikaSettingsPill(text: localizer.text(.voiceChoiceTagSpeech), tone: .plain).padding(.top, 2)
                        }
                        .disabled(picker.testing != nil)
                        .accessibilityIdentifier("speech.model." + provider.name + "." + model)
                        Divider().padding(.leading, 50)
                    }
                    manualRow(running: testing)
                }
            }
            if let problem = picker.problems[provider.id] {
                footnote(text(problem), color: palette.bad)
                    .accessibilityIdentifier("speech.failed." + provider.name)
            } else if testing && !rows.isEmpty {
                footnote(localizer.text(.modelTesting), color: palette.hint)
                    .accessibilityIdentifier("speech.testing." + provider.name)
            }
        }
    }

    /// Android ManualModel: 模型名 with an example, and 使用 on the right.
    private func manualRow(running: Bool) -> some View {
        let name = (picker.typed[provider.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: localizer.text(.modelManualName)).scaledFont(size: 13).foregroundStyle(palette.hint)
            HStack(spacing: 10) {
                TextField("", text: Binding(get: { picker.typed[provider.id] ?? "" }, set: { picker.typed[provider.id] = $0 }),
                          prompt: Text(verbatim: localizer.text(.modelExampleCompat)).foregroundColor(palette.hint))
                    .scaledFont(size: 15.5)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityLabel(localizer.text(.modelManualName))
                    .accessibilityIdentifier("speech.manual." + provider.name)
                Button(localizer.text(running ? .modelTesting : .modelsUse)) { pick(provider, name) }
                    .font(.subheadline.weight(.medium))
                    .disabled(name.isEmpty || picker.testing != nil)
                    .accessibilityIdentifier("speech.use." + provider.name)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    private func text(_ problem: SpeechProviderPicker.Problem) -> String {
        switch problem {
        case .failed(let failure): return localizer.text(.voiceChoicePickFailed(reason: localizer.text(failure.reason)))
        case .timedOut(let model):
            return localizer.text(.voiceChoicePickTimeout(model: model, seconds: Int(SpeechMethodDetector.timeout.components.seconds)))
        }
    }

    private func footnote(_ text: String, color: Color) -> some View {
        Text(verbatim: text)
            .font(.footnote).foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16).padding(.top, 8)
    }
}

/// The consent's one item for a speech model (App Review 5.1.2(i)): the
/// recordings, listed like the chat's items.
struct ModelSpeechConsentItem: View {
    let localizer: AppLocalizer
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = MikaSettingsPalette(scheme: colorScheme)
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: "•").foregroundStyle(palette.hint).accessibilityHidden(true)
            Text(verbatim: localizer.text(.voiceConsentItemRecording))
                .font(.callout).foregroundStyle(palette.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("consent.item.recording")
    }
}
#endif

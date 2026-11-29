#if os(iOS) && WOOWTECHBOT
import AssistantModels
import SwiftUI

/// Under the add form's card (Android AddProviderForm): 「手動填寫模型名」 /
/// 「不填模型名」 while models can be listed and what a typed name does, or,
/// once nothing was listed, why a model name is needed now.
@MainActor
struct ModelSetupFormNotes: View {
    @Binding var form: ModelProviderFormInput
    let localizer: AppLocalizer
    let palette: MikaSettingsPalette

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if form.noList {
                hint(form.isCustom ? .modelProbeNoListCustom : .modelProbeNoListPreset, id: "probe.noList")
            } else {
                Button(localizer.text(form.manual ? .modelProbeManualOff : .modelProbeManualOn)) {
                    form.manual.toggle()
                    // Android setManual(false): hiding the field drops the name typed in it.
                    if !form.manual { form.model = "" }
                }
                .font(.footnote)
                .padding(.horizontal, 16).padding(.top, 8)
                .accessibilityIdentifier("probe.manualModel")
                if form.manual { hint(.modelProbeManualNote, id: "probe.manualNote") }
            }
        }
    }

    private func hint(_ text: AppText, id: String) -> some View {
        Text(verbatim: localizer.text(text))
            .font(.footnote).foregroundStyle(palette.hint)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16).padding(.top, 8)
            .accessibilityIdentifier(id)
    }
}

/// Android ProviderDetail's 「重新測試」 with the probe: the models in use that
/// no test confirmed, tried one after another. One that answers is verified,
/// whether or not it calls the tool; the first failure stops and says why.
/// Once all have passed the parent drops this section, which has no message of its own.
@MainActor
struct ModelProbeRetestSection: View {
    @ObservedObject var session: ChatSession
    let provider: ModelProvider
    let models: [String]
    let localizer: AppLocalizer
    @StateObject private var tester = ModelSetupTester()
    @State private var failed: ModelProbeRejection?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase

    private var palette: MikaSettingsPalette { MikaSettingsPalette(scheme: colorScheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { failed = nil; test(models) } label: {
                Text(verbatim: localizer.text(tester.running ? .modelTesting : .modelsRetest)).frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(tester.running || session.isSubmitting)
            .padding(.top, 12)
            .accessibilityIdentifier("provider.retest")
            if let failed, case .failed(let failure) = failed.outcome {
                Text(verbatim: localizer.probeFailure(failed.model, failure, example: ModelNameExample.of(provider.baseURL)))
                    .font(.footnote).foregroundStyle(palette.bad)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16).padding(.top, 8)
                    .accessibilityIdentifier("provider.retestStatus")
            }
        }
        .onChange(of: scenePhase) { _, phase in if phase != .active { tester.reset() } }
        .onDisappear { tester.reset() }
    }

    private func test(_ queue: [String]) {
        guard let model = queue.first else { return }
        let key: String
        do { key = try session.providerKey(id: provider.id) } catch {
            failed = ModelProbeRejection(model: model, outcome: .failed(.credentials))
            return
        }
        tester.probe(provider.testConfiguration(model: model), apiKey: key,
                     client: ModelSetupTester.client(session.connectionTestClient, uiTest: session.isUITestMode)) { outcome in
            if case .failed = outcome {
                failed = ModelProbeRejection(model: model, outcome: outcome)
                return
            }
            session.markModelVerified(providerID: provider.id, model: model)
            test(Array(queue.dropFirst()))
        }
    }
}
#endif

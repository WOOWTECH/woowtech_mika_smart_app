#if os(iOS)
import AssistantModels
import SwiftUI

/// Settings › 模型's add-provider form (Android AddProviderForm) and the account sign-in sheet's
/// hand-offs, moved here unchanged from ModelProviderSettingsView.swift so the presets and 「介面」,
/// 「測試並儲存」 and the sign-in rows can change without touching the rest of the page.
extension MikaModelSettingsDetailView {
    // MARK: Add provider (Android AddProviderForm)

    var addProviderForm: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                MikaSettingsGroupLabel(title: localizer.text(.modelsAddProvider))
                Spacer()
                if !providers.isEmpty {
                    Button(localizer.text(.commonCancel)) { closeForm() }
                        .font(.subheadline)
                        .accessibilityIdentifier("setup.cancel")
                }
            }
            .padding(.top, 8)
            ModelAccountSignInGroup(signIn: signIn, document: session.providerDocument, localizer: localizer,
                                    open: { kind in signIn.clearFailure(kind); signInSheet = ModelAccountSheetTarget(kind: kind) },
                                    openProvider: { openedProvider = ModelProviderRoute(id: $0) })
            Text(verbatim: localizer.text(.signinKeyGroup))
                .font(.footnote).foregroundStyle(palette.hint)
                .padding(.bottom, 8)
            ModelChipFlow(spacing: 8) {
                ForEach(Self.offeredPresets, id: \.name) { preset in
                    presetChip(title: preset.name, selected: form.preset == preset.name, id: preset.name) {
                        selectPreset(preset.name)
                    }
                }
                presetChip(title: localizer.text(.presetCustom), selected: form.isCustom, id: "custom") {
                    selectPreset(nil)
                }
            }
            .padding(.bottom, 12)
            MikaSettingsCard { formFields }
            #if WOOWTECHBOT
            ModelSetupFormNotes(form: $form, localizer: localizer, palette: palette)
            #endif
            formHints
            formButtons
        }
    }

    private func presetChip(title: String, selected: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .scaledFont(size: 14, weight: .medium)
                .foregroundStyle(selected ? Color.white : palette.ink)
                .padding(.horizontal, 14).frame(minHeight: 34)
                .background(selected ? Color.accentColor : palette.fill, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("setup.preset." + id)
    }

    /// The chips the form offers: Android's whole list in the woowtechbot apps (b5); the other
    /// edition keeps its six OpenAI-compatible ones and no 「介面」.
    private static var offeredPresets: [ModelProviderPreset] {
        #if WOOWTECHBOT
        return ModelProviderPresets.all
        #else
        return ModelProviderPresets.all.filter { $0.kind == .openAICompatible && !$0.selfHosted }
        #endif
    }

    /// Android kindLabel; every interface 「介面」 offers has one.
    private func kindName(_ kind: ModelProviderKind) -> String {
        kind.labelText.map { localizer.text($0) } ?? ""
    }

    /// Android's small SelectChip under 「介面」.
    private func kindChip(_ kind: ModelProviderKind) -> some View {
        let selected = form.kind == kind
        return Button { form.kind = kind } label: {
            Text(verbatim: kindName(kind))
                .scaledFont(size: 13, weight: .medium)
                .foregroundStyle(selected ? Color.white : palette.ink)
                .padding(.horizontal, 12).frame(minHeight: 30)
                .background(selected ? Color.accentColor : palette.fill, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("setup.kind." + kind.rawValue)
    }

    /// Android selectPreset: another chip keeps the typed key.
    private func selectPreset(_ name: String?) {
        guard form.preset != name else { return }
        form = ModelProviderFormInput.selecting(name, key: form.key)
    }

    private var formFields: some View {
        VStack(alignment: .leading, spacing: 12) {
            #if WOOWTECHBOT
            if form.isCustom {
                // Android: 自訂 says which interface its key speaks; four wrap onto a second line when needed.
                fieldLabel(.modelKind)
                ModelChipFlow(spacing: 6) {
                    ForEach(ModelProviderKind.withAPIKey, id: \.self) { kind in kindChip(kind) }
                }
            }
            #endif
            // Android urlEditable: 自訂, and a service on the user's own machine (its local port filled in).
            if form.urlEditable {
                fieldLabel(.modelBaseURL)
                TextField("https://…", text: $form.baseURL)
                    .keyboardType(.URL)
                    .focused($field, equals: .baseURL)
                    .accessibilityIdentifier("settings.baseURL")
            }
            if form.isCustom {
                fieldLabel(.modelProviderName)
                TextField(form.urlProblem == nil && !form.defaultName.isEmpty ? form.defaultName : localizer.text(.modelProviderNameHint),
                          text: $form.name)
                    .focused($field, equals: .name)
                    .accessibilityIdentifier("setup.name")
            }
            HStack {
                fieldLabel(.modelAPIKey)
                Spacer()
                Button(localizer.text(showsKey ? .commonHide : .commonShow)) { showsKey.toggle() }
                    .font(.footnote)
                    .accessibilityIdentifier("setup.showKey")
            }
            keyField
            if modelFieldShown {
                fieldLabel(.modelManualName)
                TextField(localizer.text(form.modelExample), text: $form.model)
                    .keyboardType(.URL)
                    .focused($field, equals: .model)
                    .accessibilityIdentifier("settings.model")
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(16)
    }

    @ViewBuilder private var keyField: some View {
        let placeholder = localizer.text(form.keyRequired ? .modelKeyHint : .modelKeyOptional)
        if showsKey {
            TextField(placeholder, text: $form.key)
                .focused($field, equals: .key)
                .privacySensitive()
                .accessibilityIdentifier("settings.apiKey")
        } else {
            SecureField(placeholder, text: $form.key)
                .focused($field, equals: .key)
                .privacySensitive()
                .accessibilityIdentifier("settings.apiKey")
        }
    }

    private func fieldLabel(_ text: AppText) -> some View {
        Text(verbatim: localizer.text(text)).font(.subheadline).foregroundStyle(palette.ink)
    }

    @ViewBuilder private var formHints: some View {
        if let problem = form.urlProblem {
            hint(localizer.text(problem), color: palette.bad, id: "setup.urlProblem")
        } else if form.isUnencrypted {
            hint(localizer.text(.modelURLUnencrypted), color: palette.warn, id: "setup.urlUnencrypted")
        }
        if let problem = form.keyProblem {
            hint(localizer.text(problem), color: palette.bad, id: "setup.keyProblem")
        }
        if let preset = form.suggestedPreset, Self.offeredPresets.contains(preset) {
            // Android PresetSuggestion: the preset's own address with another 「介面」 says that too.
            hint(localizer.text(form.presetKindMismatch
                                ? .modelPresetMatchKindMismatch(name: preset.name, preset: preset.name,
                                                                presetKind: kindName(preset.kind), chosenKind: kindName(form.kind))
                                : .modelPresetMatch(name: preset.name)),
                 color: palette.warn, id: "setup.presetHint")
            Button(localizer.text(.modelUsePreset(name: preset.name))) { selectPreset(preset.name) }
                .font(.footnote.weight(.medium))
                .padding(.horizontal, 16).padding(.top, 4)
                .accessibilityIdentifier("setup.usePreset")
        }
        if form.isSelfHosted {
            hint(localizer.text(.modelSelfHostedNote), color: palette.hint, id: "setup.selfHostedNote")
        }
    }

    private func hint(_ text: String, color: Color, id: String) -> some View {
        Text(verbatim: text)
            .font(.footnote).foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16).padding(.top, 8)
            .accessibilityIdentifier(id)
    }

    // "測試並儲存": Android's probe on the Bot app (ModelAddProviderProbe.swift), the single connection test otherwise.
    #if WOOWTECHBOT
    private var testing: Bool { setupTester.running }
    private var canTest: Bool { form.canProbe }
    private var testFailure: String? { setupFailureText }
    private var testNote: AppText { .modelProbeTestNote }
    #else
    private var testing: Bool { tester.state == .testing }
    private var canTest: Bool { form.canTest }
    private var testFailure: String? {
        guard case .failed(let failure) = tester.state else { return nil }
        return localizer.text(failure.reason)
    }
    private var testNote: AppText { .modelTestNote }
    #endif

    private var formButtons: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: startTest) {
                Text(verbatim: localizer.text(testing ? .modelTesting : .modelTestSave)).frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(!canTest || testing || session.isSubmitting)
            .accessibilityIdentifier("setup.test")
            if let testFailure {
                Text(verbatim: localizer.text(.modelFailed(reason: testFailure)))
                    .font(.footnote).foregroundStyle(palette.bad)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                    .accessibilityIdentifier("setup.testFailed")
            }
            // Android: a real action, a button rather than a line of small print.
            Button { field = nil; confirmsUntested = true } label: {
                Text(verbatim: localizer.text(.modelSaveUntested)).frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(!form.canSaveUntested || testing || session.isSubmitting)
            .accessibilityIdentifier("settings.save")
            Text(verbatim: localizer.text(testNote))
                .font(.footnote).foregroundStyle(palette.hint)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
        }
        .padding(.top, 12)
    }

    private func startTest() {
        field = nil
        declinedName = nil
        #if WOOWTECHBOT
        startProbe()
        #else
        guard let configuration = form.testConfiguration else { return }
        tester.start(client: session.connectionTestClient, configuration: configuration, apiKey: form.trimmedKey)
        #endif
    }

    func testPassed() { requestSave(.tested) }

    /// Saves after the consent when this save makes the first main model
    /// (App Review 5.1.2(i)); declining saves nothing.
    func requestSave(_ kind: SaveKind) {
        declinedName = nil
        setupNote = nil; probeFirst = nil
        let snapshot = form
        guard let draft = kind.probe.map({ snapshot.draft(probe: $0) }) ?? snapshot.draft(tested: kind == .tested) else { return }
        guard session.providerDocument.consentRequirement(forAdding: draft) != nil else {
            save(snapshot, kind: kind, consented: false)
            return
        }
        consent = ModelConsentRequest(
            prompt: ModelConsentPrompt(name: draft.name, baseURL: draft.baseURL, purpose: .save),
            agree: { save(snapshot, kind: kind, consented: true) },
            decline: { tester.reset(); declinedName = draft.name })
    }

    private func save(_ snapshot: ModelProviderFormInput, kind: SaveKind, consented: Bool) {
        let saved = session.addProvider(
            name: snapshot.providerName, baseURL: snapshot.address?.absoluteString ?? snapshot.baseURL,
            sessionHeader: snapshot.sessionHeader, keyRequired: snapshot.keyRequired, key: snapshot.trimmedKey,
            model: kind.probe == nil && !snapshot.trimmedModel.isEmpty ? snapshot.trimmedModel : nil, tested: kind != .untested,
            consented: consented, kind: snapshot.providerKind, probe: kind.probe)
        tester.reset()
        declinedName = nil
        // Android: a saved provider clears and folds the form, and its models are listed.
        if saved {
            form = ModelProviderFormInput(); formOpen = false; showsKey = false; field = nil
            signIn.ensureListed(session: session)
            if let probe = kind.probe { setupSaved(probe, example: snapshot.modelExample) }
        }
    }

    private func closeForm() {
        tester.reset(); setupTester.reset()
        form = ModelProviderFormInput()
        formOpen = false; showsKey = false; field = nil; declinedName = nil; setupBlock = nil
    }

    // MARK: Account sign-ins

    /// Android SignInSheetActions.useApiKey: the sign-in's preset (xAI, OpenRouter) in the key form.
    func useKey(_ preset: String) {
        signInSheet = nil
        form = ModelProviderFormInput(preset: preset, key: form.key)
        formOpen = true
    }

    /// A finished sign-in opens its provider. With no main model yet its first
    /// model becomes the main one (Android signInWithChatGpt and
    /// signInWithAccount), after the consent when it is needed.
    func signInSheetClosed() {
        guard let finished = signIn.finished else { return }
        signIn.finished = nil
        let route = ModelProviderRoute(id: finished.providerID)
        let document = session.providerDocument
        guard document.roles.main == nil, let provider = document.provider(id: finished.providerID),
              let model = document.defaultModel(of: provider.id) else {
            openedProvider = route
            return
        }
        let ref = ModelRef(providerID: provider.id, model: model)
        guard document.consentRequirement(forMain: ref) != nil else {
            session.chooseMainModel(providerID: provider.id, model: model, typed: false, verified: false, consented: false)
            openedProvider = route
            return
        }
        consent = ModelConsentRequest(
            prompt: ModelConsentPrompt(provider: provider, purpose: .save),
            agree: {
                session.chooseMainModel(providerID: provider.id, model: model, typed: false, verified: false, consented: true)
                openedProvider = route
            },
            decline: { openedProvider = route })
    }
}
#endif

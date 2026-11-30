#if os(iOS)
import AssistantModels
import SwiftUI

/// The note "測試並儲存" leaves after a save (Android probeNote), kept typed
/// so it is said in the interface language when it is shown.
struct ModelSetupNoteState: Equatable {
    let save: ModelSetupSave
    let example: AppText
}

extension MikaModelSettingsDetailView.SaveKind {
    /// What the probe found, for a save after it.
    var probe: ModelSetupSave? {
        if case .probed(let save) = self { return save }
        return nil
    }
}

/// "測試並儲存" as Android's testAndSave (ModelSetupProbe), for the add form
/// in ModelAddProviderForm.swift: the Bot app's form runs it; the App Store
/// app's form keeps the single connection test until it turns WOOWTECHBOT on.
extension MikaModelSettingsDetailView {
    /// The model name's field: always on the single-test form; with the probe,
    /// once nothing was listed or a name is to be typed (Android showModel).
    var modelFieldShown: Bool {
        #if WOOWTECHBOT
        return form.showsModel
        #else
        return true
        #endif
    }

    /// Lists the models and tries the likeliest; an edit drops the run (formEdited).
    func startProbe() {
        guard let request = form.setupRequest, let address = form.address else { return }
        setupBlock = nil; setupNote = nil; probeFirst = nil
        let snapshot = form
        let uiTest = session.isUITestMode
        setupTester.setup(request, client: ModelSetupTester.client(session.connectionTestClient, uiTest: uiTest),
                          lister: ModelSetupTester.lister(api: snapshot.providerKind.api, base: address, key: snapshot.trimmedKey,
                                                          sessionHeader: snapshot.sessionHeader, uiTest: uiTest)) { result in
            probeFinished(result, for: snapshot)
        }
    }

    private func probeFinished(_ result: ModelSetupResult, for snapshot: ModelProviderFormInput) {
        guard form == snapshot else { return }
        switch result {
        case .blocked(let block, let expandManual):
            setupBlock = block
            // Android: some services only have a list that fails, or refuse the likeliest models; a typed name may still work.
            if expandManual { changeForm { $0.manual = true } }
        case .noList:
            changeForm { $0.noList = true }
        case .saved(let save):
            requestSave(.probed(save))
        }
    }

    /// The probe's own change to the form, which formEdited does not take as an edit.
    private func changeForm(_ change: (inout ModelProviderFormInput) -> Void) {
        var next = form
        change(&next)
        guard next != form else { return }
        probeForm = next
        form = next
    }

    /// Android edit(): a change to the form drops a running probe and why the
    /// last one saved nothing; another address lists again (setBaseUrl).
    func formEdited(from old: ModelProviderFormInput, to new: ModelProviderFormInput) {
        if new == probeForm {
            probeForm = nil
            return
        }
        setupTester.reset()
        setupBlock = nil
        if new.noList && new.baseURL != old.baseURL {
            form.noList = false
            // The field goes with it, and so does the name typed in it (Android's typedModel ignores it).
            if !new.manual { form.model = "" }
        }
    }

    /// After a save that followed the probe: its note, and the provider whose
    /// model is tried before it becomes the main one when none passed (Android pickToProbe).
    func setupSaved(_ save: ModelSetupSave, example: AppText) {
        setupNote = ModelSetupNoteState(save: save, example: example)
        probeFirst = save.noneUsable ? session.pickMainProvider : nil
    }

    /// The note in the interface language; nil when the first model tried passed.
    var setupNoteText: String? { setupNote.flatMap { localizer.setupNote($0.save, example: $0.example) } }

    /// Why the last probe saved nothing, to follow 「連線失敗：」.
    var setupFailureText: String? { setupBlock.map { localizer.setupBlock($0, example: form.modelExample) } }
}
#endif

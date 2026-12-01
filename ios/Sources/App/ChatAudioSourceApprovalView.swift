#if os(iOS)
import AssistantDocuments
import SwiftUI
import UniformTypeIdentifiers

/// An opt-in sheet for a currently active local audio operation.
@MainActor
struct ChatAudioSourceApprovalView: View {
    @ObservedObject var approval: ChatAudioSourceApproval
    /// The owner updates this value on every request/conversation transition.
    let activeContext: ChatAudioSourceApproval.Context?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.appLocalizer) private var localizer
    @Environment(\.scenePhase) private var scenePhase
    @State private var choosing = false

    private var text: AudioSourceApprovalText {
        AudioSourceApprovalText(localizer: localizer)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(verbatim: text.purpose)
                    Text(verbatim: text.limits).font(.footnote).foregroundStyle(.secondary)
                    switch approval.phase {
                    case .starting, .importing, .approving:
                        ProgressView(text.working)
                            .accessibilityIdentifier("chat.audioSource.working")
                    case .ready:
                        chooseButton(text.choose)
                    case .review(let details):
                        LabeledContent(text.file, value: details.name.isEmpty ? text.unnamed : details.name)
                            .accessibilityIdentifier("chat.audioSource.name")
                        LabeledContent(text.size, value: ByteCountFormatter.string(fromByteCount: details.bytes, countStyle: .file))
                        LabeledContent(text.duration, value: duration(details.duration))
                        Text(verbatim: text.confirmation).font(.footnote)
                        Button(text.approve) { approval.approve() }
                            .accessibilityIdentifier("chat.audioSource.approve")
                        chooseButton(text.chooseAnother)
                    case .failed(let problem):
                        Text(verbatim: text.message(problem)).foregroundStyle(.red)
                            .accessibilityIdentifier("chat.audioSource.error")
                        Button(text.retry) { approval.start() }
                            .accessibilityIdentifier("chat.audioSource.retry")
                    case .transferred, .closed:
                        EmptyView()
                    }
                }
            }
            .navigationTitle(text.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(text.cancel) { approval.end() }
                        .accessibilityIdentifier("chat.audioSource.cancel")
                }
            }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.audio], allowsMultipleSelection: false,
                      onCompletion: { result in
            switch result {
            case .success(let urls):
                if urls.count == 1, let url = urls.first { approval.picked(url) }
                else { approval.pickerFailed() }
            case .failure: approval.pickerFailed()
            }
        }, onCancellation: { })
        .onAppear {
            if activeContext == approval.context { approval.start() }
            else { approval.end() }
        }
        .onDisappear { approval.end() }
        .onChange(of: activeContext) { _, value in
            if value != approval.context { approval.end() }
        }
        .onChange(of: scenePhase) { _, value in
            if value == .background { approval.end() }
        }
        .onChange(of: approval.phase) { _, value in
            if value == .transferred || value == .closed { dismiss() }
        }
    }

    private func chooseButton(_ label: String) -> some View {
        Button(label) { choosing = true }
            .accessibilityIdentifier("chat.audioSource.choose")
    }

    private func duration(_ seconds: TimeInterval) -> String {
        String(format: "%.1f", locale: locale, seconds) + " " + text.seconds
    }
}

private struct AudioSourceApprovalText {
    let localizer: AppLocalizer
    var title: String { localizer.text(.chatAudioSourceTitle) }
    var purpose: String { localizer.text(.chatAudioSourcePurpose) }
    var limits: String { localizer.text(.chatAudioSourceLimits) }
    var confirmation: String { localizer.text(.chatAudioSourceConfirmation) }
    var choose: String { localizer.text(.chatAudioSourceChoose) }
    var chooseAnother: String { localizer.text(.chatAudioSourceChooseAnother) }
    var approve: String { localizer.text(.chatAudioSourceApprove) }
    var cancel: String { localizer.text(.chatAudioSourceCancel) }
    var retry: String { localizer.text(.chatAudioSourceRetry) }
    var working: String { localizer.text(.chatAudioSourceWorking) }
    var file: String { localizer.text(.chatAudioSourceFile) }
    var unnamed: String { localizer.text(.chatAudioSourceUnnamed) }
    var size: String { localizer.text(.chatAudioSourceSize) }
    var duration: String { localizer.text(.chatAudioSourceDuration) }
    var seconds: String { localizer.text(.chatAudioSourceSecondsUnit) }
    func message(_ problem: ChatAudioSourceApproval.Problem) -> String {
        switch problem {
        case .tooLarge: return localizer.text(.chatAudioSourceTooLarge)
        case .tooLong: return localizer.text(.chatAudioSourceTooLong)
        case .unsupported: return localizer.text(.chatAudioSourceUnsupported)
        case .insufficientSpace: return localizer.text(.chatAudioSourceSpace)
        case .cleanup: return localizer.text(.chatAudioSourceCleanup)
        case .unavailable: return localizer.text(.chatAudioSourceUnavailable)
        }
    }
}
#endif

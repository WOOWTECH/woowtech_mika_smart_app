#if os(iOS)
import AssistantDocuments
import SwiftUI
import UniformTypeIdentifiers

/// An opt-in sheet for a *currently active* request. This view is deliberately
/// not mounted until ChatSession owns the grant and its cancellation lifecycle.
@MainActor
struct ChatAudioSourceApprovalView: View {
    @ObservedObject var approval: ChatAudioSourceApproval
    /// The owner updates this value on every request/conversation transition.
    let activeContext: ChatAudioSourceApproval.Context?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase
    @State private var choosing = false

    private var text: AudioSourceApprovalText {
        AudioSourceApprovalText(chinese: ["zh", "yue"].contains(locale.language.languageCode?.identifier ?? ""))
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
        String(format: text.seconds, locale: locale, seconds)
    }
}

private struct AudioSourceApprovalText {
    let chinese: Bool
    var title: String { chinese ? "選擇音訊來源" : "Choose audio source" }
    var purpose: String { chinese ? "選擇一個音檔供本次對話請求在裝置上混音。這個畫面不會把音訊上傳給模型。" : "Choose one audio file for a local mix in this conversation request. This screen does not upload the audio to a model." }
    var limits: String { chinese ? "最多 120 秒、32 MiB；須已下載至裝置。" : "Up to 120 seconds and 32 MiB; the file must already be downloaded." }
    var confirmation: String { chinese ? "確認後只允許本次請求使用這個副本一次；選取檔案本身不代表同意。" : "Confirm one use of this copy for the current request. Choosing a file alone does not grant permission." }
    var choose: String { chinese ? "選擇音檔" : "Choose audio" }
    var chooseAnother: String { chinese ? "選擇其他音檔" : "Choose another audio file" }
    var approve: String { chinese ? "同意本次本機混音" : "Allow one local mix" }
    var cancel: String { chinese ? "取消" : "Cancel" }
    var retry: String { chinese ? "重試" : "Try again" }
    var working: String { chinese ? "正在準備音訊…" : "Preparing audio…" }
    var file: String { chinese ? "音檔" : "Audio" }
    var unnamed: String { chinese ? "已選音檔" : "Selected audio" }
    var size: String { chinese ? "大小" : "Size" }
    var duration: String { chinese ? "長度" : "Duration" }
    var seconds: String { chinese ? "%.1f 秒" : "%.1f seconds" }
    func message(_ problem: ChatAudioSourceApproval.Problem) -> String {
        switch problem {
        case .tooLarge: return chinese ? "音檔超過 32 MiB。" : "The audio exceeds 32 MiB."
        case .tooLong: return chinese ? "音檔超過 120 秒。" : "The audio exceeds 120 seconds."
        case .unsupported: return chinese ? "不支援此音訊格式。" : "This audio format isn’t supported."
        case .insufficientSpace: return chinese ? "裝置儲存空間不足。" : "There isn’t enough storage."
        case .cleanup: return chinese ? "暫存音訊尚未清理完成，請稍後重試。" : "Temporary audio cleanup hasn’t finished. Try again later."
        case .unavailable: return chinese ? "無法使用此音訊，或本次請求已結束。" : "The audio is unavailable or this request has ended."
        }
    }
}
#endif

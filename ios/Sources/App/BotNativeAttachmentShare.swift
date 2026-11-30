#if WOOWTECHBOT
import AssistantPersistence
import SwiftUI
import UIKit

/// Share the bounded bytes as typed data. There is no persistent local file or automatic playback.
private struct NativeSharedData: Identifiable {
    let id = UUID()
    let payload: BotNativeAttachmentData
}

@MainActor private final class NativeAttachmentItem: NSObject, UIActivityItemSource {
    let payload: BotNativeAttachmentData
    init(_ payload: BotNativeAttachmentData) { self.payload = payload }
    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any { payload.data }
    func activityViewController(_ activityViewController: UIActivityViewController,
                                itemForActivityType activityType: UIActivity.ActivityType?) -> Any? { payload.data }
    func activityViewController(_ activityViewController: UIActivityViewController,
                                dataTypeIdentifierForActivityType activityType: UIActivity.ActivityType?) -> String {
        payload.typeIdentifier
    }
}

private struct NativeAttachmentActivity: UIViewControllerRepresentable {
    let payload: BotNativeAttachmentData
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [NativeAttachmentItem(payload)], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) { }
}

struct NativeAttachmentShare: View {
    let localizer: AppLocalizer
    let fetch: @MainActor () async throws -> BotNativeAttachmentData
    @State private var operation: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var shared: NativeSharedData?
    @State private var error: BotNativeAttachmentError?
    private func t(_ zh: String, _ en: String) -> String { localizer.language == .english ? en : zh }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if operation == nil {
                Button(t("取得並分享", "Get and share")) { start() }
                    .accessibilityIdentifier("bot.native.attachment.share")
            } else {
                HStack {
                    ProgressView()
                    Button(t("取消取得", "Cancel download")) { cancel() }
                }
            }
            if let error {
                Text(errorText(error)).font(.caption)
                    .accessibilityIdentifier("bot.native.attachment.error")
            }
        }
        .sheet(item: $shared) { item in NativeAttachmentActivity(payload: item.payload) }
        .onDisappear { cancel() }
    }

    private func start() {
        guard operation == nil else { return }
        error = nil
        let current = UUID(); generation = current
        operation = Task { @MainActor in
            do {
                let payload = try await fetch()
                try Task.checkCancellation()
                guard generation == current else { return }
                shared = NativeSharedData(payload: payload)
            } catch is CancellationError {
                // No error or sheet after an explicit cancellation.
            } catch {
                guard generation == current else { return }
                self.error = (error as? BotNativeAttachmentError) ?? .unavailable
            }
            if generation == current { operation = nil }
        }
    }

    private func cancel() {
        generation = UUID()
        operation?.cancel()
        operation = nil
    }

    private func errorText(_ error: BotNativeAttachmentError) -> String {
        switch error {
        case .tooLarge: return t("檔案超過 8 MiB，無法在此分享。", "This file exceeds the 8 MiB sharing limit.")
        case .unsupportedType: return t("此檔案類型尚無法在此分享。", "This file type cannot be shared here yet.")
        case .invalid, .unavailable: return t("無法取得附件，請稍後重試。", "Could not retrieve the attachment. Try again later.")
        }
    }
}
#endif

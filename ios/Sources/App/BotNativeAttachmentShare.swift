#if WOOWTECHBOT
import SwiftUI
import UIKit

@MainActor private final class NativeAttachmentItem: NSObject, UIActivityItemSource {
    let payload: NativeAttachmentPayload
    init(_ payload: NativeAttachmentPayload) { self.payload = payload }
    private var item: Any { if let file = payload.file { return file.url }; return payload.data }
    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any { item }
    func activityViewController(_ activityViewController: UIActivityViewController,
                                itemForActivityType activityType: UIActivity.ActivityType?) -> Any? { item }
    func activityViewController(_ activityViewController: UIActivityViewController,
                                dataTypeIdentifierForActivityType activityType: UIActivity.ActivityType?) -> String {
        payload.typeIdentifier
    }
}

struct NativeAttachmentActivity: UIViewControllerRepresentable {
    let payload: NativeAttachmentPayload
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [NativeAttachmentItem(payload)], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) { }
}

struct NativeAttachmentControls: View {
    let localizer: AppLocalizer
    let key: NativeAttachmentKey
    let offersPlayback: Bool
    @ObservedObject var coordinator: NativeAttachmentCoordinator
    let fetch: @MainActor () async throws -> NativeAttachmentPayload
    private func t(_ zh: String, _ en: String) -> String { localizer.language == .english ? en : zh }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                if offersPlayback {
                    if coordinator.state == .playing(key) || coordinator.state == .loading(key, .play) {
                        Button(t("停止", "Stop")) { coordinator.stopAndDismiss() }
                            .accessibilityIdentifier("bot.native.attachment.stop")
                    } else {
                        Button(t("播放", "Play")) { coordinator.start(key, intent: .play, fetch: fetch) }
                            .accessibilityIdentifier("bot.native.attachment.play")
                    }
                }
                if coordinator.state == .loading(key, .share) {
                    ProgressView()
                    Button(t("取消取得", "Cancel download")) { coordinator.stopAndDismiss() }
                } else {
                    Button(t("取得並分享", "Get and share")) { coordinator.start(key, intent: .share, fetch: fetch) }
                        .accessibilityIdentifier("bot.native.attachment.share")
                }
            }
            if case let .failed(failedKey, failure) = coordinator.state, failedKey == key {
                Text(errorText(failure)).font(.caption)
                    .accessibilityIdentifier("bot.native.attachment.error")
            }
        }
    }

    private func errorText(_ failure: NativeAttachmentCoordinator.Failure) -> String {
        switch failure {
        case .tooLarge: return t("附件超過允許大小，無法在此使用。", "This attachment exceeds the allowed size.")
        case .unsupported: return t("此附件格式尚無法在此使用。", "This attachment format is not supported here.")
        case .download: return t("無法取得附件，請稍後重試。", "Could not retrieve the attachment. Try again later.")
        case .playback: return t("無法播放此音訊，請確認檔案及裝置音訊狀態。", "Could not play this audio. Check the file and device audio.")
        }
    }
}
#endif

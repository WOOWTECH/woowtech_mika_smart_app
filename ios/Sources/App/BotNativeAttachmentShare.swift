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
        if payload.typeIdentifier == "public.comma-separated-values-text", payload.file == nil {
            let provider = NativeCSVShare.provider(data: payload.data, name: payload.suggestedName)
            return UIActivityViewController(activityItemsConfiguration: UIActivityItemsConfiguration(itemProviders: [provider]))
        }
        return UIActivityViewController(activityItems: [NativeAttachmentItem(payload)], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) { }
}

struct NativeAttachmentControls: View {
    let localizer: AppLocalizer
    let key: NativeAttachmentKey
    let offersPlayback: Bool
    let offersCSVPreview: Bool
    @ObservedObject var coordinator: NativeAttachmentCoordinator
    var accessibilityPrefix: String? = nil
    let fetch: @MainActor () async throws -> NativeAttachmentPayload
    private func t(_ zh: String, _ en: String) -> String { localizer.language == .english ? en : zh }
    private func identifier(_ action: String) -> String {
        (accessibilityPrefix ?? "bot.native.attachment") + "." + action
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                if offersCSVPreview {
                    if coordinator.state == .loading(key, .preview) {
                        ProgressView()
                        Button(t("取消取得", "Cancel download")) { coordinator.stopAndDismiss() }
                            .accessibilityIdentifier(identifier("cancelPreview"))
                    } else {
                        Button(t("預覽 CSV", "Preview CSV")) { coordinator.start(key, intent: .preview, fetch: fetch) }
                            .accessibilityIdentifier(identifier("preview"))
                    }
                }
                if offersPlayback {
                    if coordinator.state == .playing(key) || coordinator.state == .loading(key, .play) {
                        Button(t("停止", "Stop")) { coordinator.stopAndDismiss() }
                            .accessibilityIdentifier(identifier("stop"))
                    } else {
                        Button(t("播放", "Play")) { coordinator.start(key, intent: .play, fetch: fetch) }
                            .accessibilityIdentifier(identifier("play"))
                    }
                }
                if coordinator.state == .loading(key, .share) {
                    ProgressView()
                    Button(t("取消取得", "Cancel download")) { coordinator.stopAndDismiss() }
                } else {
                    Button(t("取得並分享", "Get and share")) { coordinator.start(key, intent: .share, fetch: fetch) }
                        .accessibilityIdentifier(identifier("share"))
                }
            }
            if case let .failed(failedKey, failure) = coordinator.state, failedKey == key {
                Text(nativeAttachmentErrorText(failure, localizer: localizer)).font(.caption)
                    .accessibilityIdentifier(identifier("error"))
            }
        }
    }
}

func nativeAttachmentErrorText(_ failure: NativeAttachmentCoordinator.Failure, localizer: AppLocalizer) -> String {
    func t(_ zh: String, _ en: String) -> String { localizer.language == .english ? en : zh }
    switch failure {
    case .tooLarge: return t("附件超過允許大小，無法在此使用。", "This attachment exceeds the allowed size.")
    case .unsupported: return t("此附件格式尚無法在此使用，或內容不是有效的 UTF-8。", "This attachment format is unsupported or is not valid UTF-8.")
    case .invalidCSV: return t("CSV 格式有誤，無法預覽；請確認引號及內容。", "Could not preview this CSV. Check its quotes and content.")
    case .download: return t("無法取得附件，請稍後重試。", "Could not retrieve the attachment. Try again later.")
    case .playback: return t("無法播放此音訊，請確認檔案及裝置音訊狀態。", "Could not play this audio. Check the file and device audio.")
    }
}

enum NativeCSVShare {
    static func safeName(_ name: String?) -> String {
        guard let name else { return "woowtechbot.csv" }
        let basename = name.replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? ""
        let scalars = basename.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && !CharacterSet.illegalCharacters.contains($0) &&
                !(0x202A...0x202E).contains($0.value) && !(0x2066...0x2069).contains($0.value) && $0.value != 0x3A
        }
        let cleaned = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.lowercased().hasSuffix(".csv") else { return "woowtechbot.csv" }
        let stem = String(cleaned.dropLast(4)).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        guard !stem.isEmpty else { return "woowtechbot.csv" }
        var bounded = ""
        for character in stem {
            let next = String(character)
            guard bounded.utf8.count + next.utf8.count <= 180 else { break }
            bounded.append(character)
        }
        return bounded.isEmpty ? "woowtechbot.csv" : bounded + ".csv"
    }

    static func provider(data: Data, name: String? = nil) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.suggestedName = safeName(name)
        provider.registerDataRepresentation(forTypeIdentifier: "public.comma-separated-values-text", visibility: .all) { completion in
            completion(data, nil)
            return nil
        }
        return provider
    }
}
#endif

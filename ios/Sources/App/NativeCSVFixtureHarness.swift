#if DEBUG && WOOWTECHBOT && os(iOS)
import SwiftUI
import UniformTypeIdentifiers
import AssistantPersistence

/// Standalone synthetic UI fixture. The app entry point must opt in explicitly
/// under DEBUG and -UITestNativeCSVFixture; it never uses a saved service.
struct NativeCSVFixtureHarness: View {
    @StateObject private var coordinator = NativeAttachmentCoordinator()
    @State private var choosing = false
    private let localizer = AppLocalizer(language: .traditionalChinese)
    private let localKey = NativeAttachmentKey(messageID: "local-fixture", index: 0)
    private let csv = Data(base64Encoded: "77u/5aeT5ZCNLOWCmeiouyzmlbjph48s56m65qyEDQrmuKzoqabnlLIsIuWQqyzpgJfomZ8iLDIsDQrmuKzoqabkuZksIuS7luiqqiIi5L2g5aW9IiIiLDAsDQrmuKzoqabkuJksIuesrOS4gOihjA0K56ys5LqM6KGMIiwzLA0K5ris6Kmm5LiBLOWJjeW+jCDnqbrnmb0gLC0xLOWujOaIkA0K")!
    private let message = BotNativeMessage.parse([
        "id": "synthetic-csv", "role": "bot", "kind": "text",
        "attachments": [
            ["kind": "file", "name": "中文驗收.csv", "path": "synthetic-opaque-good", "mime": "text/csv"],
            ["kind": "file", "name": "invalid.csv", "path": "synthetic-opaque-invalid", "mime": "text/csv"],
            ["kind": "file", "name": "offline.csv", "path": "synthetic-opaque-offline", "mime": "text/csv"],
            ["kind": "file", "name": "slow.csv", "path": "synthetic-opaque-slow", "mime": "text/csv"]
        ]
    ])!

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Button("選擇本機 CSV 預覽") { choosing = true }.accessibilityIdentifier("bot.native.csv.chooseLocal")
                    ForEach(Array(message.attachments.enumerated()), id: \.offset) { index, attachment in
                        VStack(alignment: .leading) {
                            Text(verbatim: "fixture \(index)")
                            NativeAttachmentControls(localizer: localizer,
                                key: NativeAttachmentKey(messageID: message.id, index: index),
                                offersPlayback: attachment.isAudioCandidate, offersCSVPreview: attachment.isCSVCandidate,
                                coordinator: coordinator) {
                                switch attachment.reference {
                                case "synthetic-opaque-good": return .init(data: csv, typeIdentifier: "public.comma-separated-values-text")
                                case "synthetic-opaque-invalid": return .init(data: Data("a,\"unclosed".utf8), typeIdentifier: "public.comma-separated-values-text")
                                case "synthetic-opaque-slow":
                                    try await Task.sleep(for: .seconds(30))
                                    return .init(data: csv, typeIdentifier: "public.comma-separated-values-text")
                                default: throw BotNativeAttachmentError.unavailable
                                }
                            }
                        }.accessibilityIdentifier("bot.native.csv.fixture.\(index)")
                    }
                    if case let .failed(key, failure) = coordinator.state, key == localKey {
                        Text(nativeAttachmentErrorText(failure, localizer: localizer))
                            .accessibilityIdentifier("bot.native.csv.localError")
                    }
                }.padding()
            }
        }
        .sheet(item: $coordinator.preview, onDismiss: { coordinator.previewDismissed() }) { item in
            NativeCSVPreviewView(item: item, localizer: localizer)
                .onAppear { coordinator.previewPresented(item.id) }
        }
        .sheet(item: $coordinator.shared, onDismiss: { coordinator.shareDismissed() }) { item in
            NativeAttachmentActivity(payload: item.payload)
                .onAppear { coordinator.sharePresented(item.id) }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.commaSeparatedText], allowsMultipleSelection: false,
                      onCompletion: { result in
            switch result {
            case .success(let urls):
                guard urls.count == 1, let url = urls.first else { return }
                coordinator.start(localKey, intent: .preview) { try await NativeCSVLocalReader.read(url) }
            case .failure:
                coordinator.start(localKey, intent: .preview) { throw BotNativeAttachmentError.unavailable }
            }
        }, onCancellation: { })
    }
}
#endif

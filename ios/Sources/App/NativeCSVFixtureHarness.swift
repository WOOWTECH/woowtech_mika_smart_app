#if DEBUG && WOOWTECHBOT && os(iOS) && targetEnvironment(simulator)
import SwiftUI
import UniformTypeIdentifiers
import AssistantPersistence
import Darwin

/// Isolated simulator fixture; it never uses a saved service or credentials.
struct NativeCSVFixtureHarness: View {
    static func namespace(arguments: [String]) -> UUID? {
        let flag = "-UITestNativeCSVFixture"
        guard arguments.filter({ $0 == flag }).count == 1,
              arguments.filter({ $0 == "-UITestMode" }).count == 1,
              arguments.filter({ $0 == "-UITestNamespace" }).count == 1,
              !arguments.contains(where: { $0.hasPrefix("-Live") }),
              let index = arguments.firstIndex(of: "-UITestNamespace"), arguments.indices.contains(index + 1),
              let id = UUID(uuidString: arguments[index + 1]),
              id.uuidString.lowercased() == arguments[index + 1].lowercased() else { return nil }
        return id
    }

    let namespace: UUID
    @StateObject private var coordinator = NativeAttachmentCoordinator()
    @State private var choosing = false
    @State private var seedDirectory: URL?
    @State private var seedStatus = ""
    @State private var seedFileStatus = ""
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
                    Button("準備測試 CSV") { seed() }.accessibilityIdentifier("bot.native.csv.fixture.seed")
                    Button("清理測試 CSV") { cleanSeed() }.accessibilityIdentifier("bot.native.csv.fixture.clean")
                    Text(verbatim: seedStatus).accessibilityIdentifier("bot.native.csv.fixture.seedStatus")
                    if !seedFileStatus.isEmpty {
                        Text(verbatim: seedFileStatus).accessibilityIdentifier("bot.native.csv.fixture.seedFileStatus")
                    }
                    Button("選擇本機 CSV 預覽") { choosing = true }.accessibilityIdentifier("bot.native.csv.chooseLocal")
                    ForEach(Array(message.attachments.enumerated()), id: \.offset) { index, attachment in
                        VStack(alignment: .leading) {
                            Text(verbatim: "fixture \(index)")
                                .accessibilityIdentifier("bot.native.csv.fixture.\(index)")
                            NativeAttachmentControls(localizer: localizer,
                                key: NativeAttachmentKey(messageID: message.id, index: index),
                                offersPlayback: attachment.isAudioCandidate, offersCSVPreview: attachment.isCSVCandidate,
                                coordinator: coordinator, accessibilityPrefix: "bot.native.csv.fixture.\(index)") {
                                switch attachment.reference {
                                case "synthetic-opaque-good":
                                    return .init(data: csv, typeIdentifier: "public.comma-separated-values-text",
                                                 suggestedName: attachment.csvSuggestedName)
                                case "synthetic-opaque-invalid": return .init(data: Data("a,\"unclosed".utf8), typeIdentifier: "public.comma-separated-values-text")
                                case "synthetic-opaque-slow":
                                    try await Task.sleep(for: .seconds(30))
                                    return .init(data: csv, typeIdentifier: "public.comma-separated-values-text")
                                default: throw BotNativeAttachmentError.unavailable
                                }
                            }
                        }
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

    private func seed() {
        guard seedDirectory == nil,
              let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            seedStatus = "seed unavailable"; return
        }
        let directory = documents.appendingPathComponent("NativeCSVFixture-" + namespace.uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
            guard mkdir(directory.path, 0o700) == 0 else { seedStatus = "seed unavailable"; return }
            do { try csv.write(to: directory.appendingPathComponent("中文驗收.csv"), options: .withoutOverwriting) }
            catch { _ = rmdir(directory.path); throw error }
            seedDirectory = directory
            var info = stat()
            guard lstat(directory.appendingPathComponent("中文驗收.csv").path, &info) == 0,
                  (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else {
                seedStatus = "seed unavailable"; return
            }
            seedFileStatus = "seed file present"
            seedStatus = "seed ready"
        } catch { seedStatus = "seed unavailable" }
    }

    private func cleanSeed() {
        guard let directory = seedDirectory else { seedStatus = "no seed"; return }
        do {
            let file = directory.appendingPathComponent("中文驗收.csv")
            try FileManager.default.removeItem(at: file)
            guard rmdir(directory.path) == 0 else { seedStatus = "seed cleanup incomplete"; return }
            // Check the exact owned paths without following links; an access
            // error or dangling symlink is not evidence of absence.
            var fileInfo = stat(), dirInfo = stat()
            let fileAbsent = lstat(file.path, &fileInfo) == -1 && errno == ENOENT
            let directoryAbsent = lstat(directory.path, &dirInfo) == -1 && errno == ENOENT
            guard fileAbsent && directoryAbsent else { seedStatus = "seed cleanup incomplete"; return }
            seedFileStatus = "seed file absent"
            seedDirectory = nil
            seedStatus = "seed removed"
        } catch { seedStatus = "seed cleanup incomplete" }
    }
}
#endif

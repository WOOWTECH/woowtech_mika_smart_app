#if WOOWTECHBOT
import AVFoundation
import AssistantPersistence
import SwiftUI
import UniformTypeIdentifiers

struct NativeBot: Identifiable {
    let id: String
    let name: String
    let threadID: String
}

enum NativeChatError {
    case connection, refresh, sentRefresh, sendUnconfirmed
    func text(english: Bool) -> String {
        switch (self, english) {
        case (.connection, false): return "無法連接或驗證登入，請檢查網路及伺服器後重試。"
        case (.connection, true): return "Could not connect or verify the session. Check the network and server, then retry."
        case (.refresh, false): return "更新對話失敗，請檢查網路後重試。"
        case (.refresh, true): return "Could not refresh the conversation. Check the network and retry."
        case (.sentRefresh, false): return "訊息已送出，但更新對話失敗，請重新整理。"
        case (.sentRefresh, true): return "Message sent, but the conversation could not be refreshed."
        case (.sendUnconfirmed, false): return "送出結果未確認，請先查看對話再重試，避免重複傳送。"
        case (.sendUnconfirmed, true): return "Send was not confirmed. Check the conversation before retrying to avoid duplicates."
        }
    }
}

/// A native text client with read-only activity details.
@MainActor final class NativeChatModel: ObservableObject {
    @Published var bots: [NativeBot] = []
    @Published var selected: String?
    @Published var messages: [BotNativeMessage] = []
    @Published var draft = ""
    @Published var error: NativeChatError?
    @Published var connected = false
    @Published var sending = false
    @Published var latestRequest = UUID()
    private let service: BotServiceRecord
    private let workspace: BotWorkspaceStore
    private let http: BotNativeHTTP
    #if DEBUG && targetEnvironment(simulator)
    private let fixtureBinding: BotNativeChatFixtureBinding?
    private let fixtureConfigurationInvalid: Bool
    @Published private(set) var fixtureStage = "created"
    var fixtureHasManualReply: Bool { fixtureBinding?.hasManualReply == true }
    func releaseFixtureReply() {
        guard active, !fixtureConfigurationInvalid, fixtureHasManualReply else { return }
        // Only the closed URLProtocol response changes. The ordinary stream
        // reconnect/refresh path still has to deliver it to the transcript.
        fixtureBinding?.releaseReply()
    }
    var fixtureDiagnostic: String {
        guard fixtureBinding != nil || fixtureConfigurationInvalid else { return "" }
        return "stage=\(fixtureStage) active=\(active) verified=\(credential != nil) bots=\(bots.count) selected=\(selected != nil) messages=\(messages.count)"
    }
    #endif
    private var credential: BotNativeCredential?
    private var cursor: String?
    private var refreshTask: Task<Void, Never>?
    private var refreshPending = false
    private var sendTask: Task<Void, Never>?
    private var sendIdentity: UUID?
    private var lifetime = UUID()
    private var conversationGeneration = UUID()
    private var active = false

    func run() async {
        guard !Task.isCancelled else { fixtureTrace("run-already-cancelled"); return }
        fixtureTrace("run")
        stop()
        active = true
        let generation = lifetime
        await withTaskCancellationHandler(operation: {
            await start(generation: generation)
            guard active, lifetime == generation, !Task.isCancelled else { return }
            await stream(generation: generation)
        }, onCancel: {
            Task { @MainActor [weak self] in self?.stop(generation: generation) }
        })
        stop(generation: generation)
    }

    private func stop(generation: UUID) {
        guard lifetime == generation else { return }
        stop()
    }

    func stop() {
        fixtureTrace("stop")
        active = false; lifetime = UUID(); conversationGeneration = UUID()
        refreshPending = false; refreshTask?.cancel(); refreshTask = nil
        sendTask?.cancel(); sendTask = nil; sendIdentity = nil
        if sending { sending = false }
        credential = nil; connected = false
    }

    func select(_ id: String?) {
        guard id != selected else { return }
        conversationGeneration = UUID()
        refreshPending = false; refreshTask?.cancel(); refreshTask = nil
        sendTask?.cancel(); sendTask = nil; sendIdentity = nil; sending = false
        messages = []; draft = ""; error = nil; selected = id
    }

    func beginSend() {
        guard sendTask == nil, active else { return }
        let generation = lifetime, conversation = conversationGeneration, identity = UUID()
        sendIdentity = identity
        latestRequest = UUID()
        sendTask = Task {
            await send()
            if lifetime == generation, conversationGeneration == conversation, sendIdentity == identity {
                sendTask = nil; sendIdentity = nil
            }
        }
    }

    init(service: BotServiceRecord, workspace: BotWorkspaceStore) {
        self.service = service; self.workspace = workspace
        #if DEBUG && targetEnvironment(simulator)
        do {
            let binding = try BotNativePairingUITestFixture.chatBinding(arguments: ProcessInfo.processInfo.arguments, origin: service.policy)
            fixtureBinding = binding
            http = binding?.http ?? BotNativeHTTP()
            fixtureConfigurationInvalid = false
        } catch {
            fixtureBinding = nil
            http = BotNativePairingUITestFixture.offlineHTTP()
            fixtureConfigurationInvalid = true
        }
        #else
        http = BotNativeHTTP()
        #endif
    }

    #if DEBUG && targetEnvironment(simulator)
    /// Explicit, instance-scoped transport for deterministic lifecycle regression tests.
    init(service: BotServiceRecord, workspace: BotWorkspaceStore, httpForTesting: BotNativeHTTP) {
        self.service = service; self.workspace = workspace; http = httpForTesting
        fixtureBinding = nil; fixtureConfigurationInvalid = false
    }
    #endif

    private func safeID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 128 && value.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }

    private func object(_ data: Data) throws -> [String: Any] {
        guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw BotNativeError.invalidResponse }
        return value
    }

    private func start(generation: UUID) async {
        fixtureTrace("start")
        let conversation = conversationGeneration
        #if DEBUG && targetEnvironment(simulator)
        guard !fixtureConfigurationInvalid else { error = .connection; return }
        #endif
        do {
            let saved = try workspace.nativeCredential(service)
            fixtureTrace("session")
            let checked = try await BotNativeVerification.session(origin: service.policy, credential: saved, http: http)
            try Task.checkCancellation()
            guard active, lifetime == generation else { return }
            guard let environmentID = checked.environmentID else { throw BotNativeError.rejected }
            credential = try workspace.bindNativeEnvironment(service, credential: checked, environmentID: environmentID)
            fixtureTrace("verified")
            try await refresh()
            fixtureTrace("ready")
            if active, lifetime == generation, conversationGeneration == conversation { error = nil }
        } catch is CancellationError {
            fixtureTrace("start-cancelled")
            return
        } catch {
            fixtureTrace(Task.isCancelled ? "start-error-cancelled" : "start-error")
            if active, lifetime == generation, conversationGeneration == conversation, !Task.isCancelled { self.error = .connection }
        }
    }

    private func fixtureTrace(_ stage: String) {
        #if DEBUG && targetEnvironment(simulator)
        guard fixtureBinding != nil || fixtureConfigurationInvalid else { return }
        fixtureStage = stage
        print("NativeChatFixture \(fixtureDiagnostic)")
        #endif
    }

    func refresh() async throws {
        guard active, let credential else { throw BotNativeError.storage }
        let generation = lifetime, conversation = conversationGeneration
        let result = try object(await http.request(origin: service.policy, path: BotNativeVerification.botListPath, token: credential.token))
        try Task.checkCancellation()
        guard active, lifetime == generation, conversationGeneration == conversation else { throw CancellationError() }
        guard let rows = result["bots"] as? [[String: Any]] else { throw BotNativeError.invalidResponse }
        let next = rows.compactMap { row -> NativeBot? in
            guard let id = row["id"] as? String, let thread = row["threadId"] as? String,
                  let name = row["name"] as? String, safeID(id), safeID(thread) else { return nil }
            return NativeBot(id: id, name: name, threadID: thread)
        }
        bots = next
        if !next.contains(where: { $0.id == selected }) { selected = next.first?.id }
        guard let bot = next.first(where: { $0.id == selected }) else { messages = []; return }
        let page = try object(await http.request(origin: service.policy, path: "/api/threads/\(bot.threadID)/messages?limit=50", token: credential.token))
        guard let rows = page["messages"] as? [[String: Any]] else { throw BotNativeError.invalidResponse }
        try Task.checkCancellation()
        guard active, lifetime == generation, conversationGeneration == conversation, selected == bot.id else { throw CancellationError() }
        messages = rows.compactMap(BotNativeMessage.parse)
    }

    func scheduleRefresh() {
        guard active else { return }
        refreshPending = true
        guard refreshTask == nil else { return }
        let generation = lifetime, conversation = conversationGeneration
        refreshTask = Task {
            while refreshPending && !Task.isCancelled && active && lifetime == generation && conversationGeneration == conversation {
                refreshPending = false
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled else { break }
                do { try await refresh() } catch {
                    if active, lifetime == generation, conversationGeneration == conversation, !Task.isCancelled { self.error = .refresh }
                }
            }
            if lifetime == generation, conversationGeneration == conversation { refreshTask = nil }
        }
    }

    func attachment(_ attachment: BotNativeMessage.Attachment, messageID: String) async throws -> BotNativeAttachmentData {
        let generation = lifetime, conversation = conversationGeneration
        guard active, let credential, let bot = bots.first(where: { $0.id == selected }),
              messages.contains(where: { $0.id == messageID && $0.permitsAttachmentRequest && $0.attachments.contains(attachment) })
        else { throw BotNativeAttachmentError.invalid }
        let result = try await http.attachment(origin: service.policy, threadID: bot.threadID, messageID: messageID,
                                               reference: attachment.reference, audioOnly: attachment.audioOnly, token: credential.token,
                                               limit: attachment.isAudioCandidate ? 64 * 1024 * 1024 : 8 * 1024 * 1024,
                                               streamAudioToFile: attachment.isAudioCandidate)
        try Task.checkCancellation()
        guard active, lifetime == generation, conversationGeneration == conversation,
              selected == bot.id, bots.contains(where: { $0.id == bot.id && $0.threadID == bot.threadID }),
              self.credential?.sessionID == credential.sessionID, self.credential?.environmentID == credential.environmentID,
              messages.contains(where: { $0.id == messageID && $0.permitsAttachmentRequest && $0.attachments.contains(attachment) })
        else { throw BotNativeAttachmentError.unavailable }
        return result
    }

    private func stream(generation: UUID) async {
        while !Task.isCancelled && active && lifetime == generation {
            guard let credential else { return }
            do {
                try await http.events(origin: service.policy, token: credential.token, cursor: cursor) { [weak self] id, data in
                    await MainActor.run {
                        guard let self, self.active, self.lifetime == generation,
                              let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                              let kind = frame["kind"] as? String else { return }
                        self.cursor = BotNativeHTTP.eventCursor(current: self.cursor, id: id, kind: kind,
                                                               helloCursor: frame["cursor"] as? String,
                                                               resumed: frame["resumed"] as? Bool)
                        self.connected = true
                        if ["hello", "message", "message.patch", "thread", "bot", "bot.deleted", "bots.order"].contains(kind) {
                            self.scheduleRefresh()
                        }
                    }
                }
            } catch { }
            guard active, lifetime == generation else { return }
            connected = false
            if !Task.isCancelled { try? await Task.sleep(for: .seconds(3)) }
        }
    }

    private func send() async {
        guard active, !sending, let credential, let bot = bots.first(where: { $0.id == selected }) else { return }
        let generation = lifetime, conversation = conversationGeneration
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 128_000 else { return }
        sending = true
        defer { if lifetime == generation, conversationGeneration == conversation { sending = false } }
        do {
            let body = try JSONSerialization.data(withJSONObject: ["text": text, "threadId": bot.threadID, "sendId": UUID().uuidString])
            _ = try await http.request(origin: service.policy, path: "/api/bots/\(bot.id)/messages", method: "POST", body: body, token: credential.token)
            try Task.checkCancellation()
            guard active, lifetime == generation, conversationGeneration == conversation, selected == bot.id else { return }
            if draft.trimmingCharacters(in: .whitespacesAndNewlines) == text { draft = "" }
            error = nil
            do { try await refresh() } catch {
                if active, lifetime == generation, conversationGeneration == conversation, !Task.isCancelled { self.error = .sentRefresh }
            }
        } catch {
            if active, lifetime == generation, conversationGeneration == conversation, !Task.isCancelled { self.error = .sendUnconfirmed }
        }
    }
}

struct BotNativeServiceScreen: View {
    let service: BotServiceRecord
    @ObservedObject var workspace: BotWorkspaceStore
    let localizer: AppLocalizer
    let close: () -> Void
    @StateObject private var model: NativeChatModel
    @StateObject private var attachments = NativeAttachmentCoordinator()
    @State private var retryGeneration = 0
    @State private var showWebProfiles = false
    @State private var showManagement = false
    @State private var confirmRemoval = false
    @State private var expandedMessages: Set<String> = []
    @State private var choosingLocalCSV = false
    @State private var localCSVKey = NativeAttachmentKey(messageID: UUID().uuidString, index: 0)
    @State private var localPickerRequest: UUID?
    @State private var localPickerBot: String?
    @State private var screenActive = false
    @FocusState private var draftFocused: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scenePhase

    init(service: BotServiceRecord, workspace: BotWorkspaceStore, localizer: AppLocalizer, close: @escaping () -> Void) {
        self.service = service; self.workspace = workspace; self.localizer = localizer; self.close = close
        _model = StateObject(wrappedValue: NativeChatModel(service: service, workspace: workspace))
    }
    private func t(_ zh: String, _ en: String) -> String { localizer.language == .english ? en : zh }

    var body: some View {
        let palette = MikaVisualPalette(scheme)
        NavigationStack {
            VStack(spacing: 8) {
                HStack {
                    Text(service.origin).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Spacer()
                    Text(model.connected ? t("即時連線中", "Live") : t("即時更新離線", "Offline"))
                        .accessibilityIdentifier("bot.native.streamStatus")
                }.font(.caption).foregroundStyle(palette.secondaryInk).padding(.horizontal, 16)
                if !model.bots.isEmpty {
                    Picker(t("助理", "Assistant"), selection: Binding(get: { model.selected }, set: { model.select($0) })) {
                        ForEach(model.bots) { bot in Text(bot.name).tag(Optional(bot.id)) }
                    }
                }
                if let error = model.error {
                    Text(error.text(english: localizer.language == .english)).foregroundStyle(.red).font(.caption).accessibilityIdentifier("bot.native.error")
                    Button(t("重試", "Retry")) { retryGeneration += 1 }
                }
                Button(t("開啟網站工作區", "Open website workspace")) { showWebProfiles = true }
                    .disabled(model.sending || !model.draft.isEmpty)
                    .accessibilityIdentifier("bot.native.openWeb")
                if model.sending || !model.draft.isEmpty {
                    Text(t("請先完成傳送或處理未送出的草稿，再開啟網站。", "Finish sending or handle your unsent draft before opening the website."))
                        .font(.caption).foregroundStyle(palette.secondaryInk)
                }
                HStack {
                    Button(t("選擇本機 CSV 預覽", "Choose local CSV to preview")) {
                        localPickerBot = model.selected; localPickerRequest = UUID(); choosingLocalCSV = true
                    }
                        .accessibilityIdentifier("bot.native.csv.chooseLocal")
                    if attachments.state == .loading(localCSVKey, .preview) {
                        ProgressView()
                        Button(t("取消讀取", "Cancel reading")) { attachments.stopAndDismiss() }
                            .accessibilityIdentifier("bot.native.csv.cancelLocal")
                    }
                }.font(.caption)
                #if DEBUG && targetEnvironment(simulator)
                if model.fixtureHasManualReply {
                    Button("Release synthetic reply") { model.releaseFixtureReply() }
                        .accessibilityIdentifier("bot.native.fixture.releaseReply")
                }
                #endif
                if case let .failed(key, failure) = attachments.state, key == localCSVKey {
                    Text(nativeAttachmentErrorText(failure, localizer: localizer)).font(.caption)
                        .accessibilityIdentifier("bot.native.csv.localError")
                }
                NativeChatTranscript(messages: model.messages, conversation: model.selected, latestRequest: model.latestRequest,
                                     latestLabel: t("回到最新訊息", "Latest messages"),
                                     newMessagesLabel: t("有新訊息", "New messages")) { message in
                    nativeBubble(message, palette: palette)
                }
                #if DEBUG && targetEnvironment(simulator)
                .accessibilityValue(model.fixtureDiagnostic)
                #endif
            }.background(palette.background)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    HStack(alignment: .bottom, spacing: 10) {
                        TextField(t("輸入訊息", "Message"), text: $model.draft, axis: .vertical)
                            .focused($draftFocused)
                            .lineLimit(1...5).padding(.horizontal, 16).padding(.vertical, 12)
                            .accessibilityIdentifier("bot.native.draft")
                        Button { model.beginSend() } label: {
                            Image(systemName: "arrow.up").font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(palette.background).frame(width: 40, height: 40)
                                .background(palette.ink, in: Circle())
                        }
                        .accessibilityLabel(t("送出", "Send"))
                        .disabled(model.sending || model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.selected == nil)
                        .accessibilityIdentifier("bot.native.send").padding(4)
                    }
                    .background(palette.glass, in: Capsule())
                    .overlay(Capsule().strokeBorder(palette.glassEdge, lineWidth: 0.5))
                    .padding(.horizontal, 16).padding(.bottom, 8).background(palette.background)
                }
                .navigationTitle(service.name).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button(t("完成", "Done")) { draftFocused = false }
                            .accessibilityIdentifier("bot.native.keyboardDone")
                    }
                    ToolbarItem(placement: .cancellationAction) { Button(t("關閉", "Close"), action: close) }
                    ToolbarItem(placement: .primaryAction) {
                        Button(t("管理", "Manage")) { showManagement = true }
                            .accessibilityIdentifier("bot.native.manage")
                    }
                }
                .confirmationDialog(t("管理服務", "Manage service"), isPresented: $showManagement, titleVisibility: .visible) {
                    Button(t("移除服務並登出", "Remove service and sign out"), role: .destructive) { confirmRemoval = true }
                    Button(t("取消", "Cancel"), role: .cancel) { }
                }
                .alert(t("移除此服務？", "Remove this service?"), isPresented: $confirmRemoval) {
                    Button(t("移除", "Remove"), role: .destructive) {
                        Task { do { try await workspace.retire(service.id, remove: true) } catch { workspace.notice = .changesUnsaved } }
                    }
                    Button(t("取消", "Cancel"), role: .cancel) { }
                } message: {
                    Text(t("將清除這台裝置的登入，並嘗試撤銷伺服器工作階段。", "The local sign-in will be cleared and the server session will be revoked if reachable."))
                }
                .onAppear {
                    screenActive = true
                    if workspace.manageOnOpen { workspace.manageOnOpen = false; showManagement = true }
                }
        }
        .task(id: retryGeneration) { await model.run() }
        .sheet(isPresented: $showWebProfiles) {
            BotWebProfileChoice(workspace: workspace, localizer: localizer, origin: service.origin, open: { id, url in
                showWebProfiles = false
                workspace.openWebService(id, pairingURL: url)
            })
        }
        .sheet(item: $attachments.shared, onDismiss: { attachments.shareDismissed() }) { item in
            NativeAttachmentActivity(payload: item.payload)
                .onAppear { attachments.sharePresented(item.id) }
        }
        .sheet(item: $attachments.preview, onDismiss: { attachments.previewDismissed() }) { item in
            NativeCSVPreviewView(item: item, localizer: localizer)
                .onAppear { attachments.previewPresented(item.id) }
        }
        .fileImporter(isPresented: $choosingLocalCSV, allowedContentTypes: [.commaSeparatedText], allowsMultipleSelection: false,
                      onCompletion: { result in
            guard screenActive, localPickerRequest != nil, localPickerBot == model.selected else { return }
            localPickerRequest = nil
            switch result {
            case .success(let urls):
                guard urls.count == 1, let url = urls.first else { return }
                attachments.start(localCSVKey, intent: .preview) { try await NativeCSVLocalReader.read(url) }
            case .failure:
                attachments.start(localCSVKey, intent: .preview) { throw BotNativeAttachmentError.unavailable }
            }
        }, onCancellation: { localPickerRequest = nil })
        .onChange(of: model.selected) { _, _ in
            localPickerRequest = nil; choosingLocalCSV = false
            attachments.stopAndDismiss(); model.scheduleRefresh()
        }
        .onChange(of: service.id) { _, _ in
            localPickerRequest = nil; choosingLocalCSV = false; attachments.stopAndDismiss()
        }
        .onChange(of: scenePhase) { _, phase in if phase == .background { attachments.enteredBackground() } }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { notification in
            if let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
               raw == AVAudioSession.InterruptionType.began.rawValue { attachments.enteredBackground() }
        }
        .onDisappear { screenActive = false; localPickerRequest = nil; attachments.stopAndDismiss() }
    }

    @ViewBuilder private func nativeBubble(_ message: BotNativeMessage, palette: MikaVisualPalette) -> some View {
        let user = message.role == "user"
        let reply = user ? nil : ChatReplyMarkdown.parse(message.text)
        HStack {
            if user { Spacer(minLength: 40) }
            VStack(alignment: .leading, spacing: 8) {
                if !message.text.isEmpty {
                    if let reply, reply.hasRichBlocks {
                        ChatReplyBlocksView(blocks: reply.blocks, ink: palette.ink)
                            .accessibilityElement(children: .ignore).accessibilityLabel(Text(reply.text))
                    } else if user && (message.text.count > 600 || message.text.filter({ $0 == "\n" }).count >= 8) {
                        let expanded = expandedMessages.contains(message.id)
                        Text(verbatim: expanded ? message.text : String(message.text.prefix(600)))
                            .lineLimit(expanded ? nil : 8)
                        Button(expanded ? t("收合訊息", "Show less") : t("顯示完整訊息", "Show full message")) {
                            if expanded { expandedMessages.remove(message.id) }
                            else { expandedMessages.insert(message.id) }
                        }
                        .font(.caption.weight(.semibold))
                        .accessibilityIdentifier("bot.native.message.toggle.\(message.id)")
                    } else {
                        Text(user ? AttributedString(message.text) : reply?.text ?? AttributedString())
                    }
                }
                if let activity = message.activity {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(activity.name, systemImage: "wrench.and.screwdriver")
                            .font(.subheadline.weight(.semibold))
                        if let ok = activity.ok {
                            Text(ok ? t("步驟回報成功", "Step reported success") : t("步驟未成功", "Step did not succeed"))
                                .font(.caption)
                        }
                        if let summary = activity.summary {
                            Text(verbatim: summary).font(.subheadline)
                        }
                        if let output = activity.output {
                            DisclosureGroup(t("檢視步驟輸出", "View step output")) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: output).font(.caption)
                                    if activity.outputClipped {
                                        Text(t("僅顯示部分輸出。", "Partial output shown."))
                                            .font(.caption)
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }.font(.caption)
                        }
                    }
                    .accessibilityIdentifier("bot.native.activity.\(message.id)")
                }
                ForEach(Array(message.attachments.enumerated()), id: \.offset) { index, attachment in
                    VStack(alignment: .leading, spacing: 5) {
                        switch attachment {
                        case .file(let name, _):
                            Label {
                                Text(verbatim: name).lineLimit(2).truncationMode(.middle)
                            } icon: {
                                Image(systemName: "doc")
                            }
                        case .audio(let transcript, _):
                            Label(t("音訊", "Audio"), systemImage: "waveform")
                            if let transcript {
                                DisclosureGroup(t("顯示逐字稿", "Show transcript")) {
                                    Text(verbatim: transcript).frame(maxWidth: .infinity, alignment: .leading)
                                }.font(.caption)
                            }
                        }
                        if message.permitsAttachmentRequest {
                            NativeAttachmentControls(localizer: localizer,
                                key: NativeAttachmentKey(messageID: message.id, index: index),
                                offersPlayback: attachment.isAudioCandidate, offersCSVPreview: attachment.isCSVCandidate,
                                coordinator: attachments) {
                                let payload = try await model.attachment(attachment, messageID: message.id)
                                return NativeAttachmentPayload(data: payload.data, typeIdentifier: payload.typeIdentifier,
                                                               file: payload.file, suggestedName: attachment.csvSuggestedName)
                            }
                        } else {
                            Text(t("此附件無法在此分享。", "This attachment cannot be shared here."))
                                .font(.caption)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(user ? palette.onUserBubble.opacity(0.08) : palette.glass,
                                in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityIdentifier("bot.native.attachment.\(message.id).\(index)")
                }
                if message.hasUnsupportedContent {
                    Text(t("這則訊息含有此版本尚未支援的卡片或附件。", "This message contains a card or attachment not yet supported in this version."))
                        .font(.caption)
                }
            }
            .textSelection(.enabled).font(.system(size: 16)).lineSpacing(user ? 1 : 4)
            .foregroundStyle(user ? palette.onUserBubble : palette.ink)
            .padding(.horizontal, 14).padding(.vertical, user ? 10 : 12)
            .frame(maxWidth: user ? 320 : .infinity, alignment: .leading)
            .background(user ? palette.userBubble : palette.assistant, in: RoundedRectangle(cornerRadius: user ? 18 : 20))
        }.frame(maxWidth: .infinity, alignment: user ? .trailing : .leading)
    }
}
#endif

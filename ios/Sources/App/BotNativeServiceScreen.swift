#if WOOWTECHBOT
import AssistantPersistence
import SwiftUI

private struct NativeBot: Identifiable {
    let id: String
    let name: String
    let threadID: String
}

private struct NativeMessage: Identifiable {
    let id: String
    let role: String
    let text: String
}

private enum NativeChatError {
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

/// A small native text client. Other message types remain available in the
/// service, but are not represented as interactive controls here.
@MainActor private final class NativeChatModel: ObservableObject {
    @Published var bots: [NativeBot] = []
    @Published var selected: String?
    @Published var messages: [NativeMessage] = []
    @Published var draft = ""
    @Published var error: NativeChatError?
    @Published var connected = false
    @Published var sending = false
    private let service: BotServiceRecord
    private let workspace: BotWorkspaceStore
    private let http = BotNativeHTTP()
    private var credential: BotNativeCredential?
    private var cursor: String?
    private var refreshTask: Task<Void, Never>?

    init(service: BotServiceRecord, workspace: BotWorkspaceStore) {
        self.service = service; self.workspace = workspace
    }

    private func safeID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 128 && value.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }

    private func object(_ data: Data) throws -> [String: Any] {
        guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw BotNativeError.invalidResponse }
        return value
    }

    func start() async {
        do {
            let saved = try workspace.nativeCredential(service)
            let result = try object(await http.request(origin: service.policy, path: "/api/auth/session", token: saved.token))
            guard result["kind"] as? String == "session", result["via"] as? String == "bearer",
                  (result["id"] as? String)?.lowercased() == saved.sessionID.lowercased() else { throw BotNativeError.rejected }
            credential = saved
            try await refresh()
            error = nil
        } catch { self.error = .connection }
    }

    func refresh() async throws {
        guard let credential else { throw BotNativeError.storage }
        let result = try object(await http.request(origin: service.policy, path: "/api/bots?messages=1", token: credential.token))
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
        guard selected == bot.id else { return }
        messages = rows.compactMap { row in
            guard let id = row["id"] as? String, let role = row["role"] as? String,
                  let text = row["text"] as? String, !text.isEmpty else { return nil }
            return NativeMessage(id: id, role: role, text: text)
        }
    }

    func scheduleRefresh() {
        guard refreshTask == nil else { return }
        refreshTask = Task {
            try? await Task.sleep(for: .milliseconds(200))
            do { try await refresh() } catch { self.error = .refresh }
            refreshTask = nil
        }
    }

    func stream() async {
        while !Task.isCancelled {
            guard let credential else { return }
            do {
                try await http.events(origin: service.policy, token: credential.token, cursor: cursor) { [weak self] id, data in
                    await MainActor.run {
                        guard let self, let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                              let kind = frame["kind"] as? String else { return }
                        if let id, id.utf8.count <= 128 { self.cursor = id }
                        self.connected = true
                        if ["hello", "message", "message.patch", "thread", "bot", "bot.deleted", "bots.order"].contains(kind) {
                            self.scheduleRefresh()
                        }
                    }
                }
            } catch { }
            connected = false
            if !Task.isCancelled { try? await Task.sleep(for: .seconds(3)) }
        }
    }

    func send() async {
        guard !sending, let credential, let bot = bots.first(where: { $0.id == selected }) else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 128_000 else { return }
        sending = true; defer { sending = false }
        do {
            let body = try JSONSerialization.data(withJSONObject: ["text": text, "threadId": bot.threadID, "sendId": UUID().uuidString])
            _ = try await http.request(origin: service.policy, path: "/api/bots/\(bot.id)/messages", method: "POST", body: body, token: credential.token)
            if draft.trimmingCharacters(in: .whitespacesAndNewlines) == text { draft = "" }
            error = nil
            do { try await refresh() } catch { self.error = .sentRefresh }
        } catch { self.error = .sendUnconfirmed }
    }
}

struct BotNativeServiceScreen: View {
    let service: BotServiceRecord
    @ObservedObject var workspace: BotWorkspaceStore
    let localizer: AppLocalizer
    let close: () -> Void
    @StateObject private var model: NativeChatModel
    @State private var retryGeneration = 0
    @State private var showManagement = false
    @State private var confirmRemoval = false

    init(service: BotServiceRecord, workspace: BotWorkspaceStore, localizer: AppLocalizer, close: @escaping () -> Void) {
        self.service = service; self.workspace = workspace; self.localizer = localizer; self.close = close
        _model = StateObject(wrappedValue: NativeChatModel(service: service, workspace: workspace))
    }
    private func t(_ zh: String, _ en: String) -> String { localizer.language == .english ? en : zh }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Text(service.origin).font(.caption).textSelection(.enabled)
                Text(model.connected ? t("即時連線中", "Live updates connected") : t("即時更新離線", "Live updates offline"))
                    .font(.caption).accessibilityIdentifier("bot.native.streamStatus")
                if !model.bots.isEmpty {
                    Picker(t("助理", "Assistant"), selection: $model.selected) {
                        ForEach(model.bots) { bot in Text(bot.name).tag(Optional(bot.id)) }
                    }.onChange(of: model.selected) { _, _ in model.scheduleRefresh() }
                }
                if let error = model.error {
                    Text(error.text(english: localizer.language == .english)).foregroundStyle(.red).font(.caption).accessibilityIdentifier("bot.native.error")
                    Button(t("重試", "Retry")) { retryGeneration += 1 }
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(model.messages) { message in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(message.role == "user" ? t("你", "You") : t("助理", "Assistant")).font(.caption).foregroundStyle(.secondary)
                                Text(message.text).textSelection(.enabled)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.padding()
                }.accessibilityIdentifier("bot.native.messages")
                HStack {
                    TextField(t("輸入訊息", "Message"), text: $model.draft, axis: .vertical)
                        .textFieldStyle(.roundedBorder).accessibilityIdentifier("bot.native.draft")
                    Button(t("送出", "Send")) { Task { await model.send() } }
                        .disabled(model.sending || model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.selected == nil)
                        .accessibilityIdentifier("bot.native.send")
                }.padding(.horizontal)
            }.navigationTitle(service.name)
                .toolbar {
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
                .onAppear { if workspace.manageOnOpen { workspace.manageOnOpen = false; showManagement = true } }
                .task(id: retryGeneration) { await model.start(); await model.stream() }
        }
    }
}
#endif

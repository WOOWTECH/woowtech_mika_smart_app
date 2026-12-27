#if WOOWTECHBOT
import AssistantPersistence
import Combine
import Foundation
import WebKit

struct BotChatPresentation: Codable, Equatable {
    var title: String?
    var avatar = BotConversationAvatar()
    var draft = ""
    var updatedAt = Date()
    /// When the chat was first kept (Android `bot_ui_seen_<id>`): a draft's time and place in the history.
    var createdAt: Date?
    /// A pin given before the first save; it moves into the archive with that save.
    var pinnedAt: Date?
    var hasSavedContent: Bool { !draft.isEmpty || title != nil || !avatar.isDefault }
    var shownAt: Date { createdAt ?? updatedAt }
}

enum BotWorkspaceNotice {
    case unreadable, draftUnsaved, busy, signedOut, remoteLogoutUnconfirmed
    case notificationUnsaved, titleUnsaved, changesUnsaved, deletedMetadataUnsaved, pushCleanupUnconfirmed
    func text(_ localizer: AppLocalizer) -> String {
        let words: (String, String)
        switch self {
        case .unreadable: words = ("無法讀取服務設定；原檔保留，請解鎖後重試。", "Cannot read service settings. The original file is preserved; unlock and retry.")
        case .draftUnsaved: words = ("草稿尚未保存，請解鎖後重試。", "Draft was not saved. Unlock and try again.")
        case .busy: words = ("請先完成目前工作或保存回覆，再切換對話。", "Finish the current task or save its reply before switching conversations.")
        case .signedOut: words = ("這個服務已登出；其他服務與本機對話保留。", "This service is signed out. Other services and local chats are preserved.")
        case .remoteLogoutUnconfirmed: words = ("本機登入已清除。伺服器登出尚未確認，可在服務的裝置管理撤銷舊登入。", "Local sign-in was cleared. Server logout is unconfirmed; revoke the old sign-in in the service's device settings.")
        case .notificationUnsaved: words = ("無法保存通知開啟紀錄，請解鎖後重試。", "Could not save the notification opening record. Unlock and retry.")
        case .titleUnsaved: words = ("對話已保存，但名稱尚未同步；請重新編輯名稱。", "The conversation was saved, but its name was not synchronized. Edit its name again.")
        case .changesUnsaved: words = ("變更尚未保存，請重試。", "Changes were not saved. Try again.")
        case .deletedMetadataUnsaved: words = ("對話已刪除，但圖示與草稿清除尚未保存。", "Conversation deleted; icon and draft cleanup was not saved.")
        case .pushCleanupUnconfirmed: words = ("本機登入已清除，但舊推播註冊尚未確認撤銷；請在服務的裝置管理撤銷舊登入。", "Local sign-in was cleared, but push registration removal is unconfirmed. Revoke the old sign-in in the service's device settings.")
        }
        return localizer.language == .english ? words.1 : words.0
    }
}

struct BotWorkspaceSnapshot: Codable {
    var registry = BotServiceRegistry()
    var chats: [String: BotChatPresentation] = [:]
    var currentChat: String?
    var openedEvents: [String] = []
    // Optional preserves decoding of pre-push encrypted workspaces.
    var push: BotPushPreferences?
    /// The service shown when the app last went out of sight, kept until the user closes that screen (owner 2026-11-28,
    /// Android `BotResumeEntry` as of woow.27): reopening the app after it was closed returns there. Only the service ID.
    var resume: UUID?
    func validate() throws {
        try registry.validate()
        try push?.validate()
        guard chats.count <= 300, openedEvents.count <= 256,
              currentChat.map({ UUID(uuidString: $0) != nil }) ?? true else { throw BotServiceError.invalidData }
        for (id, chat) in chats {
            guard UUID(uuidString: id) != nil, chat.draft.utf8.count <= 128_000,
                  chat.title.map({ ConversationArchive.normalizedTitle($0) == $0 }) ?? true,
                  chat.updatedAt.timeIntervalSinceReferenceDate.isFinite else { throw BotServiceError.invalidData }
            try chat.avatar.validate()
        }
    }
}

struct BotWebChoice: Equatable {
    let sourceID: UUID
    let target: BotNotificationTarget?
}

/// Separate encrypted sidecar: neither the existing archive nor any website's
/// credentials are migrated into this file. Failed reads disable writes.
@MainActor final class BotWorkspaceStore: ObservableObject {
    static let shared = BotWorkspaceStore()
    @Published private(set) var state = BotWorkspaceSnapshot()
    @Published private(set) var available = false
    @Published var notice: BotWorkspaceNotice?
    @Published var selectedService: UUID? {
        willSet {
            if selectedService != newValue, let old = selectedService { sessions[old]?.leaveMediaScreen() }
        }
    }
    /// A selection is transient, contains no credentials, and never implies a website login.
    @Published private(set) var webChoice: BotWebChoice?
    /// Set with `selectedService` when the service's own "…" asked to open its management sheet (not persisted).
    @Published var manageOnOpen = false
    private let vault: EncryptedLearningFile?
    private var sessions: [UUID: BotWebSession] = [:]
    private var dataStores: [UUID: WKWebsiteDataStore] = [:]
    private var cleaning = Set<UUID>()
    var services: [BotServiceRecord] { state.registry.services }
    var selectableServices: [BotServiceRecord] { services.filter(\.isSelectable) }
    private let nativeKeys: any BotNativeKeyStore
    #if DEBUG
    /// Isolated tests can inspect routing without issuing a network request or receiving an invitation.
    var webNavigationForTesting: ((UUID, Bool, Bool) -> Void)?
    #endif

    init(vault: EncryptedLearningFile? = nil, nativeKeys: (any BotNativeKeyStore)? = nil) {
        let defaultKeys = LearningKeychainStore(service: "io.woowtech.assistant.woowtechbot.native-session.v1")
        #if DEBUG && targetEnvironment(simulator)
        let chosenKeys: any BotNativeKeyStore
        var invalidFixture = false
        do {
            if let service = try BotNativePairingUITestFixture.keychainService(arguments: ProcessInfo.processInfo.arguments) {
                guard nativeKeys == nil else { throw BotNativeError.storage }
                chosenKeys = LearningKeychainStore(service: service)
            } else { chosenKeys = nativeKeys ?? defaultKeys }
        } catch {
            // A malformed fixture configuration never falls back to personal storage.
            chosenKeys = LearningKeychainStore(service: "io.woowtech.assistant.native-fixture-disabled." + UUID().uuidString)
            invalidFixture = true
        }
        self.nativeKeys = chosenKeys
        if invalidFixture {
            self.vault = nil
            self.notice = .unreadable
            return
        }
        #else
        self.nativeKeys = nativeKeys ?? defaultKeys
        #endif
        let file: EncryptedLearningFile?
        do {
            if let vault { file = vault }
            else {
                let arguments = ProcessInfo.processInfo.arguments
                let location = try ConversationArchiveStore.location(arguments: arguments)
                let workspaceFile = EncryptedLearningFile(url: location.url.deletingLastPathComponent().appendingPathComponent("woowtechbot.vault"),
                    keys: LearningKeychainStore(service: location.service + ".woowtechbot"))
                #if DEBUG && targetEnvironment(simulator)
                try BotWorkspaceUITestFixture.prepare(arguments: arguments, location: location, vault: workspaceFile)
                #endif
                file = workspaceFile
            }
        } catch { file = nil }
        self.vault = file
        do {
            try reload()
            Task { await cleanRetiredProfiles() }
        } catch { notice = .unreadable }
    }

    func reload() throws {
        do {
            guard let vault else { throw BotServiceError.unavailable }
            let next = try vault.withExclusiveAccess { try vault.load(BotWorkspaceSnapshot.self) ?? BotWorkspaceSnapshot() }
            try next.validate(); state = next; available = true
        } catch { available = false; throw error }
    }

    func change(_ edit: (inout BotWorkspaceSnapshot) throws -> Void) throws {
        guard available, let vault else { throw BotServiceError.unavailable }
        let next = try vault.withExclusiveAccess {
            var next = try vault.load(BotWorkspaceSnapshot.self) ?? BotWorkspaceSnapshot()
            try next.validate(); try edit(&next); try next.validate(); try vault.save(next)
            return next
        }
        state = next
    }

    @discardableResult func add(name: String, address: String, allowLAN: Bool) throws -> UUID {
        var record = try BotServiceRecord(name: name, address: address, allowHTTPLAN: allowLAN)
        record.webProfileSelected = true
        try change { try $0.registry.add(record) }; return record.id
    }

    /// A redeemed credential is installed only after authenticated API verification.
    /// Never put the server token in workspace metadata.
    @discardableResult func installNative(_ record: BotServiceRecord, verified: BotVerifiedNativeConnection) throws -> UUID {
        guard record.policy == verified.origin, let environment = verified.credential.environmentID else { throw BotNativeError.rejected }
        guard available, let vault else { throw BotNativeError.storage }
        let credential = verified.credential
        var native = record
        native.nativePairing = true; native.nativeVerified = true
        let data = try JSONSerialization.data(withJSONObject: ["token": credential.token, "sessionID": credential.sessionID, "environmentID": environment])
        do {
            let next = try vault.withExclusiveAccess {
                var next = try vault.load(BotWorkspaceSnapshot.self) ?? BotWorkspaceSnapshot()
                try next.validate()
                // Check the actual registry and target before adding any key.
                try next.registry.add(native); try next.validate()
                guard try nativeKeys.read(id: native.profileID.uuidString) == nil else { throw BotNativeError.storage }
                do { try nativeKeys.insert(data, id: native.profileID.uuidString) }
                catch {
                    // A failed insert/readback must never erase a pre-existing
                    // item or imply that no credential reached secure storage.
                    throw BotNativeError.storageRecoveryRequired
                }
                do {
                    guard try nativeKeys.read(id: native.profileID.uuidString) == data else {
                        throw BotNativeError.storageRecoveryRequired
                    }
                    try vault.save(next)
                } catch {
                    // A thrown write is not proof that publication never happened.
                    // Remove only this new key after both stores prove no reference.
                    let original = error
                    do {
                        let observed = try vault.load(BotWorkspaceSnapshot.self) ?? BotWorkspaceSnapshot()
                        try observed.validate()
                        guard !observed.registry.services.contains(where: { $0.id == native.id || $0.profileID == native.profileID }),
                              !observed.registry.retiredProfiles.contains(native.profileID),
                              try nativeKeys.read(id: native.profileID.uuidString) == data else {
                            throw BotNativeError.storageRecoveryRequired
                        }
                        try nativeKeys.remove(id: native.profileID.uuidString)
                    } catch { throw BotNativeError.storageRecoveryRequired }
                    throw original
                }
                return next
            }
            state = next
        } catch {
            available = false; notice = .unreadable
            throw error
        }
        return native.id
    }

    /// Explicit local-only refresh before spending a one-use invitation. A failed
    /// Keychain read is not an empty store and never authorizes deletion/re-pairing.
    func prepareNativePairing() throws {
        do {
            guard let vault else { throw BotNativeError.storage }
            let next = try vault.withExclusiveAccess {
                let next = try vault.load(BotWorkspaceSnapshot.self) ?? BotWorkspaceSnapshot()
                try next.validate()
                for service in next.registry.services where service.nativePairing == true {
                    _ = try managementCredential(service)
                }
                return next
            }
            state = next; available = true
        } catch {
            available = false; notice = .unreadable
            throw BotNativeError.storage
        }
    }

    func nativeCredential(_ record: BotServiceRecord) throws -> BotNativeCredential {
        guard record.nativePairing == true else { throw BotNativeError.storage }
        do { return try BotNativeCredentialStorage.decode(nativeKeys.read(id: record.profileID.uuidString)) }
        catch { throw BotNativeError.storage }
    }

    private func managementCredential(_ record: BotServiceRecord) throws -> BotNativeCredential? {
        do {
            let data = try nativeKeys.read(id: record.profileID.uuidString)
            // Logout deliberately rotates to an empty profile and disables it.
            // Confirmed absence there is valid; a thrown read is never absence.
            if data == nil, !record.enabled, record.nativeVerified != true { return nil }
            return try BotNativeCredentialStorage.decode(data)
        } catch { throw BotNativeError.storage }
    }

    func bindNativeEnvironment(_ record: BotServiceRecord, credential: BotNativeCredential, environmentID: String) throws -> BotNativeCredential {
        guard BotNativeCredentialStorage.validEnvironment(environmentID),
              credential.environmentID == nil || credential.environmentID == environmentID else { throw BotNativeError.rejected }
        guard available, let vault else { throw BotNativeError.storage }
        return try vault.withExclusiveAccess {
            let latest = try vault.load(BotWorkspaceSnapshot.self) ?? BotWorkspaceSnapshot()
            try latest.validate()
            guard latest.registry.services.contains(where: {
                $0.id == record.id && $0.profileID == record.profileID && $0.enabled && $0.nativePairing == true && $0.policy == record.policy
            }) else { throw BotNativeError.rejected }
            let saved = try nativeCredential(record)
            guard BotNativeCredentialStorage.sameIdentity(saved, credential),
                  saved.environmentID == nil || saved.environmentID == environmentID else { throw BotNativeError.storageRecoveryRequired }
            if saved.environmentID == nil {
                let data = try JSONSerialization.data(withJSONObject: ["token": saved.token, "sessionID": saved.sessionID, "environmentID": environmentID])
                try nativeKeys.replace(data, id: record.profileID.uuidString)
                guard try nativeKeys.read(id: record.profileID.uuidString) == data else { throw BotNativeError.storageRecoveryRequired }
            }
            return BotNativeCredential(token: saved.token, sessionID: saved.sessionID, environmentID: environmentID)
        }
    }

    /// Native records select a website profile explicitly; no native credential is read.
    func openService(_ id: UUID, manage: Bool = false) {
        guard let record = selectableServices.first(where: { $0.id == id && $0.enabled }) else { return }
        if record.nativePairing == true {
            showWebChoice(record.id)
        } else {
            manageOnOpen = manage
            guard let web = session(id) else { return }
            webChoice = nil; selectedService = id
            web.openList()
        }
    }

    func showWebChoice(_ id: UUID, target: BotNotificationTarget? = nil) {
        guard services.contains(where: { $0.id == id && $0.enabled && $0.isSelectable }) else { return }
        manageOnOpen = false
        webChoice = BotWebChoice(sourceID: id, target: target)
        selectedService = id
    }

    /// Explicit restoration keeps the same isolated website profile, without a login claim.
    func restoreWebProfile(_ id: UUID) throws {
        try change { try $0.registry.selectWebProfile(id) }
    }

    func cancelWebChoice() { webChoice = nil; forgetResume(); selectedService = nil }

    /// Selection is published before any WebKit load so the media gate's
    /// isSelected closure sees the right profile throughout navigation.
    func openWebService(_ id: UUID, pairingURL: URL?) {
        guard let record = selectableServices.first(where: { $0.id == id && $0.enabled && $0.nativePairing != true }),
              let web = session(id) else { return }
        if let pairingURL, (try? BotPairingLink.validate(pairingURL.absoluteString, for: record.policy)) == nil { return }
        let choice = webChoice
        if let choice {
            guard let source = services.first(where: { $0.id == choice.sourceID && $0.enabled && $0.isSelectable }),
                  source.origin == record.origin else { return }
        }
        var notificationURL: URL?
        if let target = choice?.target {
            guard !state.openedEvents.contains(target.deduplicationKey) else { return }
            // Only the exact website profile that received a notification may
            // open its target. Never infer account identity from origin.
            if target.serviceID == id { notificationURL = try? target.url(for: record) }
            do {
                try change {
                    $0.openedEvents.append(target.deduplicationKey)
                    $0.openedEvents = Array($0.openedEvents.suffix(256))
                }
            } catch { notice = .notificationUnsaved; return }
        }
        webChoice = nil; manageOnOpen = false; selectedService = id
        #if DEBUG
        if let observe = webNavigationForTesting {
            observe(id, pairingURL != nil, notificationURL != nil); return
        }
        #endif
        if let pairingURL { web.openPairingOnce(pairingURL) }
        else if let notificationURL { web.openTarget(notificationURL) }
        else { web.openList() }
    }

    /// The service screen went out of sight without the user closing it; it stays recorded while it is open.
    func rememberResume(_ id: UUID) {
        guard state.resume != id else { return }
        try? change { $0.resume = id }
    }
    /// The user closed the service screen.
    func forgetResume() {
        guard state.resume != nil else { return }
        try? change { $0.resume = nil }
    }
    /// At launch: reopen the service the app was left on, if it is still enabled.
    /// Android BotResumeEntry: only a plain launch resumes; a notification tap does not.
    private var resumeSuppressed = false

    func suppressResume() {
        resumeSuppressed = true
        if state.resume != nil { forgetResume() }
    }

    func resumeIfNeeded() {
        guard !resumeSuppressed, let id = state.resume else { return }
        forgetResume()
        guard selectedService == nil, selectableServices.contains(where: { $0.id == id && $0.enabled }) else { return }
        showWebChoice(id)
    }

    func session(_ id: UUID) -> BotWebSession? {
        guard available, let record = selectableServices.first(where: { $0.id == id && $0.enabled && $0.nativePairing != true }) else { return nil }
        if let current = sessions[id], current.service.profileID == record.profileID { return current }
        let session = BotWebSession(service: record, dataStore: websiteDataStore(record.profileID), isSelected: { [weak self] candidate in
            guard let self, self.available, self.selectedService == record.id, self.sessions[record.id] === candidate else { return false }
            return self.services.contains { $0.id == record.id && $0.profileID == record.profileID && $0.enabled && $0.policy == record.policy }
        })
        sessions[id] = session
        return session
    }

    /// Retain one data-store object per profile, including while native push
    /// reads its cookie store. A temporary parent can disappear during an async read.
    func websiteDataStore(_ profile: UUID) -> WKWebsiteDataStore {
        if let stored = dataStores[profile] { return stored }
        let stored = WKWebsiteDataStore(forIdentifier: profile)
        dataStores[profile] = stored
        // 網路代理 (B7): Play sets the proxy on every WebView of the app, woowtechbot's service pages too; the
        // service's own native requests stay direct, as Play's woowtechbot clients do not use NetProxy.
        WebProxy.register(stored)
        return stored
    }

    func setEnabled(_ id: UUID, _ enabled: Bool) throws {
        // Disconnecting closes its screen: reopening the app no longer returns to it.
        try change { try $0.registry.setEnabled(id, enabled); if !enabled, $0.resume == id { $0.resume = nil } }
        if !enabled {
            if selectedService == id { selectedService = nil }
            sessions.removeValue(forKey: id)?.invalidate()
        }
        BotPushController.shared.schedule()
    }

    /// Commit a new identity first. Requests finishing afterwards cannot revive
    /// the old profile, even if the server is unreachable.
    func retire(_ id: UUID, remove: Bool) async throws {
        guard let record = services.first(where: { $0.id == id }) else { throw BotServiceError.stale }
        if record.nativePairing == true {
            // Locked/corrupt/missing storage must not become a destructive logout.
            var credential: BotNativeCredential?
            try change {
                guard let current = $0.registry.services.first(where: { $0.id == id }),
                      current.profileID == record.profileID, current.policy == record.policy,
                      current.nativePairing == true else { throw BotServiceError.stale }
                credential = try managementCredential(current)
                _ = try $0.registry.retire(id, remove: remove)
                if $0.resume == id { $0.resume = nil }
            }
            if selectedService == id { selectedService = nil }
            var revoked = false
            if let credential,
               let result = try? await BotNativeHTTP().request(origin: record.policy, path: "/api/auth/logout", method: "POST",
                                                                body: Data("{}".utf8), token: credential.token),
               let body = try? JSONSerialization.jsonObject(with: result) as? [String: Any] {
                revoked = body["ok"] as? Bool == true
            }
            await cleanRetiredProfiles()
            notice = state.registry.retiredProfiles.contains(record.profileID) ? .changesUnsaved : (revoked ? .signedOut : .remoteLogoutUnconfirmed)
            return
        }
        let dataStore = websiteDataStore(record.profileID)
        try change { _ = try $0.registry.retire(id, remove: remove); if $0.resume == id { $0.resume = nil } }
        if selectedService == id { selectedService = nil }
        sessions.removeValue(forKey: id)?.invalidate()
        let cookies = await dataStore.httpCookieStore.allCookies()
        let pushRevoked = await BotPushController.shared.retire(record, cookies: cookies)
        await dataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        let revoked = await BotRemoteLogout.revoke(record, cookies: cookies)
        notice = !pushRevoked ? .pushCleanupUnconfirmed : (revoked ? .signedOut : .remoteLogoutUnconfirmed)
        await cleanRetiredProfiles()
    }

    func cleanRetiredProfiles() async {
        for id in state.registry.retiredProfiles where !cleaning.contains(id) {
            cleaning.insert(id)
            dataStores.removeValue(forKey: id)
            do {
                try nativeKeys.remove(id: id.uuidString)
                try await WKWebsiteDataStore.remove(forIdentifier: id)
                try change { $0.registry.acknowledgeRemoval(id) }
            } catch { /* In-use profiles remain queued for the next process. */ }
            cleaning.remove(id)
        }
    }

    func presentation(_ id: String) -> BotChatPresentation { state.chats[id] ?? .init() }
    func saveDraft(_ id: String, text: String) throws {
        guard presentation(id).draft != text || state.currentChat != id else { return }
        try change {
            var chat = $0.chats[id] ?? .init(); chat.draft = text; chat.updatedAt = Date()
            if chat.createdAt == nil { chat.createdAt = chat.updatedAt }
            $0.chats[id] = chat; $0.currentChat = id
            // Blank untouched chats have no recoverable content. Keeping one
            // for every New tap would eventually exhaust the sidecar's bound.
            // A pin stays until the first save takes it.
            $0.chats = $0.chats.filter { $0.value.hasSavedContent || $0.value.pinnedAt != nil }
        }
    }
    func savePresentation(_ id: String, title: String?, avatar: BotConversationAvatar) throws {
        try change {
            var chat = $0.chats[id] ?? .init(); chat.title = title; chat.avatar = avatar
            if chat.createdAt == nil { chat.createdAt = Date() }
            $0.chats[id] = chat
        }
    }
    func setDraftPinned(_ id: String, _ pinned: Bool) throws {
        guard (presentation(id).pinnedAt != nil) != pinned else { return }
        try change {
            var chat = $0.chats[id] ?? .init(); chat.pinnedAt = pinned ? Date() : nil
            if chat.createdAt == nil { chat.createdAt = Date() }
            $0.chats[id] = chat
        }
    }
    func forgetChat(_ id: String) throws {
        try change {
            $0.chats.removeValue(forKey: id)
            if $0.currentChat == id { $0.currentChat = nil }
        }
    }

    /// A notification tap requests an explicit profile choice. Payloads contain
    /// IDs, never URLs, commands, model text or credentials.
    @discardableResult func openNotificationTarget(_ target: BotNotificationTarget) -> Bool {
        guard !state.openedEvents.contains(target.deduplicationKey),
              let record = selectableServices.first(where: { $0.id == target.serviceID && $0.enabled }),
              (try? target.url(for: record)) != nil else { return false }
        showWebChoice(record.id, target: target)
        return true
    }
}

private final class BotRemoteLogout: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }

    static func revoke(_ service: BotServiceRecord, cookies: [HTTPCookie]) async -> Bool {
        let url = service.policy.url.appendingPathComponent("api/auth/logout")
        let relevant = cookies.filter {
            let domain = $0.domain.hasPrefix(".") ? String($0.domain.dropFirst()) : $0.domain
            let host = url.host ?? ""
            let pathMatches = url.path == $0.path || url.path.hasPrefix($0.path.hasSuffix("/") ? $0.path : $0.path + "/")
            return (host == domain || host.hasSuffix("." + domain)) && pathMatches &&
                (!$0.isSecure || url.scheme == "https") && ($0.expiresDate.map { $0 > Date() } ?? true)
        }
        guard !relevant.isEmpty else { return false }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil; configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 15; configuration.timeoutIntervalForResource = 20
        let session = URLSession(configuration: configuration, delegate: BotRemoteLogout(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url); request.httpMethod = "POST"
        request.setValue(service.origin, forHTTPHeaderField: "Origin")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (key, value) in HTTPCookie.requestHeaderFields(with: relevant) { request.setValue(value, forHTTPHeaderField: key) }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  response.url == url else { return false }
            if http.statusCode == 204 { return true }
            var data = Data()
            for try await byte in bytes { guard data.count < 4096 else { return false }; data.append(byte) }
            return (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["ok"] as? Bool == true
        } catch { return false }
    }
}
#endif

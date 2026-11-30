#if WOOWTECHBOT
import AssistantPersistence
import Combine
import CryptoKit
import FirebaseCore
import FirebaseMessaging
import OSLog
import UIKit
import UserNotifications
import WebKit

enum BotPushStatus {
    case off, unavailable, permission, simulator, waitingAPNs, checking, signIn, httpsRequired
    case serverNotReady, registered, retry, cleanupPending, signInUnavailable
    /// `overall`: the switch row, about every service (Android's bot_push sentences); otherwise one service's row.
    func text(_ localizer: AppLocalizer, overall: Bool = false) -> String {
        let value: (String, String)
        switch self {
        case .off: value = ("機器人通知已關閉。", "Bot notifications are off.")
        case .unavailable:
            value = ("此版本尚未提供這個應用程式專用的 Firebase 設定，無法使用推播通知。",
                     "Notifications are unavailable in this build. This app’s own Firebase configuration has not been supplied.")
        case .permission: value = ("請在 iOS 設定允許通知後繼續。", "Allow notifications in iOS settings to continue.")
        case .simulator: value = ("請在實機驗收 APNs 推播", "Verify APNs push on a physical device")
        case .waitingAPNs: value = ("正在連接通知服務", "Connecting to the notification service")
        case .checking: value = ("通知註冊或移除尚待完成。", "Notification registration or removal is pending.")
        case .signIn: value = ("請先在此服務配對或登入", "Pair or sign in to this service first")
        case .signInUnavailable: value = ("暫時無法讀取登入狀態，請開啟服務後重試", "Cannot read sign-in yet; open the service and retry")
        case .httpsRequired: value = ("遠端推播需要 HTTPS 服務", "Remote push requires an HTTPS service")
        case .serverNotReady:
            value = overall ? ("推播尚未就緒：配對服務的通知註冊整合尚未提供。",
                               "Push delivery is not ready: the paired service registration integration is not available yet.")
                            : ("服務尚未提供 iOS 推播", "This service is not ready for iOS push")
        case .registered: value = ("註冊已確認，尚未驗證通知送達。", "Registration acknowledged. Delivery has not been verified.")
        case .retry: value = Self.retrySentence
        case .cleanupPending:
            value = overall ? Self.retrySentence : ("舊推播註冊尚未確認撤銷", "Previous push registration removal is unconfirmed")
        }
        return localizer.language == .english ? value.1 : value.0
    }
    private static let retrySentence = ("通知註冊檢查或更新尚未完成，既有紀錄已保留。請確認網路後重試。",
        "Could not finish checking or updating notification registrations. Existing records are retained. Check your connection and retry.")
}

/// The existing notification-center delegate remains the sole delegate. Firebase
/// swizzling and automatic token generation are disabled in the Bot-only plist.
@MainActor final class BotPushController: NSObject, ObservableObject, MessagingDelegate {
    static let shared = BotPushController()
    @Published private(set) var status: BotPushStatus = .off
    @Published private(set) var services: [UUID: BotPushStatus] = [:]
    private var worker: Task<Void, Never>?
    private var needsRefresh = false
    private var retiring = false
    private var epoch = UUID()
    private var apnsReady = false
    private var authorized: [UUID: BotPushSession] = [:]
    private var workspace: BotWorkspaceStore { .shared }
    var optedIn: Bool { workspace.state.push?.enabled == true }
    var pendingCleanup: Int { workspace.state.push?.registrations.filter { !$0.acknowledged }.count ?? 0 }
    /// The language each registration carries, so the push relay writes the notification in the app's language.
    private(set) var locale = "zh-TW"
    /// What the notification service extension reads to show the bot and an excerpt (owner 2026-11-28, Android woow.26):
    /// one item per service whose registration the server acknowledged, in the access group shared with the extension.
    private let previews: BotPushPreviewKeychain? = (Bundle.main.object(forInfoDictionaryKey: "WoowBotPreviewAccessGroup") as? String)
        .flatMap { $0.hasPrefix("$(") || $0.isEmpty ? nil : BotPushPreviewKeychain(accessGroup: $0) }
    /// A new interface language registers again, as smart re-registers its token string.
    func setInterfaceLanguage(english: Bool) {
        registerCategories(english: english)
        let next = english ? "en" : "zh-TW"
        guard next != locale else { return }
        locale = next
        if optedIn { schedule() }
    }

    /// What iOS shows instead of a notification's text while previews are hidden (Settings > Notifications > Show
    /// Previews): the relay's generic sentence, as Android's public version on a locked screen. The extension sets the
    /// category from the reason.
    private func registerCategories(english: Bool) {
        UNUserNotificationCenter.current().getNotificationCategories { existing in
            let ours = ["finished", "attention", "failed"].map { reason in
                UNNotificationCategory(identifier: BotPushPreviewText.category(reason: reason), actions: [], intentIdentifiers: [],
                                       hiddenPreviewsBodyPlaceholder: BotPushPreviewText.generic(reason: reason, english: english), options: [])
            }
            UNUserNotificationCenter.current().setNotificationCategories(Set(existing.filter { !$0.identifier.hasPrefix("woowtechbot.") } + ours))
        }
    }

    /// This build carries the app's own Firebase settings (Android `controller.configured`), checked without starting
    /// Firebase: the switch row says so before the person opts in. Each app names its own Firebase iOS app in
    /// `WoowFirebaseAppID` (project.yml's WOOW_FIREBASE_APP_ID); without one, or with another app's configuration,
    /// Firebase is never configured.
    static let isConfigurable: Bool = firebaseOptions() != nil
    private static func firebaseOptions() -> FirebaseOptions? {
        guard let appID = Bundle.main.object(forInfoDictionaryKey: "WoowFirebaseAppID") as? String,
              !appID.isEmpty, !appID.hasPrefix("$("),
              let path = Bundle.main.path(forResource: "GoogleService-Info", ofType: "plist"),
              let options = FirebaseOptions(contentsOfFile: path),
              options.projectID == "woowtech-assistant", options.gcmSenderID == "795023111689",
              options.googleAppID == appID,
              Bundle.main.bundleIdentifier == options.bundleID else { return nil }
        return options
    }

    private func configure() -> Bool {
        if FirebaseApp.app() != nil { return true }
        guard let options = Self.firebaseOptions() else { return false }
        FirebaseApp.configure(options: options)
        Messaging.messaging().isAutoInitEnabled = false
        Messaging.messaging().delegate = self
        return true
    }

    /// Android: turning on asks the system first; consent is kept only once notifications are allowed. Denied before,
    /// the switch stays off and the person allows notifications in iOS Settings.
    func setOptIn(_ enabled: Bool) {
        guard enabled else { store(false); return }
        Task {
            let center = UNUserNotificationCenter.current()
            switch await center.notificationSettings().authorizationStatus {
            case .denied: status = .off; return
            case .notDetermined:
                let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
                guard granted else { status = .off; return }
            default: break
            }
            store(true)
        }
    }
    private func store(_ enabled: Bool) {
        do {
            try workspace.change {
                var push = $0.push ?? BotPushPreferences(); push.enabled = enabled; $0.push = push
            }
        } catch { status = .retry; return }
        invalidate()
        if enabled { status = .checking }
        schedule()
    }

    /// Synchronously revoke cached eligibility before an asynchronous retry.
    func invalidate() { epoch = UUID(); authorized = [:] }
    /// Nothing registers, checks or unregisters while bot push is off (the App Store app until the push relay is live).
    func schedule() {
        guard AppEditionFeatures.botPush else { return }
        invalidate(); needsRefresh = true
        guard worker == nil, !retiring else { return }
        worker = Task { [weak self] in
            guard let self else { return }
            while self.needsRefresh && !Task.isCancelled {
                self.needsRefresh = false
                await self.reconcile()
            }
            self.worker = nil
        }
    }

    func didRegisterAPNs(_ token: Data) {
        guard optedIn, configure() else { return }
        Messaging.messaging().apnsToken = token; apnsReady = true; schedule()
    }
    func didFailAPNs() { apnsReady = false; invalidate(); status = .retry }
    nonisolated func messaging(_ messaging: Messaging, didReceiveRegistrationToken fcmToken: String?) {
        // Never persist/log the callback token; fetch the current token in the serialized worker.
        Task { @MainActor in if self.optedIn { self.schedule() } }
    }

    private func reconcile() async {
        guard workspace.available else { status = .retry; return }
        let generation = epoch
        status = .checking
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        guard generation == epoch else { return }
        let permission = [.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus)
        let enabled = optedIn && permission
        let retainedRecords = workspace.services.filter(\.enabled)
        let records = workspace.selectableServices.filter(\.enabled)
        services = Dictionary(uniqueKeysWithValues: records.map { ($0.id, enabled ? .checking : (optedIn ? .permission : .off)) })
        var cleanupOK = true
        for entry in workspace.state.push?.registrations ?? [] {
            // Hiding an old record is not a sign-out or a request to revoke it.
            let retained = enabled && retainedRecords.contains { $0.id == entry.service.id && $0.profileID == entry.service.profileID && $0.origin == entry.service.origin }
            if !retained {
                do { try await revoke(entry, cookies: nil) }
                catch { cleanupOK = false; services[entry.service.id] = .cleanupPending }
            }
            guard generation == epoch, !Task.isCancelled else { return }
        }
        guard enabled else {
            previews?.deleteAll()
            UIApplication.shared.unregisterForRemoteNotifications(); apnsReady = false
            #if !targetEnvironment(simulator)
            if FirebaseApp.app() != nil {
                Messaging.messaging().isAutoInitEnabled = false
                do { try await Messaging.messaging().deleteToken() }
                catch { cleanupOK = false; BotPushDiagnostics.failure(error, stage: "delete-token") }
            }
            #endif
            status = cleanupOK ? (optedIn ? .permission : .off) : .cleanupPending
            return
        }
        #if !targetEnvironment(simulator)
        guard configure() else {
            services = Dictionary(uniqueKeysWithValues: records.map { ($0.id, .unavailable) })
            status = .unavailable; return
        }
        #endif
        // Discovery is useful on simulators, but simulator injection is never reported as FCM delivery.
        // Services are asked side by side, each within its own time limit (BotPushHTTP), so one unreachable service holds
        // back the others by seconds, not by the sum of every timeout (Android woow.26: two unreachable PaaS labs).
        // The existing registration contract requires a website cookie. A
        // native bearer session has no such cookie and needs its own backend
        // authorization contract; do not try to register it as a web session.
        let https = records.filter { $0.origin.hasPrefix("https://") && $0.nativePairing != true }
        for service in records where service.nativePairing == true { services[service.id] = .serverNotReady }
        for service in records where !service.origin.hasPrefix("https://") { services[service.id] = .httpsRequired }
        let found = await withTaskGroup(of: (UUID, Result<BotPushSession, Error>).self) { group in
            for service in https {
                group.addTask { @MainActor in
                    do { return (service.id, .success(try await BotPushSession.discover(service))) }
                    catch { return (service.id, .failure(error)) }
                }
            }
            var results: [UUID: Result<BotPushSession, Error>] = [:]
            for await (id, result) in group { results[id] = result }
            return results
        }
        guard generation == epoch, !Task.isCancelled else { return }
        var ready: [BotPushSession] = []
        for service in https {
            do {
                guard let result = found[service.id] else { continue }
                let connection = try result.get()
                let current = await connection.current(in: workspace)
                guard generation == epoch, !Task.isCancelled else { return }
                guard current else { services[service.id] = .retry; continue }
                services[service.id] = connection.discovery.ready ? .waitingAPNs : .serverNotReady
                if connection.discovery.ready { ready.append(connection) }
            } catch BotPushFailure.signIn { services[service.id] = .signIn }
            catch BotPushFailure.cookieTimeout { services[service.id] = .signInUnavailable }
            catch BotServiceError.invalidData { services[service.id] = .serverNotReady }
            catch { services[service.id] = .retry; BotPushDiagnostics.failure(error, stage: "discovery") }
            guard generation == epoch, !Task.isCancelled else { return }
        }
        #if targetEnvironment(simulator)
        status = .simulator
        return
        #else
        // Android: no paired service ready (none at all included) is "not ready", with its retry row.
        guard !ready.isEmpty else { status = .serverNotReady; return }
        guard apnsReady else {
            UIApplication.shared.registerForRemoteNotifications(); status = .waitingAPNs; return
        }
        do {
            let token = try await Messaging.messaging().token()
            guard generation == epoch, optedIn, !Task.isCancelled else { return }
            let digest = SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
            for connection in ready {
                let service = connection.service
                do {
                    let current = await connection.current(in: workspace)
                    guard generation == epoch, !Task.isCancelled else { return }
                    guard current else { services[service.id] = .retry; continue }
                    let old = workspace.state.push?.registrations ?? []
                    if old.contains(where: { $0.service.id == service.id && $0.identity != connection.discovery.identity }) {
                        services[service.id] = .cleanupPending; cleanupOK = false; continue
                    }
                    let entry = BotPushRegistration(service: service, identity: connection.discovery.identity, tokenDigest: digest)
                    // Persist ambiguity before making a request. Network errors never erase this ledger.
                    try save(entry)
                    let body = try BotPushDiscovery.registrationBody(serviceID: service.id, token: token, locale: locale)
                    let data = try await connection.request(method: "PUT", path: BotPushDiscovery.devicePath, body: body)
                    let stillCurrent = await connection.current(in: workspace)
                    guard generation == epoch, !Task.isCancelled else { return }
                    guard stillCurrent else { services[service.id] = .retry; continue }
                    try BotPushDiscovery.validateAcknowledgement(data, serviceID: service.id)
                    var confirmed = entry; confirmed.acknowledged = true; try save(confirmed)
                    authorized[service.id] = connection; services[service.id] = .registered
                    // Only now may the extension read this service's previews, with this verified session.
                    if let credential = try? BotPushPreviewCredential(serviceId: service.id, origin: service.origin, cookie: connection.cookie,
                                                                      sessionId: connection.discovery.sessionID, locale: locale) {
                        try? previews?.save(credential)
                    }
                } catch {
                    // One deployment's timeout or rejected ACK must not prevent
                    // the other independently authenticated services from registering.
                    services[service.id] = .retry
                    BotPushDiagnostics.failure(error, stage: "register")
                }
            }
            guard generation == epoch, !Task.isCancelled else { return }
            status = !cleanupOK ? .cleanupPending : (authorized.count == ready.count ? .registered : .retry)
        } catch { status = .retry }
        #endif
    }

    private func save(_ registration: BotPushRegistration) throws {
        try workspace.change {
            var push = $0.push ?? BotPushPreferences()
            push.registrations.removeAll { $0.identity == registration.identity }
            push.registrations.append(registration); $0.push = push
        }
    }
    private func revoke(_ entry: BotPushRegistration, cookies: [HTTPCookie]?) async throws {
        // No more previews for it, whether or not the server answers.
        previews?.delete(entry.service.id)
        let connection = try await BotPushSession.discover(entry.service, cookies: cookies)
        guard connection.discovery.identity == entry.identity else { throw BotPushFailure.stale }
        let path = BotPushDiscovery.devicePath + "?serviceId=" + entry.service.id.uuidString.lowercased()
        let data = try await connection.request(method: "DELETE", path: path)
        try BotPushDiscovery.validateAcknowledgement(data, serviceID: nil)
        try workspace.change { $0.push?.registrations.removeAll { $0.identity == entry.identity } }
    }

    /// Uses the ORIGINAL cookie snapshot before website data is removed. No new
    /// profile may acknowledge cleanup of a retired identity.
    func retire(_ service: BotServiceRecord, cookies: [HTTPCookie]) async -> Bool {
        previews?.delete(service.id)
        retiring = true; invalidate(); worker?.cancel()
        await worker?.value; worker = nil
        defer { retiring = false; schedule() }
        var complete = true
        for entry in workspace.state.push?.registrations.filter({ $0.service.profileID == service.profileID }) ?? [] {
            do { try await revoke(entry, cookies: cookies) } catch { complete = false }
        }
        let center = UNUserNotificationCenter.current()
        let own = await center.deliveredNotifications().filter {
            Self.target($0.request.content.userInfo)?.serviceID == service.id
        }.map { $0.request.identifier }
        center.removeDeliveredNotifications(withIdentifiers: own)
        return complete
    }

    static func target(_ info: [AnyHashable: Any]) -> BotNotificationTarget? {
        if let fields = info["woowtechbot"] as? [String: String] { return try? .init(fields: fields) }
        // FCM data values must be strings. Its reserved outer metadata is not routing input.
        if let text = info["woowtechbot"] as? String, text.utf8.count <= 2048,
           let fields = try? JSONDecoder().decode([String: String].self, from: Data(text.utf8)) {
            return try? .init(fields: fields)
        }
        return nil
    }
    func mayPresent(_ info: [AnyHashable: Any]) async -> Bool {
        let generation = epoch
        guard optedIn, let target = Self.target(info), let connection = authorized[target.serviceID],
              await connection.current(in: workspace), generation == epoch, optedIn else { return false }
        return true
    }
    /// Android BotPushTapEntry (Q1): the tap opens the conversation at once, offline or signed out too; the website
    /// asks for a sign-in itself. The target holds IDs only and authorizes nothing, so only local checks run: the
    /// service still exists and is on, the target is well formed (BotNotificationTarget), and each event opens once.
    func open(_ info: [AnyHashable: Any]) async {
        guard AppEditionFeatures.botPush, let target = Self.target(info),
              workspace.selectableServices.contains(where: { $0.id == target.serviceID && $0.enabled }) else { return }
        // A tap that started the app opens its conversation, not the service shown when the app was last closed.
        workspace.suppressResume()
        _ = workspace.openNotificationTarget(target)
    }
}

private enum BotPushFailure: Error { case signIn, stale, transport, oversize, cookieTimeout, http(Int) }

private enum BotPushDiagnostics {
    static let log = Logger(subsystem: "io.woowtech.assistant.bot", category: "BotPush")
    static func failure(_ error: Error, stage: String) {
        // Only internal categories and numeric codes: never an error description,
        // URL, cookie, registration token, account or server response body.
        let category = (error as? BotPushFailure).map { String(describing: $0) }
            ?? (error is URLError ? "connection" : "other")
        log.error("\(stage, privacy: .public): \(category, privacy: .public), code \((error as NSError).code)")
    }
}

/// Cookies are process-only, captured from one WKWebsiteDataStore. The transport
/// has no shared cookie jar, redirect following, cache, token logging or URL from a server.
@MainActor private struct BotPushSession {
    let service: BotServiceRecord
    let cookie: String
    let discovery: BotPushDiscovery
    static func discover(_ service: BotServiceRecord, cookies suppliedCookies: [HTTPCookie]? = nil) async throws -> Self {
        guard service.origin.hasPrefix("https://") else { throw BotPushFailure.signIn }
        let cookies: [HTTPCookie]
        if let supplied = suppliedCookies { cookies = supplied }
        else {
            let workspace = BotWorkspaceStore.shared
            let known = workspace.services.contains { $0.id == service.id && $0.profileID == service.profileID && $0.origin == service.origin }
                || workspace.state.registry.retiredProfiles.contains(service.profileID)
            guard known else { throw BotPushFailure.signIn }
            cookies = try await BotPushCookieRead.read(workspace.websiteDataStore(service.profileID))
        }
        let cookie = try capture(service, cookies: cookies)
        let data = try await BotPushHTTP.send(service: service, cookie: cookie, sessionID: nil,
            method: "GET", path: "/api/auth/session", body: nil)
        return try Self(service: service, cookie: cookie, discovery: BotPushDiscovery(data: data, service: service))
    }
    static func capture(_ service: BotServiceRecord, cookies: [HTTPCookie]) throws -> String {
        func header(_ path: String) -> String {
            let host = service.policy.url.host ?? ""
            return cookies.filter {
                let domain = $0.domain.hasPrefix(".") ? String($0.domain.dropFirst()) : $0.domain
                return (host == domain || ($0.domain.hasPrefix(".") && host.hasSuffix("." + domain))) &&
                    ($0.expiresDate.map { $0 > Date() } ?? true) &&
                    (path == $0.path || path.hasPrefix($0.path.hasSuffix("/") ? $0.path : $0.path + "/"))
            }.sorted { ($0.name, $0.path, $0.value) < ($1.name, $1.path, $1.value) }
                .map { $0.name + "=" + $0.value }.joined(separator: "; ")
        }
        let value = header("/api/auth/session")
        // Scalars, not Characters: "\r\n" is one Character, so `contains("\n")` would miss it.
        guard !value.isEmpty, value.utf8.count <= 16384, value == header(BotPushDiscovery.devicePath),
              !value.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" }) else { throw BotPushFailure.signIn }
        return value
    }
    func current(in workspace: BotWorkspaceStore) async -> Bool {
        guard workspace.available, workspace.services.contains(where: {
            $0.id == service.id && $0.enabled && $0.profileID == service.profileID && $0.origin == service.origin
        }) else { return false }
        guard let cookies = try? await BotPushCookieRead.read(workspace.websiteDataStore(service.profileID)) else { return false }
        return workspace.available && workspace.services.contains(where: {
            $0.id == service.id && $0.enabled && $0.profileID == service.profileID && $0.origin == service.origin
        }) && (try? Self.capture(service, cookies: cookies)) == cookie
    }
    func request(method: String, path: String, body: Data? = nil) async throws -> Data {
        try await BotPushHTTP.send(service: service, cookie: cookie, sessionID: discovery.sessionID, method: method, path: path, body: body)
    }
}

@MainActor private final class BotPushCookieRead {
    private var completion: CheckedContinuation<[HTTPCookie], Error>?
    private init(_ completion: CheckedContinuation<[HTTPCookie], Error>) { self.completion = completion }
    private func finish(_ result: Result<[HTTPCookie], Error>) {
        guard let completion else { return }; self.completion = nil
        completion.resume(with: result)
    }
    static func read(_ store: WKWebsiteDataStore) async throws -> [HTTPCookie] {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { completion in
            let pending = BotPushCookieRead(completion)
            let timeout = Task { @MainActor in
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled else { return }
                BotPushDiagnostics.log.error("cookie read timed out")
                pending.finish(.failure(BotPushFailure.cookieTimeout))
            }
            store.httpCookieStore.getAllCookies { cookies in
                // WebKit delivers this callback on MainActor. Resume directly;
                // an extra unstructured task needlessly delays the completion.
                withExtendedLifetime(store) {}
                BotPushDiagnostics.log.debug("cookie read callback received")
                timeout.cancel(); pending.finish(.success(cookies))
            }
        }
    }
}

private final class BotPushHTTP: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private actor RetryWindow {
        var until: [String: Date] = [:]
        func check(_ origin: String) throws {
            if let date = until[origin], date > Date() { throw BotPushFailure.transport }
        }
        func limit(_ origin: String, seconds: TimeInterval) { until[origin] = Date().addingTimeInterval(max(30, min(seconds, 86400))) }
    }
    private static let retryWindow = RetryWindow()
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    static func send(service: BotServiceRecord, cookie: String, sessionID: String?, method: String, path: String, body: Data?) async throws -> Data {
        let valid = (method == "GET" && ["/api/auth/session", BotPushDiscovery.devicePath].contains(path)) ||
            (method == "PUT" && path == BotPushDiscovery.devicePath) ||
            (method == "DELETE" && path == BotPushDiscovery.devicePath + "?serviceId=" + service.id.uuidString.lowercased())
        guard valid, service.origin.hasPrefix("https://"), let url = URL(string: service.origin + path), service.policy.allows(url) else { throw BotPushFailure.transport }
        try await retryWindow.check(service.origin)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil; configuration.urlCache = nil; configuration.httpShouldSetCookies = false
        // Each kind of request bounds its own time, as Android woow.26: an unreachable service answers discovery within 8 s.
        let discovery = path == "/api/auth/session"
        configuration.timeoutIntervalForRequest = discovery ? 8 : 20; configuration.timeoutIntervalForResource = discovery ? 8 : 25
        let session = URLSession(configuration: configuration, delegate: BotPushHTTP(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url); request.httpMethod = method; request.httpBody = body
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        request.setValue(service.origin, forHTTPHeaderField: "Origin")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Mozilla/5.0 WOOWTECH-Assistant-iOS", forHTTPHeaderField: "User-Agent")
        if let sessionID { request.setValue(sessionID, forHTTPHeaderField: "X-Woowtech-Session-Id") }
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse else { throw BotPushFailure.transport }
        if response.statusCode == 429 {
            await retryWindow.limit(service.origin, seconds: TimeInterval(response.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 30)
        }
        if [401, 403].contains(response.statusCode) { throw BotPushFailure.signIn }
        guard response.statusCode == 200 else { throw BotPushFailure.http(response.statusCode) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 65536 else { throw BotPushFailure.oversize }
            data.append(byte)
        }
        return data
    }
}
#endif

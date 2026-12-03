#if DEBUG && targetEnvironment(simulator) && WOOWTECHBOT
import AssistantBrowser
import AssistantPersistence
import Combine
import CryptoKit
import Security
import SwiftUI
import WebKit

/// Integration must gate app/delegate startup AND BotWebSession's push callbacks
/// on requested(), even when namespace() rejects malformed fixture intent.
/// Only local HTML is loaded. No server, authentication, TLS or OS-failure proof.
enum BotWebProfileRestartFixture {
    static let flag = "-UITestBotWebProfileRestart"
    static func requested(_ args: [String]) -> Bool { args.contains { $0.hasPrefix(flag) } }
    static func namespace(_ args: [String]) -> UUID? {
        let required = [flag, "-UITestMode", "-UITestNamespace"]
        guard required.allSatisfy({ wanted in args.filter { $0 == wanted }.count == 1 }),
              !args.contains(where: { $0.hasPrefix("-Live") }),
              !args.contains(where: { $0.hasPrefix("-UITest") && !required.contains($0) }),
              let index = args.firstIndex(of: "-UITestNamespace"), args.indices.contains(index + 1),
              let id = UUID(uuidString: args[index + 1]),
              id.uuidString.lowercased() == args[index + 1].lowercased() else { return nil }
        return id
    }
}

/// Real Keychain operations, with counts ONLY for calls made by the product
/// workspace. Setup and verification use a separate adapter to the same service.
private final class ProfileRestartNativeKeys: BotNativeKeyStore {
    let storage: LearningKeychainStore
    private(set) var reads = 0
    private(set) var mutations = 0
    init(service: String) { storage = LearningKeychainStore(service: service) }
    func read(id: String) throws -> Data? { reads += 1; return try storage.read(id: id) }
    func insert(_ data: Data, id: String) throws { mutations += 1; try storage.insert(data, id: id) }
    func replace(_ data: Data, id: String) throws { mutations += 1; try storage.replace(data, id: id) }
    func remove(id: String) throws { mutations += 1; try storage.remove(id: id) }
    func removeAll(except id: String) throws { mutations += 1; try storage.removeAll(except: id) }
}

@MainActor private final class ProfileRestartModel: ObservableObject {
    enum Failure: String, Error {
        case arguments, storage, identity, native, navigation, website, cleanup
        case navigationRejected, navigationFailed, navigationDeadline
    }
    let namespace: UUID
    let process = "pid=\(ProcessInfo.processInfo.processIdentifier);boot=\(UUID().uuidString)"
    let origin: String
    let root: URL
    let vaultKeys: LearningKeychainStore
    let nativeKeys: ProfileRestartNativeKeys
    let expected: [BotServiceRecord]
    private let credential: Data
    private var vault: EncryptedLearningFile
    private var store: BotWorkspaceStore?
    private var sessions: [String: BotWebSession] = [:]
    private var baseline: Data?
    private var selected: String?
    private weak var container: UIView?
    @Published private(set) var status = "STARTING"
    @Published private(set) var identity = "UNSEEDED"
    @Published private(set) var website = "UNREAD"
    @Published private(set) var audit = "UNREAD"
    @Published private(set) var navigation = "UNREAD"
    @Published private(set) var busy = false
    @Published private(set) var seeded = false
    private var started = false

    init(namespace: UUID) throws {
        guard BotWebProfileRestartFixture.namespace(ProcessInfo.processInfo.arguments) == namespace else {
            throw Failure.arguments
        }
        self.namespace = namespace
        let fixtureOrigin = "https://web-profile-" + namespace.uuidString.lowercased() + ".example.invalid"
        origin = fixtureOrigin
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw Failure.storage
        }
        root = support.appendingPathComponent("BotWebProfileRestart", isDirectory: true)
            .appendingPathComponent(namespace.uuidString, isDirectory: true)
        let service = "io.woowtech.assistant.web-profile-restart." + namespace.uuidString
        vaultKeys = LearningKeychainStore(service: service + ".vault")
        nativeKeys = ProfileRestartNativeKeys(service: service + ".native")
        vault = EncryptedLearningFile(url: root.appendingPathComponent("workspace.vault"), keys: vaultKeys)
        // Deterministic, namespace-derived UUIDs allow scoped cleanup even after
        // partial setup. Existing records are validated, never regenerated on disk.
        let rows: [[String: Any]] = ["A", "B", "native"].map { role in
            var row: [String: Any] = [
                "id": Self.identifier(namespace, "service." + role).uuidString,
                "profileID": Self.identifier(namespace, "profile." + role).uuidString,
                "name": "Restart fixture " + role, "origin": fixtureOrigin,
                "allowHTTPLAN": false, "enabled": true
            ]
            if role == "native" { row["nativePairing"] = true; row["nativeVerified"] = true }
            else { row["webProfileSelected"] = true }
            return row
        }
        expected = try JSONDecoder().decode([BotServiceRecord].self, from: JSONSerialization.data(withJSONObject: rows))
        credential = try JSONSerialization.data(withJSONObject: [
            "token": "omb_sess_" + namespace.uuidString.replacingOccurrences(of: "-", with: "").lowercased() + String(repeating: "x", count: 11),
            "sessionID": Self.identifier(namespace, "synthetic.session").uuidString,
            "environmentID": "synthetic-" + namespace.uuidString
        ], options: [.sortedKeys])
        _ = try BotNativeCredentialStorage.decode(credential)
    }

    private static func identifier(_ namespace: UUID, _ role: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data(("BotWebProfileRestart/" + namespace.uuidString + "/" + role).utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x80 // UUID version 8: namespace-derived SHA-256.
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    func start() {
        guard !started else { return }; started = true
        perform {
            let saved = try self.vault.withExclusiveAccess { try self.vault.load(BotWorkspaceSnapshot.self) }
            // Validate before constructing the product store: its initializer
            // schedules retired-profile cleanup, which must never see foreign IDs.
            if let saved, !self.isExpected(saved) { throw Failure.identity }
            self.store = BotWorkspaceStore(vault: self.vault, nativeKeys: self.nativeKeys)
            guard self.store?.available == true else { throw Failure.storage }
            if saved != nil {
                self.baseline = try Data(contentsOf: self.root.appendingPathComponent("workspace.vault"))
                try self.checkNativeAndRegistry()
                self.seeded = true
                self.status = "RESTORED"
            } else { self.status = "EMPTY" }
        }
    }

    func seed() {
        perform {
            guard !self.seeded, let store = self.store, store.available,
                  try self.vault.withExclusiveAccess({ try self.vault.load(BotWorkspaceSnapshot.self) }) == nil else {
                throw Failure.storage
            }
            for record in self.expected {
                guard try self.nativeKeys.storage.read(id: record.profileID.uuidString) == nil else { throw Failure.native }
            }
            // Explicit setup only. No writes to native credentials or website
            // state occur on launch, selection, checkpoint, or verification.
            try self.nativeKeys.storage.insert(self.credential, id: self.expected[2].profileID.uuidString)
            try store.change { snapshot in
                guard snapshot.registry.services.isEmpty else { throw Failure.storage }
                for record in self.expected { try snapshot.registry.add(record) }
            }
            self.baseline = try Data(contentsOf: self.root.appendingPathComponent("workspace.vault"))
            try self.checkNativeAndRegistry()
            self.seeded = true
            self.status = "SEEDED"
        }
    }

    func select(_ role: String) {
        perform {
            guard let store = self.store, self.seeded,
                  let index = ["A", "B"].firstIndex(of: role) else { throw Failure.identity }
            let record = self.expected[index]
            var routed: UUID?
            // This existing hook intercepts ONLY the network entry. The actual
            // product selector creates/caches the actual BotWebSession/data store.
            store.webNavigationForTesting = { id, pairing, target in
                if !pairing && !target { routed = id }
            }
            store.openWebService(record.id, pairingURL: nil)
            store.webNavigationForTesting = nil
            guard routed == record.id, store.selectedService == record.id,
                  let session = store.session(record.id),
                  session.service == record,
                  session.webView.configuration.websiteDataStore === store.websiteDataStore(record.profileID),
                  session.webView.configuration.websiteDataStore.identifier == record.profileID,
                  session.webView.configuration.websiteDataStore.isPersistent else { throw Failure.identity }
            if let other = self.sessions[role == "A" ? "B" : "A"] {
                guard other.webView.configuration.websiteDataStore !== session.webView.configuration.websiteDataStore else {
                    throw Failure.identity
                }
            }
            self.sessions[role] = session; self.selected = role
            self.mount(session.webView)
            let marker = "LOCAL_" + UUID().uuidString
            let html = """
            <!doctype html><html><head><meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; connect-src 'none'; script-src 'none'; form-action 'none'; base-uri 'none'">
            <title>\(marker)</title></head><body>Local website profile \(role)</body></html>
            """
            guard let url = URL(string: self.origin + "/fixture") else { throw Failure.navigation }
            try await ProfileRestartDocumentLoad().load(session, html: html, url: url, title: marker) {
                self.navigation = $0
            }
            try await self.readWebsite(role)
            try self.checkNativeAndRegistry()
            self.status = "SELECTED_" + role
        }
    }

    func writeSelected() {
        perform {
            guard let role = self.selected, let session = self.sessions[role] else { throw Failure.website }
            let value = role + "-" + self.namespace.uuidString
            guard let host = URL(string: self.origin)?.host else { throw Failure.website }
            for name in ["profile_fixture", "only_" + role] {
                guard let cookie = HTTPCookie(properties: [
                    .name: name, .value: value, .domain: host, .path: "/", .secure: "TRUE",
                    .expires: Date().addingTimeInterval(24 * 60 * 60)
                ]) else { throw Failure.website }
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    session.webView.configuration.websiteDataStore.httpCookieStore.setCookie(cookie) { continuation.resume() }
                }
            }
            _ = try await session.webView.callAsyncJavaScript("""
                localStorage.setItem('profile_fixture', value);
                localStorage.setItem('only_' + role, value);
                return true;
                """, arguments: ["role": role, "value": value], in: nil, contentWorld: .page)
            // Completion + actual readback, never a sleep or a copied cookie jar.
            try await self.readWebsite(role)
            try self.checkNativeAndRegistry()
            self.status = "WRITTEN_" + role
        }
    }

    func checkpoint() {
        perform {
            for role in ["A", "B"] {
                guard let session = self.sessions[role] else { throw Failure.website }
                try await self.readWebsite(role)
                let records: [WKWebsiteDataRecord] = await withCheckedContinuation { continuation in
                    session.webView.configuration.websiteDataStore.fetchDataRecords(
                        ofTypes: [WKWebsiteDataTypeCookies, WKWebsiteDataTypeLocalStorage]) {
                            continuation.resume(returning: $0)
                        }
                }
                let types = records.reduce(into: Set<String>()) { $0.formUnion($1.dataTypes) }
                guard types.contains(WKWebsiteDataTypeLocalStorage), types.contains(WKWebsiteDataTypeCookies) else {
                    throw Failure.website
                }
            }
            try self.checkNativeAndRegistry()
            // Public WebKit completion/readback is not an fsync guarantee. The
            // following actual process relaunch is the persistence assertion.
            self.status = "RESTART_READY"
        }
    }

    private func readWebsite(_ role: String) async throws {
        guard let session = sessions[role],
              let profileID = session.webView.configuration.websiteDataStore.identifier else { throw Failure.website }
        let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            session.webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
        let raw = try await session.webView.callAsyncJavaScript("""
            const storage = {};
            for (let i = 0; i < localStorage.length; i++) {
                const key = localStorage.key(i); storage[key] = localStorage.getItem(key);
            }
            return { origin: location.origin, cookie: document.cookie, storage: storage };
            """, arguments: [:], in: nil, contentWorld: .page)
        guard let page = raw as? [String: Any], page["origin"] as? String == origin,
              page["cookie"] is String, page["storage"] is [String: String] else { throw Failure.website }
        // Report ALL cookies/keys, including unexpected native or opposite-profile
        // state. The UI test independently compares exact sets and values.
        let report: [String: Any] = ["role": role, "page": page, "profileID": profileID.uuidString,
            "cookies": cookies.map { ["name": $0.name, "value": $0.value, "domain": $0.domain,
                "path": $0.path, "secure": $0.isSecure, "persistent": $0.expiresDate != nil] as [String: Any] }]
        website = String(decoding: try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]), as: UTF8.self)
    }

    private func checkNativeAndRegistry() throws {
        guard let store, let baseline, store.available,
              isExpected(store.state),
              store.session(expected[2].id) == nil,
              nativeKeys.reads == 0, nativeKeys.mutations == 0,
              try nativeKeys.storage.read(id: expected[2].profileID.uuidString) == credential,
              try Data(contentsOf: root.appendingPathComponent("workspace.vault")) == baseline else { throw Failure.native }
        for record in expected.prefix(2) {
            guard try nativeKeys.storage.read(id: record.profileID.uuidString) == nil else { throw Failure.native }
        }
        // Read back persisted metadata as well as the in-memory product registry.
        guard let saved = try vault.withExclusiveAccess({ try vault.load(BotWorkspaceSnapshot.self) }),
              saved.registry == store.state.registry else { throw Failure.identity }
        var fields = ["namespace": namespace.uuidString, "origin": origin,
                      "vaultSHA256": SHA256.hash(data: baseline).map { String(format: "%02x", $0) }.joined()]
        for (role, record) in zip(["A", "B", "native"], store.services) {
            fields[role + "Service"] = record.id.uuidString
            fields[role + "Profile"] = record.profileID.uuidString
        }
        identity = String(decoding: try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]), as: UTF8.self)
        audit = "productReads=\(nativeKeys.reads);productMutations=\(nativeKeys.mutations);native=exact;webCredentials=absent;registry=exact;vault=exact"
    }

    private func isExpected(_ snapshot: BotWorkspaceSnapshot) -> Bool {
        snapshot.registry.services == expected && snapshot.registry.retiredProfiles.isEmpty && snapshot.chats.isEmpty
            && snapshot.currentChat == nil && snapshot.openedEvents.isEmpty && snapshot.push == nil && snapshot.resume == nil
    }

    func attach(_ view: UIView) { container = view; if let selected, let session = sessions[selected] { mount(session.webView) } }
    private func mount(_ web: WKWebView) {
        guard let container else { return }
        container.subviews.forEach { $0.removeFromSuperview() }
        web.removeFromSuperview(); web.frame = container.bounds
        web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(web)
    }

    func cleanup() {
        perform {
            // No registry-derived cleanup targets: only this UUID's generated IDs,
            // directory, and two exact Keychain services can ever be removed.
            self.container?.subviews.forEach { $0.removeFromSuperview() }
            self.sessions.values.forEach { $0.invalidate() }; self.sessions.removeAll()
            self.store = nil; self.selected = nil
            // Let UIKit/WebKit release detached views before requesting profile
            // removal. This is lifecycle cleanup, never a persistence delay.
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { continuation.resume() }
            }
            for record in self.expected {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    WKWebsiteDataStore.remove(forIdentifier: record.profileID) { error in
                        if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                    }
                }
                let downloads = PendingFileFolder.live("BotDownloads/" + record.profileID.uuidString).root
                if FileManager.default.fileExists(atPath: downloads.path) { try FileManager.default.removeItem(at: downloads) }
            }
            for service in [self.vaultKeys.service, self.nativeKeys.storage.service] {
                let result = SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: service, kSecAttrSynchronizable as String: false] as CFDictionary)
                guard result == errSecSuccess || result == errSecItemNotFound else { throw Failure.cleanup }
            }
            if FileManager.default.fileExists(atPath: self.root.path) { try FileManager.default.removeItem(at: self.root) }
            self.seeded = false; self.status = "CLEANED"
        }
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy, status != "CLEANED" else { return }
        busy = true; status = "BUSY"
        Task { @MainActor in
            defer { busy = false }
            do { try await operation() }
            catch {
                let detail = (error as? Failure)?.rawValue ?? "\((error as NSError).domain):\((error as NSError).code)"
                status = "ERROR_" + detail
            }
        }
    }
}

/// Shared by the real loader and pure observer contracts. Subscribe immediately
/// before issuing one local load; never mutate the product's published state.
@MainActor final class BotWebProfileRestartLoadState {
    enum Phase: String { case awaitingStart, loading, loadingEnded }
    private(set) var phase: Phase = .awaitingStart
    private(set) var emittedFailure = false
    private var subscriptions = Set<AnyCancellable>()

    init(loading: Published<Bool>.Publisher, failed: Published<Bool>.Publisher,
         onFailure: @escaping () -> Void) {
        // Initial @Published replays describe the previous load. Require a new
        // start/end pair before accepting this request's unique document marker.
        loading.dropFirst().sink { [weak self] value in
            guard let self, !self.emittedFailure else { return }
            if value { self.phase = .loading }
            else if self.phase == .loading { self.phase = .loadingEnded }
        }.store(in: &subscriptions)
        // Consume new failure emissions synchronously, including true -> true
        // before didStart. A later Task/property read must not erase a failure.
        failed.dropFirst().filter { $0 }.sink { [weak self] _ in
            guard let self, !self.emittedFailure else { return }
            self.emittedFailure = true
            onFailure()
        }.store(in: &subscriptions)
    }

    func isReady(failed: Bool, loading: Bool, webLoading: Bool, urlMatches: Bool, titleMatches: Bool) -> Bool {
        !emittedFailure && phase == .loadingEnded && !failed && !loading && !webLoading && urlMatches && titleMatches
    }
}

/// Observe product navigation completion without replacing its navigation or UI
/// delegates. The timeout only fails a load; it never declares persistence ready.
@MainActor private final class ProfileRestartDocumentLoad {
    private var continuation: CheckedContinuation<Void, Error>?
    private var observation: AnyCancellable?
    private var state: BotWebProfileRestartLoadState?
    private var deadline: Task<Void, Never>?
    private var diagnose: ((String) -> Void)?
    func load(_ session: BotWebSession, html: String, url: URL, title: String,
              receipt: @escaping (String) -> Void) async throws {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let began = ProcessInfo.processInfo.systemUptime
            let initialFailed = session.failed
            // Passive, credential-free evidence survives in the existing UI
            // hierarchy attachment, including failures before website readback.
            // emittedFailure is authoritative during @Published's willSet;
            // failedProperty can still contain the preceding value at that point.
            diagnose = { [weak self, weak session] outcome in
                guard let session else { return }
                receipt("request=\(title);profile=\(session.service.profileID.uuidString);initialFailed=\(initialFailed)"
                    + ";outcome=\(outcome);elapsedMS=\(Int((ProcessInfo.processInfo.systemUptime - began) * 1000))"
                    + ";phase=\(self?.state?.phase.rawValue ?? "awaitingStart");emittedFailure=\(self?.state?.emittedFailure ?? false)"
                    + ";failedProperty=\(session.failed);loading=\(session.loading);webLoading=\(session.webView.isLoading)"
                    + ";urlMatches=\(session.webView.url == url);titleMatches=\(session.webView.title == title)")
            }
            state = BotWebProfileRestartLoadState(loading: session.$loading, failed: session.$failed) { [weak self] in
                self?.finish(.failure(ProfileRestartModel.Failure.navigationFailed))
            }
            diagnose?("requested")
            observation = Publishers.CombineLatest4(session.$loading, session.$failed,
                session.webView.publisher(for: \.title), session.webView.publisher(for: \.isLoading))
                .sink { [weak self, weak session] _ in
                    Task { @MainActor [weak self, weak session] in
                        guard let self, let session else { return }
                        if self.state?.isReady(failed: session.failed, loading: session.loading,
                            webLoading: session.webView.isLoading, urlMatches: session.webView.url == url,
                            titleMatches: session.webView.title == title) == true {
                            self.finish(.success(()))
                        }
                    }
                }
            deadline = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(45)) } catch { return }
                self?.finish(.failure(ProfileRestartModel.Failure.navigationDeadline))
            }
            if session.webView.loadHTMLString(html, baseURL: url) == nil {
                finish(.failure(ProfileRestartModel.Failure.navigationRejected))
            }
        }
    }
    private func finish(_ result: Result<Void, Error>) {
        guard let continuation else { return }
        switch result {
        case .success: diagnose?("ready")
        case .failure(let error): diagnose?((error as? ProfileRestartModel.Failure)?.rawValue ?? "error")
        }
        diagnose = nil
        self.continuation = nil; observation = nil; state = nil
        deadline?.cancel(); deadline = nil
        continuation.resume(with: result)
    }
}

@MainActor struct BotWebProfileRestartHarness: View {
    let namespace: UUID
    @State private var model: ProfileRestartModel?
    @State private var failed = false
    var body: some View {
        Group {
            if let model { ProfileRestartControls(model: model) }
            else { Text(failed ? "ERROR_setup" : "STARTING").accessibilityIdentifier("profile.restart.status") }
        }
        .task {
            guard model == nil, !failed else { return }
            do { let next = try ProfileRestartModel(namespace: namespace); model = next; next.start() }
            catch { failed = true }
        }
    }
}

@MainActor private struct ProfileRestartControls: View {
    @ObservedObject var model: ProfileRestartModel
    var body: some View {
        VStack(spacing: 8) {
            Text(model.status).accessibilityIdentifier("profile.restart.status")
            HStack {
                Button("Seed") { model.seed() }.accessibilityIdentifier("profile.restart.seed").disabled(model.seeded)
                Button("Select A") { model.select("A") }.accessibilityIdentifier("profile.restart.selectA").disabled(!model.seeded)
                Button("Select B") { model.select("B") }.accessibilityIdentifier("profile.restart.selectB").disabled(!model.seeded)
            }
            HStack {
                Button("Write selected") { model.writeSelected() }.accessibilityIdentifier("profile.restart.write").disabled(!model.seeded)
                Button("Checkpoint") { model.checkpoint() }.accessibilityIdentifier("profile.restart.checkpoint").disabled(!model.seeded)
                Button("Clean") { model.cleanup() }.accessibilityIdentifier("profile.restart.clean")
            }
            Text("Process").accessibilityLabel(model.process).accessibilityIdentifier("profile.restart.process")
            Text("Service and profile identity").accessibilityLabel(model.identity).accessibilityIdentifier("profile.restart.identity")
            Text("Native storage audit").accessibilityLabel(model.audit).accessibilityIdentifier("profile.restart.audit")
            Text("Navigation receipt").accessibilityLabel(model.navigation).accessibilityIdentifier("profile.restart.navigation")
            Text("Measured website state").accessibilityLabel(model.website).accessibilityIdentifier("profile.restart.website")
            ProfileRestartWebContainer(model: model).frame(minHeight: 120)
        }
        .padding(8)
        .disabled(model.busy)
    }
}

@MainActor private struct ProfileRestartWebContainer: UIViewRepresentable {
    let model: ProfileRestartModel
    func makeUIView(context: Context) -> UIView { let view = UIView(); model.attach(view); return view }
    func updateUIView(_ view: UIView, context: Context) {}
    static func dismantleUIView(_ view: UIView, coordinator: ()) { view.subviews.forEach { $0.removeFromSuperview() } }
}
#endif

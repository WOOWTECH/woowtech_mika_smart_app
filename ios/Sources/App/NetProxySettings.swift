import AssistantModels
import Foundation
import Network
import Security
#if os(iOS)
import SwiftUI
import WebKit
#endif

/// Where 設定 › 進階與其他 › 網路代理 is kept. The address may carry a user name and password, so like Play's
/// NetProxyStore (kept encrypted with the Keystore, apart from the plain preferences) it is a Keychain item, never a
/// default or a log line.
protocol NetProxySecretStoring {
    func read() throws -> String?
    func write(_ value: String) throws
    func remove() throws
}

struct NetProxyKeychain: NetProxySecretStoring {
    let service: String
    private static let account = "proxy"

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: Self.account,
         kSecAttrSynchronizable as String: false]
    }

    func read() throws -> String? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data, let text = String(data: data, encoding: .utf8) else {
            throw NetProxyStoreError.keychain(status)
        }
        return text
    }

    func write(_ value: String) throws {
        let data = Data(value.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw NetProxyStoreError.keychain(status) }
        var add = query
        add[kSecValueData as String] = data
        // Model requests may run while the screen is locked, after the first unlock.
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let added = SecItemAdd(add as CFDictionary, nil)
        guard added == errSecSuccess else { throw NetProxyStoreError.keychain(added) }
    }

    func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw NetProxyStoreError.keychain(status) }
    }
}

/// Not kept between launches: tests, and a UI test launch whose namespace is not valid.
final class NetProxyMemorySecret: NetProxySecretStoring {
    private(set) var value: String?
    init(_ value: String? = nil) { self.value = value }
    func read() throws -> String? { value }
    func write(_ value: String) throws { self.value = value }
    func remove() throws { value = nil }
}

enum NetProxyStoreError: Error, Equatable {
    case invalidAddress
    case keychain(OSStatus)
}

/// 網路代理, like Play's NetProxyStore: empty means none (direct). A saved value goes to `NetworkProxy.shared` for the
/// app's own connections and to the in-app browser (`WebProxy`).
@MainActor
final class NetProxyStore: ObservableObject {
    static let productionService = "io.woowtech.assistant.net-proxy.v1"
    static let shared = NetProxyStore.live()

    /// What is saved, trimmed; empty when none.
    @Published private(set) var proxy = ""
    private let secret: NetProxySecretStoring
    private let network: NetworkProxy
    private let onChange: @MainActor () -> Void
    /// A read that failed (for example before the first unlock) is tried again by `loadIfNeeded`.
    private var loaded = false

    init(secret: NetProxySecretStoring, network: NetworkProxy = .shared,
         onChange: @escaping @MainActor () -> Void = { WebProxy.applyAll() }) {
        self.secret = secret
        self.network = network
        self.onChange = onChange
        loadIfNeeded()
    }

    func loadIfNeeded() {
        guard !loaded else { return }
        // Nothing saved reads as nil and counts as loaded; only a failed read is tried again.
        let stored: String?
        do { stored = try secret.read() } catch { return }
        loaded = true
        // A value that no longer reads as an address (written by hand, say) is kept but not used, like Play.
        let value = (stored ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        proxy = value
        network.update(value)
        onChange()
    }

    /// Saves `text` without the spaces around it; empty removes the item. The dialog only offers 儲存 for text
    /// `NetProxyStore.valid` accepts.
    func set(_ text: String) throws {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.valid(value) else { throw NetProxyStoreError.invalidAddress }
        if value.isEmpty { try secret.remove() } else { try secret.write(value) }
        loaded = true
        proxy = value
        network.update(value)
        onChange()
    }

    /// Empty (none), or a scheme, host and port (http, https, socks5, socks5h) with no path after them.
    static func valid(_ text: String) -> Bool { ProxyAddress.valid(text) }

    /// The service the setting is kept under: production, or one UI test namespace's; nil for a UI test launch whose
    /// namespace is not valid (nothing is read or written then).
    static func service(arguments: [String], debug: Bool) -> String? {
        guard let suite = try? AppLanguagePreferences.suiteName(arguments: arguments, debug: debug) else { return nil }
        return productionService + suite.dropFirst(AppLanguagePreferences.productionSuite.count)
    }

    static func live(arguments: [String] = ProcessInfo.processInfo.arguments) -> NetProxyStore {
        #if DEBUG
        let debug = true
        #else
        let debug = false
        #endif
        guard let service = service(arguments: arguments, debug: debug) else {
            return NetProxyStore(secret: NetProxyMemorySecret())
        }
        let keychain = NetProxyKeychain(service: service)
        if service != productionService, arguments.contains("-UITestResetStorage") { try? keychain.remove() }
        return NetProxyStore(secret: keychain)
    }
}

/// 網路代理's words (Play NetProxyCopy, woowtech strings). The address shows its scheme, host and port only, never
/// the user name or password.
enum NetProxyCopy {
    /// The row's value: 未設定, or the address.
    static func value(_ proxy: String, localizer: AppLocalizer) -> String {
        ProxyAddress.parse(proxy)?.display ?? localizer.text(.settingsModelNotSet)
    }

    /// The row's subtitle: what it is for, or why it is not used where it is not (an https:// proxy; a SOCKS proxy
    /// with a user name and password in the browser).
    static func subtitle(_ proxy: String, browser: WebProxy.Mode, localizer: AppLocalizer) -> String {
        if let address = ProxyAddress.parse(proxy), !address.forApp { return localizer.text(.netProxyContainerOnly) }
        if browser == .socksWithCredentials { return localizer.text(.netProxyBrowserSocksAuth) }
        return localizer.text(.netProxyRowDetail)
    }
}

/// The in-app browser's proxy (Play WebProxy): the same address as 網路代理. Play sets it for every WebView of the
/// app, so here it is set on every website data store the app's pages use: the browser's (with web tasks) and each
/// woowtechbot service's. A SOCKS proxy with a user name and password is not used there, as on Play, whose browser
/// engine cannot; the browser then connects directly.
enum WebProxy {
    enum Mode: Equatable {
        /// No proxy, or one only for other connections (https://): direct.
        case off
        /// The browser uses the proxy.
        case applied
        /// A SOCKS proxy with a user name and password: direct.
        case socksWithCredentials
    }

    /// The browser's mode for `address` (Play WebProxy.mode with a WebView that supports it: iOS 17 and later all do).
    static func mode(_ address: ProxyAddress?) -> Mode {
        guard let address, address.forApp else { return .off }
        return address.socks && address.hasCredentials ? .socksWithCredentials : .applied
    }

    static func mode() -> Mode { mode(NetworkProxy.shared.current()) }

    /// What a data store is given: the proxy with this device's and the local network's names left out (WebKit
    /// excludes by domain only, so Play's address ranges are not here), or nothing.
    static func configurations(for address: ProxyAddress?) -> [ProxyConfiguration] {
        guard mode(address) == .applied, let address, var proxy = NetworkProxy.proxyConfiguration(for: address) else { return [] }
        proxy.excludedDomains = ProxyBypass.excludedDomains
        return [proxy]
    }

    #if os(iOS)
    @MainActor private static let stores = NSHashTable<WKWebsiteDataStore>.weakObjects()

    /// Keeps `store` following the setting from now on.
    @MainActor static func register(_ store: WKWebsiteDataStore) {
        stores.add(store)
        apply(to: store)
    }

    /// The setting changed: every registered store takes it (pages load with it from their next request).
    @MainActor static func applyAll() {
        for store in stores.allObjects { apply(to: store) }
    }

    @MainActor private static func apply(to store: WKWebsiteDataStore) {
        let configurations = configurations(for: NetworkProxy.shared.current())
        // Like Play, a store never given a proxy is left alone.
        if configurations.isEmpty, store.proxyConfigurations.isEmpty { return }
        store.proxyConfigurations = configurations
    }
    #else
    @MainActor static func applyAll() {}
    #endif
}

#if os(iOS)
/// Play NetProxyDialog: one field, empty meaning none; text that is not an address says how to write it there and
/// 儲存 stays off.
@MainActor
struct NetProxySheet: View {
    let localizer: AppLocalizer
    let save: (String) -> Bool
    let cancel: () -> Void
    @State private var text: String
    @Environment(\.colorScheme) private var colorScheme
    private var palette: MikaSettingsPalette { MikaSettingsPalette(scheme: colorScheme) }

    init(initial: String, localizer: AppLocalizer, save: @escaping (String) -> Bool, cancel: @escaping () -> Void) {
        self.localizer = localizer; self.save = save; self.cancel = cancel
        _text = State(initialValue: initial)
    }

    var body: some View {
        let ok = NetProxyStore.valid(text)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: localizer.text(.netProxyHint))
                        .font(.footnote).foregroundStyle(palette.hint)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4)
                        .accessibilityIdentifier("settings.netProxy.hint")
                    TextField(text: $text, prompt: Text(verbatim: "http://127.0.0.1:7890")) {
                        Text(verbatim: localizer.text(.netProxyTitle))
                    }
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .padding(12)
                    .background(palette.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(ok ? Color.clear : palette.bad, lineWidth: 1))
                    .accessibilityLabel(localizer.text(.netProxyTitle))
                    .accessibilityIdentifier("settings.netProxy.input")
                    .padding(.top, 8)
                    if !ok {
                        Text(verbatim: localizer.text(.netProxyInvalid))
                            .font(.footnote).foregroundStyle(palette.bad)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 4)
                            .accessibilityIdentifier("settings.netProxy.invalid")
                    }
                }
                .padding(16)
            }
            .mikaPageCanvas(palette.page)
            .navigationTitle(localizer.text(.netProxyTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(localizer.text(.commonCancel), action: cancel)
                        .accessibilityIdentifier("settings.netProxy.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(localizer.text(.commonSave)) { _ = save(text) }
                        .disabled(!ok)
                        .accessibilityIdentifier("settings.netProxy.save")
                }
            }
        }
    }
}
#endif

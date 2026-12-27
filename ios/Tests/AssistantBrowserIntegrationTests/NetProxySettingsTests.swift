#if DEBUG && targetEnvironment(simulator) && canImport(WoowAssistant)
import AssistantModels
import Network
import Security
import WebKit
import XCTest
@testable import WoowAssistant

/// B7 (docs/play-parity-20261227/platform-diff.md): 設定 › 進階與其他 › 網路代理 as Play 0.1.37-play.10 keeps and
/// shows it (NetProxyStore.kt, NetProxySettings.kt, WebProxy.kt): kept apart from the plain preferences (here the
/// Keychain), empty meaning none, an address of http, https, socks5 or socks5h with a port and no path, shown without
/// its user name and password, and set on the in-app browser too unless it is a SOCKS proxy with a password.
@MainActor final class NetProxySettingsTests: XCTestCase {
    private final class FlakySecret: NetProxySecretStoring {
        var value: String?
        var failing = false
        var reads = 0
        init(_ value: String?) { self.value = value }
        func read() throws -> String? {
            reads += 1
            if failing { throw NetProxyStoreError.keychain(errSecInteractionNotAllowed) }
            return value
        }
        func write(_ value: String) throws { self.value = value }
        func remove() throws { value = nil }
    }

    private let zh = AppLocalizer(language: .traditionalChinese)
    private let en = AppLocalizer(language: .english)

    override func tearDown() {
        NetworkProxy.shared.update("")
        WebProxy.applyAll()
        super.tearDown()
    }

    // MARK: NetProxyStore (Play NetProxyStoreTest)

    func testTheSavedProxyIsReadAtLaunchAndReachesTheConnections() {
        let network = NetworkProxy()
        var changes = 0
        let store = NetProxyStore(secret: NetProxyMemorySecret(" http://alice:s3cret@10.0.0.2:8080 "), network: network,
                                  onChange: { changes += 1 })
        XCTAssertEqual(store.proxy, "http://alice:s3cret@10.0.0.2:8080")
        XCTAssertEqual(network.current()?.display, "http://10.0.0.2:8080")
        XCTAssertEqual(network.current()?.password, "s3cret")
        XCTAssertEqual(changes, 1, "the browser takes the saved proxy")
    }

    func testNothingSavedMeansDirect() {
        let secret = FlakySecret(nil)
        let network = NetworkProxy()
        let store = NetProxyStore(secret: secret, network: network, onChange: {})
        XCTAssertEqual(store.proxy, "")
        XCTAssertNil(network.current())
        store.loadIfNeeded()
        XCTAssertEqual(secret.reads, 1, "nothing saved still counts as read")
    }

    func testAReadBeforeTheFirstUnlockIsTriedAgain() {
        let secret = FlakySecret("socks5://127.0.0.1:1080")
        secret.failing = true
        let network = NetworkProxy()
        let store = NetProxyStore(secret: secret, network: network, onChange: {})
        XCTAssertEqual(store.proxy, "")
        XCTAssertNil(network.current())
        secret.failing = false
        store.loadIfNeeded()
        XCTAssertEqual(store.proxy, "socks5://127.0.0.1:1080")
        XCTAssertEqual(network.current()?.display, "socks5://127.0.0.1:1080")
        store.loadIfNeeded()
        XCTAssertEqual(secret.reads, 2)
    }

    func testSavingTrimsAndEmptyRemoves() throws {
        let secret = NetProxyMemorySecret()
        let network = NetworkProxy()
        var changes = 0
        let store = NetProxyStore(secret: secret, network: network, onChange: { changes += 1 })
        XCTAssertEqual(changes, 1)

        try store.set("  socks5://bob:pw@10.0.0.9:1080  ")
        XCTAssertEqual(secret.value, "socks5://bob:pw@10.0.0.9:1080")
        XCTAssertEqual(store.proxy, "socks5://bob:pw@10.0.0.9:1080")
        XCTAssertEqual(network.current()?.user, "bob")
        XCTAssertEqual(changes, 2)

        try store.set("   ")
        XCTAssertNil(secret.value, "empty removes the item")
        XCTAssertEqual(store.proxy, "")
        XCTAssertNil(network.current())
        XCTAssertEqual(changes, 3)
    }

    func testTextThatIsNotAnAddressIsNotSaved() throws {
        let secret = NetProxyMemorySecret("http://10.0.0.2:8080")
        let store = NetProxyStore(secret: secret, network: NetworkProxy(), onChange: {})
        XCTAssertThrowsError(try store.set("127.0.0.1:7890")) { XCTAssertEqual($0 as? NetProxyStoreError, .invalidAddress) }
        XCTAssertEqual(secret.value, "http://10.0.0.2:8080")
        XCTAssertEqual(store.proxy, "http://10.0.0.2:8080")
    }

    func testOnlyProxyAddressesAreAccepted() {
        for ok in ["", "http://127.0.0.1:7890", "https://proxy.example.com:443", "socks5h://u:p@[::1]:1080", "HTTP://host:80/"] {
            XCTAssertTrue(NetProxyStore.valid(ok), ok)
        }
        for bad in ["127.0.0.1:7890", "ftp://h:21", "http://host", "http://host:0", "http://host:70000", "http://h:80/path",
                    "http://h :80", "http://h:80?x=1"] {
            XCTAssertFalse(NetProxyStore.valid(bad), bad)
        }
    }

    func testTheSettingIsKeptPerUITestNamespaceAndRemovedAfterAReinstall() {
        XCTAssertEqual(NetProxyStore.service(arguments: [], debug: false), NetProxyStore.productionService)
        XCTAssertEqual(NetProxyStore.service(arguments: ["-UITestMode"], debug: false), NetProxyStore.productionService)
        let id = UUID().uuidString
        XCTAssertEqual(NetProxyStore.service(arguments: ["-UITestMode", "-UITestNamespace", id], debug: true),
                       NetProxyStore.productionService + ".test." + id)
        XCTAssertNil(NetProxyStore.service(arguments: ["-UITestMode"], debug: true), "an invalid namespace reads nothing")
        XCTAssertTrue(FreshInstallKeychainReset.services.contains(NetProxyStore.productionService))
    }

    // MARK: NetProxyCopy (Play NetProxyCopy, woowtech strings)

    func testTheRowShowsTheAddressWithoutItsCredentials() {
        XCTAssertEqual(NetProxyCopy.value("", localizer: zh), "未設定")
        XCTAssertEqual(NetProxyCopy.value("", localizer: en), "Not set")
        XCTAssertEqual(NetProxyCopy.value("http://alice:s3cret@10.0.0.2:8080", localizer: zh), "http://10.0.0.2:8080")
        XCTAssertEqual(NetProxyCopy.value("socks5://127.0.0.1:1080", localizer: zh), "socks5://127.0.0.1:1080")
        XCTAssertEqual(NetProxyCopy.value("not an address", localizer: zh), "未設定")
    }

    func testTheSubtitleSaysWhereTheProxyIsNotUsed() {
        func subtitle(_ proxy: String, _ localizer: AppLocalizer) -> String {
            NetProxyCopy.subtitle(proxy, browser: WebProxy.mode(ProxyAddress.parse(proxy)), localizer: localizer)
        }
        XCTAssertEqual(subtitle("", zh), "呼叫模型、帳號登入和內建瀏覽器都走它")
        XCTAssertEqual(subtitle("http://10.0.0.2:8080", zh), "呼叫模型、帳號登入和內建瀏覽器都走它")
        XCTAssertEqual(subtitle("socks5://127.0.0.1:1080", en), "For model requests, account sign-in and the in-app browser")
        XCTAssertEqual(subtitle("https://proxy.example.com:443", zh), "https:// 代理不用於渥屋助理的連線，會照舊直連；請改用 http:// 或 socks5://。")
        XCTAssertEqual(subtitle("socks5://u:p@127.0.0.1:1080", zh), "內建瀏覽器用不了需要帳號密碼的 SOCKS 代理，它直連。")
        XCTAssertEqual(subtitle("socks5h://u:p@127.0.0.1:1080", en),
                       "The in-app browser can’t use a SOCKS proxy that needs a user name and password, so it connects directly.")
    }

    func testTheAdvancedRowNamesTheProxy() {
        XCTAssertEqual(zh.text(.settingsAdvancedDetail), "網路代理與 MCP 伺服器")
        XCTAssertEqual(en.text(.settingsAdvancedDetail), "Network proxy & MCP servers")
        XCTAssertEqual(zh.text(.netProxyTitle), "網路代理")
        XCTAssertEqual(en.text(.netProxyTitle), "Network proxy")
    }

    // MARK: WebProxy (Play WebProxyTest)

    func testTheBrowserUsesTheProxyUnlessItIsASocksProxyWithAPassword() throws {
        XCTAssertEqual(WebProxy.mode(nil), .off)
        XCTAssertEqual(WebProxy.mode(ProxyAddress.parse("https://proxy.example.com:443")), .off)
        XCTAssertEqual(WebProxy.mode(ProxyAddress.parse("http://10.0.0.2:8080")), .applied)
        XCTAssertEqual(WebProxy.mode(ProxyAddress.parse("http://a:b@10.0.0.2:8080")), .applied, "an HTTP proxy's password works")
        XCTAssertEqual(WebProxy.mode(ProxyAddress.parse("socks5://127.0.0.1:1080")), .applied)
        XCTAssertEqual(WebProxy.mode(ProxyAddress.parse("socks5://u:p@127.0.0.1:1080")), .socksWithCredentials)

        let applied = WebProxy.configurations(for: ProxyAddress.parse("http://10.0.0.2:8080"))
        XCTAssertEqual(applied.count, 1)
        XCTAssertEqual(applied.first?.excludedDomains, ["localhost", "local", "lan", "home.arpa", "internal"])
        XCTAssertTrue(WebProxy.configurations(for: ProxyAddress.parse("socks5://u:p@127.0.0.1:1080")).isEmpty)
        XCTAssertTrue(WebProxy.configurations(for: nil).isEmpty)
    }

    func testEveryRegisteredWebsiteDataStoreFollowsTheSetting() {
        let browser = WKWebsiteDataStore.nonPersistent()
        let service = WKWebsiteDataStore.nonPersistent()
        WebProxy.register(browser)
        XCTAssertTrue(browser.proxyConfigurations.isEmpty, "no proxy: the store is left alone")

        NetworkProxy.shared.update("http://10.0.0.2:8080")
        WebProxy.applyAll()
        XCTAssertEqual(browser.proxyConfigurations.count, 1)
        WebProxy.register(service)
        XCTAssertEqual(service.proxyConfigurations.count, 1, "a store registered later takes the current setting")

        NetworkProxy.shared.update("socks5://u:p@127.0.0.1:1080")
        WebProxy.applyAll()
        XCTAssertTrue(browser.proxyConfigurations.isEmpty, "a SOCKS proxy with a password: the browser connects directly")
        XCTAssertTrue(service.proxyConfigurations.isEmpty)

        NetworkProxy.shared.update("socks5://127.0.0.1:1080")
        WebProxy.applyAll()
        XCTAssertEqual(browser.proxyConfigurations.count, 1)
        NetworkProxy.shared.update("")
        WebProxy.applyAll()
        XCTAssertTrue(browser.proxyConfigurations.isEmpty, "removing the setting removes the proxy")
    }

    func testSavingTheSettingUpdatesTheBrowser() throws {
        let browser = WKWebsiteDataStore.nonPersistent()
        WebProxy.register(browser)
        let store = NetProxyStore(secret: NetProxyMemorySecret(), network: .shared)
        try store.set("http://10.0.0.2:8080")
        XCTAssertEqual(browser.proxyConfigurations.count, 1)
        try store.set("")
        XCTAssertTrue(browser.proxyConfigurations.isEmpty)
    }
}
#endif

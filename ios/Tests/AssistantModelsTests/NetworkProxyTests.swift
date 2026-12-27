import Foundation
@testable import AssistantModels
import XCTest

/// 設定 › 進階與其他 › 網路代理 for the app's own connections, as Play 0.1.37-play.10 (core/net: ProxyAddress.kt,
/// LocalHosts.kt, NetProxy.kt and their tests; docs/play-parity-20261227/platform-diff.md B7).
final class NetworkProxyTests: XCTestCase {
    private let remote = URL(string: "https://api.example.com/v1/chat/completions")!

    // MARK: ProxyAddress (Play ProxyAddressTest, NetProxyTest, NetProxyStoreTest)

    func testParsesAnAddressAndNeverShowsItsCredentials() throws {
        let proxy = try XCTUnwrap(ProxyAddress.parse(" http://alice:s3cret@10.0.0.2:8080 "))
        XCTAssertEqual(proxy.scheme, "http")
        XCTAssertEqual(proxy.host, "10.0.0.2")
        XCTAssertEqual(proxy.port, 8080)
        XCTAssertEqual(proxy.user, "alice")
        XCTAssertEqual(proxy.password, "s3cret")
        XCTAssertEqual(proxy.display, "http://10.0.0.2:8080")
        XCTAssertFalse(String(describing: proxy).contains("s3cret"))
        XCTAssertFalse(proxy.socks)
        XCTAssertTrue(proxy.forApp)

        let v6 = try XCTUnwrap(ProxyAddress.parse("socks5h://u:p@[::1]:1080"))
        XCTAssertEqual(v6.host, "::1")
        XCTAssertEqual(v6.display, "socks5h://[::1]:1080")
        XCTAssertTrue(v6.socks)
        XCTAssertTrue(v6.hasCredentials)
        XCTAssertTrue(v6.forApp)

        XCTAssertFalse(try XCTUnwrap(ProxyAddress.parse("https://proxy.example.com:443")).forApp,
                       "an https:// proxy is not used for the app's own connections")
    }

    func testOnlyProxyAddressesAreAccepted() {
        for ok in ["", "   ", "http://127.0.0.1:7890", "https://proxy.example.com:443", "socks5h://u:p@[::1]:1080", "HTTP://host:80/"] {
            XCTAssertTrue(ProxyAddress.valid(ok), ok)
        }
        for bad in ["127.0.0.1:7890", "ftp://h:21", "http://host", "http://host:0", "http://host:70000", "http://h:80/path",
                    "http://h :80", "http://h:80?x=1", "http://h:80#x"] {
            XCTAssertFalse(ProxyAddress.valid(bad), bad)
            XCTAssertNil(ProxyAddress.parse(bad), bad)
        }
        XCTAssertNil(ProxyAddress.parse(""))
    }

    func testCredentialsAreDecodedOnceAndKeepTheirPlusSigns() throws {
        for scheme in ["socks5", "socks5h"] {
            let proxy = try XCTUnwrap(ProxyAddress.parse(scheme + "://team%3Aalice:secret@proxy.example:1080"))
            XCTAssertEqual(proxy.user, "team:alice")
            XCTAssertEqual(proxy.password, "secret")
        }
        let noPassword = try XCTUnwrap(ProxyAddress.parse("socks5://team%3Aalice@proxy.example:1080"))
        XCTAssertEqual(noPassword.user, "team:alice")
        XCTAssertEqual(noPassword.password, "")
        let plus = try XCTUnwrap(ProxyAddress.parse("socks5://team+alice%40example.com:p%3Ass+word%2B%25%253A@proxy.example:1080"))
        XCTAssertEqual(plus.user, "team+alice@example.com")
        XCTAssertEqual(plus.password, "p:ss+word+%%3A")
    }

    // MARK: ProxyBypass (Play LocalHostsTest, NetProxyTest)

    func testLocalHostsAreStrict() {
        for host in ["localhost", "LOCALHOST", "api.localhost", "127.0.0.1", "127.8.9.10", "::1", "[::1]", "10.0.0.5", "172.16.0.1",
                     "172.31.255.255", "192.168.1.10", "169.254.3.4", "nas.local", "nas.local.", "fd00::1", "fc12:3456::1", "fe80::1"] {
            XCTAssertTrue(ProxyBypass.isLocal(host), host)
        }
        for host in ["example.com", "8.8.8.8", "172.15.0.1", "172.32.0.1", "192.169.1.1", "11.0.0.1", "169.255.0.1", "2001:db8::1",
                     "localhost.example.com", "local", "10.0.0", "10.0.0.256", "", "1.2.3.4.5", "nas", "box.lan"] {
            XCTAssertFalse(ProxyBypass.isLocal(host), host)
        }
    }

    func testThisDeviceAndTheLocalNetworkConnectDirectly() {
        for host in ["localhost", "LOCALHOST", "127.0.0.1", "10.1.2.3", "172.20.0.1", "192.168.1.5", "169.254.1.1", "100.100.1.1",
                     "::1", "[::1]", "fe80::1", "fd12:3456::1", "nas", "printer.local", "box.lan", "router.home.arpa", "svc.internal"] {
            XCTAssertTrue(ProxyBypass.bypassesProxy(host), host)
        }
        for host in ["api.openai.com", "8.8.8.8", "172.32.0.1", "100.128.0.1", "192.169.0.1", "2001:db8::1",
                     "generativelanguage.googleapis.com"] {
            XCTAssertFalse(ProxyBypass.bypassesProxy(host), host)
        }
    }

    // MARK: NetworkProxy (Play NetProxyTest selector)

    func testRemoteHostsGoThroughTheProxyAndTheLocalNetworkStaysDirect() {
        let net = NetworkProxy(setting: "socks5://127.0.0.1:1080")
        XCTAssertEqual(net.proxy(for: "api.example.com")?.display, "socks5://127.0.0.1:1080")
        XCTAssertNil(net.proxy(for: "192.168.1.20"))
        XCTAssertNil(net.proxy(for: "localhost"))
        XCTAssertNil(net.proxy(for: nil))

        net.update("http://10.0.0.2:8080")
        XCTAssertEqual(net.proxy(for: "api.example.com")?.scheme, "http", "a new setting applies to the next request")
        net.update("")
        XCTAssertNil(net.proxy(for: "api.example.com"))
        net.update("https://proxy.example.com:443")
        XCTAssertNil(net.proxy(for: "api.example.com"), "an https:// proxy leaves the app's connections direct")
        XCTAssertEqual(net.currentSetting, "https://proxy.example.com:443")
        net.update("not an address")
        XCTAssertNil(net.current(), "a value that is not an address is kept but not used")
    }

    func testNoProxyHandsBackTheClientsOwnSession() {
        let base = URLSession(configuration: .ephemeral)
        defer { base.invalidateAndCancel() }
        XCTAssertTrue(NetworkProxy().session(base, for: remote) === base)
        XCTAssertTrue(NetworkProxy(setting: "https://proxy.example.com:443").session(base, for: remote) === base)
    }

    func testAProxiedRequestUsesACopyOfTheSessionWithTheProxy() throws {
        guard #available(iOS 17.0, macOS 14.0, *) else { throw XCTSkip("proxy configurations need iOS 17") }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 42
        let base = URLSession(configuration: configuration)
        defer { base.invalidateAndCancel() }
        let net = NetworkProxy(setting: "http://alice:s3cret@10.0.0.2:8080")

        let proxied = net.session(base, for: remote)
        XCTAssertFalse(proxied === base)
        XCTAssertEqual(proxied.configuration.proxyConfigurations.count, 1)
        XCTAssertEqual(proxied.configuration.timeoutIntervalForRequest, 42, "the client's own settings are kept")
        XCTAssertTrue(net.session(base, for: remote) === proxied, "one copy per client session until the setting changes")
        XCTAssertTrue(net.session(base, for: URL(string: "http://192.168.1.20:11434/v1")!) === base, "a local model connects directly")
        XCTAssertTrue(base.configuration.proxyConfigurations.isEmpty, "the client's session is not changed")

        net.update("http://alice:s3cret@10.0.0.2:8080")
        XCTAssertTrue(net.session(base, for: remote) === proxied, "saving the same address keeps the session")
        net.update("socks5://127.0.0.1:1080")
        let changed = net.session(base, for: remote)
        XCTAssertFalse(changed === proxied, "a new setting makes a new copy")
        XCTAssertEqual(changed.configuration.proxyConfigurations.count, 1)
        net.update("")
        XCTAssertTrue(net.session(base, for: remote) === base)
    }

    func testAReleasedSessionIsNotMovedToAWorkingCopy() throws {
        guard #available(iOS 17.0, macOS 14.0, *) else { throw XCTSkip("proxy configurations need iOS 17") }
        let base = URLSession(configuration: .ephemeral)
        let net = NetworkProxy(setting: "http://10.0.0.2:8080")
        XCTAssertFalse(net.session(base, for: remote) === base)
        base.invalidateAndCancel()
        net.release(base)
        XCTAssertTrue(net.session(base, for: remote) === base, "requests on an invalidated session fail as they did")
        net.update("socks5://127.0.0.1:1080")
        XCTAssertTrue(net.session(base, for: remote) === base, "still released after the setting changes")
    }

    func testAPerRequestConfigurationTakesTheProxy() throws {
        guard #available(iOS 17.0, macOS 14.0, *) else { throw XCTSkip("proxy configurations need iOS 17") }
        let base = URLSessionConfiguration.ephemeral
        let net = NetworkProxy(setting: "socks5://u:p@127.0.0.1:1080")
        let proxied = net.configuration(base, for: remote)
        XCTAssertFalse(proxied === base)
        XCTAssertEqual(proxied.proxyConfigurations.count, 1)
        XCTAssertTrue(base.proxyConfigurations.isEmpty)
        XCTAssertTrue(net.configuration(base, for: URL(string: "http://nas.local:8000")!) === base)
        XCTAssertTrue(NetworkProxy().configuration(base, for: remote) === base)
    }

    func testOnlyAddressesForTheAppMakeAProxyConfiguration() throws {
        guard #available(iOS 17.0, macOS 14.0, *) else { throw XCTSkip("proxy configurations need iOS 17") }
        for text in ["http://10.0.0.2:8080", "http://a:b@10.0.0.2:8080", "socks5://127.0.0.1:1080", "socks5h://u:p@[::1]:1080"] {
            XCTAssertNotNil(NetworkProxy.proxyConfiguration(for: try XCTUnwrap(ProxyAddress.parse(text))), text)
        }
        XCTAssertNil(NetworkProxy.proxyConfiguration(for: try XCTUnwrap(ProxyAddress.parse("https://proxy.example.com:443"))))
    }

    func testTheAppsConnectionsStartDirect() {
        XCTAssertEqual(NetworkProxy().currentSetting, "")
        XCTAssertNil(NetworkProxy().current())
    }
}

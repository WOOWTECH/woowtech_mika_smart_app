import Foundation
#if canImport(Network)
import Network
#endif

/// A network proxy address as Play writes it (core/net/ProxyAddress.kt): `scheme://[user:password@]host:port`, the
/// scheme one of http, https, socks5 and socks5h, with no path after it. `description` and `display` never carry the
/// user name or password, so the address can show on screen or reach a log.
public struct ProxyAddress: Equatable, Sendable, CustomStringConvertible {
    public static let schemes: Set<String> = ["http", "https", "socks5", "socks5h"]

    public let scheme: String
    /// A host name or IP address; an IPv6 address without its brackets.
    public let host: String
    public let port: Int
    public let user: String
    public let password: String

    public var socks: Bool { scheme == "socks5" || scheme == "socks5h" }
    public var hasCredentials: Bool { !user.isEmpty }
    /// Whether the app's own connections can use it. Like Play, an https:// proxy (TLS to the proxy itself) is not
    /// used for them; on Play only the container's commands use one, and iOS has no container, so it stays unused.
    public var forApp: Bool { scheme != "https" }
    /// The scheme, host and port, without the user name or password.
    public var display: String { scheme + "://" + (host.contains(":") ? "[" + host + "]" : host) + ":" + String(port) }
    public var description: String { display }

    /// The address, or nil when the text is empty or not written this way.
    public static func parse(_ text: String) -> ProxyAddress? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains(where: { $0.isWhitespace }),
              let parts = URLComponents(string: value),
              let scheme = parts.scheme?.lowercased(), schemes.contains(scheme),
              let rawHost = parts.host else { return nil }
        var host = rawHost
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        guard !host.isEmpty, let port = parts.port, (1...65535).contains(port),
              parts.percentEncodedPath.isEmpty || parts.percentEncodedPath == "/",
              parts.percentEncodedQuery == nil, parts.percentEncodedFragment == nil else { return nil }
        // Decoded once; a + stays a +, as Play's decodeCredential keeps it.
        guard let user = (parts.percentEncodedUser ?? "").removingPercentEncoding,
              let password = (parts.percentEncodedPassword ?? "").removingPercentEncoding else { return nil }
        return ProxyAddress(scheme: scheme, host: host, port: port, user: user, password: password)
    }

    /// Empty (no proxy), or an address `parse` reads.
    public static func valid(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || parse(text) != nil
    }
}

/// Play's LocalHosts (core/net/LocalHosts.kt), from the address alone and without a DNS lookup.
public enum ProxyBypass {
    /// This device (localhost, 127.0.0.0/8, ::1), private ranges (10/8, 172.16/12, 192.168/16, fc00::/7), link-local
    /// (169.254/16, fe80::/10) and `.local` names.
    public static func isLocal(_ host: String) -> Bool {
        let h = normalize(host)
        if h.isEmpty { return false }
        if h == "localhost" || h.hasSuffix(".localhost") || h.hasSuffix(".local") { return true }
        if let (a, b) = ipv4(h) {
            return a == 127 || a == 10 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168) || (a == 169 && b == 254)
        }
        if h.contains(":") {
            if h == "::1" { return true }
            guard let first = Int(h.prefix(while: { $0 != ":" }), radix: 16) else { return false }
            return first & 0xfe00 == 0xfc00 || first & 0xffc0 == 0xfe80
        }
        return false
    }

    /// A host that connects directly while a proxy is set: `isLocal`, plus names without a dot (machines on the local
    /// network), the `.lan`, `.home.arpa` and `.internal` suffixes, and the shared address range 100.64/10.
    public static func bypassesProxy(_ host: String) -> Bool {
        if isLocal(host) { return true }
        let h = normalize(host)
        if h.isEmpty { return false }
        if suffixes.contains(where: { h.hasSuffix($0) }) { return true }
        if let (a, b) = ipv4(h) { return a == 100 && (64...127).contains(b) }
        if h.contains(":") { return false }
        return !h.contains(".")
    }

    /// The names the in-app browser connects to directly (Play LocalHosts.BYPASS_RULES without its address ranges:
    /// a WebKit proxy configuration excludes domains only).
    public static let excludedDomains = ["localhost", "local", "lan", "home.arpa", "internal"]

    private static let suffixes = [".lan", ".home.arpa", ".internal"]

    private static func normalize(_ host: String) -> String {
        var h = host.trimmingCharacters(in: .whitespacesAndNewlines)
        while h.hasPrefix("[") { h.removeFirst() }
        while h.hasSuffix("]") { h.removeLast() }
        while h.hasSuffix(".") { h.removeLast() }
        return h.lowercased()
    }

    /// The first two parts of a dotted four-part IPv4 address.
    private static func ipv4(_ h: String) -> (Int, Int)? {
        let parts = h.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.allSatisfy({ ("0"..."9").contains($0) }), let n = Int(part), (0...255).contains(n) else { return nil }
            numbers.append(n)
        }
        return (numbers[0], numbers[1])
    }
}

/// What went wrong on the proxy's part of the way, said apart from the service's own errors (Play ProxyFailure).
public enum ProxyFailure: String, Equatable, Sendable {
    /// The proxy could not be reached, or it did not pass the request on. Worth trying again a little later.
    case unreachable
    /// The proxy wants a user name and password and refused the ones given (or none were given; HTTP 407).
    case authFailed
}

/// 設定 › 進階與其他 › 網路代理 for the app's own connections, as Play's NetProxy (core/net/NetProxy.kt): model requests
/// and model lists, account sign-in, MCP servers and their sign-in. A request to a host on this device or the local
/// network (`ProxyBypass.bypassesProxy`) connects directly, and so does every request when no proxy is set or it is an
/// https:// one. woowtechbot's own requests never come here, as on Play (its OkHttp clients are not NetProxy's).
///
/// A session's proxy is fixed when it is made, so `session(_:for:)` hands out a copy of the client's session made with
/// the proxy (iOS 17 `proxyConfigurations`), kept until the setting changes; the next request then uses the new
/// setting and requests already running finish as they were, as `NetProxy.changed()` does.
public final class NetworkProxy: @unchecked Sendable {
    /// The app's one; the App sets it from the saved setting when it starts and whenever the setting is saved.
    public static let shared = NetworkProxy()

    private struct Derived {
        weak var base: URLSession?
        /// nil once the client invalidated `base` (`release`): requests on it then fail as they would without a proxy.
        let session: URLSession?
    }

    private let lock = NSLock()
    private var setting = ""
    private var address: ProxyAddress?
    private var derived: [ObjectIdentifier: Derived] = [:]

    public init(setting: String = "") {
        let raw = setting.trimmingCharacters(in: .whitespacesAndNewlines)
        self.setting = raw
        address = Self.appAddress(raw)
    }

    /// The saved text, trimmed; empty when no proxy is set.
    public var currentSetting: String { locked { setting } }

    /// The proxy the app's own connections use now; nil when none is set, it cannot be read, or it is an https:// one.
    public func current() -> ProxyAddress? { locked { address } }

    /// The proxy a connection to `host` uses; nil (direct) for this device and the local network.
    public func proxy(for host: String?) -> ProxyAddress? {
        locked { Self.proxy(address, for: host) }
    }

    /// A new setting: later requests use it, and the sessions made for the old one finish what runs and go.
    public func update(_ text: String) {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let stale: [URLSession] = locked {
            guard raw != setting else { return [] }
            setting = raw
            address = Self.appAddress(raw)
            let sessions = derived.values.compactMap(\.session)
            derived = derived.filter { $0.value.session == nil && $0.value.base != nil }
            return sessions
        }
        stale.forEach { $0.finishTasksAndInvalidate() }
    }

    /// The session to send a request for `url` on: `base` itself when it connects directly, otherwise a copy of it
    /// that goes through the proxy.
    public func session(_ base: URLSession, for url: URL?) -> URLSession {
        guard #available(iOS 17.0, macOS 14.0, *) else { return base }
        var gone: [URLSession] = []
        let session: URLSession? = locked {
            for (id, entry) in derived where entry.base == nil {
                if let session = entry.session { gone.append(session) }
                derived[id] = nil
            }
            let key = ObjectIdentifier(base)
            let entry = derived[key].flatMap { $0.base === base ? $0 : nil }
            // Released: `base` itself, which the client invalidated.
            if let entry, entry.session == nil { return nil }
            guard let address = Self.proxy(address, for: url?.host) else { return nil }
            if let made = entry?.session { return made }
            let configuration = base.configuration
            guard Self.apply(address, to: configuration) else { return nil }
            let made = URLSession(configuration: configuration, delegate: base.delegate, delegateQueue: nil)
            derived[key] = Derived(base: base, session: made)
            return made
        }
        // The client that owned these sessions is gone, and it cancelled its own when it went.
        gone.forEach { $0.invalidateAndCancel() }
        return session ?? base
    }

    /// The client invalidated `base`: the copy made from it goes too (`cancel`: now; otherwise after what runs), and
    /// later requests on `base` are not moved to a working copy.
    public func release(_ base: URLSession, cancel: Bool = true) {
        let made: URLSession? = locked {
            let key = ObjectIdentifier(base)
            let old = derived[key].flatMap { $0.base === base ? $0.session : nil }
            derived[key] = Derived(base: base, session: nil)
            return old
        }
        if cancel { made?.invalidateAndCancel() } else { made?.finishTasksAndInvalidate() }
    }

    /// `base` with the proxy for `url` set, for a client that makes a session per request.
    public func configuration(_ base: URLSessionConfiguration, for url: URL?) -> URLSessionConfiguration {
        guard #available(iOS 17.0, macOS 14.0, *), let address = proxy(for: url?.host),
              let copy = base.copy() as? URLSessionConfiguration, Self.apply(address, to: copy) else { return base }
        return copy
    }

    /// The Network framework proxy for `address`: HTTP CONNECT for http://, SOCKSv5 for socks5:// and socks5h://
    /// (the proxy resolves the host name either way), with the user name and password when it has them.
    @available(iOS 17.0, macOS 14.0, *)
    public static func proxyConfiguration(for address: ProxyAddress) -> ProxyConfiguration? {
        guard address.forApp, let port = NWEndpoint.Port(rawValue: UInt16(clamping: address.port)) else { return nil }
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(address.host), port: port)
        let proxy = address.socks ? ProxyConfiguration(socksv5Proxy: endpoint)
            : ProxyConfiguration(httpCONNECTProxy: endpoint, tlsOptions: nil)
        // ProxyConfiguration wraps nw_proxy_config_t, so the credential is set on the value itself.
        if address.hasCredentials { proxy.applyCredential(username: address.user, password: address.password) }
        return proxy
    }

    @available(iOS 17.0, macOS 14.0, *)
    @discardableResult
    static func apply(_ address: ProxyAddress, to configuration: URLSessionConfiguration) -> Bool {
        guard let proxy = proxyConfiguration(for: address) else { return false }
        configuration.proxyConfigurations = [proxy]
        return true
    }

    /// Play NetProxy.failure: whether this failed request for `url` failed on the proxy's part of the way, so it can be
    /// said as the proxy's problem rather than the service's. nil when the request connected directly (no proxy, an
    /// https:// one, or a host on this device or the local network) or the error is not about reaching the proxy.
    public func failure(for url: URL?, error: Error) -> ProxyFailure? {
        guard proxy(for: url?.host) != nil else { return nil }
        return Self.classify(error)
    }

    /// Play NetProxy.classify for URLSession's errors, looking at the error and up to five errors under it: the proxy
    /// refused the user name or password (CFNetwork's bad proxy credentials, SOCKS5 bad credentials, or URLSession's
    /// "authentication required" while going through the proxy) is `authFailed`; the proxy could not be reached or did
    /// not pass the request on (CFNetwork's proxy connection failures and a CONNECT it refused, SOCKS errors, cannot
    /// connect to or find the host it was connecting to) is `unreachable`. Anything else (a cut while reading the reply,
    /// a time-out, cancellation) is not the proxy's problem: nil, as Play's classify. Only error codes are read.
    public static func classify(_ error: Error) -> ProxyFailure? {
        var chain: [NSError] = []
        var next: NSError? = error as NSError
        while let current = next, chain.count < 6 {
            chain.append(current)
            next = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        let network = chain.filter { $0.domain == cfNetworkDomain }.map(\.code)
        let url = chain.filter { $0.domain == NSURLErrorDomain }.map(\.code)
        if network.contains(where: { authCodes.contains($0) }) || url.contains(NSURLErrorUserAuthenticationRequired) { return .authFailed }
        if network.contains(where: { unreachableCodes.contains($0) || socksCodes.contains($0) }) { return .unreachable }
        if url.contains(where: { connectingCodes.contains($0) }) { return .unreachable }
        return nil
    }

    private static let cfNetworkDomain = "kCFErrorDomainCFNetwork"
    /// kCFErrorHTTPBadProxyCredentials, kCFSOCKS5ErrorBadCredentials.
    private static let authCodes: Set<Int> = [307, 122]
    /// kCFErrorHTTPProxyConnectionFailure, kCFErrorHTTPSProxyConnectionFailure,
    /// kCFStreamErrorHTTPSProxyFailureUnexpectedResponseToCONNECTMethod.
    private static let unreachableCodes: Set<Int> = [306, 310, 311]
    /// kCFSOCKSError* (100–101), kCFSOCKS4Error* (110–113) and kCFSOCKS5Error* (120–124).
    private static let socksCodes = 100..<130
    /// While going through the proxy these happen before anything reached the service (Play: ConnectException,
    /// NoRouteToHostException, UnknownHostException).
    private static let connectingCodes: Set<Int> = [NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed]

    private static func appAddress(_ raw: String) -> ProxyAddress? {
        guard let address = ProxyAddress.parse(raw), address.forApp else { return nil }
        return address
    }

    private static func proxy(_ address: ProxyAddress?, for host: String?) -> ProxyAddress? {
        guard let address, let host, !ProxyBypass.bypassesProxy(host) else { return nil }
        return address
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}

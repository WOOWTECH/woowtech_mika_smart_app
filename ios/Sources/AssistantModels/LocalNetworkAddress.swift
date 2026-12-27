import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// An address on this device or the local network, judged by the address alone (no DNS): loopback, private
/// and link-local IPv4 and IPv6 (IPv4-mapped IPv6 by its IPv4 rules), `localhost`, `.local`, `.home.arpa`, or a
/// one-label name. The browser's manual LAN approval, model providers and MCP servers share this one rule
/// (Q3), so plain HTTP is accepted only for a local destination; model providers and MCP servers go through
/// ModelTransportPolicy, which can narrow it to this device. Like the browser's rule it is not a DNS or SSRF
/// boundary: a name can still resolve elsewhere.
public enum LocalNetworkAddress {
    /// The URL when `address` (http or https) names a local destination by the rules above, else nil. Both the
    /// raw spelling and Foundation's parsed spelling must pass: some Foundation versions repair or drop parts.
    public static func candidate(_ address: String) -> URL? {
        guard address.utf8.count <= 8192, let url = URL(string: address), url.baseURL == nil,
              isLocal(url, address: address), isLocal(url, address: url.absoluteString) else { return nil }
        return url
    }

    private static func isLocal(_ url: URL, address: String) -> Bool {
        guard let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme) else { return false }
        // Inspect the serialized authority as well as the scheme. Foundation and browsers differ on legacy
        // numeric hosts, escaped hosts and malformed ports.
        guard let separator = address.range(of: "://"), address[..<separator.lowerBound].lowercased() == scheme else {
            return false
        }
        let authority = address[separator.upperBound...].prefix { !"/?#".contains($0) }
        guard !authority.isEmpty, !authority.contains("@") else { return false }
        let host: String
        let port: Substring?
        let isIPv6 = authority.first == "["
        if isIPv6 {
            guard let closing = authority.firstIndex(of: "]") else { return false }
            host = String(authority[authority.index(after: authority.startIndex)..<closing])
            let suffix = authority[authority.index(after: closing)...]
            guard suffix.isEmpty || suffix.first == ":" else { return false }
            port = suffix.isEmpty ? nil : suffix.dropFirst()
        } else {
            let parts = authority.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count <= 2 else { return false }
            host = String(parts[0])
            port = parts.count == 2 ? parts[1] : nil
        }
        // A root-dot host keeps its exact boundary out of a local approval.
        guard !host.isEmpty, !host.hasSuffix(".") else { return false }
        if let port {
            guard isDecimal(port), let number = Int(port), (1...65535).contains(number) else { return false }
        }
        if isIPv6 {
            guard !host.contains("%"), let bytes = ipv6Bytes(host) else { return false }
            // Deprecated IPv6 site-local is not local here.
            guard !(bytes[0] == 0xfe && bytes[1] & 0xc0 == 0xc0) else { return false }
            return ipv6Local(bytes)
        }
        guard !host.contains("%") else { return false }
        let name = host.lowercased()
        guard isDNSName(name) else { return false }
        if let bytes = ipv4Bytes(name) { return ipv4Local(bytes) }
        // Browser URL parsing can read a numeric last label as IPv4: shorthand, integer, octal and hex forms
        // are never local names.
        if endsInNumber(name) { return false }
        return isLocalName(name) || !name.contains(".")
    }

    private static func isDecimal<S: StringProtocol>(_ text: S) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy { (48...57).contains($0) }
    }

    private static func isDNSName(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= 253 else { return false }
        return name.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
            !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-" &&
            label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
        }
    }

    private static func isLocalName(_ name: String) -> Bool {
        ["localhost", "local", "home.arpa"].contains { name == $0 || name.hasSuffix("." + $0) }
    }

    private static func endsInNumber(_ name: String) -> Bool {
        guard let label = name.split(separator: ".").last else { return false }
        if isDecimal(label) { return true }
        return label.hasPrefix("0x") && label.dropFirst(2).utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
    }

    private static func ipv4Bytes(_ host: String) -> [UInt8]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var bytes = [UInt8]()
        for part in parts {
            guard isDecimal(part), part.count == 1 || part.first != "0", let byte = UInt8(part) else { return nil }
            bytes.append(byte)
        }
        return bytes
    }

    /// The 16 bytes of an IPv6 literal (without brackets), its embedded IPv4 held to canonical dotted form.
    public static func ipv6Bytes(_ host: String) -> [UInt8]? {
        // Darwin inet_pton accepts leading zeros in an embedded dotted IPv4 address.
        if host.contains(".") {
            guard let dottedSuffix = host.split(separator: ":").last, ipv4Bytes(String(dottedSuffix)) != nil else { return nil }
        }
        var address = in6_addr()
        let parsed = host.withCString { inet_pton(AF_INET6, $0, &address) }
        guard parsed == 1 else { return nil }
        return withUnsafeBytes(of: address) { Array($0) }
    }

    /// Loopback (127/8), private (10/8, 172.16/12, 192.168/16) or link-local (169.254/16).
    private static func ipv4Local(_ bytes: [UInt8]) -> Bool {
        let first = bytes[0], second = bytes[1]
        return first == 127 || first == 10 || (first == 172 && (16...31).contains(second))
            || (first == 192 && second == 168) || (first == 169 && second == 254)
    }

    /// Loopback (::1), IPv4-mapped by the IPv4 rules, unique local (fc00::/7) or link-local (fe80::/10).
    private static func ipv6Local(_ bytes: [UInt8]) -> Bool {
        if bytes.prefix(15).allSatisfy({ $0 == 0 }) && bytes[15] == 1 { return true }
        if bytes.prefix(10).allSatisfy({ $0 == 0 }) && bytes[10] == 255 && bytes[11] == 255 {
            return ipv4Local(Array(bytes.suffix(4)))
        }
        if bytes.prefix(12).allSatisfy({ $0 == 0 }) { return false }
        return bytes[0] & 0xfe == 0xfc || (bytes[0] == 0xfe && bytes[1] & 0xc0 == 0x80)
    }
}

/// Where plain HTTP may carry model prompts, API keys and MCP data (C3). The App sets `allowsLocalNetworkHTTP` once
/// at launch from its edition switch (WoowFeatureLANModelHTTP); the package never reads the bundle itself. On (the
/// default, and the Bot app): plain HTTP also to the local network, by LocalNetworkAddress (Q3). Off (the App Store
/// app), as the Play build's PlayTransportPolicy: HTTPS anywhere, plain HTTP only to this device by the names
/// `localhost` and `127.0.0.1`. The browser's manual LAN approval and the woowtechbot service rules do not use it.
public enum ModelTransportPolicy {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var storedAllowsLocalNetworkHTTP = true

    /// The hosts that count as this device when local-network HTTP is off, exactly as Play's PlayTransportPolicy.
    public static let thisDeviceHosts: Set<String> = ["localhost", "127.0.0.1"]

    /// Whether model services and MCP servers may use plain HTTP to the local network.
    public static var allowsLocalNetworkHTTP: Bool {
        get { lock.lock(); defer { lock.unlock() }; return storedAllowsLocalNetworkHTTP }
        set { lock.lock(); defer { lock.unlock() }; storedAllowsLocalNetworkHTTP = newValue }
    }

    /// Whether `url` may carry model or MCP traffic: HTTPS, or plain HTTP that `allowsHTTP` accepts.
    public static func allowsScheme(of url: URL,
                                    localNetworkHTTP: Bool = ModelTransportPolicy.allowsLocalNetworkHTTP) -> Bool {
        switch url.scheme?.lowercased() {
        case "https": return true
        case "http": return allowsHTTP(url.absoluteString, localNetworkHTTP: localNetworkHTTP)
        default: return false
        }
    }

    /// Whether the plain-HTTP `address` may be used: a local destination by LocalNetworkAddress, and with
    /// local-network HTTP off also one of `thisDeviceHosts`.
    public static func allowsHTTP(_ address: String,
                                  localNetworkHTTP: Bool = ModelTransportPolicy.allowsLocalNetworkHTTP) -> Bool {
        guard let url = LocalNetworkAddress.candidate(address), url.scheme?.lowercased() == "http" else { return false }
        return localNetworkHTTP || isThisDevice(url)
    }

    /// Whether `url` names this device by one of `thisDeviceHosts`.
    public static func isThisDevice(_ url: URL) -> Bool {
        guard let host = URLComponents(url: url, resolvingAgainstBaseURL: false)?.host?.lowercased() else { return false }
        return thisDeviceHosts.contains(host)
    }
}

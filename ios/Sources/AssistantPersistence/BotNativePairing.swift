import Foundation

/// Pairing secrets stay in memory until a person confirms the destination.
public struct BotNativeInvitation: Equatable {
    public enum Secret: Equatable {
        case code(String)
        case legacyCredential(String)
    }
    public let origin: BotServiceOrigin
    public let secret: Secret

    public static func manual(origin: String, code: String) throws -> Self {
        let origin = try BotServiceOrigin(origin)
        return Self(origin: origin, secret: .code(try normalizedCode(code)))
    }

    /// The HA QR is HTTPS /pair#code=…; older openmausbot invitations carry
    /// address plus either a code or a distinct `omb_pair_…` credential.
    public static func parse(_ raw: String) throws -> Self {
        guard (1...4096).contains(raw.utf8.count), !raw.contains("\\"),
              !raw.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) }),
              let c = URLComponents(string: raw) else { throw BotServiceError.invalidAddress }
        if c.scheme?.lowercased() == "https" {
            guard c.user == nil, c.password == nil, c.percentEncodedPath == "/pair", c.query == nil,
                  let host = c.host, let fragment = c.percentEncodedFragment,
                  fragment.hasPrefix("code="), !fragment.dropFirst(5).contains("&") else { throw BotServiceError.invalidAddress }
            var root = URLComponents(); root.scheme = "https"; root.host = host; root.port = c.port
            guard let value = root.string else { throw BotServiceError.invalidAddress }
            return try manual(origin: value, code: String(fragment.dropFirst(5)))
        }
        guard c.scheme?.lowercased() == "openmausbot", c.host == "pair", c.user == nil, c.password == nil,
              c.port == nil, c.path.isEmpty, c.fragment == nil, let items = c.queryItems,
              items.count >= 2, items.count <= 3 else { throw BotServiceError.invalidAddress }
        var fields: [String: String] = [:]
        for item in items {
            guard ["address", "code", "token", "name"].contains(item.name), fields[item.name] == nil,
                  let value = item.value, !value.isEmpty else { throw BotServiceError.invalidAddress }
            fields[item.name] = value
        }
        guard let address = fields["address"], (fields["code"] == nil) != (fields["token"] == nil) else {
            throw BotServiceError.invalidAddress
        }
        let origin = try BotServiceOrigin(address)
        if let code = fields["code"] { return Self(origin: origin, secret: .code(try normalizedCode(code))) }
        guard let token = fields["token"], token.hasPrefix("omb_pair_"), token.utf8.count == 52,
              token.dropFirst(9).utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }) else {
            throw BotServiceError.invalidAddress
        }
        return Self(origin: origin, secret: .legacyCredential(token))
    }

    private static func normalizedCode(_ raw: String) throws -> String {
        guard raw.utf8.count <= 32, raw.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 32 }) else {
            throw BotServiceError.invalidData
        }
        let normalized = raw.uppercased().filter { $0 != "-" && $0 != " " }
        let alphabet = Set("23456789ABCDEFGHJKLMNPQRSTUVWXYZ")
        guard normalized.count == 12, normalized.allSatisfy({ alphabet.contains($0) }) else { throw BotServiceError.invalidData }
        return normalized
    }
}

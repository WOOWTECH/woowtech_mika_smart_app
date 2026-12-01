import CryptoKit
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Candidate verifier only. It neither fetches a profile nor installs a WebKit handler.
/// The caller must obtain session facts over the selected HTTPS connection, recheck
/// selection/generation, and atomically commit the rollback floor after verification.
enum NativeWorkspaceSignedProfile {
    enum Failure: Error { case unverified }
    enum Mode { case sourceModules, classicIIFE }

    struct Session {
        let kind: String
        let via: String
        let scopes: [String]
        let environmentID: String
        let origin: String
    }

    struct Inputs {
        // Data may wrap caller-owned memory. The native owner must exclude
        // mutation while verify snapshots it; a Swift value alone is not proof
        // that external storage is immutable. Never use the input again to inject.
        let documentBytes: Data
        /// Native-approved immutable keyId -> Ed25519 SubjectPublicKeyInfo DER.
        let pinnedKeys: [String: Data]
        let session: Session
        let origin: String
        let minimumReleaseCounter: UInt64
        let nowMilliseconds: UInt64
        let mode: Mode
        let assets: [String: Data]
        let bootstrapBytes: Data?
    }

    struct BootstrapSnapshot {
        let name: String
        let format: String
        let globalName: String
        let byteCount: Int
        let sha256: String
        let source: String
        fileprivate init(name: String, format: String, globalName: String, byteCount: Int, sha256: String, source: String) {
            self.name = name; self.format = format; self.globalName = globalName
            self.byteCount = byteCount; self.sha256 = sha256; self.source = source
        }
    }

    /// This is artifact verification, not runtime attestation or an authorization
    /// to register a handler. The unsigned environment relies on native HTTPS session evidence.
    struct Proof {
        let releaseCounter: UInt64
        let expiresAtMs: UInt64
        let origin: String
        let environmentID: String
        let routePolicy: String
        let fullWorkspace: Bool
        let operations: [String]
        let runtimeAttestation: Bool
        let bootstrap: BootstrapSnapshot?
        fileprivate init(releaseCounter: UInt64, expiresAtMs: UInt64, origin: String,
                         environmentID: String, bootstrap: BootstrapSnapshot?) {
            self.releaseCounter = releaseCounter; self.expiresAtMs = expiresAtMs
            self.origin = origin; self.environmentID = environmentID
            self.routePolicy = NativeWorkspaceProtocolProfile.core
            self.fullWorkspace = false; self.operations = []; self.runtimeAttestation = false
            self.bootstrap = bootstrap
        }

        /// The caller must additionally recheck its native session ID, selection,
        /// generation, latest rollback floor and trusted-clock policy before use.
        func matchesNativeSession(_ session: Session, origin: String, nowMilliseconds: UInt64) -> Bool {
            NativeWorkspaceSignedProfile.exact(self.origin, origin) &&
                NativeWorkspaceSignedProfile.exact(session.origin, origin) &&
                NativeWorkspaceSignedProfile.exact(environmentID, session.environmentID) &&
                NativeWorkspaceSignedProfile.exact(session.kind, "session") &&
                NativeWorkspaceSignedProfile.exact(session.via, "bearer") &&
                session.scopes.contains(where: { NativeWorkspaceSignedProfile.exact($0, "client") }) &&
                nowMilliseconds <= NativeWorkspaceSignedProfile.maximumInteger && nowMilliseconds < expiresAtMs
        }
    }

    private static let maximumInteger: UInt64 = 9_007_199_254_740_991
    private static let sourceNames = ["bootstrap.mjs", "file-fetch.mjs", "renderer-client.mjs"]
    private static let spkiPrefix: [UInt8] = [0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0x00]

    static func verify(_ input: Inputs) throws -> Proof {
        do { return try verified(input) } catch { throw Failure.unverified }
    }

    private static func verified(_ input: Inputs) throws -> Proof {
        guard canonicalHTTPSOrigin(input.origin), exact(input.session.origin, input.origin),
              exact(input.session.kind, "session"), exact(input.session.via, "bearer"),
              input.session.scopes.contains(where: { exact($0, "client") }),
              !input.session.environmentID.isEmpty, input.session.environmentID.utf8.count <= 256,
              (1...maximumInteger).contains(input.minimumReleaseCounter), input.nowMilliseconds <= maximumInteger else { throw Failure.unverified }
        let document = try object(NativeWorkspaceProfileJSON.parse(input.documentBytes, maximumBytes: 49_152), keys: ["environmentId", "signed"])
        guard exact(try string(document, "environmentId"), input.session.environmentID) else { throw Failure.unverified }
        let signed = try object(required(document, "signed"), keys: ["v", "algorithm", "keyId", "payloadBase64", "signatureBase64"])
        guard try number(signed, "v") == 1, exact(try string(signed, "algorithm"), "Ed25519") else { throw Failure.unverified }
        let keyID = try string(signed, "keyId")
        guard validKeyID(keyID), let spki = input.pinnedKeys.first(where: { exact($0.key, keyID) })?.value,
              spki.count == spkiPrefix.count + 32, Array(spki.prefix(spkiPrefix.count)) == spkiPrefix else { throw Failure.unverified }
        let payload = try decodeBase64(string(signed, "payloadBase64"), maximumBytes: 32_768)
        let signature = try decodeBase64(string(signed, "signatureBase64"), maximumBytes: 64)
        guard signature.count == 64,
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: Data(spki.suffix(32))),
              key.isValidSignature(signature, for: payload) else { throw Failure.unverified }
        let classic = input.mode == .classicIIFE
        var keys = ["manifestVersion", "releaseCounter", "expiresAtMs", "routePolicy", "serverBundleSHA256", "assets", "fullWorkspace", "operations"]
        if classic { keys.append("bootstrap") }
        let manifest = try object(NativeWorkspaceProfileJSON.parse(payload, maximumBytes: 32_768), keys: keys)
        let counter = try number(manifest, "releaseCounter"), expires = try number(manifest, "expiresAtMs")
        guard try number(manifest, "manifestVersion") == (classic ? 2 : 1),
              counter >= input.minimumReleaseCounter, expires > input.nowMilliseconds,
              exact(try string(manifest, "routePolicy"), NativeWorkspaceProtocolProfile.core),
              validHash(try string(manifest, "serverBundleSHA256")),
              case .bool(false) = try required(manifest, "fullWorkspace"),
              case .array(let operations) = try required(manifest, "operations"), operations.isEmpty else { throw Failure.unverified }
        let assets = try object(required(manifest, "assets"), keys: sourceNames)
        for name in sourceNames {
            let hash = try string(assets, name)
            guard validHash(hash), let supplied = input.assets[name] else { throw Failure.unverified }
            let bytes = try ownedBytes(supplied, maximumBytes: 2_097_152)
            guard exact(digest(bytes), hash) else { throw Failure.unverified }
        }
        var snapshot: BootstrapSnapshot?
        if classic {
            let entry = try object(required(manifest, "bootstrap"), keys: ["format", "name", "bytes", "sha256", "globalName", "sourceAssets"])
            let count = try number(entry, "bytes"), hash = try string(entry, "sha256")
            guard exact(try string(entry, "format"), "classic-iife"),
                  exact(try string(entry, "name"), "bootstrap-iife.js"),
                  exact(try string(entry, "globalName"), "WorkspaceBootstrapCandidate"),
                  (1...65_536).contains(count), validHash(hash),
                  case .array(let names) = try required(entry, "sourceAssets"), names.count == sourceNames.count,
                  let supplied = input.bootstrapBytes, supplied.count == Int(count) else { throw Failure.unverified }
            // Bound ACTUAL length before copying, then hash and decode the very
            // same owned bytes. Do not hash caller storage and later reread it.
            let bytes = try ownedBytes(supplied, maximumBytes: 65_536)
            guard exact(digest(bytes), hash), let source = String(data: bytes, encoding: .utf8),
                  source.utf8.elementsEqual(bytes) else { throw Failure.unverified }
            for (actual, expected) in zip(names, sourceNames) {
                guard case .string(let name) = actual, exact(name, expected) else { throw Failure.unverified }
            }
            snapshot = BootstrapSnapshot(name: "bootstrap-iife.js", format: "classic-iife", globalName: "WorkspaceBootstrapCandidate",
                                         byteCount: bytes.count, sha256: hash, source: source)
        }
        return Proof(releaseCounter: counter, expiresAtMs: expires, origin: input.origin,
                     environmentID: input.session.environmentID, bootstrap: snapshot)
    }

    private static func exact(_ a: String, _ b: String) -> Bool { a.utf8.elementsEqual(b.utf8) }

    /// Internal bounded-copy seam also tested with Data(bytesNoCopy:). The
    /// caller must synchronize access through this copy; concurrent mutation
    /// of external memory is unsupported, including during withUnsafeBytes.
    static func ownedBytes(_ supplied: Data, maximumBytes: Int) throws -> Data {
        guard maximumBytes >= 0, supplied.count <= maximumBytes else { throw Failure.unverified }
        return supplied.withUnsafeBytes { raw in
            guard let base = raw.baseAddress, !raw.isEmpty else { return Data() }
            return Data(bytes: base, count: raw.count)
        }
    }

    static func canonicalHTTPSOrigin(_ origin: String) -> Bool {
        // Local native bound; HA profile v3 does not specify an origin byte limit.
        guard !origin.isEmpty, origin.utf8.count <= 2048,
              !origin.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) }),
              !origin.contains("\\"), let components = URLComponents(string: origin),
              components.scheme == "https", components.user == nil, components.password == nil,
              let rawHost = components.host, !rawHost.isEmpty, exact(rawHost, rawHost.lowercased()),
              components.path.isEmpty, components.query == nil, components.fragment == nil,
              components.port != 443, components.port.map({ (0...65535).contains($0) }) ?? true,
              let url = components.url, exact(url.absoluteString, origin) else { return false }
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !host.isEmpty, host.utf8.allSatisfy({ $0 < 128 }), !host.contains("%") else { return false }
        if host.contains(":") {
            var address = in6_addr()
            guard inet_pton(AF_INET6, host, &address) == 1 else { return false }
            let octets = withUnsafeBytes(of: &address) { Array($0) }
            guard exact(serializeIPv6(octets), host) else { return false }
        } else {
            let forbidden: Set<UInt8> = [0x23, 0x25, 0x2f, 0x3a, 0x3c, 0x3e, 0x3f, 0x40, 0x5b, 0x5c, 0x5d, 0x5e, 0x7c]
            guard host.utf8.allSatisfy({ $0 > 0x20 && $0 < 0x7f && !forbidden.contains($0) }),
                  canonicalIPv4OrDomain(host) else { return false }
        }
        var canonical = URLComponents()
        canonical.scheme = "https"; canonical.host = rawHost; canonical.port = components.port
        guard let rebuilt = canonical.url?.absoluteString, exact(rebuilt, origin) else { return false }
        return true
    }

    /// WHATWG serializes IPv6 as eight hexadecimal pieces with the first
    /// longest run of at least two zeros compressed; never dotted IPv4.
    private static func serializeIPv6(_ octets: [UInt8]) -> String {
        guard octets.count == 16 else { return "" }
        let pieces = stride(from: 0, to: 16, by: 2).map { UInt16(octets[$0]) << 8 | UInt16(octets[$0 + 1]) }
        var bestStart = 0, bestLength = 0, index = 0
        while index < pieces.count {
            guard pieces[index] == 0 else { index += 1; continue }
            let start = index
            while index < pieces.count && pieces[index] == 0 { index += 1 }
            let length = index - start
            if length > bestLength && length >= 2 { bestStart = start; bestLength = length }
        }
        if bestLength == 0 { return pieces.map { String($0, radix: 16) }.joined(separator: ":") }
        let before = pieces[..<bestStart].map { String($0, radix: 16) }.joined(separator: ":")
        let after = pieces[(bestStart + bestLength)...].map { String($0, radix: 16) }.joined(separator: ":")
        return before + "::" + after
    }

    /// If a domain ends in an IPv4 number, WHATWG treats the entire host as
    /// IPv4. Accept only its already-serialized four decimal octets.
    private static func canonicalIPv4OrDomain(_ host: String) -> Bool {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard !labels.isEmpty else { return false }
        let last = labels.last!.isEmpty && labels.count > 1 ? labels[labels.count - 2] : labels.last!
        guard !last.isEmpty else { return false }
        let digits = last.utf8.allSatisfy { (48...57).contains($0) }
        let hexadecimal = last.hasPrefix("0x") && last.dropFirst(2).utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
        guard digits || hexadecimal else { return true }
        guard labels.count == 4 else { return false }
        return labels.allSatisfy { part in
            !part.isEmpty && (part.count == 1 || part.first != "0") &&
                part.utf8.allSatisfy { (48...57).contains($0) } &&
                Int(part).map { (0...255).contains($0) } == true
        }
    }

    private static func validKeyID(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        func alphanumeric(_ c: UInt8) -> Bool { (48...57).contains(c) || (65...90).contains(c) || (97...122).contains(c) }
        return (1...64).contains(bytes.count) && alphanumeric(bytes[0]) &&
            bytes.dropFirst().allSatisfy { alphanumeric($0) || [45, 46, 95].contains($0) }
    }
    private static func validHash(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private static func digest(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
    private static func decodeBase64(_ text: String, maximumBytes: Int) throws -> Data {
        guard text.utf8.count <= 4 * ((maximumBytes + 2) / 3), let bytes = Data(base64Encoded: text),
              bytes.count <= maximumBytes, exact(bytes.base64EncodedString(), text) else { throw Failure.unverified }
        return bytes
    }
    private static func object(_ value: NativeWorkspaceProfileJSONValue, keys: [String]) throws -> [Data: NativeWorkspaceProfileJSONValue] {
        guard case .object(let result) = value, Set(result.keys) == Set(keys.map { Data($0.utf8) }) else { throw Failure.unverified }
        return result
    }
    private static func required(_ object: [Data: NativeWorkspaceProfileJSONValue], _ key: String) throws -> NativeWorkspaceProfileJSONValue {
        guard let value = object[Data(key.utf8)] else { throw Failure.unverified }; return value
    }
    private static func string(_ object: [Data: NativeWorkspaceProfileJSONValue], _ key: String) throws -> String {
        guard case .string(let value) = try required(object, key) else { throw Failure.unverified }; return value
    }
    private static func number(_ object: [Data: NativeWorkspaceProfileJSONValue], _ key: String) throws -> UInt64 {
        guard case .number(let value) = try required(object, key) else { throw Failure.unverified }; return value
    }
}

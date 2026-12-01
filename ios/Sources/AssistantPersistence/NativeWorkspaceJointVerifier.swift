import CryptoKit
import Foundation

/// Offline artifact verification only. This type grants no handler, runtime or
/// session authority and does not persist a rollback floor.
enum NativeWorkspaceJointVerifier {
    enum Failure: Error, Equatable { case unverified }
    typealias Mode = NativeWorkspaceSignedProfile.Mode

    /// Native facts, never values selected by the document or renderer. Value
    /// semantics detach the capture from later changes to the provider's state.
    struct Binding {
        var active: Bool
        var selected: Bool
        var sessionID: String
        var generation: UInt64
        var revision: UInt64
        var expiresAtMs: UInt64
        var kind: String
        var via: String
        var scopes: [String]
        var origin: String
        var environmentID: String
    }

    struct Inputs {
        let jointEnvelopeBytes: Data
        let packageEnvelopeBytes: Data
        let manifestBytes: Data
        let profileDocumentBytes: Data
        let sourceBytes: [String: Data]
        let bootstrapBytes: Data?
        /// Native-approved Ed25519 SPKI DER, shared by all three verifications.
        let pinnedKeys: [String: Data]
        let expectedServerBundleSHA256: String
        let requiredBootstrapMode: Mode
        // Synchronous, authoritative native callbacks. The owner must serialize
        // its state and exclude concurrent mutation of foreign Data storage while
        // it is copied. These samples are not a subsequent use-time authorization.
        let readBinding: () throws -> Binding
        let readMinimumReleaseCounter: () throws -> UInt64
        let clock: () throws -> UInt64
        /// Must bound acquisition before allocating/reading. A disk adapter must
        /// additionally enforce regular files and refuse symlinks at every component.
        let readAsset: (_ name: String, _ maximumBytes: Int) throws -> Data
    }

    struct Artifact {
        let jointID: String
        let releaseID: String
        let profilePayloadSHA256: String
        let releaseCounter: UInt64
        let expiresAtMs: UInt64
        let serverBundleSHA256: String
        let origin: String
        let environmentID: String
        let routePolicy: String
        let bootstrapMode: Mode
        let fileCount: Int
        let sourceHead: String
        let verifiedAtMs: UInt64
        let bootstrapGlobalName: String?
        var fullWorkspace: Bool { false }
        var productEnabled: Bool { false }
        var runtimeAttestation: Bool { false }
        var reusableSessionAuthorization: Bool { false }
        var operations: [String] { [] }
        private let bytes: Snapshot

        fileprivate init(claims: Claims, bytes: Snapshot, binding: Binding, mode: Mode,
                         sourceHead: String, verifiedAtMs: UInt64, bootstrapGlobalName: String?) {
            self.jointID = NativeWorkspaceJointVerifier.digest(bytes.joint)
            self.releaseID = NativeWorkspaceJointVerifier.digest(bytes.package)
            self.profilePayloadSHA256 = claims.profileHash
            self.releaseCounter = claims.counter
            self.expiresAtMs = claims.expiry
            self.serverBundleSHA256 = claims.bundle
            self.origin = binding.origin
            self.environmentID = binding.environmentID
            self.routePolicy = NativeWorkspaceProtocolProfile.core
            self.bootstrapMode = mode
            self.fileCount = bytes.assets.count
            self.sourceHead = sourceHead
            self.verifiedAtMs = verifiedAtMs
            self.bootstrapGlobalName = bootstrapGlobalName
            self.bytes = bytes
        }

        // Each accessor detaches storage; none performs a callback or a lazy read.
        func jointEnvelope() -> Data { NativeWorkspaceJointVerifier.detached(bytes.joint) }
        func packageEnvelope() -> Data { NativeWorkspaceJointVerifier.detached(bytes.package) }
        func manifest() -> Data { NativeWorkspaceJointVerifier.detached(bytes.manifest) }
        func profileDocument() -> Data { NativeWorkspaceJointVerifier.detached(bytes.profile) }
        func asset(_ name: String) -> Data? {
            guard NativeWorkspaceJointVerifier.assetPath(name) else { return nil }
            return bytes.assets[name].map { NativeWorkspaceJointVerifier.detached($0) }
        }
        func source(_ name: String) -> Data? {
            bytes.sources.first(where: { NativeWorkspaceJointVerifier.exact($0.key, name) })
                .map { NativeWorkspaceJointVerifier.detached($0.value) }
        }
        func bootstrap() -> Data? { bytes.bootstrap.map { NativeWorkspaceJointVerifier.detached($0) } }
    }

    fileprivate struct Snapshot {
        let joint: Data
        let package: Data
        let manifest: Data
        let profile: Data
        let sources: [String: Data]
        let bootstrap: Data?
        var assets: [String: Data] = [:]
    }

    fileprivate struct Claims {
        let counter: UInt64
        let expiry: UInt64
        let bundle: String
        let origin: String
        let environmentID: String
        let packageCount: UInt64
        let packageHash: String
        let manifestCount: UInt64
        let manifestHash: String
        let profileKeyID: String
        let profileCount: UInt64
        let profileHash: String
    }

    private struct FileDescriptor {
        let count: Int
        let hash: String
    }
    private typealias Value = NativeWorkspaceProfileJSONValue
    private typealias Object = [Data: Value]
    private static let maximumInteger: UInt64 = 9_007_199_254_740_991
    private static let sourceNames = ["bootstrap.mjs", "file-fetch.mjs", "renderer-client.mjs"]
    private static let envelopeKeys = ["v", "algorithm", "keyId", "payloadBase64", "signatureBase64"]
    private static let spkiPrefix: [UInt8] = [0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0x00]

    static func verify(_ input: Inputs) throws -> Artifact {
        do { return try checked(input) } catch { throw Failure.unverified }
    }

    private static func checked(_ input: Inputs) throws -> Artifact {
        guard validHash(input.expectedServerBundleSHA256) else { throw Failure.unverified }
        // Freeze every supplied buffer and trust pin before invoking any native
        // callback, including clock/binding/floor readers. Hash and return only these copies.
        var keys: [String: Data] = [:]
        for (id, bytes) in input.pinnedKeys {
            keys[id] = try owned(bytes, maximum: 44)
        }
        var sources: [String: Data] = [:]
        for name in sourceNames {
            guard let supplied = input.sourceBytes.first(where: { exact($0.key, name) })?.value else { throw Failure.unverified }
            sources[name] = try owned(supplied, maximum: 2_097_152)
        }
        let bootstrap: Data?
        switch input.requiredBootstrapMode {
        case .sourceModules:
            guard input.bootstrapBytes == nil else { throw Failure.unverified }
            bootstrap = nil
        case .classicIIFE:
            guard let supplied = input.bootstrapBytes else { throw Failure.unverified }
            bootstrap = try owned(supplied, maximum: 65_536)
        }
        var snapshot = Snapshot(joint: try owned(input.jointEnvelopeBytes, maximum: 8_192),
            package: try owned(input.packageEnvelopeBytes, maximum: 8_192),
            manifest: try owned(input.manifestBytes, maximum: 262_144),
            profile: try owned(input.profileDocumentBytes, maximum: 49_152),
            sources: sources, bootstrap: bootstrap)
        let jointRaw = try signedPayload(snapshot.joint, keys: keys)
        let claims = try jointClaims(jointRaw, expectedBundle: input.expectedServerBundleSHA256,
                                    mode: input.requiredBootstrapMode)

        // Read time AFTER potentially slow floor/binding providers, at both ends.
        let floor = try input.readMinimumReleaseCounter()
        let binding = try capture(input.readBinding())
        let now = try input.clock()
        guard validFloor(floor), now <= maximumInteger, claims.counter >= floor,
              claims.expiry > now, binding.expiresAtMs > now,
              exact(claims.origin, binding.origin), exact(claims.environmentID, binding.environmentID),
              UInt64(snapshot.package.count) == claims.packageCount, digest(snapshot.package) == claims.packageHash,
              UInt64(snapshot.manifest.count) == claims.manifestCount, digest(snapshot.manifest) == claims.manifestHash
        else { throw Failure.unverified }

        // The joint binds the decoded legacy payload and key ID, deliberately NOT
        // the profile outer wrapper. The legacy verifier checks its own signature.
        let document = try object(parse(snapshot.profile, maximum: 49_152), keys: ["environmentId", "signed"])
        let signed = try object(required(document, "signed"), keys: envelopeKeys)
        guard exact(try string(signed, "keyId"), claims.profileKeyID) else { throw Failure.unverified }
        let profileRaw = try base64(string(signed, "payloadBase64"), maximum: 32_768)
        guard UInt64(profileRaw.count) == claims.profileCount, digest(profileRaw) == claims.profileHash
        else { throw Failure.unverified }
        let legacy = try NativeWorkspaceSignedProfile.verify(.init(documentBytes: snapshot.profile, pinnedKeys: keys,
            session: .init(kind: binding.kind, via: binding.via, scopes: binding.scopes,
                           environmentID: binding.environmentID, origin: binding.origin),
            origin: binding.origin, minimumReleaseCounter: floor, nowMilliseconds: now,
            mode: input.requiredBootstrapMode, assets: snapshot.sources, bootstrapBytes: snapshot.bootstrap))
        let legacyPayload = try object(parse(profileRaw, maximum: 32_768))
        guard legacy.releaseCounter == claims.counter, legacy.expiresAtMs == claims.expiry,
              exact(try string(legacyPayload, "serverBundleSHA256"), claims.bundle),
              exact(try string(legacyPayload, "routePolicy"), NativeWorkspaceProtocolProfile.core)
        else { throw Failure.unverified }

        // Verify the package signature independently, even when joint hashes match.
        let packageRaw = try signedPayload(snapshot.package, keys: keys)
        try verifyPackage(packageRaw, manifest: snapshot.manifest, claims: claims)
        let manifest = try validateManifest(snapshot.manifest)
        for name in manifest.files.keys.sorted() {
            guard let descriptor = manifest.files[name] else { throw Failure.unverified }
            let supplied = try input.readAsset(name, descriptor.count)
            let bytes = try owned(supplied, maximum: descriptor.count)
            guard bytes.count == descriptor.count, digest(bytes) == descriptor.hash else { throw Failure.unverified }
            snapshot.assets[name] = bytes
        }

        let finalFloor = try input.readMinimumReleaseCounter()
        let finalBinding = try capture(input.readBinding())
        let finalTime = try input.clock()
        guard validFloor(finalFloor), finalFloor >= floor, claims.counter >= finalFloor,
              sameBinding(binding, finalBinding), finalTime <= maximumInteger, finalTime >= now,
              finalTime < claims.expiry, finalTime < binding.expiresAtMs else { throw Failure.unverified }
        return Artifact(claims: claims, bytes: snapshot, binding: binding, mode: input.requiredBootstrapMode,
                        sourceHead: manifest.sourceHead, verifiedAtMs: finalTime,
                        bootstrapGlobalName: legacy.bootstrap?.globalName)
    }

    private static func jointClaims(_ raw: Data, expectedBundle: String, mode: Mode) throws -> Claims {
        let p = try object(parse(raw, maximum: 4_096), keys: ["domain", "manifestVersion", "releaseCounter",
            "expiresAtMs", "serverBundleSHA256", "routePolicy", "deployment", "package", "profile", "fullWorkspace", "operations"])
        let counter = try number(p, "releaseCounter"), expiry = try number(p, "expiresAtMs")
        let bundle = try string(p, "serverBundleSHA256")
        guard exact(try string(p, "domain"), "woow.native-workspace.joint-release.v1"),
              try number(p, "manifestVersion") == 1, validFloor(counter), validHash(bundle), exact(bundle, expectedBundle),
              exact(try string(p, "routePolicy"), NativeWorkspaceProtocolProfile.core) else { throw Failure.unverified }
        try noCapabilities(p)
        let deployment = try object(required(p, "deployment"), keys: ["origin", "environmentId"])
        let origin = try string(deployment, "origin"), environment = try string(deployment, "environmentId")
        guard NativeWorkspaceSignedProfile.canonicalHTTPSOrigin(origin), identifier(environment) else { throw Failure.unverified }
        let package = try object(required(p, "package"), keys: ["envelopeBytes", "envelopeSHA256", "manifestBytes", "manifestSHA256"])
        let packageCount = try number(package, "envelopeBytes"), manifestCount = try number(package, "manifestBytes")
        let packageHash = try string(package, "envelopeSHA256"), manifestHash = try string(package, "manifestSHA256")
        let profile = try object(required(p, "profile"), keys: ["schemaRevision", "keyId", "payloadBytes", "payloadSHA256", "bootstrapMode"])
        let profileKeyID = try string(profile, "keyId"), profileCount = try number(profile, "payloadBytes")
        let profileHash = try string(profile, "payloadSHA256")
        guard (1...8_192).contains(packageCount), (1...262_144).contains(manifestCount),
              validHash(packageHash), validHash(manifestHash), validKeyID(profileKeyID),
              (1...32_768).contains(profileCount), validHash(profileHash),
              exact(try string(profile, "schemaRevision"), "20261201-signed-profile-schema-3"),
              exact(try string(profile, "bootstrapMode"), mode == .classicIIFE ? "classic-iife" : "source-modules")
        else { throw Failure.unverified }
        return Claims(counter: counter, expiry: expiry, bundle: bundle, origin: origin, environmentID: environment,
                      packageCount: packageCount, packageHash: packageHash, manifestCount: manifestCount,
                      manifestHash: manifestHash, profileKeyID: profileKeyID, profileCount: profileCount, profileHash: profileHash)
    }

    private static func verifyPackage(_ raw: Data, manifest: Data, claims: Claims) throws {
        let p = try object(parse(raw, maximum: 4_096), keys: ["domain", "manifestVersion", "releaseCounter",
            "expiresAtMs", "serverBundleSHA256", "manifest", "fullWorkspace", "operations"])
        guard exact(try string(p, "domain"), "woow.native-workspace.release-package.v1"),
              try number(p, "manifestVersion") == 1, try number(p, "releaseCounter") == claims.counter,
              try number(p, "expiresAtMs") == claims.expiry,
              exact(try string(p, "serverBundleSHA256"), claims.bundle) else { throw Failure.unverified }
        try noCapabilities(p)
        let descriptor = try object(required(p, "manifest"), keys: ["name", "bytes", "sha256"])
        let count = try number(descriptor, "bytes"), hash = try string(descriptor, "sha256")
        guard exact(try string(descriptor, "name"), "candidate.json"), (1...262_144).contains(count), validHash(hash),
              count == UInt64(manifest.count), hash == digest(manifest) else { throw Failure.unverified }
    }

    private static func validateManifest(_ bytes: Data) throws -> (sourceHead: String, files: [String: FileDescriptor]) {
        let m = try object(parse(bytes, maximum: 262_144), keys: ["buildEvidenceSha256", "buildRevision",
            "dependencyInventorySource", "document", "entry", "fullWorkspace", "limitations", "messageInvokeRevision",
            "productEnabled", "purpose", "revision", "routePolicy", "signedProfile", "sourceHead", "sourceOverlays",
            "webArtifactCount", "files", "outputDependencies"])
        let sourceHead = try string(m, "sourceHead"), entry = try string(m, "entry")
        guard exact(try string(m, "revision"), "20261201-workspace-test-input-2"),
              exact(try string(m, "buildRevision"), "20261201-native-entry-build-2"),
              case .bool(false) = try required(m, "fullWorkspace"),
              case .bool(false) = try required(m, "productEnabled"), case .null = try required(m, "signedProfile"),
              lowerHex(sourceHead, count: 40), validHash(try string(m, "buildEvidenceSha256")),
              exact(try string(m, "messageInvokeRevision"), "20261201-message-invoke-2"),
              exact(try string(m, "document"), "web/index.html"), entry.hasPrefix("web/assets/"),
              case .array(let limitations) = try required(m, "limitations"), !limitations.isEmpty
        else { throw Failure.unverified }
        for value in limitations { guard case .string = value else { throw Failure.unverified } }
        let policy = try object(required(m, "routePolicy"), keys: ["id", "sha256"])
        guard exact(try string(policy, "id"), NativeWorkspaceProtocolProfile.core), validHash(try string(policy, "sha256"))
        else { throw Failure.unverified }
        // package.cjs requires presence, but defines no further semantics for
        // purpose, dependencyInventorySource or sourceOverlays. They confer no authority.
        let rawFiles = try object(required(m, "files"))
        guard (1...512).contains(rawFiles.count), try number(m, "webArtifactCount") == UInt64(rawFiles.count - 1),
              rawFiles[Data("web/index.html".utf8)] != nil, rawFiles[Data(entry.utf8)] != nil,
              rawFiles[Data("native/message-invoke.js".utf8)] != nil else { throw Failure.unverified }
        var files: [String: FileDescriptor] = [:]
        var total: UInt64 = 0
        for (rawName, value) in rawFiles {
            guard let name = String(data: rawName, encoding: .utf8), assetPath(name),
                  name.hasPrefix("web/") || exact(name, "native/message-invoke.js") else { throw Failure.unverified }
            let d = try object(value, keys: ["bytes", "sha256"])
            let count = try number(d, "bytes"), hash = try string(d, "sha256")
            guard count <= 16_777_216, validHash(hash) else { throw Failure.unverified }
            total += count
            guard total <= 67_108_864 else { throw Failure.unverified }
            files[name] = FileDescriptor(count: Int(count), hash: hash)
        }
        let graph = try object(required(m, "outputDependencies"))
        guard graph[Data(entry.dropFirst(4).utf8)] != nil else { throw Failure.unverified }
        for (rawName, value) in graph {
            guard let name = String(data: rawName, encoding: .utf8), assetPath(name), files["web/" + name] != nil
            else { throw Failure.unverified }
            let edges = try object(value, keys: ["imports", "dynamicImports", "css", "assets"])
            for refs in edges.values {
                guard case .array(let refs) = refs, refs.count <= 512 else { throw Failure.unverified }
                var seen = Set<Data>()
                for ref in refs {
                    guard case .string(let ref) = ref, assetPath(ref), files["web/" + ref] != nil,
                          seen.insert(Data(ref.utf8)).inserted else { throw Failure.unverified }
                }
            }
        }
        return (sourceHead, files)
    }

    private static func capture(_ b: Binding) throws -> Binding {
        guard b.active, b.selected, identifier(b.sessionID), identifier(b.environmentID),
              b.generation <= maximumInteger, b.revision <= maximumInteger, b.expiresAtMs <= maximumInteger,
              exact(b.kind, "session"), exact(b.via, "bearer"), NativeWorkspaceSignedProfile.canonicalHTTPSOrigin(b.origin),
              b.scopes.contains(where: { exact($0, "client") }),
              b.scopes.allSatisfy({ exact($0, "client") || exact($0, "admin") }),
              Set(b.scopes.map { Data($0.utf8) }).count == b.scopes.count else { throw Failure.unverified }
        var result = b
        result.scopes.sort()
        return result
    }

    private static func sameBinding(_ a: Binding, _ b: Binding) -> Bool {
        a.active == b.active && a.selected == b.selected && exact(a.sessionID, b.sessionID) &&
            a.generation == b.generation && a.revision == b.revision && a.expiresAtMs == b.expiresAtMs &&
            exact(a.kind, b.kind) && exact(a.via, b.via) && exact(a.origin, b.origin) &&
            exact(a.environmentID, b.environmentID) && a.scopes.map { Data($0.utf8) } == b.scopes.map { Data($0.utf8) }
    }

    private static func signedPayload(_ envelope: Data, keys: [String: Data]) throws -> Data {
        let e = try object(parse(envelope, maximum: 8_192), keys: envelopeKeys)
        let id = try string(e, "keyId")
        guard try number(e, "v") == 1, exact(try string(e, "algorithm"), "Ed25519"), validKeyID(id),
              let spki = keys.first(where: { exact($0.key, id) })?.value,
              spki.count == 44, Array(spki.prefix(12)) == spkiPrefix
        else { throw Failure.unverified }
        let raw = try base64(string(e, "payloadBase64"), maximum: 4_096)
        let signature = try base64(string(e, "signatureBase64"), maximum: 64)
        let key = try Curve25519.Signing.PublicKey(rawRepresentation: Data(spki.suffix(32)))
        guard signature.count == 64, key.isValidSignature(signature, for: raw) else { throw Failure.unverified }
        return raw
    }

    private static func noCapabilities(_ value: Object) throws {
        guard case .bool(false) = try required(value, "fullWorkspace"),
              case .array(let operations) = try required(value, "operations"), operations.isEmpty else { throw Failure.unverified }
    }
    private static func parse(_ bytes: Data, maximum: Int) throws -> Value {
        try NativeWorkspaceProfileJSON.parse(bytes, maximumBytes: maximum)
    }
    private static func object(_ value: Value, keys: [String]? = nil) throws -> Object {
        guard case .object(let result) = value else { throw Failure.unverified }
        if let keys = keys, Set(result.keys) != Set(keys.map { Data($0.utf8) }) { throw Failure.unverified }
        return result
    }
    private static func required(_ object: Object, _ key: String) throws -> Value {
        guard let value = object[Data(key.utf8)] else { throw Failure.unverified }
        return value
    }
    private static func string(_ object: Object, _ key: String) throws -> String {
        guard case .string(let value) = try required(object, key) else { throw Failure.unverified }
        return value
    }
    private static func number(_ object: Object, _ key: String) throws -> UInt64 {
        guard case .number(let value) = try required(object, key), value <= maximumInteger else { throw Failure.unverified }
        return value
    }
    private static func base64(_ value: String, maximum: Int) throws -> Data {
        guard value.utf8.count <= 4 * ((maximum + 2) / 3), let bytes = Data(base64Encoded: value),
              bytes.count <= maximum, exact(bytes.base64EncodedString(), value) else { throw Failure.unverified }
        return bytes
    }
    private static func owned(_ bytes: Data, maximum: Int) throws -> Data {
        try NativeWorkspaceSignedProfile.ownedBytes(bytes, maximumBytes: maximum)
    }
    private static func detached(_ bytes: Data) -> Data {
        bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress, !raw.isEmpty else { return Data() }
            return Data(bytes: base, count: raw.count)
        }
    }
    private static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
    private static func exact(_ a: String, _ b: String) -> Bool { a.utf8.elementsEqual(b.utf8) }
    private static func validFloor(_ value: UInt64) -> Bool { (1...maximumInteger).contains(value) }
    private static func identifier(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 256 && !value.utf8.contains { $0 < 32 || $0 == 127 }
    }
    private static func validHash(_ value: String) -> Bool { lowerHex(value, count: 64) }
    private static func lowerHex(_ value: String, count: Int) -> Bool {
        value.utf8.count == count && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private static func alphanumeric(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
    }
    private static func validKeyID(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        return (1...64).contains(bytes.count) && bytes.first.map { alphanumeric($0) } == true &&
            bytes.allSatisfy { alphanumeric($0) || [45, 46, 95].contains($0) }
    }
    private static func assetPath(_ value: String) -> Bool {
        (1...240).contains(value.utf8.count) && value.utf8.allSatisfy { alphanumeric($0) || [45, 46, 47, 95].contains($0) } &&
            value.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }
}

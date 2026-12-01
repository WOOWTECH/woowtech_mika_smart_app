import CoreFoundation
import CryptoKit
import Foundation
import XCTest
@testable import AssistantPersistence

/// Synthetic, offline artifact tests only. Fixture public keys never enter app trust.
final class NativeWorkspaceJointVerifierTests: XCTestCase {
    private typealias V = NativeWorkspaceJointVerifier

    func testAll43ExactPublicVectorsReachNativeVerifier() throws {
        let root = try JointFixture.load()
        let cases = try XCTUnwrap(root["cases"] as? [[String: Any]])
        XCTAssertEqual(cases.count, 43)
        XCTAssertEqual(Set(cases.compactMap { $0["name"] as? String }).count, 43)
        var positive = 0, negative = 0, invoked = 0
        for item in cases {
            // Setup errors escape the test; they never satisfy a negative vector.
            let fixture = try JointFixture(root: root, item: item)
            let name = try JointFixture.string(item["name"])
            let expected = try JointFixture.string(item["expected"])
            guard ["verified-no-capabilities", "JOINT_RELEASE_UNVERIFIED"].contains(expected) else {
                throw JointFixture.Error.invalid
            }
            let inputs = fixture.inputs()
            invoked += 1
            if expected == "verified-no-capabilities" {
                positive += 1
                let artifact = try V.verify(inputs)
                XCTAssertFalse(artifact.fullWorkspace, name)
                XCTAssertFalse(artifact.productEnabled, name)
                XCTAssertFalse(artifact.runtimeAttestation, name)
                XCTAssertFalse(artifact.reusableSessionAuthorization, name)
                XCTAssertTrue(artifact.operations.isEmpty, name)
                XCTAssertEqual(artifact.releaseCounter, 10, name)
                XCTAssertEqual(artifact.expiresAtMs, 1_700_000_060_000, name)
                XCTAssertEqual(artifact.verifiedAtMs, fixture.now, name)
                XCTAssertEqual(artifact.jointID, JointFixture.digest(fixture.joint), name)
                XCTAssertEqual(artifact.releaseID, JointFixture.digest(fixture.package), name)
                XCTAssertEqual(artifact.serverBundleSHA256, fixture.bundle, name)
                XCTAssertEqual(artifact.origin, fixture.binding.origin, name)
                XCTAssertEqual(artifact.environmentID, fixture.binding.environmentID, name)
                XCTAssertTrue(artifact.bootstrapMode == fixture.mode, name)
                XCTAssertEqual(artifact.bootstrapGlobalName, fixture.mode == .classicIIFE ? "WorkspaceBootstrapCandidate" : nil, name)
                XCTAssertEqual(artifact.jointEnvelope(), fixture.joint, name)
                XCTAssertEqual(artifact.packageEnvelope(), fixture.package, name)
                XCTAssertEqual(artifact.profileDocument(), fixture.profile, name)
                XCTAssertEqual(artifact.manifest(), fixture.manifest, name)
                XCTAssertEqual(artifact.bootstrap(), fixture.bootstrap, name)
                XCTAssertEqual(artifact.fileCount, fixture.files.count, name)
                for (path, bytes) in fixture.files { XCTAssertEqual(artifact.asset(path), bytes, name + path) }
                for (path, bytes) in fixture.sources { XCTAssertEqual(artifact.source(path), bytes, name + path) }
                XCTAssertNil(artifact.asset("../candidate.json"))
                XCTAssertNil(artifact.source("unknown.mjs"))
            } else {
                negative += 1
                XCTAssertThrowsError(try V.verify(inputs), name) { error in
                    XCTAssertEqual(error as? V.Failure, .unverified, name)
                }
            }
        }
        XCTAssertEqual(invoked, 43)
        XCTAssertEqual(positive, 3)
        XCTAssertEqual(negative, 40)
    }

    func testDistinctApprovedKeysAndAllThreeIndependentTrustRequirements() throws {
        let signer = JointTestSigner()
        let valid = try JointFixture()
        try signer.reseal(valid)
        XCTAssertNoThrow(try V.verify(valid.inputs()))
        for id in ["test-joint", "test-package", "test-profile"] {
            let f = try JointFixture()
            try signer.reseal(f)
            f.keys.removeValue(forKey: id)
            rejected(f, noAssetReads: true)
        }
    }

    func testTrustKeyIDDoesNotUseSwiftCanonicalEquivalence() throws {
        let f = try JointFixture()
        try JointTestSigner(jointKeyID: "K").reseal(f)
        XCTAssertNoThrow(try V.verify(f.inputs()))
        let pin = try XCTUnwrap(f.keys.removeValue(forKey: "K"))
        f.keys["\u{212a}"] = pin
        rejected(f, noAssetReads: true)
    }

    func testInnerCounterExpiryAndBundleCannotDisagreeEvenWithResealedJoint() throws {
        let signer = JointTestSigner()
        let replacements: [(String, Any)] = [("releaseCounter", 11), ("expiresAtMs", 1_700_000_060_001 as UInt64),
                                           ("serverBundleSHA256", String(repeating: "b", count: 64))]
        for (key, value) in replacements {
            let profile = try JointFixture()
            try signer.reseal(profile, profileMutation: { $0[key] = value })
            rejected(profile, noAssetReads: true)
            let package = try JointFixture()
            try signer.reseal(package, packageMutation: { $0[key] = value })
            rejected(package, noAssetReads: true)
        }
    }

    func testProfileOuterReserializationAllowedButPackageOuterBytesBound() throws {
        let profile = try JointFixture()
        profile.profile = try JSONSerialization.data(withJSONObject: JointFixture.object(profile.profile), options: [.prettyPrinted, .sortedKeys])
        XCTAssertNoThrow(try V.verify(profile.inputs()))
        let package = try JointFixture()
        package.package = try JSONSerialization.data(withJSONObject: JointFixture.object(package.package), options: [.prettyPrinted, .sortedKeys])
        rejected(package, noAssetReads: true)
        let manifest = try JointFixture()
        manifest.manifest.append(0x20)
        rejected(manifest, noAssetReads: true)
    }

    func testBindingInvalidationDuringAssetIO() throws {
        let mutations: [(String, (inout V.Binding) -> Void)] = [
            ("revocation", { $0.active = false }), ("selection", { $0.selected = false }),
            ("session", { $0.sessionID += "-new" }), ("generation", { $0.generation += 1 }),
            ("authorization revision", { $0.revision += 1 }), ("expiry", { $0.expiresAtMs += 1 }),
            ("kind", { $0.kind = "other" }), ("via", { $0.via = "cookie" }),
            ("scopes", { $0.scopes = ["client", "admin"] }),
            ("origin", { $0.origin = "https://other.invalid" }), ("environment", { $0.environmentID += "-new" })
        ]
        for (name, mutate) in mutations {
            let f = try JointFixture()
            f.onAsset = { _, _ in mutate(&f.binding) }
            rejected(f, message: name)
            XCTAssertTrue(f.events.contains(where: { $0.hasPrefix("asset:") }), name)
        }
    }

    func testScopeOrderIsImmaterialButDuplicatesAreRejected() throws {
        let f = try JointFixture()
        f.binding.scopes = ["admin", "client"]
        f.onAsset = { _, _ in f.binding.scopes = ["client", "admin"] }
        defer { f.clearHooks() }
        XCTAssertNoThrow(try V.verify(f.inputs()))
        let duplicate = try JointFixture()
        duplicate.binding.scopes = ["client", "client"]
        rejected(duplicate, noAssetReads: true)
        let finalDuplicate = try JointFixture()
        finalDuplicate.onAsset = { _, _ in finalDuplicate.binding.scopes = ["client", "client"] }
        rejected(finalDuplicate)
    }

    func testUnicodeIdentifiersUseBytesAtInitialAndFinalBindings() throws {
        let f = try JointFixture()
        f.binding.sessionID = "caf\u{e9}"
        f.onAsset = { _, _ in f.binding.sessionID = "cafe\u{301}" }
        // These compare equal with Swift String ==, but identify different native sessions.
        rejected(f)
        let env = try JointFixture()
        env.binding.environmentID = "caf\u{e9}"
        var document = try JointFixture.object(env.profile)
        document["environmentId"] = env.binding.environmentID
        env.profile = try JointFixture.json(document)
        try JointTestSigner().reseal(env, jointMutation: { p in
            var deployment = try JointFixture.dictionary(p["deployment"])
            deployment["environmentId"] = env.binding.environmentID
            p["deployment"] = deployment
        })
        XCTAssertNoThrow(try V.verify(env.inputs()))
        env.binding.environmentID = "cafe\u{301}"
        // Keep the unsigned wrapper consistent with native state so the legacy
        // environment guard cannot mask a joint deployment byte-comparison bug.
        document = try JointFixture.object(env.profile)
        document["environmentId"] = env.binding.environmentID
        env.profile = try JointFixture.json(document)
        XCTAssertNoThrow(try NativeWorkspaceSignedProfile.verify(.init(
            documentBytes: env.profile, pinnedKeys: env.keys,
            session: .init(kind: env.binding.kind, via: env.binding.via, scopes: env.binding.scopes,
                           environmentID: env.binding.environmentID, origin: env.binding.origin),
            origin: env.binding.origin, minimumReleaseCounter: env.floor, nowMilliseconds: env.now,
            mode: env.mode, assets: env.sources, bootstrapBytes: env.bootstrap)))
        rejected(env, noAssetReads: true)
    }

    func testFloorAndClockRecheckedAfterAssetIO() throws {
        let mutations: [(String, (JointFixture) -> Void)] = [
            ("floor advanced", { $0.floor = 11 }), ("floor regressed", { $0.floor = 9 }),
            ("zero floor", { $0.floor = 0 }), ("unsafe floor", { $0.floor = UInt64.max }),
            ("time regressed", { $0.now -= 1 }), ("joint expiry", { $0.now = 1_700_000_060_000 }),
            ("unsafe time", { $0.now = UInt64.max })
        ]
        for (name, mutate) in mutations {
            let f = try JointFixture()
            f.onAsset = { _, _ in mutate(f) }
            rejected(f, message: name)
        }
        let expiredSession = try JointFixture()
        expiredSession.binding.expiresAtMs = expiredSession.now + 1
        expiredSession.onAsset = { _, _ in expiredSession.now = expiredSession.binding.expiresAtMs }
        rejected(expiredSession)
        let floorAdvanceWithinRelease = try JointFixture()
        floorAdvanceWithinRelease.floor = 9
        floorAdvanceWithinRelease.onAsset = { _, _ in floorAdvanceWithinRelease.floor = 10 }
        defer { floorAdvanceWithinRelease.clearHooks() }
        XCTAssertNoThrow(try V.verify(floorAdvanceWithinRelease.inputs()))
    }

    func testTimeSampleOccursAfterFloorAndBindingAtBothEnds() throws {
        let f = try JointFixture()
        XCTAssertNoThrow(try V.verify(f.inputs()))
        XCTAssertEqual(Array(f.events.prefix(3)), ["floor", "binding", "clock"])
        XCTAssertEqual(Array(f.events.suffix(3)), ["floor", "binding", "clock"])
        for stage in ["floor", "binding"] {
            for occurrence in [1, 2] {
                let delayed = try JointFixture()
                var reads = 0
                let hook: () throws -> Void = {
                    reads += 1
                    if reads == occurrence { delayed.now = 1_700_000_060_000 }
                }
                if stage == "floor" { delayed.onFloor = hook } else { delayed.onBinding = hook }
                rejected(delayed, message: stage + String(occurrence), noAssetReads: occurrence == 1)
            }
        }
    }

    func testNativeCallbackErrorsAreUniformlyRejected() throws {
        for stage in ["floor", "binding", "clock", "asset"] {
            let f = try JointFixture()
            let fail: () throws -> Void = { throw JointFixture.Error.invalid }
            switch stage {
            case "floor": f.onFloor = fail
            case "binding": f.onBinding = fail
            case "clock": f.onClock = fail
            default: f.onAsset = { _, _ in throw JointFixture.Error.invalid }
            }
            rejected(f, message: stage)
        }
    }

    func testSourceModeRejectsEvenEmptyClassicBytes() throws {
        let root = try JointFixture.load()
        let cases = try XCTUnwrap(root["cases"] as? [[String: Any]])
        let item = try XCTUnwrap(cases.first { $0["name"] as? String == "source modules exact pair" })
        let f = try JointFixture(root: root, item: item)
        f.bootstrap = Data()
        rejected(f, noAssetReads: true)
    }

    func testActualInputAndReaderLengthsAreBounded() throws {
        let mutations: [(JointFixture) -> Void] = [
            { $0.joint = Data(repeating: 0, count: 8_193) },
            { $0.package = Data(repeating: 0, count: 8_193) },
            { $0.manifest = Data(repeating: 0, count: 262_145) },
            { $0.profile = Data(repeating: 0, count: 49_153) },
            { $0.sources["bootstrap.mjs"] = Data(repeating: 0, count: 2_097_153) },
            { $0.bootstrap = Data(repeating: 0, count: 65_537) }
        ]
        for mutate in mutations {
            let f = try JointFixture()
            mutate(f)
            rejected(f, noAssetReads: true)
            XCTAssertTrue(f.events.isEmpty)
        }
        for adjustment in [-1, 1] {
            let f = try JointFixture()
            f.onAsset = { name, maximum in
                f.files[name] = Data(repeating: 0, count: maximum + adjustment)
            }
            rejected(f)
        }
    }

    func testSnapshotsPrecedeEvenInitialNativeCallbacksAndAccessorsDetach() throws {
        let f = try JointFixture()
        let originalJoint = f.joint, originalPackage = f.package, originalManifest = f.manifest, originalProfile = f.profile
        let originalSources = f.sources, originalBootstrap = f.bootstrap
        var foreign: [JointForeignBuffer] = []
        func borrowed(_ bytes: Data) -> Data {
            let buffer = JointForeignBuffer(bytes)
            foreign.append(buffer)
            return buffer.data
        }
        f.joint = borrowed(f.joint); f.package = borrowed(f.package)
        f.manifest = borrowed(f.manifest); f.profile = borrowed(f.profile)
        f.sources = f.sources.mapValues { borrowed($0) }
        f.bootstrap = try borrowed(XCTUnwrap(f.bootstrap))
        f.keys = f.keys.mapValues { borrowed($0) }
        f.onFloor = { foreign.forEach { $0.zero() } }
        defer { f.clearHooks() }
        let artifact = try V.verify(f.inputs())
        XCTAssertEqual(artifact.jointEnvelope(), originalJoint)
        XCTAssertEqual(artifact.packageEnvelope(), originalPackage)
        XCTAssertEqual(artifact.manifest(), originalManifest)
        XCTAssertEqual(artifact.profileDocument(), originalProfile)
        XCTAssertEqual(artifact.bootstrap(), originalBootstrap)
        for (name, bytes) in originalSources { XCTAssertEqual(artifact.source(name), bytes) }
        var escaped = artifact.jointEnvelope()
        escaped.resetBytes(in: 0..<escaped.count)
        XCTAssertEqual(artifact.jointEnvelope(), originalJoint)
        let calls = f.events
        _ = artifact.asset("web/index.html")
        XCTAssertEqual(f.events, calls)
        withExtendedLifetime(foreign) {}
    }

    func testPackageAssetsCopiedBeforeNextCallback() throws {
        let f = try JointFixture()
        let originals = f.files
        let buffers = originals.mapValues { JointForeignBuffer($0) }
        f.files = buffers.mapValues { $0.data }
        var previous: JointForeignBuffer?
        f.onAsset = { name, maximum in
            XCTAssertEqual(maximum, originals[name]?.count)
            previous?.zero()
            previous = buffers[name]
        }
        f.onFloor = { previous?.zero() }
        defer { f.clearHooks() }
        let artifact = try V.verify(f.inputs())
        for (name, bytes) in originals { XCTAssertEqual(artifact.asset(name), bytes) }
        withExtendedLifetime(buffers) {}
    }

    func testSignedPackageManifestPathsGraphAndLimitsBeforeAssetReads() throws {
        let signer = JointTestSigner()
        let mutations: [(String, (inout [String: Any]) throws -> Void)] = [
            ("unknown root", { $0["extra"] = false }),
            ("enabled product", { $0["productEnabled"] = true }),
            ("missing entry graph", { $0["outputDependencies"] = [:] as [String: Any] }),
            ("dependency traversal", { m in try Self.graphRefs(&m, refs: ["../outside.js"]) }),
            ("missing dependency", { m in try Self.graphRefs(&m, refs: ["assets/missing.js"]) }),
            ("duplicate dependency", { m in try Self.graphRefs(&m, refs: ["assets/main.js", "assets/main.js"]) }),
            ("unknown edge", { m in
                var graph = try JointFixture.dictionary(m["outputDependencies"])
                var edges = try JointFixture.dictionary(graph["assets/main.js"])
                edges["other"] = [String]()
                graph["assets/main.js"] = edges; m["outputDependencies"] = graph
            }),
            ("oversized file", { m in try Self.fileSize(&m, name: "web/assets/main.js", count: 16_777_217) }),
            ("total bytes", { m in
                var files = try JointFixture.dictionary(m["files"])
                for i in 0..<5 { files["web/assets/large\(i).js"] = ["bytes": 16_777_216, "sha256": String(repeating: "a", count: 64)] }
                m["files"] = files; m["webArtifactCount"] = files.count - 1
            }),
            ("file count", { m in
                var files = try JointFixture.dictionary(m["files"])
                for i in 0..<510 { files["web/assets/empty\(i).js"] = ["bytes": 0, "sha256": JointFixture.digest(Data())] }
                m["files"] = files; m["webArtifactCount"] = files.count - 1
            }),
            ("path traversal", { m in
                var files = try JointFixture.dictionary(m["files"])
                files["web/../outside.js"] = ["bytes": 0, "sha256": JointFixture.digest(Data())]
                m["files"] = files; m["webArtifactCount"] = files.count - 1
            })
        ]
        for (name, mutate) in mutations {
            let f = try JointFixture()
            var manifest = try JointFixture.object(f.manifest)
            try mutate(&manifest)
            f.manifest = try JointFixture.json(manifest)
            try signer.reseal(f)
            rejected(f, message: name, noAssetReads: true)
        }
        // Zero bytes is a valid package file, including an empty entry artifact.
        let empty = try JointFixture()
        var manifest = try JointFixture.object(empty.manifest)
        var files = try JointFixture.dictionary(manifest["files"])
        files["web/assets/main.js"] = ["bytes": 0, "sha256": JointFixture.digest(Data())]
        files["web/assets/K.js"] = ["bytes": 0, "sha256": JointFixture.digest(Data())]
        manifest["files"] = files; manifest["webArtifactCount"] = files.count - 1
        empty.manifest = try JointFixture.json(manifest)
        empty.files["web/assets/main.js"] = Data()
        empty.files["web/assets/K.js"] = Data()
        try signer.reseal(empty)
        let artifact = try V.verify(empty.inputs())
        XCTAssertEqual(artifact.asset("web/assets/main.js"), Data())
        XCTAssertEqual(artifact.asset("web/assets/K.js"), Data())
        XCTAssertNil(artifact.asset("web/assets/\u{212a}.js"))
    }

    private func rejected(_ f: JointFixture, message: String = "", noAssetReads: Bool = false,
                          file: StaticString = #filePath, line: UInt = #line) {
        defer { f.clearHooks() }
        let start = f.events.count
        XCTAssertThrowsError(try V.verify(f.inputs()), message, file: file, line: line) { error in
            XCTAssertEqual(error as? V.Failure, .unverified, message, file: file, line: line)
        }
        if noAssetReads {
            XCTAssertFalse(f.events.dropFirst(start).contains(where: { $0.hasPrefix("asset:") }), message, file: file, line: line)
        }
    }
    private static func graphRefs(_ m: inout [String: Any], refs: [String]) throws {
        var graph = try JointFixture.dictionary(m["outputDependencies"])
        var edges = try JointFixture.dictionary(graph["assets/main.js"])
        edges["imports"] = refs; graph["assets/main.js"] = edges; m["outputDependencies"] = graph
    }
    private static func fileSize(_ m: inout [String: Any], name: String, count: Int) throws {
        var files = try JointFixture.dictionary(m["files"])
        var descriptor = try JointFixture.dictionary(files[name])
        descriptor["bytes"] = count; files[name] = descriptor; m["files"] = files
    }
}

private final class JointFixture {
    typealias V = NativeWorkspaceJointVerifier
    enum Error: Swift.Error { case invalid }
    var joint: Data, package: Data, manifest: Data, profile: Data
    var sources: [String: Data], files: [String: Data], keys: [String: Data]
    var bootstrap: Data?
    var bundle: String
    var mode: V.Mode
    var binding: V.Binding
    var floor: UInt64, now: UInt64
    var events: [String] = []
    var onFloor: (() throws -> Void)?
    var onBinding: (() throws -> Void)?
    var onClock: (() throws -> Void)?
    var onAsset: ((String, Int) throws -> Void)?

    convenience init() throws { try self.init(root: Self.load(), item: ["overrides": [:] as [String: Any]]) }
    init(root: [String: Any], item: [String: Any]) throws {
        var p = try Self.dictionary(root["defaults"])
        for (key, value) in try Self.dictionary(item["overrides"]) { p[key] = value }
        joint = try Self.decode(p["jointEnvelopeBase64"])
        package = try Self.decode(p["packageEnvelopeBase64"])
        manifest = try Self.decode(p["manifestBase64"])
        profile = try Self.decode(p["profileDocumentBase64"])
        sources = try Self.dictionary(p["sourceBase64"]).mapValues { try Self.decode($0) }
        files = try Self.dictionary(p["filesBase64"]).mapValues { try Self.decode($0) }
        bootstrap = p["bootstrapBase64"] is NSNull ? nil : try Self.decode(p["bootstrapBase64"])
        let keyID = try Self.string(root["keyId"])
        let ids: [String]
        if let override = p["trustedKeyIds"] {
            guard let supplied = override as? [String] else { throw Error.invalid }; ids = supplied
        } else { ids = [keyID] }
        keys = ids.contains(keyID) ? [keyID: try Self.decode(root["publicKeySPKIBase64"])] : [:]
        bundle = try Self.string(p["expectedServerBundleSHA256"])
        switch try Self.string(p["requiredBootstrapMode"]) {
        case "classic-iife": mode = .classicIIFE
        case "source-modules": mode = .sourceModules
        default: throw Error.invalid
        }
        let b = try Self.dictionary(p["binding"])
        guard let scopes = b["scopes"] as? [String] else { throw Error.invalid }
        binding = V.Binding(active: try Self.bool(b["active"]), selected: try Self.bool(b["selected"]),
            sessionID: try Self.string(b["sessionId"]), generation: try Self.number(b["generation"]),
            revision: try Self.number(b["revision"]), expiresAtMs: try Self.number(b["expiresAtMs"]),
            kind: try Self.string(b["kind"]), via: try Self.string(b["via"]), scopes: scopes,
            origin: try Self.string(b["origin"]), environmentID: try Self.string(b["environmentId"]))
        floor = try Self.number(p["minimumReleaseCounter"]); now = try Self.number(p["now"])
    }

    func inputs() -> V.Inputs {
        V.Inputs(jointEnvelopeBytes: joint, packageEnvelopeBytes: package, manifestBytes: manifest,
            profileDocumentBytes: profile, sourceBytes: sources, bootstrapBytes: bootstrap, pinnedKeys: keys,
            expectedServerBundleSHA256: bundle, requiredBootstrapMode: mode,
            readBinding: { self.events.append("binding"); try self.onBinding?(); return self.binding },
            readMinimumReleaseCounter: { self.events.append("floor"); try self.onFloor?(); return self.floor },
            clock: { self.events.append("clock"); try self.onClock?(); return self.now },
            readAsset: { name, maximum in
                self.events.append("asset:" + name); try self.onAsset?(name, maximum)
                guard let bytes = self.files[name] else { throw Error.invalid }
                return bytes
            })
    }

    func clearHooks() { onFloor = nil; onBinding = nil; onClock = nil; onAsset = nil }

    static func load() throws -> [String: Any] {
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/signed-joint-v1/joint-vectors.json")
        let bytes = try Data(contentsOf: path)
        guard bytes.count == 75_940, digest(bytes) == "4441bf2f3a3b3fd34da993cba52860a3fb274cef280264de04ed73eeddf2ad22" else { throw Error.invalid }
        let root = try object(bytes)
        guard try string(root["revision"]) == "20261201-joint-release-v1-vectors-1" else { throw Error.invalid }
        return root
    }
    static func dictionary(_ value: Any?) throws -> [String: Any] {
        guard let value = value as? [String: Any] else { throw Error.invalid }; return value
    }
    static func string(_ value: Any?) throws -> String {
        guard let value = value as? String else { throw Error.invalid }; return value
    }
    static func number(_ value: Any?) throws -> UInt64 {
        guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
              value.doubleValue >= 0, value.doubleValue.rounded() == value.doubleValue,
              value.doubleValue <= 9_007_199_254_740_991 else { throw Error.invalid }
        return value.uint64Value
    }
    static func bool(_ value: Any?) throws -> Bool {
        guard let value = value as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { throw Error.invalid }
        return value.boolValue
    }
    static func decode(_ value: Any?) throws -> Data {
        let text = try string(value)
        guard let bytes = Data(base64Encoded: text), bytes.base64EncodedString() == text else { throw Error.invalid }
        return bytes
    }
    static func object(_ bytes: Data) throws -> [String: Any] { try dictionary(JSONSerialization.jsonObject(with: bytes)) }
    static func json(_ object: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) }
    static func digest(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
}

/// Fresh, ephemeral test keys. No key bytes are stored on disk or used by production.
private struct JointTestSigner {
    private let joint = Curve25519.Signing.PrivateKey()
    private let package = Curve25519.Signing.PrivateKey()
    private let profile = Curve25519.Signing.PrivateKey()
    private let jointKeyID: String
    typealias Mutation = (inout [String: Any]) throws -> Void

    init(jointKeyID: String = "test-joint") { self.jointKeyID = jointKeyID }

    func reseal(_ f: JointFixture, profileMutation: Mutation? = nil,
                packageMutation: Mutation? = nil, jointMutation: Mutation? = nil) throws {
        var document = try JointFixture.object(f.profile)
        let oldSigned = try JointFixture.dictionary(document["signed"])
        var profilePayload = try payload(oldSigned)
        try profileMutation?(&profilePayload)
        let profileRaw = try JointFixture.json(profilePayload)
        document["signed"] = try envelope(profileRaw, id: "test-profile", key: profile)
        f.profile = try JointFixture.json(document)
        var packagePayload = try payload(JointFixture.object(f.package))
        packagePayload["manifest"] = ["name": "candidate.json", "bytes": f.manifest.count, "sha256": JointFixture.digest(f.manifest)]
        try packageMutation?(&packagePayload)
        f.package = try JointFixture.json(envelope(JointFixture.json(packagePayload), id: "test-package", key: package))
        var jointPayload = try payload(JointFixture.object(f.joint))
        jointPayload["package"] = ["envelopeBytes": f.package.count, "envelopeSHA256": JointFixture.digest(f.package),
                                   "manifestBytes": f.manifest.count, "manifestSHA256": JointFixture.digest(f.manifest)]
        var profileClaim = try JointFixture.dictionary(jointPayload["profile"])
        profileClaim["keyId"] = "test-profile"; profileClaim["payloadBytes"] = profileRaw.count
        profileClaim["payloadSHA256"] = JointFixture.digest(profileRaw); jointPayload["profile"] = profileClaim
        try jointMutation?(&jointPayload)
        f.joint = try JointFixture.json(envelope(JointFixture.json(jointPayload), id: jointKeyID, key: joint))
        f.keys = [jointKeyID: spki(joint), "test-package": spki(package), "test-profile": spki(profile)]
    }
    private func payload(_ envelope: [String: Any]) throws -> [String: Any] {
        try JointFixture.object(JointFixture.decode(envelope["payloadBase64"]))
    }
    private func envelope(_ raw: Data, id: String, key: Curve25519.Signing.PrivateKey) throws -> [String: Any] {
        ["v": 1, "algorithm": "Ed25519", "keyId": id, "payloadBase64": raw.base64EncodedString(),
         "signatureBase64": try key.signature(for: raw).base64EncodedString()]
    }
    private func spki(_ key: Curve25519.Signing.PrivateKey) -> Data {
        Data([0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0x00]) + key.publicKey.rawRepresentation
    }
}

private final class JointForeignBuffer {
    private let pointer: UnsafeMutableRawPointer
    private let count: Int
    init(_ bytes: Data) {
        count = bytes.count
        pointer = .allocate(byteCount: max(1, bytes.count), alignment: 1)
        bytes.withUnsafeBytes { raw in
            if let base = raw.baseAddress, !raw.isEmpty { pointer.copyMemory(from: base, byteCount: raw.count) }
        }
    }
    var data: Data { Data(bytesNoCopy: pointer, count: count, deallocator: .none) }
    func zero() { pointer.initializeMemory(as: UInt8.self, repeating: 0, count: count) }
    deinit { pointer.deallocate() }
}

import CryptoKit
import CoreFoundation
import Foundation
import XCTest
@testable import AssistantPersistence

/// Public synthetic HA profile-v3 vectors. The fixture keys are never release trust.
/// Tests exercise the native candidate directly; no WebKit, endpoint or device is involved.
final class NativeWorkspaceSignedProfileTests: XCTestCase {
    private enum FixtureError: Error { case invalid(String) }
    private enum InputRejection: Error { case invalid(String) }
    private typealias Verifier = NativeWorkspaceSignedProfile

    private func dictionary(_ value: Any?, _ name: String) throws -> [String: Any] {
        guard let value = value as? [String: Any] else { throw FixtureError.invalid(name) }
        return value
    }

    private func string(_ value: Any?, _ name: String) throws -> String {
        guard let value = value as? String else { throw FixtureError.invalid(name) }
        return value
    }

    private func number(_ value: Any?, _ name: String) throws -> UInt64 {
        guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
              value.doubleValue >= 0, value.doubleValue.rounded() == value.doubleValue,
              value.doubleValue <= 9_007_199_254_740_991 else { throw InputRejection.invalid(name) }
        return value.uint64Value
    }

    private func decode(_ value: Any?, _ name: String) throws -> Data {
        let text = try string(value, name)
        guard let bytes = Data(base64Encoded: text), bytes.base64EncodedString() == text else {
            throw FixtureError.invalid(name)
        }
        return bytes
    }

    private func load(_ filename: String, revision: String, count: Int) throws -> [String: Any] {
        let expectedBytes: Int
        let expectedSHA256: String
        switch filename {
        case "profile-v2-vectors.json":
            expectedBytes = 311_233
            expectedSHA256 = "3117637a1884d66496356577358d392ee21559021265278a861744d00bc5bbc7"
        case "profile-wire-v3-vectors.json":
            expectedBytes = 440_342
            expectedSHA256 = "8ecbf65a3737080ee0eced62497624237a9911bafbcd6950841f44fab0fb5268"
        default:
            throw FixtureError.invalid("unknown fixture")
        }
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/signed-profile-v3/" + filename)
        let data = try Data(contentsOf: path)
        guard data.count == expectedBytes,
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == expectedSHA256 else {
            throw FixtureError.invalid("fixture byte count or SHA-256 mismatch")
        }
        let root = try dictionary(JSONSerialization.jsonObject(with: data), "root")
        XCTAssertEqual(root["revision"] as? String, revision)
        guard let cases = root["cases"] as? [[String: Any]] else { throw FixtureError.invalid("cases") }
        XCTAssertEqual(cases.count, count)
        XCTAssertEqual(Set(cases.compactMap { $0["name"] as? String }).count, count)
        return root
    }

    /// Apply own-property overrides, including explicit null; never fall back to defaults for null.
    private func input(_ root: [String: Any], _ item: [String: Any], raw: Bool) throws -> Verifier.Inputs {
        var parameters = try dictionary(root["defaults"], "defaults")
        for (key, value) in try dictionary(item["overrides"], "overrides") { parameters[key] = value }
        guard let session = parameters["session"] as? [String: Any] else {
            throw InputRejection.invalid("session")
        }
        guard let scopes = session["scopes"] as? [String] else { throw InputRejection.invalid("session.scopes") }
        let nativeSession = Verifier.Session(kind: try string(session["kind"], "session.kind"),
            via: try string(session["via"], "session.via"), scopes: scopes,
            environmentID: try string(session["environmentId"], "session.environmentId"),
            origin: try string(session["origin"], "session.origin"))
        guard let modeName = parameters["requiredBootstrapMode"] as? String else {
            throw InputRejection.invalid("requiredBootstrapMode")
        }
        let mode: Verifier.Mode
        switch modeName {
        case "source-modules": mode = .sourceModules
        case "classic-iife": mode = .classicIIFE
        default: throw InputRejection.invalid("requiredBootstrapMode")
        }
        guard let encodedAssets = parameters["assetsBase64"] as? [String: Any] else {
            throw InputRejection.invalid("assetsBase64")
        }
        var assets: [String: Data] = [:]
        for (name, value) in encodedAssets {
            if value is NSNull { throw InputRejection.invalid("asset bytes") }
            assets[name] = try decode(value, "asset bytes")
        }
        let bootstrap: Data?
        if parameters["bootstrapBase64"] is NSNull { bootstrap = nil }
        else { bootstrap = try decode(parameters["bootstrapBase64"], "bootstrap bytes") }
        let keyID = try string(root["keyId"], "keyId")
        let spki = try decode(root["publicKeySPKIBase64"], "SPKI")
        let keyIDs: [String]
        if let override = parameters["trustedKeyIds"] {
            guard let ids = override as? [String] else { throw InputRejection.invalid("trustedKeyIds") }
            keyIDs = ids
        } else { keyIDs = [keyID] }
        guard keyIDs.allSatisfy({ $0 == keyID }), Set(keyIDs).count == keyIDs.count else {
            throw FixtureError.invalid("invalid fixture keys")
        }
        let keys = Dictionary(uniqueKeysWithValues: keyIDs.map { ($0, spki) })
        let document: Data
        if raw {
            // The outer fixture is JSON; the response bytes inside it must not be parsed/re-encoded.
            document = try decode(item["documentBase64"], "raw document")
        } else {
            // Only the portable fixture supplies a decoded document.
            let object = try dictionary(item["document"], "portable document")
            document = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        }
        return Verifier.Inputs(documentBytes: document, pinnedKeys: keys, session: nativeSession,
            origin: try string(parameters["origin"], "origin"),
            minimumReleaseCounter: try number(parameters["minimumReleaseCounter"], "minimumReleaseCounter"),
            nowMilliseconds: try number(parameters["now"], "now"), mode: mode,
            assets: assets, bootstrapBytes: bootstrap)
    }

    private func runVectors(_ root: [String: Any], raw: Bool) throws {
        guard let cases = root["cases"] as? [[String: Any]] else { throw FixtureError.invalid("cases") }
        let portableInputRejections = ["unknown native execution mode": "requiredBootstrapMode",
                                       "absent source assets": "assetsBase64",
                                       "scope string is not scope array": "session.scopes"]
        var verifierCalls = 0
        var inputRejections = 0
        for item in cases {
            let name = try string(item["name"], "case name")
            let expected = try string(item["expected"], "expected")
            let label = "signed-profile \(raw ? "raw" : "portable") | \(name)"
            do {
                let native = try input(root, item, raw: raw)
                if !raw && portableInputRejections[name] != nil {
                    XCTFail("\(label): expected typed input rejection before verifier")
                    print("\(label) | FAIL input-accepted")
                    continue
                }
                if name == "missing IIFE bytes" && native.bootstrapBytes != nil {
                    XCTFail("\(label): explicit null was replaced by a default")
                    print("\(label) | FAIL null-not-preserved")
                    continue
                }
                do {
                    verifierCalls += 1
                    let proof = try Verifier.verify(native)
                    guard expected == "verified-no-capabilities" else {
                        XCTFail("\(label): unexpectedly verified"); print("\(label) | FAIL unexpected-verified"); continue
                    }
                    var correct = proof.releaseCounter == 5 && !proof.fullWorkspace && proof.operations.isEmpty && !proof.runtimeAttestation
                        && proof.routePolicy == "woow.native-workspace.core.v1.2"
                    if native.mode == .classicIIFE {
                        guard let snapshot = proof.bootstrap, let bytes = native.bootstrapBytes else {
                            XCTFail("\(label): missing verified snapshot"); print("\(label) | FAIL missing-snapshot"); continue
                        }
                        correct = correct && Data(snapshot.source.utf8) == bytes && snapshot.byteCount == bytes.count
                            && snapshot.name == "bootstrap-iife.js" && snapshot.format == "classic-iife"
                            && snapshot.globalName == "WorkspaceBootstrapCandidate"
                            && snapshot.sha256 == SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
                        var changed = bytes
                        let savedSource = snapshot.source
                        changed[changed.startIndex] ^= 1
                        correct = correct && snapshot.source == savedSource && Data(snapshot.source.utf8) != changed
                    } else { correct = correct && proof.bootstrap == nil }
                    if correct { print("\(label) | PASS verified-no-capabilities") }
                    else { XCTFail("\(label): invalid proof or snapshot"); print("\(label) | FAIL invalid-proof") }
                } catch Verifier.Failure.unverified {
                    if expected == "PROFILE_UNVERIFIED" { print("\(label) | PASS verifier-rejected") }
                    else { XCTFail("\(label): verifier rejected positive vector"); print("\(label) | FAIL verifier-rejected") }
                } catch {
                    XCTFail("\(label): unexpected verifier error \(type(of: error))"); print("\(label) | FAIL unexpected-error")
                }
            } catch InputRejection.invalid(let field) {
                if !raw && expected == "PROFILE_UNVERIFIED" && portableInputRejections[name] == field {
                    inputRejections += 1
                    print("\(label) | PASS native-input-rejected: \(field)")
                } else {
                    XCTFail("\(label): unexpected native input rejection at \(field)")
                    print("\(label) | FAIL unexpected-input-rejection")
                }
            } catch {
                // Corrupt fixtures or decoding bugs must never count as a negative result.
                XCTFail("\(label): fixture/setup error \(error)"); print("\(label) | FAIL fixture-error")
            }
        }
        XCTAssertEqual(verifierCalls, raw ? 76 : 33, "Every representable vector must invoke the native verifier")
        XCTAssertEqual(inputRejections, raw ? 0 : 3, "Only explicitly named typed-input cases may stop before verifier")
        print("signed-profile \(raw ? "raw" : "portable") | verifier-calls=\(verifierCalls) | native-input-rejections=\(inputRejections)")
    }

    func testPortable36IndividualVectors() throws {
        let root = try load("profile-v2-vectors.json", revision: "20261201-signed-profile-bootstrap-v2-vectors-1", count: 36)
        try runVectors(root, raw: false)
    }

    func testRawWire76IndividualVectors() throws {
        let root = try load("profile-wire-v3-vectors.json", revision: "20261201-signed-profile-wire-v3-vectors-1", count: 76)
        try runVectors(root, raw: true)
    }

    func testOwnedSnapshotDetachesExternalStorageAndBoundsActualCount() throws {
        let count = 65_536
        let allocation = UnsafeMutableRawPointer.allocate(byteCount: count + 1, alignment: 1)
        allocation.initializeMemory(as: UInt8.self, repeating: 0x61, count: count + 1)
        defer { allocation.deallocate() }
        let external = Data(bytesNoCopy: allocation, count: count, deallocator: .none)
        let owned = try Verifier.ownedBytes(external, maximumBytes: count)
        allocation.storeBytes(of: UInt8(0x62), as: UInt8.self)
        XCTAssertEqual(owned.first, 0x61)
        XCTAssertEqual(owned.count, count)
        let oversized = Data(bytesNoCopy: allocation, count: count + 1, deallocator: .none)
        XCTAssertThrowsError(try Verifier.ownedBytes(oversized, maximumBytes: count))
    }

    func testClassicProofRetainsSnapshotAfterExternalBootstrapMutation() throws {
        let root = try load("profile-wire-v3-vectors.json", revision: "20261201-signed-profile-wire-v3-vectors-1", count: 76)
        let cases = try XCTUnwrap(root["cases"] as? [[String: Any]])
        let native = try input(root, XCTUnwrap(cases.first), raw: true)
        let bytes = try XCTUnwrap(native.bootstrapBytes)
        let allocation = UnsafeMutableRawPointer.allocate(byteCount: bytes.count, alignment: 1)
        defer { allocation.deallocate() }
        bytes.withUnsafeBytes { raw in allocation.copyMemory(from: raw.baseAddress!, byteCount: raw.count) }
        let external = Data(bytesNoCopy: allocation, count: bytes.count, deallocator: .none)
        let aliased = Verifier.Inputs(documentBytes: native.documentBytes, pinnedKeys: native.pinnedKeys,
            session: native.session, origin: native.origin, minimumReleaseCounter: native.minimumReleaseCounter,
            nowMilliseconds: native.nowMilliseconds, mode: native.mode, assets: native.assets, bootstrapBytes: external)
        let proof = try Verifier.verify(aliased)
        let snapshot = try XCTUnwrap(proof.bootstrap)
        allocation.storeBytes(of: allocation.load(as: UInt8.self) ^ 1, as: UInt8.self)
        XCTAssertEqual(Data(snapshot.source.utf8), bytes)
        XCTAssertEqual(snapshot.sha256, SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
        XCTAssertThrowsError(try Verifier.verify(aliased), "A new verification must reject the changed execution bytes")
    }

    func testNativeSessionMatchRechecksExpiryAndUnsignedSessionFacts() throws {
        let root = try load("profile-wire-v3-vectors.json", revision: "20261201-signed-profile-wire-v3-vectors-1", count: 76)
        let cases = try XCTUnwrap(root["cases"] as? [[String: Any]])
        let native = try input(root, XCTUnwrap(cases.first), raw: true)
        let proof = try Verifier.verify(native)
        XCTAssertTrue(proof.matchesNativeSession(native.session, origin: native.origin, nowMilliseconds: native.nowMilliseconds))
        XCTAssertFalse(proof.matchesNativeSession(native.session, origin: native.origin, nowMilliseconds: proof.expiresAtMs))
        let other = Verifier.Session(kind: "session", via: "bearer", scopes: ["client"],
                                     environmentID: "other", origin: native.origin)
        XCTAssertFalse(proof.matchesNativeSession(other, origin: native.origin, nowMilliseconds: native.nowMilliseconds))
        // This helper has no connection/session UUID, generation or document
        // identity. It is intentionally NOT a proof-use admission API.
    }

    func testFixtureSPKIRequiresExactEd25519DER() throws {
        let root = try load("profile-wire-v3-vectors.json", revision: "20261201-signed-profile-wire-v3-vectors-1", count: 76)
        let cases = try XCTUnwrap(root["cases"] as? [[String: Any]])
        let native = try input(root, XCTUnwrap(cases.first), raw: true)
        let keyID = try string(root["keyId"], "keyId")
        let spki = try XCTUnwrap(native.pinnedKeys[keyID])
        XCTAssertEqual(spki.count, 44)
        XCTAssertNoThrow(try Verifier.verify(native))
        for bad in [Data(spki.suffix(32)), Data([0]) + Data(spki.dropFirst()), spki + Data([0])] {
            let altered = Verifier.Inputs(documentBytes: native.documentBytes, pinnedKeys: [keyID: bad],
                session: native.session, origin: native.origin, minimumReleaseCounter: native.minimumReleaseCounter,
                nowMilliseconds: native.nowMilliseconds, mode: native.mode, assets: native.assets,
                bootstrapBytes: native.bootstrapBytes)
            XCTAssertThrowsError(try Verifier.verify(altered))
        }
    }

    func testNativeScopeNullRejectsAtTypedInputBoundary() throws {
        let root = try load("profile-v2-vectors.json", revision: "20261201-signed-profile-bootstrap-v2-vectors-1", count: 36)
        let defaults = try dictionary(root["defaults"], "defaults")
        var session = try dictionary(defaults["session"], "session")
        session["scopes"] = NSNull()
        let cases = try XCTUnwrap(root["cases"] as? [[String: Any]])
        var item = try XCTUnwrap(cases.first)
        item["overrides"] = ["session": session]
        XCTAssertThrowsError(try input(root, item, raw: false)) { error in
            guard let rejection = error as? InputRejection,
                  case .invalid(let field) = rejection, field == "session.scopes" else {
                XCTFail("expected the explicit scopes type rejection, got \(error)")
                return
            }
        }
    }
}

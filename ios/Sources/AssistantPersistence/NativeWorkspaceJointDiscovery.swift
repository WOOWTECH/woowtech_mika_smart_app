import CryptoKit
import Foundation

/// Parses distribution bytes only. This is NOT signature verification, a server
/// profile, a session proof, or permission to execute any returned asset.
struct NativeWorkspaceJointDiscovery {
    static let maximumBytes = 131_072
    static let prefix = "/api/native-workspace/joint-release/v1"
    let jointEnvelope: Data
    let packageEnvelope: Data
    let profileDocument: Data
    let jointID: String

    init(bytes: Data) throws {
        let raw = try NativeWorkspaceSignedProfile.ownedBytes(bytes, maximumBytes: Self.maximumBytes)
        guard case .object(let object) = try NativeWorkspaceProfileJSON.parse(raw, maximumBytes: Self.maximumBytes),
              Set(object.keys) == Set(["v", "jointEnvelopeBase64", "packageEnvelopeBase64", "profileDocumentBase64"].map { Data($0.utf8) }),
              let version = object[Data("v".utf8)], case .number(1) = version else { throw NativeWorkspaceJointError.invalidResponse }
        jointEnvelope = try Self.decode(object[Data("jointEnvelopeBase64".utf8)], maximum: 8_192)
        packageEnvelope = try Self.decode(object[Data("packageEnvelopeBase64".utf8)], maximum: 8_192)
        profileDocument = try Self.decode(object[Data("profileDocumentBase64".utf8)], maximum: 49_152)
        jointID = SHA256.hash(data: jointEnvelope).map { String(format: "%02x", $0) }.joined()
    }

    private static func decode(_ value: NativeWorkspaceProfileJSONValue?, maximum: Int) throws -> Data {
        guard let value, case .string(let text) = value, !text.isEmpty,
              text.utf8.count <= 4 * ((maximum + 2) / 3),
              let data = Data(base64Encoded: text), !data.isEmpty, data.count <= maximum,
              data.base64EncodedString().utf8.elementsEqual(text.utf8) else { throw NativeWorkspaceJointError.invalidResponse }
        return data
    }

    enum Source: String, CaseIterable {
        case bootstrap = "bootstrap.mjs", fileFetch = "file-fetch.mjs", renderer = "renderer-client.mjs"
    }
    enum Resource {
        case manifest, source(Source), classicBootstrap
        var maximumBytes: Int {
            switch self {
            case .manifest: return 262_144
            case .source: return 2_097_152
            case .classicBootstrap: return 65_536
            }
        }
        var mime: String {
            switch self { case .manifest: return "application/json"; default: return "application/octet-stream" }
        }
        fileprivate var suffix: String {
            switch self {
            case .manifest: return "candidate.json"
            case .source(let source): return "sources/" + source.rawValue
            case .classicBootstrap: return "bootstrap-iife.js"
            }
        }
    }

    /// No response-supplied URL, arbitrary path, query, or asset pathname enters
    /// this API. Full package assets require their separate signed-manifest gate.
    func path(for resource: Resource) -> String { Self.prefix + "/" + jointID + "/" + resource.suffix }
}

enum NativeWorkspaceJointError: Error, Equatable {
    case invalidRequest, invalidResponse, tooLarge, busy, cancelled, timeout
    case bindingChanged, clockUnavailable, expired, unavailable
    case httpStatus(Int), redirectRefused, tlsFailure, networkFailure
}

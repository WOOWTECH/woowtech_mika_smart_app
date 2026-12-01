import Foundation

/// Candidate policy only. This does not attest that a connected server or renderer
/// implements the workspace bridge, and does not enable any production capability.
public enum NativeWorkspacePolicyError: String, Error, Sendable {
    case invalidRequest = "INVALID_REQUEST"
    case forbiddenRoute = "FORBIDDEN_ROUTE"
    case tooLarge = "TOO_LARGE"
    case unsupportedMediaType = "UNSUPPORTED_MEDIA_TYPE"
    case unsupportedRoutePolicy = "UNSUPPORTED_ROUTE_POLICY"
}

public struct NativeWorkspaceApprovedRoute: Equatable, Sendable {
    public let operation: String
    public let method: String
    public let path: String
    public let query: [String: String]
    /// Session state must be projected by native code, never forwarded verbatim.
    public var requiresNativeSessionProjection: Bool { path == "/api/auth/session" }

    public func url(origin: BotServiceOrigin) throws -> URL {
        guard !origin.insecureLAN, origin.url.scheme == "https",
              var components = URLComponents(url: origin.url, resolvingAgainstBaseURL: false)
        else { throw NativeWorkspacePolicyError.invalidRequest }
        components.path = path
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        components.percentEncodedQuery = query.isEmpty ? nil : try query.keys.sorted().map { key in
            guard let name = key.addingPercentEncoding(withAllowedCharacters: allowed),
                  let value = query[key]?.addingPercentEncoding(withAllowedCharacters: allowed)
            else { throw NativeWorkspacePolicyError.invalidRequest }
            return name + "=" + value
        }.joined(separator: "&")
        guard let result = components.url, origin.allows(result) else { throw NativeWorkspacePolicyError.invalidRequest }
        return result
    }
}

public enum NativeWorkspaceRoutePolicy {
    public static let identifier = "woow.native-workspace.core.v1.2"
    public static let candidateImage = "sha256:8975646c412e6bd6db94c7d204d507a06cd44591ec97f7a760bd04531928dc77"
    public static let candidateBundleSHA256 = "27597e567f8a7008205f17fc8d74f6e846e1661f892d2c9062a036d5758bd65a"
    public static let requestBytes = 1_048_576
    public static let responseBytes = 2_097_152
    public static let fileBytes = 67_108_864 // Local conservative cap, NOT an advertised server limit.
    private static let identifierPattern = "[A-Za-z0-9_-]{1,128}"
    private static let uuidPattern = "[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"
    public static let uploadMIMEs: Set<String> = [
        "text/csv", "text/plain", "application/pdf", "application/octet-stream",
        "image/png", "image/jpeg", "image/webp", "audio/wav", "audio/x-wav",
        "audio/mpeg", "audio/mp4", "audio/ogg", "audio/flac", "video/mp4"
    ]

    private enum ValueRule {
        case integer(ClosedRange<Int>), identifier, uuid, text(ClosedRange<Int>), exact(String), filename
        func accepts(_ value: String) -> Bool {
            switch self {
            case .integer(let bounds):
                return !value.isEmpty && value.utf8.allSatisfy { (48...57).contains($0) } &&
                    (value == "0" || !value.hasPrefix("0")) && Int(value).map({ bounds.contains($0) }) == true
            case .identifier: return matches(value, identifierPattern)
            case .uuid: return matches(value, uuidPattern)
            case .text(let bounds): return bounds.contains(value.utf8.count)
            case .exact(let expected): return value == expected
            case .filename:
                return (1...255).contains(value.utf8.count) && !value.contains("/") && !value.contains("\\") && value != "." && value != ".."
            }
        }
    }

    /// All approvals are operation AND method specific. Unknown routes, query keys,
    /// duplicate keys, and methods (including implicit HEAD/OPTIONS) are denied.
    public static func approve(operation: String, method: String, target: String,
                               contentType: String? = nil, policy: String?) throws -> NativeWorkspaceApprovedRoute {
        guard policy == identifier else { throw NativeWorkspacePolicyError.unsupportedRoutePolicy }
        guard target.utf8.count <= 4096, target.utf8.allSatisfy({ $0 < 128 }),
              target.filter({ $0 == "?" }).count <= 1, !target.contains("#"), !target.contains("\\"),
              !hasControl(target), target.hasPrefix("/"), !target.hasPrefix("//")
        else { throw NativeWorkspacePolicyError.invalidRequest }
        let pieces = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let path = String(pieces[0])
        guard path.utf8.allSatisfy({ (33...126).contains($0) }), !path.contains("%"), !path.contains(":")
        else { throw NativeWorkspacePolicyError.invalidRequest }
        let query = try decodeQuery(pieces.count == 2 ? String(pieces[1]) : nil)
        var rules: [String: ValueRule] = [:]
        var required = Set<String>()
        let id = identifierPattern
        switch (operation, method) {
        case ("request", "GET"):
            if matches(path, "/api/auth/session") || matches(path, "/api/(health|edition|brand|team-map|notifications|inbox|inbox/count)") { }
            else if matches(path, "/api/bots(/" + id + ")?") { rules = ["messages": .integer(0...500)] }
            else if matches(path, "/api/threads/" + id + "/messages") { rules = ["limit": .integer(1...500), "before": .identifier] }
            else if path == "/api/search" { rules = ["q": .text(1...512), "limit": .integer(1...100)] }
            else { throw NativeWorkspacePolicyError.forbiddenRoute }
        case ("request", "POST"):
            guard matches(path, "/api/bots/" + id + "/(messages|read|interrupt)") ||
                    matches(path, "/api/(notifications/read-all|notifications/" + id + "/read|inbox/read-all|inbox/" + id + "/(read|done))")
            else { throw NativeWorkspacePolicyError.forbiddenRoute }
        case ("events.open", "GET"):
            guard path == "/api/events" else { throw NativeWorkspacePolicyError.forbiddenRoute }
            rules = ["screens": .exact("off"), "frames": .exact("thread"), "window": .exact("1")]
            required = ["screens", "frames"]
        case ("upload.open", "POST"):
            guard path == "/api/files" else { throw NativeWorkspacePolicyError.forbiddenRoute }
            rules = ["name": .filename, "uploadId": .uuid]; required = ["name", "uploadId"]
        case ("download.open", "POST"):
            guard matches(path, "/api/threads/" + id + "/messages/" + id + "/file") else { throw NativeWorkspacePolicyError.forbiddenRoute }
        case ("logout", "POST"):
            guard path == "/api/auth/logout" else { throw NativeWorkspacePolicyError.forbiddenRoute }
        default: throw NativeWorkspacePolicyError.forbiddenRoute
        }
        guard required.isSubset(of: Set(query.keys)), query.allSatisfy({ rules[$0.key]?.accepts($0.value) == true })
        else { throw NativeWorkspacePolicyError.forbiddenRoute }
        if method == "GET" {
            guard contentType == nil else { throw NativeWorkspacePolicyError.unsupportedMediaType }
        } else if operation == "upload.open" {
            guard let contentType else { throw NativeWorkspacePolicyError.unsupportedMediaType }
            try validateUploadMIME(contentType)
        } else {
            guard contentType.map(isJSONMime) == true else { throw NativeWorkspacePolicyError.unsupportedMediaType }
        }
        return NativeWorkspaceApprovedRoute(operation: operation, method: method, path: path, query: query)
    }

    public static func requestHeaders(_ headers: [String: String], body: Data?,
                                      route: NativeWorkspaceApprovedRoute) throws -> [String: String] {
        guard route.operation == "request" else { throw NativeWorkspacePolicyError.invalidRequest }
        let normalized = try boundedHeaders(headers, total: 4096)
        guard Set(normalized.keys).isSubset(of: ["accept", "content-type", "if-match", "if-none-match"])
        else { throw NativeWorkspacePolicyError.invalidRequest }
        if let accept = normalized["accept"], !isJSONMime(accept) { throw NativeWorkspacePolicyError.unsupportedMediaType }
        if route.method == "GET" {
            guard normalized["content-type"] == nil else { throw NativeWorkspacePolicyError.unsupportedMediaType }
        } else {
            guard normalized["content-type"].map(isJSONMime) == true else { throw NativeWorkspacePolicyError.unsupportedMediaType }
            guard body != nil else { throw NativeWorkspacePolicyError.unsupportedMediaType }
        }
        if let body {
            guard route.method != "GET", route.method != "HEAD" else { throw NativeWorkspacePolicyError.invalidRequest }
            guard body.count <= requestBytes else { throw NativeWorkspacePolicyError.tooLarge }
            guard normalized["content-type"].map(isJSONMime) == true,
                  String(data: body, encoding: .utf8) != nil,
                  (try? JSONSerialization.jsonObject(with: body, options: [.fragmentsAllowed])) != nil
            else { throw NativeWorkspacePolicyError.unsupportedMediaType }
        }
        return normalized
    }

    /// Checks materialized headers after URLSession's parser. This is NOT a hard
    /// 16 KiB bound on URLSession/CFNetwork's internal network header parser.
    public static func responseHeaders(_ headers: [String: String], requireJSON: Bool) throws -> [String: String] {
        let normalized = try boundedHeaders(headers, total: 16 * 1024, boundEachValue: false)
        let exposed: Set<String> = ["content-type", "content-length", "etag", "cache-control", "content-disposition", "x-content-type-options"]
        let filtered = normalized.filter { exposed.contains($0.key) }
        _ = try boundedHeaders(filtered, total: 8192)
        if requireJSON, filtered["content-type"].map(isJSONMime) != true { throw NativeWorkspacePolicyError.unsupportedMediaType }
        return filtered
    }

    public static func validateJSONResponse(_ data: Data) throws {
        guard data.count <= responseBytes else { throw NativeWorkspacePolicyError.tooLarge }
        guard String(data: data, encoding: .utf8) != nil,
              (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) != nil
        else { throw NativeWorkspacePolicyError.unsupportedMediaType }
    }

    public static func validateUploadMIME(_ mime: String) throws {
        // The same strict case/UTF-8 charset grammar applies to uploads and JSON.
        guard let base = mimeBase(mime), uploadMIMEs.contains(base) else { throw NativeWorkspacePolicyError.unsupportedMediaType }
    }

    private static func decodeQuery(_ raw: String?) throws -> [String: String] {
        guard let raw else { return [:] }
        guard !raw.isEmpty, raw.utf8.count <= 2048 else { throw NativeWorkspacePolicyError.invalidRequest }
        var result: [String: String] = [:]
        for pair in raw.split(separator: "&", omittingEmptySubsequences: false) {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, let name = decode(String(parts[0])), let value = decode(String(parts[1])),
                  !name.isEmpty, result[name] == nil, !hasControl(name), !hasControl(value)
            else { throw NativeWorkspacePolicyError.invalidRequest }
            result[name] = value
        }
        return result
    }
    private static func decode(_ text: String) -> String? {
        // Match URLSearchParams form decoding once. Re-encode approved values for
        // URLSession so an encoded percent/plus cannot trigger a second decode.
        text.replacingOccurrences(of: "+", with: " ").removingPercentEncoding
    }
    private static func boundedHeaders(_ headers: [String: String], total: Int,
                                       boundEachValue: Bool = true) throws -> [String: String] {
        var result: [String: String] = [:], size = 0
        for (key, value) in headers {
            guard !key.isEmpty, key.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }),
                  !value.unicodeScalars.contains(where: { ($0.value < 32 && $0.value != 9) || (127...159).contains($0.value) }), result[key.lowercased()] == nil
            else { throw NativeWorkspacePolicyError.invalidRequest }
            guard !boundEachValue || value.utf8.count <= 2048 else { throw NativeWorkspacePolicyError.tooLarge }
            size += key.utf8.count + value.utf8.count + 4
            guard size <= total else { throw NativeWorkspacePolicyError.tooLarge }
            result[key.lowercased()] = value
        }
        return result
    }
    private static func isJSONMime(_ text: String) -> Bool { mimeBase(text) == "application/json" }
    private static func mimeBase(_ text: String) -> String? {
        guard text.utf8.count <= 2048, text.utf8.allSatisfy({ $0 < 128 }) else { return nil }
        let lower = text.lowercased()
        guard matches(lower, "[a-z0-9!#$&^_.+-]+/[a-z0-9!#$&^_.+-]+(?:[ \t]*;[ \t]*charset[ \t]*=[ \t]*utf-8)?") else { return nil }
        return String(lower.split(separator: ";", maxSplits: 1)[0]).trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
    }
    private static func hasControl(_ value: String) -> Bool {
        value.unicodeScalars.contains { $0.value < 32 || (127...159).contains($0.value) }
    }
    private static func matches(_ value: String, _ pattern: String) -> Bool {
        value.range(of: "\\A(?:" + pattern + ")\\z", options: .regularExpression) != nil
    }
}

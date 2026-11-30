import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum BotNativeError: Error, Equatable {
    case rejected, rateLimited, unavailable, tls, invalidResponse, storage
}

#if DEBUG
/// Only the two fixed exchange categories are exposed to an explicitly
/// enabled local diagnostic. No address, body or credential is captured.
public enum BotPairExchangeAttempt: Equatable, Sendable {
    case authPair, legacyPair
}
#endif

/// An ephemeral, cookie-free transport. Redirects are refused so neither a
/// pairing secret nor a bearer token can be forwarded to another destination.
public final class BotNativeHTTP: NSObject, URLSessionTaskDelegate {
    private let configuration: URLSessionConfiguration
    #if DEBUG
    public var exchangeAttemptObserver: (@MainActor (BotPairExchangeAttempt) -> Void)?
    #endif
    public init(configuration: URLSessionConfiguration = .ephemeral) {
        self.configuration = configuration
        self.configuration.httpShouldSetCookies = false
        self.configuration.httpCookieStorage = nil
        self.configuration.urlCache = nil
        self.configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        super.init()
    }
    public func urlSession(_ session: URLSession, task: URLSessionTask,
                           willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                           completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }

    public func request(origin: BotServiceOrigin, path: String, method: String = "GET", body: Data? = nil,
                        token: String? = nil, accept: String = "application/json") async throws -> Data {
        guard path.hasPrefix("/api/"), !path.contains("#"), !path.contains("\\"),
              !path.contains("%"), !path.contains(".."), !path.contains("//"),
              let url = URL(string: origin.value + path), origin.allows(url) else { throw BotNativeError.invalidResponse }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = method; request.httpShouldHandleCookies = false
        request.setValue(accept, forHTTPHeaderField: "Accept")
        if let body { request.httpBody = body; request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let token {
            guard Self.validToken(token) else { throw BotNativeError.invalidResponse }
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        do {
            #if DEBUG
            if method.uppercased() == "POST", let observer = exchangeAttemptObserver {
                let category: BotPairExchangeAttempt? = path == "/api/auth/pair" ? .authPair : (path == "/api/pair" ? .legacyPair : nil)
                if let category { await observer(category) }
            }
            #endif
            let (data, response) = try await session.data(for: request)
            guard let response = response as? HTTPURLResponse, data.count <= 2_000_000 else { throw BotNativeError.invalidResponse }
            switch response.statusCode {
            case 200...299: return data
            case 400, 401, 403, 404, 409, 410: throw BotNativeError.rejected
            case 429: throw BotNativeError.rateLimited
            default: throw BotNativeError.unavailable
            }
        } catch let error as BotNativeError { throw error }
        catch let error as URLError {
            switch error.code {
            case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected,
                 .clientCertificateRequired: throw BotNativeError.tls
            default: throw BotNativeError.unavailable
            }
        } catch { throw BotNativeError.unavailable }
    }

    public static func validToken(_ value: String) -> Bool {
        value.hasPrefix("omb_sess_") && value.utf8.count == 52 && value.dropFirst(9).utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }

    #if canImport(Darwin)
    /// A bounded SSE connection; the caller owns reconnection and its cursor.
    public func events(origin: BotServiceOrigin, token: String, cursor: String?,
                       receive: @escaping (String?, Data) async -> Void) async throws {
        guard Self.validToken(token), let url = URL(string: origin.value + "/api/events?screens=off&frames=thread"),
              origin.allows(url) else { throw BotNativeError.invalidResponse }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 90)
        request.httpShouldHandleCookies = false
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if let cursor, cursor.utf8.count <= 128, !cursor.contains(where: { $0.isNewline }) {
            request.setValue(cursor, forHTTPHeaderField: "Last-Event-ID")
        }
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200,
              response.mimeType?.lowercased() == "text/event-stream" else { throw BotNativeError.unavailable }
        var id: String?, lines: [String] = [], size = 0
        for try await rawLine in bytes.lines {
            try Task.checkCancellation()
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
            if line.isEmpty {
                if !lines.isEmpty { await receive(id, Data(lines.joined(separator: "\n").utf8)) }
                id = nil; lines.removeAll(keepingCapacity: true); size = 0
            } else if line.hasPrefix("id:") {
                id = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("data:") {
                var value = String(line.dropFirst(5)); if value.first == " " { value.removeFirst() }
                size += value.utf8.count
                guard size <= 1_000_000 else { throw BotNativeError.invalidResponse }
                lines.append(value)
            }
        }
    }
    #endif
}

public struct BotNativeCredential {
    public let token: String
    public let sessionID: String
    public let environmentID: String?
    public init(token: String, sessionID: String, environmentID: String? = nil) {
        self.token = token; self.sessionID = sessionID; self.environmentID = environmentID
    }
}

public enum BotNativePairing {
    /// Call only after the person has confirmed the displayed origin. Never
    /// retry an ambiguous exchange automatically: the code may be consumed.
    public static func redeem(_ invitation: BotNativeInvitation, label: String, http: BotNativeHTTP) async throws -> BotNativeCredential {
        let body: [String: String]
        let path: String
        switch invitation.secret {
        case .code(let code):
            path = "/api/auth/pair"; body = ["code": code, "label": label]
        case .legacyCredential(let credential):
            path = "/api/pair"; body = ["credential": credential, "deviceName": label, "pairRequestId": UUID().uuidString]
        }
        let data = try await http.request(origin: invitation.origin, path: path, method: "POST",
                                          body: JSONSerialization.data(withJSONObject: body))
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = object["token"] as? String, BotNativeHTTP.validToken(token) else { throw BotNativeError.invalidResponse }
        let identity: [String: Any]?
        switch invitation.secret {
        case .code: identity = object["session"] as? [String: Any]
        case .legacyCredential: identity = object["device"] as? [String: Any]
        }
        guard let id = identity?["id"] as? String, UUID(uuidString: id) != nil else { throw BotNativeError.invalidResponse }
        return BotNativeCredential(token: token, sessionID: id)
    }
}

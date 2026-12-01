import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum BotNativeError: Error, Equatable {
    case rejected, rateLimited, unavailable, tls, invalidResponse, storage
    /// The exchange may have consumed the invitation; never suggest reusing it.
    case pairingOutcomeUnknown
    /// Local publication/readback is uncertain. Preserve data and inspect locally.
    case storageRecoveryRequired
}

public enum BotNativeAttachmentError: Error, Equatable {
    case invalid, unavailable, unsupportedType, tooLarge
}

public struct BotNativeAttachmentData {
    public let data: Data
    public let file: BotNativeTemporaryFile?
    /// A fixed UTI chosen from the response MIME allowlist, never from a server filename.
    public let typeIdentifier: String
}

#if DEBUG
/// Only the two fixed exchange categories are exposed to an explicitly
/// enabled local diagnostic. No address, body or credential is captured.
public enum BotPairExchangeAttempt: Equatable, Sendable {
    case authPair, legacyPair
}
#endif

#if canImport(Darwin)
/// Owns one REST task. Inspect headers before permitting body delivery and
/// retain at most the REST limit even when the server omits the length.
final class BotNativeBoundedREST: NSObject, URLSessionDataDelegate {
    private static let limit = 2_000_000
    private let lock = NSLock()
    private var continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var cancelled = false
    private var response: HTTPURLResponse?
    private var data = Data()

    func load(configuration: URLSessionConfiguration, request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if cancelled {
                    lock.unlock()
                    continuation.resume(throwing: URLError(.cancelled))
                    return
                }
                let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
                let task = session.dataTask(with: request)
                self.continuation = continuation
                self.session = session
                self.task = task
                task.resume()
                lock.unlock()
            }
        }, onCancel: { self.finish(.failure(URLError(.cancelled))) })
    }

    private func finish(_ result: Result<(Data, HTTPURLResponse), Error>) {
        lock.lock()
        cancelled = true
        let continuation = self.continuation
        let session = self.session
        let task = self.task
        self.continuation = nil
        self.session = nil
        self.task = nil
        lock.unlock()
        task?.cancel()
        session?.invalidateAndCancel()
        continuation?.resume(with: result)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse,
              response.expectedContentLength <= Int64(Self.limit),
              !Self.exceedsLimit(http.value(forHTTPHeaderField: "Content-Length")) else {
            finish(.failure(BotNativeError.invalidResponse))
            completionHandler(.cancel)
            return
        }
        lock.lock()
        let active = continuation != nil
        if active { self.response = http }
        lock.unlock()
        completionHandler(active ? .allow : .cancel)
    }

    // Also inspect a valid decimal header directly: synthetic URLProtocol
    // responses need not populate URLResponse.expectedContentLength.
    private static func exceedsLimit(_ header: String?) -> Bool {
        guard let value = header?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty,
              value.utf8.allSatisfy({ (48...57).contains($0) }) else { return false }
        let digits = String(value.drop(while: { $0 == "0" }))
        let maximum = String(limit)
        return digits.count > maximum.count || (digits.count == maximum.count && digits > maximum)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        lock.lock()
        let active = continuation != nil
        let oversized = active && chunk.count > Self.limit - data.count
        if active && !oversized { data.append(chunk) }
        lock.unlock()
        if oversized { finish(.failure(BotNativeError.invalidResponse)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let response = self.response
        let data = self.data
        lock.unlock()
        if let error { finish(.failure(error)) }
        else if let response { finish(.success((data, response))) }
        else { finish(.failure(BotNativeError.invalidResponse)) }
    }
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
        self.configuration = Self.isolatedConfiguration(configuration)
        super.init()
    }
    static func isolatedConfiguration(_ configuration: URLSessionConfiguration) -> URLSessionConfiguration {
        let copy = configuration.copy() as! URLSessionConfiguration
        copy.httpShouldSetCookies = false
        copy.httpCookieStorage = nil
        copy.urlCredentialStorage = nil
        copy.httpAdditionalHeaders = nil
        copy.urlCache = nil
        copy.requestCachePolicy = .reloadIgnoringLocalCacheData
        return copy
    }
    public func urlSession(_ session: URLSession, task: URLSessionTask,
                           willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                           completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }

    public func request(origin: BotServiceOrigin, path: String, method: String = "GET", body: Data? = nil,
                        token: String? = nil, accept: String = "application/json") async throws -> Data {
        guard !origin.insecureLAN, path.hasPrefix("/api/"), !path.contains("#"), !path.contains("\\"),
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
        do {
            #if DEBUG
            if method.uppercased() == "POST", let observer = exchangeAttemptObserver {
                let category: BotPairExchangeAttempt? = path == "/api/auth/pair" ? .authPair : (path == "/api/pair" ? .legacyPair : nil)
                if let category { await observer(category) }
            }
            #endif
            #if canImport(Darwin)
            let (data, response) = try await BotNativeBoundedREST().load(configuration: configuration, request: request)
            #else
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            let (data, rawResponse) = try await session.data(for: request)
            guard let response = rawResponse as? HTTPURLResponse, data.count <= 2_000_000 else { throw BotNativeError.invalidResponse }
            #endif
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

    /// A hello reports the newest server cursor *before* any replay. Advancing to
    /// it during a resumed replay could skip unseen frames if the stream drops.
    public static func eventCursor(current: String?, id: String?, kind: String,
                                   helloCursor: String?, resumed: Bool?) -> String? {
        if let id, validCursor(id) { return id }
        if kind == "hello", resumed != true, let helloCursor, validCursor(helloCursor) { return helloCursor }
        return current
    }

    private static func validCursor(_ cursor: String) -> Bool {
        !cursor.isEmpty && cursor.utf8.count <= 128 && !cursor.contains(where: { $0.isNewline }) &&
        !cursor.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    #if canImport(Darwin)
    /// Explicit user-initiated, message-scoped retrieval; never fetch the attachment path as a URL.
    /// A hard cap applies while bytes arrive, even without a Content-Length header.
    public func attachment(origin: BotServiceOrigin, threadID: String, messageID: String, reference: String,
                           audioOnly: Bool, token: String, limit: Int = 8 * 1024 * 1024,
                           streamAudioToFile: Bool = false) async throws -> BotNativeAttachmentData {
        func validID(_ id: String) -> Bool {
            !id.isEmpty && id.utf8.count <= 128 && id.utf8.allSatisfy {
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
            }
        }
        guard validID(threadID), validID(messageID), Self.validToken(token),
              !reference.isEmpty, reference.utf8.count <= 16_384,
              !reference.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              (1...(streamAudioToFile ? 64 * 1024 * 1024 : 8 * 1024 * 1024)).contains(limit),
              let url = URL(string: origin.value + "/api/threads/\(threadID)/messages/\(messageID)/file"), origin.allows(url)
        else { throw BotNativeAttachmentError.invalid }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = "POST"; request.httpShouldHandleCookies = false
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["path": reference])
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200,
              response.url == url else { throw BotNativeAttachmentError.unavailable }
        let type = try Self.attachmentType(response.mimeType, audioOnly: audioOnly)
        let declared = response.expectedContentLength
        guard declared < 0 || declared <= Int64(limit) else { throw BotNativeAttachmentError.tooLarge }
        if streamAudioToFile {
            guard ["public.mp3", "public.mpeg-4-audio", "com.microsoft.waveform-audio"].contains(type)
            else { throw BotNativeAttachmentError.unsupportedType }
            let ext = type == "public.mp3" ? "mp3" : (type == "public.mpeg-4-audio" ? "m4a" : "wav")
            let owner = try BotNativeAudioTempStore.shared.create(extension: ext)
            let url = owner.url
            var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
            #if os(iOS)
            attributes[.protectionKey] = FileProtectionType.complete
            #endif
            guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: attributes)
            else { throw BotNativeAttachmentError.unavailable }
            #if os(iOS)
            // Set before writing any bytes and fail closed on devices if protection cannot be verified.
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
            #if !targetEnvironment(simulator)
            let protection = try FileManager.default.attributesOfItem(atPath: url.path)[.protectionKey]
            let value = (protection as? FileProtectionType)?.rawValue ?? (protection as? String)
            guard value == FileProtectionType.complete.rawValue else { throw BotNativeAttachmentError.unavailable }
            #endif
            #endif
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            var buffer = Data(), prefix = Data(), count = 0
            buffer.reserveCapacity(64 * 1024)
            for try await byte in bytes {
                try Task.checkCancellation()
                guard count < limit else { throw BotNativeAttachmentError.tooLarge }
                count += 1
                if prefix.count < 12 { prefix.append(byte) }
                buffer.append(byte)
                if buffer.count == 64 * 1024 { try handle.write(contentsOf: buffer); buffer.removeAll(keepingCapacity: true) }
            }
            try Task.checkCancellation()
            guard declared < 0 || Int64(count) == declared else { throw BotNativeAttachmentError.unavailable }
            guard Self.plausibleAttachment(prefix, type: type) else { throw BotNativeAttachmentError.unsupportedType }
            if !buffer.isEmpty { try handle.write(contentsOf: buffer) }
            try Task.checkCancellation()
            return BotNativeAttachmentData(data: Data(), file: owner, typeIdentifier: type)
        }
        var data = Data()
        if declared > 0 { data.reserveCapacity(Int(declared)) }
        for try await byte in bytes {
            try Task.checkCancellation()
            guard data.count < limit else { throw BotNativeAttachmentError.tooLarge }
            data.append(byte)
        }
        try Task.checkCancellation()
        guard declared < 0 || Int64(data.count) == declared else { throw BotNativeAttachmentError.unavailable }
        guard Self.plausibleAttachment(data, type: type) else { throw BotNativeAttachmentError.unsupportedType }
        return BotNativeAttachmentData(data: data, file: nil, typeIdentifier: type)
    }

    /// Minimal magic checks; these do not prove that a document or audio stream is valid or playable.
    static func plausibleAttachment(_ data: Data, type: String) -> Bool {
        switch type {
        case "com.adobe.pdf": return data.starts(with: Data("%PDF-".utf8))
        case "public.plain-text", "public.comma-separated-values-text":
            return !data.contains(0) && String(data: data, encoding: .utf8) != nil
        case "public.mp3":
            return data.starts(with: Data("ID3".utf8)) || (data.count >= 2 && data[0] == 0xff && data[1] & 0xe0 == 0xe0)
        case "com.microsoft.waveform-audio":
            return data.count >= 12 && data.starts(with: Data("RIFF".utf8)) && data[8..<12] == Data("WAVE".utf8)
        case "public.mpeg-4-audio": return data.count >= 8 && data[4..<8] == Data("ftyp".utf8)
        default: return false
        }
    }

    static func attachmentType(_ mime: String?, audioOnly: Bool) throws -> String {
        switch mime?.lowercased() {
        case "audio/mpeg": return "public.mp3"
        case "audio/mp4": return "public.mpeg-4-audio"
        case "audio/wav", "audio/x-wav", "audio/wave": return "com.microsoft.waveform-audio"
        case "text/csv", "text/comma-separated-values":
            guard !audioOnly else { throw BotNativeAttachmentError.unsupportedType }
            return "public.comma-separated-values-text"
        case "application/pdf" where !audioOnly: return "com.adobe.pdf"
        case "text/plain" where !audioOnly: return "public.plain-text"
        default: throw BotNativeAttachmentError.unsupportedType
        }
    }

    /// A bounded SSE connection; the caller owns reconnection and its cursor.
    public func events(origin: BotServiceOrigin, token: String, cursor: String?,
                       receive: @escaping (String?, Data) async -> Void) async throws {
        let request = try eventRequest(origin: origin, token: token, cursor: cursor)
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200,
              response.mimeType?.lowercased() == "text/event-stream" else { throw BotNativeError.unavailable }
        var parser = BotNativeSSEParser()
        for try await byte in bytes {
            try Task.checkCancellation()
            if let frame = try parser.append(byte) {
                try Task.checkCancellation()
                await receive(frame.id, frame.data)
            }
        }
        try Task.checkCancellation()
        // An incomplete event at EOF is deliberately discarded.
    }

    func eventRequest(origin: BotServiceOrigin, token: String, cursor: String?) throws -> URLRequest {
        guard Self.validToken(token), let url = URL(string: origin.value + "/api/events?screens=off&frames=thread"),
              origin.allows(url) else { throw BotNativeError.invalidResponse }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 90)
        request.httpShouldHandleCookies = false
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if let cursor, Self.validCursor(cursor) { request.setValue(cursor, forHTTPHeaderField: "Last-Event-ID") }
        return request
    }
    #endif
}

/// Bounds every event field and line before accepting more bytes. The limit
/// includes line separators, with CRLF counted as one normalized separator.
struct BotNativeSSEParser {
    struct Frame {
        let id: String?
        let data: Data
    }

    static let maxEventBytes = 1_000_000
    private var line = Data()
    private var data = Data()
    private var id: String?
    private var dataLines = 0
    private var eventBytes = 0
    private var skipLF = false

    mutating func append(_ byte: UInt8) throws -> Frame? {
        if skipLF {
            skipLF = false
            if byte == 10 { return nil }
        }
        eventBytes += 1
        guard eventBytes <= Self.maxEventBytes else { throw BotNativeError.invalidResponse }
        if byte == 10 || byte == 13 {
            if byte == 13 { skipLF = true }
            return finishLine()
        }
        line.append(byte)
        return nil
    }

    private mutating func finishLine() -> Frame? {
        defer { line.removeAll(keepingCapacity: true) }
        if line.isEmpty {
            let frame = dataLines > 0 ? Frame(id: id, data: data) : nil
            data = Data(); id = nil; dataLines = 0; eventBytes = 0
            return frame
        }
        let text = String(decoding: line, as: UTF8.self)
        if text.hasPrefix("id:") {
            id = String(text.dropFirst(3)).trimmingCharacters(in: .whitespaces)
        } else if text.hasPrefix("data:") {
            var value = String(text.dropFirst(5))
            if value.first == " " { value.removeFirst() }
            if dataLines > 0 { data.append(10) }
            data.append(contentsOf: value.utf8)
            dataLines += 1
        }
        return nil
    }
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
        try Task.checkCancellation()
        let data: Data
        do {
            data = try await http.request(origin: invitation.origin, path: path, method: "POST",
                                          body: JSONSerialization.data(withJSONObject: body))
        } catch BotNativeError.rejected { throw BotNativeError.rejected }
        catch BotNativeError.rateLimited { throw BotNativeError.rateLimited }
        catch BotNativeError.tls { throw BotNativeError.tls }
        catch { throw BotNativeError.pairingOutcomeUnknown }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = object["token"] as? String, BotNativeHTTP.validToken(token) else { throw BotNativeError.pairingOutcomeUnknown }
        let identity: [String: Any]?
        switch invitation.secret {
        case .code: identity = object["session"] as? [String: Any]
        case .legacyCredential: identity = object["device"] as? [String: Any]
        }
        guard let id = identity?["id"] as? String, UUID(uuidString: id) != nil else { throw BotNativeError.pairingOutcomeUnknown }
        return BotNativeCredential(token: token, sessionID: id)
    }
}

/// One displayed confirmation owns one exchange, even if its result is unknown.
/// Cancelling before confirmation consumes only this in-memory invitation.
@MainActor public final class BotNativePairingAttempt {
    private var invitation: BotNativeInvitation?
    private var cancelled = false
    public init(_ invitation: BotNativeInvitation) { self.invitation = invitation }
    public func cancel() { cancelled = true; invitation = nil }
    public func redeem(label: String, http: BotNativeHTTP) async throws -> BotNativeCredential {
        guard !cancelled, !Task.isCancelled else { cancel(); throw CancellationError() }
        guard let invitation else { throw BotNativeError.pairingOutcomeUnknown }
        self.invitation = nil // Before the first suspension; a second tap cannot send.
        return try await BotNativePairing.redeem(invitation, label: label, http: http)
    }
}

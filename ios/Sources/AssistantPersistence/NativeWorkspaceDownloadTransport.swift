#if canImport(Darwin)
import Foundation

/// Candidate only: the caller owns context lifecycle and must recheck the selected
/// service after awaiting. Nothing here registers a WebKit handler or capability.
public final class NativeWorkspaceDownloadTransport: NSObject, URLSessionTaskDelegate {
    public struct Result {
        public let handle: NativeWorkspaceTransferStore.Handle
        public let filename: String
        public let contentType: String
        public let byteCount: Int
    }
    private let configuration: URLSessionConfiguration
    private let store: NativeWorkspaceTransferStore
    private let maximumBytes: Int
    #if DEBUG && (os(macOS) || targetEnvironment(simulator))
    /// Set by an isolated fixture before the first request; never used by release.
    var fixtureTrust: NativeWorkspaceTLSFixtureTrust?
    #endif

    public init(store: NativeWorkspaceTransferStore, configuration: URLSessionConfiguration = .ephemeral,
                maximumBytes: Int = NativeWorkspaceTransferStore.defaultLimit) throws {
        guard (1...NativeWorkspaceTransferStore.defaultLimit).contains(maximumBytes) else {
            throw NativeWorkspaceDownloadError.invalidRequest
        }
        self.store = store
        self.maximumBytes = maximumBytes
        let isolated = configuration.copy() as! URLSessionConfiguration
        isolated.httpShouldSetCookies = false
        isolated.httpCookieStorage = nil
        isolated.urlCredentialStorage = nil
        isolated.httpAdditionalHeaders = nil
        isolated.urlCache = nil
        isolated.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.configuration = isolated
        super.init()
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask,
                           willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                           completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    /// Returns only after EOF has committed a complete protected staging file.
    /// No server error response, path, credential or body is put in an error.
    public func open(origin: BotServiceOrigin, token: String, request: NativeWorkspaceDownloadRequest,
                     context: NativeWorkspaceTransferStore.Context) async throws -> Result {
        guard !origin.insecureLAN, BotNativeHTTP.validToken(token),
              let url = URL(string: origin.value + request.route), origin.allows(url) else {
            throw NativeWorkspaceDownloadError.invalidRequest
        }
        var http = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        http.httpMethod = "POST"
        http.httpShouldHandleCookies = false
        http.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        http.setValue("application/json", forHTTPHeaderField: "Content-Type")
        http.setValue("*/*", forHTTPHeaderField: "Accept")
        http.httpBody = try request.body()
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var handle: NativeWorkspaceTransferStore.Handle?
        do {
            try Task.checkCancellation()
            // Reserve the same per-context slots used by uploads before starting
            // network work. The empty protected file receives bytes only after 200.
            // A document switch or idle expiry must stop a producer stalled in
            // bytes.next(), without waiting for another byte to reach the store.
            // Weak capture avoids retaining transport -> store -> session -> delegate.
            let file = try await store.begin(in: context, cancelProducer: { [weak session] in
                session?.invalidateAndCancel()
            })
            handle = file
            try Task.checkCancellation()
            // Async URLSession tasks deliver task callbacks to the explicitly
            // supplied delegate, including redirect decisions.
            let (bytes, rawResponse) = try await session.bytes(for: http, delegate: self)
            guard let response = rawResponse as? HTTPURLResponse, response.url == url else {
                throw NativeWorkspaceDownloadError.networkFailure
            }
            switch response.statusCode {
            case 200: break
            case 300...399: throw NativeWorkspaceDownloadError.redirectRefused
            case 401: throw NativeWorkspaceDownloadError.sessionEnded(httpStatus: 401)
            case 403: throw NativeWorkspaceDownloadError.downloadRefused(httpStatus: 403)
            default: throw NativeWorkspaceDownloadError.unexpectedStatus(httpStatus: response.statusCode)
            }
            let headers = try Self.responseHeaders(response.allHeaderFields)
            let type = try Self.contentType(headers["content-type"])
            let expected = try Self.contentLength(headers["content-length"], limit: maximumBytes)
            let filename = NativeWorkspaceDownloadFilename.parse(headers["content-disposition"])
            try Task.checkCancellation()
            var buffer = Data(), count = 0, sequence: UInt64 = 0
            buffer.reserveCapacity(NativeWorkspaceTransferStore.chunkLimit)
            for try await byte in bytes {
                try Task.checkCancellation()
                guard count < maximumBytes else { throw NativeWorkspaceDownloadError.tooLarge }
                count += 1
                if let expected, count > expected { throw NativeWorkspaceDownloadError.lengthMismatch }
                buffer.append(byte)
                if buffer.count == NativeWorkspaceTransferStore.chunkLimit {
                    try await store.append(buffer, sequence: sequence, to: file, in: context)
                    sequence += 1
                    buffer.removeAll(keepingCapacity: true)
                }
            }
            try Task.checkCancellation()
            guard expected == nil || expected == count else { throw NativeWorkspaceDownloadError.lengthMismatch }
            if !buffer.isEmpty { try await store.append(buffer, sequence: sequence, to: file, in: context) }
            try Task.checkCancellation()
            try await store.finish(file, in: context)
            try Task.checkCancellation()
            return Result(handle: file, filename: filename, contentType: type, byteCount: count)
        } catch {
            #if DEBUG && (os(macOS) || targetEnvironment(simulator))
            fixtureTrust?.recordTransportFailure(error)
            #endif
            if let handle { try? await store.cancel(handle, in: context) }
            // Cleanup can suspend. A session owner may cancel this task while retiring
            // siblings, but must still receive the 401 already observed by this request.
            if let failure = error as? NativeWorkspaceDownloadError, case .sessionEnded = failure {
                throw failure
            }
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw NativeWorkspaceDownloadError.cancelled
            }
            if let failure = error as? NativeWorkspaceDownloadError { throw failure }
            if let failure = error as? NativeWorkspaceTransferStore.Failure {
                switch failure {
                case .invalidSize: throw NativeWorkspaceDownloadError.tooLarge
                case .sizeMismatch: throw NativeWorkspaceDownloadError.lengthMismatch
                default: throw failure
                }
            }
            throw NativeWorkspaceDownloadError.networkFailure
        }
    }

    /// Applied to headers already materialized by URLSession, before staging.
    /// The policy caps all materialized fields at 16 KiB and the exposed fields
    /// at 8 KiB with a 2 KiB per-value limit; it cannot cap CFNetwork's parser.
    static func responseHeaders(_ fields: [AnyHashable: Any]) throws -> [String: String] {
        var headers: [String: String] = [:]
        for (key, value) in fields {
            guard let name = key.base as? String, let value = value as? String,
                  headers[name] == nil else { throw NativeWorkspaceDownloadError.invalidResponse }
            headers[name] = value
        }
        do {
            return try NativeWorkspaceRoutePolicy.responseHeaders(headers, requireJSON: false)
        } catch let error as NativeWorkspacePolicyError {
            if error == .tooLarge { throw NativeWorkspaceDownloadError.tooLarge }
            throw NativeWorkspaceDownloadError.invalidResponse
        }
    }

    private static func contentLength(_ value: String?, limit: Int) throws -> Int? {
        guard let value else { return nil }
        let text = value.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw NativeWorkspaceDownloadError.lengthMismatch
        }
        guard let length = Int(text) else { throw NativeWorkspaceDownloadError.tooLarge }
        guard length <= limit else { throw NativeWorkspaceDownloadError.tooLarge }
        return length
    }

    private static func contentType(_ value: String?) throws -> String {
        guard let value, !value.isEmpty, value.utf8.count <= 128,
              value.utf8.allSatisfy({ $0 < 128 }) else {
            throw NativeWorkspaceDownloadError.unsupportedMediaType
        }
        let lower = value.lowercased()
        let pattern = "\\A[a-z0-9!#$&^_.+-]+/[a-z0-9!#$&^_.+-]+(?:[ \t]*;[ \t]*charset[ \t]*=[ \t]*utf-8)?\\z"
        guard lower.range(of: pattern, options: .regularExpression) != nil else {
            throw NativeWorkspaceDownloadError.unsupportedMediaType
        }
        let base = String(lower.split(separator: ";", maxSplits: 1)[0])
            .trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        let allowed: Set<String> = ["text/csv", "text/plain", "application/pdf", "application/octet-stream",
                                    "image/png", "image/jpeg", "image/webp", "audio/wav", "audio/x-wav",
                                    "audio/mpeg", "audio/mp4", "audio/ogg", "audio/flac", "video/mp4"]
        guard allowed.contains(base) else { throw NativeWorkspaceDownloadError.unsupportedMediaType }
        return value
    }
}
#endif

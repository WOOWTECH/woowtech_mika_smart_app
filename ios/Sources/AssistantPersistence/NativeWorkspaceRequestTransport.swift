#if canImport(Darwin)
import Foundation

public enum NativeWorkspaceRequestError: Error, Equatable {
    case invalidRequest, nativeProjectionRequired, invalidResponse, tooLarge
    case sessionEnded(httpStatus: Int)
    case redirectRefused, cancelled, timeout, tlsFailure, networkFailure
}

/// Candidate transport only; no bridge dispatch, profile verification, or capability is enabled.
public final class NativeWorkspaceRequestTransport {
    public struct Response {
        public let status: Int
        public let headers: [String: String]
        public let body: Data
    }

    private let configuration: URLSessionConfiguration
    #if DEBUG && (os(macOS) || targetEnvironment(simulator))
    private var fixtureTrust: NativeWorkspaceTLSFixtureTrust?
    #endif

    public init(configuration: URLSessionConfiguration = .ephemeral) {
        let copy = configuration.copy() as! URLSessionConfiguration
        copy.httpShouldSetCookies = false; copy.httpCookieStorage = nil
        copy.urlCredentialStorage = nil; copy.httpAdditionalHeaders = nil; copy.urlCache = nil
        copy.requestCachePolicy = .reloadIgnoringLocalCacheData
        copy.timeoutIntervalForResource = 30
        self.configuration = copy
    }

    #if DEBUG && (os(macOS) || targetEnvironment(simulator))
    convenience init(configuration: URLSessionConfiguration, fixtureTrust: NativeWorkspaceTLSFixtureTrust) {
        self.init(configuration: configuration)
        self.fixtureTrust = fixtureTrust
    }
    #endif

    /// The caller owns native session projection and must recheck its context after await.
    /// An observed 401 reports its status before MIME/body validation. The native session
    /// owner must separately retire credentials and other context resources; this transport
    /// cancels only its own request. Local cancellation is never reported as an HTTP 401.
    /// No retry is initiated here. URLSession/OS network behavior remains platform controlled.
    public func request(origin: BotServiceOrigin, token: String, route: NativeWorkspaceApprovedRoute,
                        headers: [String: String], body: Data?) async throws -> Response {
        guard route.operation == "request", BotNativeHTTP.validToken(token) else { throw NativeWorkspaceRequestError.invalidRequest }
        guard !route.requiresNativeSessionProjection else { throw NativeWorkspaceRequestError.nativeProjectionRequired }
        let approved = try NativeWorkspaceRoutePolicy.requestHeaders(headers, body: body, route: route)
        let url = try route.url(origin: origin)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = route.method; request.httpBody = body; request.httpShouldHandleCookies = false
        for (name, value) in approved { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let conditional = route.method == "GET" && approved["if-none-match"]
            .map { !$0.trimmingCharacters(in: CharacterSet(charactersIn: " \t")).isEmpty } == true
        let loader = Loader()
        #if DEBUG && (os(macOS) || targetEnvironment(simulator))
        loader.fixtureTrust = fixtureTrust
        #endif
        return try await loader.load(configuration: configuration, request: request, conditional: conditional)
    }

    private final class Loader: NSObject, URLSessionDataDelegate {
        #if DEBUG && (os(macOS) || targetEnvironment(simulator))
        var fixtureTrust: NativeWorkspaceTLSFixtureTrust?

        func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            guard let fixtureTrust, challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust else {
                completionHandler(.performDefaultHandling, nil); return
            }
            fixtureTrust.onStage?("trust_challenge")
            let credential = fixtureTrust.evaluate(challenge)
            fixtureTrust.onEvaluation?(credential != nil)
            if let credential { completionHandler(.useCredential, credential) }
            else { completionHandler(.cancelAuthenticationChallenge, nil) }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
                fixtureTrust?.onStage?("task_trust_challenge")
            }
            urlSession(session, didReceive: challenge, completionHandler: completionHandler)
        }
        #endif
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Response, Error>?
        private var session: URLSession?
        private var task: URLSessionDataTask?
        private var timer: DispatchSourceTimer?
        private var ended = false
        private var conditional = false
        private var expectedURL: URL?
        private var status: Int?
        private var headers: [String: String] = [:]
        private var body = Data()

        func load(configuration: URLSessionConfiguration, request: URLRequest, conditional: Bool) async throws -> Response {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    lock.lock()
                    if ended { lock.unlock(); continuation.resume(throwing: NativeWorkspaceRequestError.cancelled); return }
                    let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
                    let task = session.dataTask(with: request)
                    let timer = DispatchSource.makeTimerSource(queue: .global())
                    self.continuation = continuation; self.session = session; self.task = task; self.timer = timer
                    self.conditional = conditional; expectedURL = request.url
                    timer.schedule(deadline: .now() + 30)
                    timer.setEventHandler { [weak self] in self?.finish(.failure(NativeWorkspaceRequestError.timeout)) }
                    timer.resume(); task.resume(); lock.unlock()
                }
            } onCancel: { self.finish(.failure(NativeWorkspaceRequestError.cancelled)) }
        }

        private func finish(_ result: Result<Response, Error>) {
            lock.lock()
            let complete = finishLocked(result)
            lock.unlock()
            complete()
        }

        /// Called under lock; cancellation and continuations run only after unlock.
        private func finishLocked(_ result: Result<Response, Error>) -> () -> Void {
            guard !ended else { return {} }
            ended = true
            let continuation = self.continuation, session = self.session, task = self.task, timer = self.timer
            self.continuation = nil; self.session = nil; self.task = nil; self.timer = nil
            return {
                timer?.cancel(); task?.cancel(); session?.invalidateAndCancel()
                continuation?.resume(with: result)
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
            finish(.failure(NativeWorkspaceRequestError.redirectRefused))
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            lock.lock()
            guard !ended, task === dataTask else { lock.unlock(); completionHandler(.cancel); return }
            let expectedURL = self.expectedURL, conditional = self.conditional
            if let http = response as? HTTPURLResponse, http.url == expectedURL, http.statusCode == 401 {
                // Classify and claim the originating 401 together, before a later
                // cancellation can win finish(). Already-ended requests stay ended.
                let complete = finishLocked(.failure(NativeWorkspaceRequestError.sessionEnded(httpStatus: http.statusCode)))
                lock.unlock()
                completionHandler(.cancel)
                complete()
                return
            }
            lock.unlock()
            do {
                guard let http = response as? HTTPURLResponse, http.url == expectedURL,
                      (200...599).contains(http.statusCode) else { throw NativeWorkspaceRequestError.invalidResponse }
                let status = http.statusCode
                if status == 304 && !conditional { throw NativeWorkspaceRequestError.invalidResponse }
                if (300...399).contains(status) && status != 304 { throw NativeWorkspaceRequestError.redirectRefused }
                let empty = status == 204 || status == 205 || status == 304
                var raw: [String: String] = [:]
                for (key, value) in http.allHeaderFields {
                    guard let key = key.base as? String, let value = value as? String, raw[key] == nil else {
                        throw NativeWorkspaceRequestError.invalidResponse
                    }
                    raw[key] = value
                }
                let filtered = try NativeWorkspaceRoutePolicy.responseHeaders(raw, requireJSON: !empty)
                if !empty {
                    if response.expectedContentLength > Int64(NativeWorkspaceRoutePolicy.responseBytes) {
                        throw NativeWorkspaceRequestError.tooLarge
                    }
                    if let value = filtered["content-length"] {
                        let text = value.trimmingCharacters(in: .whitespaces)
                        guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }) else {
                            throw NativeWorkspaceRequestError.invalidResponse
                        }
                        guard let size = UInt64(text), size <= UInt64(NativeWorkspaceRoutePolicy.responseBytes) else {
                            throw NativeWorkspaceRequestError.tooLarge
                        }
                    }
                }
                lock.lock()
                let active = !ended
                if active { self.status = status; self.headers = filtered }
                lock.unlock()
                completionHandler(active ? .allow : .cancel)
            } catch {
                finish(.failure(error)); completionHandler(.cancel)
            }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            lock.lock()
            guard !ended else { lock.unlock(); return }
            let empty = status == 204 || status == 205 || status == 304
            let error: NativeWorkspaceRequestError? = empty && !data.isEmpty ? .invalidResponse :
                (data.count > NativeWorkspaceRoutePolicy.responseBytes - body.count ? .tooLarge : nil)
            if error == nil { body.append(data) }
            lock.unlock()
            if let error { finish(.failure(error)) }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error = error as? URLError {
                switch error.code {
                case .cancelled: finish(.failure(NativeWorkspaceRequestError.cancelled))
                case .timedOut: finish(.failure(NativeWorkspaceRequestError.timeout))
                case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
                     .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
                     .clientCertificateRejected, .clientCertificateRequired:
                    finish(.failure(NativeWorkspaceRequestError.tlsFailure))
                default: finish(.failure(NativeWorkspaceRequestError.networkFailure))
                }
                return
            }
            if error != nil { finish(.failure(NativeWorkspaceRequestError.networkFailure)); return }
            lock.lock()
            let status = self.status, headers = self.headers, body = self.body
            lock.unlock()
            do {
                guard let status else { throw NativeWorkspaceRequestError.invalidResponse }
                if status != 204 && status != 205 && status != 304 {
                    try NativeWorkspaceRoutePolicy.validateJSONResponse(body)
                }
                finish(.success(Response(status: status, headers: headers, body: body)))
            } catch { finish(.failure(error)) }
        }
    }
}
#endif

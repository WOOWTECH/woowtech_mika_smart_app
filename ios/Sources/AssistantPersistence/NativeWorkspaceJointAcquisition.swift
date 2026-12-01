#if canImport(Darwin)
import Foundation

/// Native session owner snapshot, never renderer input. The owner must change
/// revision on same-ID authorization changes and invalidate before navigation,
/// selection, logout or revocation. sessionBinding is a native opaque identity.
struct NativeWorkspaceAcquisitionBinding: Equatable {
    let profile: NativeWorkspaceProfileBinding
    let revision: UInt64
    let sessionExpiresAtMilliseconds: Int64
    let scopes: Set<String>
    init(profile: NativeWorkspaceProfileBinding, revision: UInt64,
         sessionExpiresAtMilliseconds: Int64, scopes: Set<String>) throws {
        let maximum = NativeWorkspaceProfileCommitGate.maximumInteger
        guard revision <= UInt64(maximum), profile.generation <= UInt64(maximum),
              (1...maximum).contains(sessionExpiresAtMilliseconds),
              !profile.environmentUTF8.contains(where: { $0 < 32 || $0 == 127 }),
              scopes.contains("client"), scopes.isSubset(of: ["client", "admin"]) else {
            throw NativeWorkspaceJointError.invalidRequest
        }
        self.profile = profile; self.revision = revision
        self.sessionExpiresAtMilliseconds = sessionExpiresAtMilliseconds; self.scopes = scopes
    }
}

/// Data acquisition only, no renderer route, key installation, signature proof,
/// persistent counter update, execution or capability grant. One request per owner.
/// Production clock/session providers are deliberately not supplied here.
@MainActor final class NativeWorkspaceJointAcquisition {
    private let binding: NativeWorkspaceAcquisitionBinding
    private let current: @MainActor () -> NativeWorkspaceAcquisitionBinding?
    private let clock: @MainActor () throws -> Int64
    private let configuration: URLSessionConfiguration
    private let mode: NativeWorkspaceSignedProfile.Mode
    private var token: String
    private var highWater: Int64?
    private var ended = false
    private var active: JointLoader?
    private var discovered: NativeWorkspaceJointDiscovery?

    init(binding: NativeWorkspaceAcquisitionBinding, token: String,
         mode: NativeWorkspaceSignedProfile.Mode, configuration: URLSessionConfiguration = .ephemeral,
         current: @escaping @MainActor () -> NativeWorkspaceAcquisitionBinding?,
         clock: @escaping @MainActor () throws -> Int64) throws {
        guard BotNativeHTTP.validToken(token) else { throw NativeWorkspaceJointError.invalidRequest }
        let copy = configuration.copy() as! URLSessionConfiguration
        copy.httpShouldSetCookies = false; copy.httpCookieStorage = nil
        copy.urlCredentialStorage = nil; copy.httpAdditionalHeaders = nil; copy.urlCache = nil
        copy.requestCachePolicy = .reloadIgnoringLocalCacheData; copy.timeoutIntervalForResource = 30
        self.binding = binding; self.token = token; self.mode = mode
        self.current = current; self.clock = clock; self.configuration = copy
    }

    func invalidate() { ended = true; discovered = nil; token = ""; active?.cancel() }

    func discovery() async throws -> NativeWorkspaceJointDiscovery {
        guard active == nil else { throw NativeWorkspaceJointError.busy }
        discovered = nil
        let bytes = try await load(path: NativeWorkspaceJointDiscovery.prefix,
                                   maximum: NativeWorkspaceJointDiscovery.maximumBytes, mime: "application/json")
        let value: NativeWorkspaceJointDiscovery
        do { value = try NativeWorkspaceJointDiscovery(bytes: bytes) }
        catch { throw NativeWorkspaceJointError.invalidResponse }
        try checkBinding()
        guard !Task.isCancelled else { throw NativeWorkspaceJointError.cancelled }
        discovered = value
        return value
    }

    func resource(_ resource: NativeWorkspaceJointDiscovery.Resource) async throws -> Data {
        guard let discovered else { throw NativeWorkspaceJointError.unavailable }
        if case .classicBootstrap = resource, mode != .classicIIFE { throw NativeWorkspaceJointError.invalidRequest }
        return try await load(path: discovered.path(for: resource), maximum: resource.maximumBytes, mime: resource.mime)
    }

    private func checkBinding() throws {
        guard !ended else { throw NativeWorkspaceJointError.cancelled }
        let before = current()
        guard !ended else { throw NativeWorkspaceJointError.cancelled }
        guard before == binding else { invalidate(); throw NativeWorkspaceJointError.bindingChanged }
        let now: Int64
        do { now = try clock() } catch { invalidate(); throw NativeWorkspaceJointError.clockUnavailable }
        guard !ended else { throw NativeWorkspaceJointError.cancelled }
        guard (0...NativeWorkspaceProfileCommitGate.maximumInteger).contains(now), now >= (highWater ?? 0) else {
            invalidate(); throw NativeWorkspaceJointError.clockUnavailable
        }
        highWater = now
        guard now < binding.sessionExpiresAtMilliseconds else { invalidate(); throw NativeWorkspaceJointError.expired }
        let after = current()
        guard !ended else { throw NativeWorkspaceJointError.cancelled }
        guard after == binding else { invalidate(); throw NativeWorkspaceJointError.bindingChanged }
    }

    private func load(path: String, maximum: Int, mime: String) async throws -> Data {
        guard active == nil else { throw NativeWorkspaceJointError.busy }
        try checkBinding()
        guard !Task.isCancelled else { throw NativeWorkspaceJointError.cancelled }
        let origin = try BotServiceOrigin(binding.profile.origin)
        guard !origin.insecureLAN, let url = URL(string: origin.value + path), origin.allows(url) else {
            throw NativeWorkspaceJointError.invalidRequest
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = "GET"; request.httpShouldHandleCookies = false
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue(mime, forHTTPHeaderField: "Accept")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let loader = JointLoader(maximum: maximum, mime: mime); active = loader
        defer { active = nil }
        do {
            let data = try await loader.load(configuration: configuration, request: request)
            try checkBinding()
            guard !Task.isCancelled else { throw NativeWorkspaceJointError.cancelled }
            return data
        } catch {
            // Preserve a genuinely observed 401 across cleanup/invalidation races.
            if (error as? NativeWorkspaceJointError) == .httpStatus(401) { invalidate(); throw error }
            if ended { throw error }
            try checkBinding()
            throw error
        }
    }
}

/// Header limits apply after CFNetwork materialization, not before its parser.
private final class JointLoader: NSObject, URLSessionDataDelegate {
    private let lock = NSLock()
    private let maximum: Int
    private let mime: String
    private var ended = false
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var continuation: CheckedContinuation<Data, Error>?
    private var timer: DispatchSourceTimer?
    private var expectedURL: URL?
    private var accepted = false
    private var declared: Int?
    private var bytes = Data()

    init(maximum: Int, mime: String) { self.maximum = maximum; self.mime = mime }
    func cancel() { finish(.failure(NativeWorkspaceJointError.cancelled)) }
    func load(configuration: URLSessionConfiguration, request: URLRequest) async throws -> Data {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                guard !ended else { lock.unlock(); continuation.resume(throwing: NativeWorkspaceJointError.cancelled); return }
                let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
                let task = session.dataTask(with: request)
                let timer = DispatchSource.makeTimerSource(queue: .global())
                self.session = session; self.task = task; self.continuation = continuation
                self.timer = timer; expectedURL = request.url
                timer.schedule(deadline: .now() + 30)
                timer.setEventHandler { [weak self] in self?.finish(.failure(NativeWorkspaceJointError.timeout)) }
                timer.resume(); task.resume(); lock.unlock()
            }
        } onCancel: { self.cancel() }
    }
    private func finish(_ result: Result<Data, Error>) {
        lock.lock(); let complete = finishLocked(result); lock.unlock(); complete()
    }
    private func finishLocked(_ result: Result<Data, Error>) -> () -> Void {
        guard !ended else { return {} }
        ended = true
        let session = self.session, task = self.task, continuation = self.continuation, timer = self.timer
        self.session = nil; self.task = nil; self.continuation = nil; self.timer = nil; bytes = Data()
        return {
            timer?.cancel(); task?.cancel(); session?.invalidateAndCancel()
            continuation?.resume(with: result)
        }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil); finish(.failure(NativeWorkspaceJointError.redirectRefused))
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        lock.lock()
        guard !ended, task === dataTask else { lock.unlock(); completionHandler(.cancel); return }
        do {
            guard let http = response as? HTTPURLResponse, http.url == expectedURL,
                  (200...599).contains(http.statusCode) else { throw NativeWorkspaceJointError.invalidResponse }
            if (300...399).contains(http.statusCode) { throw NativeWorkspaceJointError.redirectRefused }
            guard http.statusCode == 200 else { throw NativeWorkspaceJointError.httpStatus(http.statusCode) }
            var raw: [String: String] = [:]
            for (key, value) in http.allHeaderFields {
                guard let key = key.base as? String, let value = value as? String, raw[key.lowercased()] == nil else {
                    throw NativeWorkspaceJointError.invalidResponse
                }
                raw[key.lowercased()] = value
            }
            _ = try NativeWorkspaceRoutePolicy.responseHeaders(raw, requireJSON: mime == "application/json")
            if mime != "application/json", raw["content-type"]?.lowercased() != mime { throw NativeWorkspaceJointError.invalidResponse }
            if let encoding = raw["content-encoding"], encoding.lowercased() != "identity" { throw NativeWorkspaceJointError.invalidResponse }
            guard http.expectedContentLength <= Int64(maximum) else { throw NativeWorkspaceJointError.tooLarge }
            if let value = raw["content-length"] {
                let value = value.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
                guard !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }), let count = Int(value) else {
                    throw NativeWorkspaceJointError.invalidResponse
                }
                guard count <= maximum else { throw NativeWorkspaceJointError.tooLarge }
                declared = count
            }
            accepted = true; lock.unlock(); completionHandler(.allow)
        } catch {
            let safe = (error as? NativeWorkspaceJointError) ?? .invalidResponse
            let complete = finishLocked(.failure(safe)); lock.unlock(); completionHandler(.cancel); complete()
        }
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        guard !ended, task === dataTask else { lock.unlock(); return }
        guard accepted, data.count <= maximum - bytes.count,
              declared.map({ data.count <= $0 - bytes.count }) ?? true else {
            let complete = finishLocked(.failure(NativeWorkspaceJointError.tooLarge)); lock.unlock(); complete(); return
        }
        bytes.append(data); lock.unlock()
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        guard !ended, self.task === task else { lock.unlock(); return }
        let result: Result<Data, Error>
        if let error {
            let failure: NativeWorkspaceJointError
            switch (error as? URLError)?.code {
            case .cancelled: failure = .cancelled
            case .timedOut: failure = .timeout
            case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
                 .clientCertificateRejected, .clientCertificateRequired: failure = .tlsFailure
            default: failure = .networkFailure
            }
            result = .failure(failure)
        } else if !accepted || declared.map({ $0 != bytes.count }) == true {
            result = .failure(NativeWorkspaceJointError.invalidResponse)
        } else { result = .success(bytes) }
        let complete = finishLocked(result); lock.unlock(); complete()
    }
}
#endif

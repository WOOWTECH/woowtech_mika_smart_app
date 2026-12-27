import AssistantModels
import Foundation

/// Android LegacySseMcpEndpoint, the 2024-11-05 HTTP+SSE transport (b15): a GET opens an event stream whose
/// `endpoint` event gives the address every JSON-RPC message is POSTed to, and each response comes back on the
/// stream as a `message` event carrying the request's id. One channel is one server session. When the stream
/// ends (the server restarted, the network dropped, or it was silent longer than Android's 70 s read timeout)
/// everything still waiting fails, nothing is sent again, and the client connects anew for the next request.
/// Server requests and notifications on the stream are not answered or run, as on Android.
final class MCPLegacySSEChannel: @unchecked Sendable {
    struct Limits: Sendable {
        /// Android waits at most 15 s for the endpoint event once the stream is open.
        var endpointWait: Duration = .seconds(15)
        /// Android's read timeout (McpServerStore's OkHttp client): a stream silent this long has ended.
        var idleTimeout: TimeInterval = 70
        /// One event's data, the same bound as one JSON response; the stream itself has no total bound.
        var eventBytes = MCPHTTPTransport.maximumResponseBytes
    }

    private let streamSession: URLSession
    private let postSession: URLSession
    private let limits: Limits
    private let ended: @Sendable (MCPLegacySSEChannel) -> Void
    private let lock = NSLock()
    // Guarded by lock.
    private var reader: Task<Void, Never>?
    private var endpointTimer: Task<Void, Never>?
    private var endpointResult: Result<URL, Error>?
    private var endpointWaiter: CheckedContinuation<URL, Error>?
    private var postURL: URL?
    private var replies: [String: MCPPendingReply] = [:]
    private var finished = false

    /// `ended` runs once when an open stream (one that gave its endpoint) ends by itself, never after close().
    init(configuration: URLSessionConfiguration, limits: Limits = Limits(),
         ended: @escaping @Sendable (MCPLegacySSEChannel) -> Void) {
        // Like MCPHTTPTransport: no credential, cookie or cache persistence, whatever was injected.
        func session(request: TimeInterval, resource: TimeInterval) -> URLSession {
            let copy = (configuration.copy() as? URLSessionConfiguration) ?? .ephemeral
            copy.timeoutIntervalForRequest = request
            copy.timeoutIntervalForResource = resource
            copy.urlCache = nil
            copy.httpCookieStorage = nil
            copy.urlCredentialStorage = nil
            copy.requestCachePolicy = .reloadIgnoringLocalCacheData
            return URLSession(configuration: copy)
        }
        streamSession = session(request: limits.idleTimeout, resource: 24 * 60 * 60)
        postSession = session(request: 60, resource: 60)
        self.limits = limits
        self.ended = ended
    }

    deinit {
        streamSession.invalidateAndCancel()
        postSession.invalidateAndCancel()
        NetworkProxy.shared.release(streamSession)
        NetworkProxy.shared.release(postSession)
    }

    /// The stream is open and has given its POST address.
    var isOpen: Bool {
        lock.lock(); defer { lock.unlock() }
        return !finished && postURL != nil
    }

    /// GETs the stream and waits for its endpoint event; nothing else is sent before it.
    func open(_ url: URL, token: String?, deadline: ContinuousClock.Instant) async throws {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: limits.idleTimeout)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("WoowAssistant/0.1", forHTTPHeaderField: "User-Agent")
        // Redirects are refused (MCPRejectRedirects), so the token only ever goes to this server.
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        start(request, base: url)
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { _ = try await self.endpoint() }
                group.addTask {
                    try await ContinuousClock().sleep(until: deadline)
                    throw MCPError.timedOut
                }
                defer { group.cancelAll() }
                _ = try await group.next()
            }
        } catch let refused as MCPAuthorizationFailure where !Task.isCancelled {
            throw refused
        } catch { throw MCPError.sanitized(error) }
    }

    /// POSTs one message to the endpoint. A request waits for its response on the stream until the deadline;
    /// a notification (no id) returns once the server accepted it. Never retried.
    func send(_ body: Data, expectedID: String?, token: String?, deadline: ContinuousClock.Instant) async throws -> MCPHTTPReply {
        do {
            guard let registered = register(expectedID) else { throw MCPError.transportFailure }
            defer { if let expectedID { unregister(expectedID) } }
            let (target, slot) = registered
            try await post(body, to: target, token: token, deadline: deadline)
            guard let expectedID, let slot else { return MCPHTTPReply(result: nil, sessionID: nil, byteCount: 0) }
            let data = try await withThrowingTaskGroup(of: Data.self) { group in
                group.addTask { try await slot.wait() }
                group.addTask {
                    try await ContinuousClock().sleep(until: deadline)
                    throw MCPError.timedOut
                }
                defer { group.cancelAll() }
                guard let data = try await group.next() else { throw MCPError.cancelled }
                return data
            }
            try Task.checkCancellation()
            guard let result = try MCPRPCResponse.result(data, expectedID: expectedID) else { throw MCPError.invalidResponse }
            return MCPHTTPReply(result: result, sessionID: nil, byteCount: data.count)
        } catch let refused as MCPAuthorizationFailure where !Task.isCancelled {
            throw refused
        } catch { throw MCPError.sanitized(error) }
    }

    /// Ends the stream and fails whatever waits. `ended` does not run.
    func close() {
        lock.lock()
        finished = true
        let task = reader, waiting = Array(replies.values)
        reader = nil
        replies = [:]
        lock.unlock()
        task?.cancel()
        streamSession.invalidateAndCancel()
        postSession.invalidateAndCancel()
        NetworkProxy.shared.release(streamSession)
        NetworkProxy.shared.release(postSession)
        settleEndpoint(.failure(MCPError.cancelled))
        waiting.forEach { $0.resolve(.failure(MCPError.transportFailure)) }
    }

    /// Android resolveEndpoint: the endpoint event gives an absolute or relative address, which may not change
    /// the host, go from HTTPS to HTTP or carry a user name or password. Plain HTTP stays local-only (b16).
    static func postEndpoint(_ payload: String, base: URL) -> URL? {
        let text = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 8192, let url = URL(string: text, relativeTo: base)?.absoluteURL,
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              base.scheme?.lowercased() != "https" || scheme == "https",
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.user == nil, parts.password == nil,
              let host = parts.host?.lowercased(), !host.isEmpty,
              host == URLComponents(url: base, resolvingAgainstBaseURL: false)?.host?.lowercased(),
              ModelTransportPolicy.allowsScheme(of: url) else { return nil }
        return url
    }

    /// The id of a JSON-RPC response on the stream. Server requests, notifications, batches and anything
    /// unreadable are skipped, as Android skips them.
    static func responseID(_ data: Data) -> String? {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: data), case .object(let object) = value,
              object["jsonrpc"] == .string("2.0"), object["method"] == nil, case .string(let id)? = object["id"] else { return nil }
        return id
    }

    // MARK: The stream

    private func start(_ request: URLRequest, base: URL) {
        let session = streamSession, eventBytes = limits.eventBytes
        let task = Task { [weak self] in
            do {
                let (bytes, response) = try await NetworkProxy.shared.session(session, for: request.url).bytes(for: request, delegate: MCPRejectRedirects())
                defer { bytes.task.cancel() }
                try MCPLegacySSEChannel.checkStream(response)
                self?.streamOpened()
                var parser = MCPSSEEventParser(maximumEventBytes: eventBytes)
                for try await byte in bytes {
                    guard let event = try parser.append(byte) else { continue }
                    guard let self else { return }
                    self.dispatch(event, base: base)
                }
                self?.end(MCPError.transportFailure)
            } catch { self?.end(error) }
        }
        lock.lock()
        if finished { lock.unlock(); task.cancel(); return }
        reader = task
        lock.unlock()
    }

    /// As MCPHTTPTransport reads a response: no redirect, a refused token with its challenge, 2xx only; and a
    /// stream that is not an event stream fails at once instead of when the endpoint wait runs out.
    private static func checkStream(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw MCPError.invalidResponse }
        try check(status: http.statusCode, challenge: http.value(forHTTPHeaderField: "WWW-Authenticate"))
        if let type = http.mimeType?.lowercased(), type != "text/event-stream" { throw MCPError.invalidResponse }
    }

    private static func check(status: Int, challenge header: String?) throws {
        if (300..<400).contains(status) { throw MCPError.redirectRejected }
        if status == 401 || status == 403 {
            let challenge = MCPBearerChallenge(header)
            if status == 401 || challenge?.error == "insufficient_scope" {
                throw MCPAuthorizationFailure(status: status, challenge: challenge)
            }
        }
        guard (200..<300).contains(status) else { throw MCPError.httpStatus(statusCode: status) }
    }

    private func streamOpened() {
        let wait = limits.endpointWait
        let timer = Task { [weak self] in
            do { try await ContinuousClock().sleep(until: ContinuousClock.now.advanced(by: wait)) } catch { return }
            // Android: "legacy MCP SSE did not provide an endpoint".
            self?.settleEndpoint(.failure(MCPError.invalidResponse))
        }
        lock.lock()
        if endpointResult != nil || finished { lock.unlock(); timer.cancel(); return }
        endpointTimer = timer
        lock.unlock()
    }

    private func dispatch(_ event: MCPSSEEvent, base: URL) {
        switch event.name {
        case "endpoint":
            // Android: an address it may not use is skipped (the wait then runs out); the first good one stays.
            guard let url = Self.postEndpoint(String(decoding: event.data, as: UTF8.self), base: base) else { return }
            settleEndpoint(.success(url))
        case "message":
            guard let id = Self.responseID(event.data) else { return }
            lock.lock()
            let slot = replies[id]
            lock.unlock()
            slot?.resolve(.success(event.data))
        default: return
        }
    }

    private func end(_ error: Error) {
        lock.lock()
        // A stream that never gave its endpoint only fails open().
        let opened = !finished && postURL != nil
        finished = true
        let waiting = Array(replies.values)
        replies = [:]
        lock.unlock()
        settleEndpoint(.failure((error as? MCPAuthorizationFailure) ?? MCPError.sanitized(error)))
        waiting.forEach { $0.resolve(.failure(MCPError.transportFailure)) }
        if opened { ended(self) }
    }

    private func settleEndpoint(_ result: Result<URL, Error>) {
        lock.lock()
        guard endpointResult == nil else { lock.unlock(); return }
        endpointResult = result
        if case .success(let url) = result { postURL = url }
        let waiter = endpointWaiter, timer = endpointTimer
        endpointWaiter = nil
        endpointTimer = nil
        lock.unlock()
        timer?.cancel()
        waiter?.resume(with: result)
    }

    private func endpoint() async throws -> URL {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                lock.lock()
                if let result = endpointResult { lock.unlock(); continuation.resume(with: result); return }
                // A cancellation handler that already ran found no waiter to resume.
                if Task.isCancelled { lock.unlock(); continuation.resume(throwing: CancellationError()); return }
                endpointWaiter = continuation
                lock.unlock()
            }
        } onCancel: {
            lock.lock()
            let waiter = endpointWaiter
            endpointWaiter = nil
            lock.unlock()
            waiter?.resume(throwing: CancellationError())
        }
    }

    // MARK: Messages

    /// The endpoint, and for a request the slot its response lands in, registered before the POST so a
    /// response that comes before the POST's own answer is kept.
    private func register(_ id: String?) -> (URL, MCPPendingReply?)? {
        lock.lock(); defer { lock.unlock() }
        guard !finished, let postURL else { return nil }
        guard let id else { return (postURL, nil) }
        let slot = MCPPendingReply()
        replies[id] = slot
        return (postURL, slot)
    }

    private func unregister(_ id: String) {
        lock.lock()
        replies[id] = nil
        lock.unlock()
    }

    /// Android reads none of the POST's answer; only its status counts (2024-11-05 servers answer 202).
    private func post(_ body: Data, to url: URL, token: String?, deadline: ContinuousClock.Instant) async throws {
        let remaining = ContinuousClock.now.duration(to: deadline)
        guard remaining > .zero else { throw MCPError.timedOut }
        let seconds = Double(remaining.components.seconds) + Double(remaining.components.attoseconds) / 1e18
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: min(60, seconds))
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("WoowAssistant/0.1", forHTTPHeaderField: "User-Agent")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        request.httpBody = body
        let session = postSession, prepared = request
        let answer = try await withThrowingTaskGroup(of: MCPPostAnswer.self) { group in
            group.addTask {
                let (bytes, response) = try await NetworkProxy.shared.session(session, for: prepared.url).bytes(for: prepared, delegate: MCPRejectRedirects())
                bytes.task.cancel()
                guard let http = response as? HTTPURLResponse else { throw MCPError.invalidResponse }
                return MCPPostAnswer(status: http.statusCode, challenge: http.value(forHTTPHeaderField: "WWW-Authenticate"))
            }
            group.addTask {
                try await ContinuousClock().sleep(until: deadline)
                throw MCPError.timedOut
            }
            defer { group.cancelAll() }
            guard let answer = try await group.next() else { throw MCPError.cancelled }
            return answer
        }
        try Self.check(status: answer.status, challenge: answer.challenge)
    }
}

private struct MCPPostAnswer: Sendable {
    let status: Int
    let challenge: String?
}

/// Where one request's response lands: kept if it comes before anyone waits, failed when the stream ends.
private final class MCPPendingReply: @unchecked Sendable {
    private let lock = NSLock()
    private var outcome: Result<Data, Error>?
    private var waiter: CheckedContinuation<Data, Error>?

    func resolve(_ result: Result<Data, Error>) {
        lock.lock()
        guard outcome == nil else { lock.unlock(); return }
        outcome = result
        let waiting = waiter
        waiter = nil
        lock.unlock()
        waiting?.resume(with: result)
    }

    func wait() async throws -> Data {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                lock.lock()
                if let outcome { lock.unlock(); continuation.resume(with: outcome); return }
                waiter = continuation
                lock.unlock()
            }
        } onCancel: { resolve(.failure(CancellationError())) }
    }
}

/// One server-sent event.
struct MCPSSEEvent: Equatable, Sendable {
    let name: String
    let data: Data
}

/// The event stream's format (WHATWG server-sent events): `event` names an event, `data` lines join with a
/// newline, a blank line dispatches it, and comments and the other fields are skipped. Unlike MCPSSEParser,
/// which reads one response, a stream has no total bound: each event stays within `maximumEventBytes`.
struct MCPSSEEventParser {
    let maximumEventBytes: Int
    private var line = Data()
    private var name = ""
    private var data = Data()
    private var hasData = false
    private var afterCR = false
    private var firstLine = true

    init(maximumEventBytes: Int) { self.maximumEventBytes = maximumEventBytes }

    mutating func append(_ byte: UInt8) throws -> MCPSSEEvent? {
        if afterCR {
            afterCR = false
            if byte == 10 { return nil }
        }
        if byte == 13 || byte == 10 {
            afterCR = byte == 13
            return try finishLine()
        }
        line.append(byte)
        // A data line holds at most one event's data plus its field name.
        guard line.count <= maximumEventBytes + 8 else { throw MCPError.responseTooLarge }
        return nil
    }

    private mutating func finishLine() throws -> MCPSSEEvent? {
        if firstLine {
            firstLine = false
            if line.starts(with: [0xef, 0xbb, 0xbf]) { line.removeFirst(3) }
        }
        defer { line.removeAll(keepingCapacity: true) }
        if line.isEmpty {
            defer { name = ""; data.removeAll(keepingCapacity: true); hasData = false }
            guard hasData else { return nil }
            return MCPSSEEvent(name: name.isEmpty ? "message" : name, data: data)
        }
        if line.first == UInt8(ascii: ":") { return nil }
        let field: Data, value: Data
        if let colon = line.firstIndex(of: UInt8(ascii: ":")) {
            field = line[line.startIndex..<colon]
            var rest = line[line.index(after: colon)...]
            if rest.first == 32 { rest = rest.dropFirst() }
            value = Data(rest)
        } else {
            field = line
            value = Data()
        }
        switch String(decoding: field, as: UTF8.self) {
        case "event": name = String(decoding: value, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        case "data":
            if hasData { data.append(10) }
            data.append(value)
            hasData = true
            guard data.count <= maximumEventBytes else { throw MCPError.responseTooLarge }
        default: break
        }
        return nil
    }
}

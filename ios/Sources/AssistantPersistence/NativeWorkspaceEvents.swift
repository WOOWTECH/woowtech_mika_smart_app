import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum NativeWorkspaceEventsError: Error, Equatable, Sendable {
    case invalidArgument, notOpen, busy, closed, cancelled
    case sessionEnded(httpStatus: Int)
    case rejected, invalidResponse, redirect, overflow, timeout, transport, tls
}

public struct NativeWorkspaceEventChunk: Equatable, Sendable {
    public let sequence: Int
    public let data: Data
    public let eof: Bool
    public let timedOut: Bool
}

/// One connection per instance; close, cancellation and transport errors are terminal.
/// Raw bytes may split UTF-8 or SSE frames. Every returned chunk (including timeout/EOF)
/// increments sequence, starting at 0. A zero wait only polls already buffered bytes.
/// The 256 KiB cap bounds unread application bytes, not URLSession/OS receive buffers.
/// Task suspension is best effort; late delegate callbacks still obey that cap.
/// No cookie or credential is exposed to callers. This is transport, not a browser bridge.
/// An observed 401 terminates this connection before MIME validation. The native session
/// owner must independently retire credentials and sibling resources; closing a sibling
/// does not fabricate a 401. No session revalidation request is implemented here.
public final class NativeWorkspaceEvents: @unchecked Sendable {
    // All mutable state, including URLSession task suspend/resume balancing, is locked by Connection.
    private let connection: Connection
    private let beforeDelivery: (@Sendable (Delivery) async -> Void)?

    enum Delivery: Equatable, Sendable { case open, read }

    public init(configuration: URLSessionConfiguration = .ephemeral) {
        connection = Connection(configuration: configuration)
        beforeDelivery = nil
    }

    // Suspend after transport completion but before the caller accepts ownership.
    // Tests exercise this race without blocking a delegate or cooperative executor.
    init(configuration: URLSessionConfiguration, beforeDelivery: @escaping @Sendable (Delivery) async -> Void) {
        connection = Connection(configuration: configuration)
        self.beforeDelivery = beforeDelivery
    }

    /// Accepts only the two canonical events paths approved by the caller's route policy.
    /// Replay cursors belong in Last-Event-ID, never in a query `since` parameter.
    public func open(origin: BotServiceOrigin, token: String, lastEventID: String?,
                     path: String = "/api/events?screens=off&frames=thread") async throws {
        guard !origin.insecureLAN, origin.url.scheme == "https",
              path == "/api/events?screens=off&frames=thread" || path == "/api/events?screens=off&frames=thread&window=1",
              BotNativeHTTP.validToken(token), lastEventID.map({ value in
            value.utf8.count <= 128 && !value.unicodeScalars.contains {
                CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0)
            }
        }) ?? true,
              let url = URL(string: origin.value + path), origin.allows(url)
        else { throw NativeWorkspaceEventsError.invalidArgument }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpShouldHandleCookies = false
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if let lastEventID, !lastEventID.isEmpty { request.setValue(lastEventID, forHTTPHeaderField: "Last-Event-ID") }
        let operation = Operation()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                connection.open(request, operation: operation, continuation: continuation)
            }
            await beforeDelivery?(.open)
            try connection.acceptDelivery(operation)
        } onCancel: {
            self.connection.cancel(operation)
        }
    }

    /// A cancelled pending read closes the connection; it cannot silently consume bytes for a later read.
    public func read(maxBytes: Int = 65_536, waitMilliseconds: Int) async throws -> NativeWorkspaceEventChunk {
        guard (1...65_536).contains(maxBytes), (0...15_000).contains(waitMilliseconds)
        else { throw NativeWorkspaceEventsError.invalidArgument }
        let operation = Operation()
        return try await withTaskCancellationHandler {
            let chunk = try await withCheckedThrowingContinuation { continuation in
                connection.read(maxBytes: maxBytes, waitMilliseconds: waitMilliseconds,
                                operation: operation, continuation: continuation)
            }
            await beforeDelivery?(.read)
            try connection.acceptDelivery(operation)
            return chunk
        } onCancel: {
            self.connection.cancel(operation)
        }
    }

    public func close() { connection.close() }
    deinit { connection.close() }

    // Read-only, non-sensitive state for deterministic backpressure/concurrency tests.
    var snapshot: (bufferedBytes: Int, pendingRead: Bool, suspended: Bool, pendingDelivery: Bool, hasTransport: Bool) {
        connection.snapshot
    }

    private final class Operation: @unchecked Sendable {
        // Access only under Connection.lock, including cancellation before admission.
        var isCancelled = false
    }

    private final class Connection: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private typealias Completion = () -> Void
        private struct Read {
            let operation: Operation
            let maximum: Int
            let continuation: CheckedContinuation<NativeWorkspaceEventChunk, Error>
        }
        private let lock = NSLock()
        private let configuration: URLSessionConfiguration
        private var session: URLSession?
        private var task: URLSessionDataTask?
        private var expectedURL: URL?
        private var opening: (Operation, CheckedContinuation<Void, Error>)?
        private var reading: Read?
        private var deliveringOpen: Operation?
        private var deliveringRead: Operation?
        private var timer: DispatchSourceTimer?
        private var started = false
        private var ready = false
        private var suspended = false
        private var eof = false
        private var failure: NativeWorkspaceEventsError?
        private var buffer = Data()
        private var sequence = 0
        private static let maximumBufferedBytes = 256 * 1024

        init(configuration: URLSessionConfiguration) {
            // Copy: neither the caller's later mutation nor inherited Cookie/Authorization headers apply.
            let copy = configuration.copy() as! URLSessionConfiguration
            copy.httpShouldSetCookies = false
            copy.httpCookieStorage = nil
            copy.urlCredentialStorage = nil
            copy.urlCache = nil
            copy.httpAdditionalHeaders = [:]
            copy.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.configuration = copy
            super.init()
        }

        private func locked<T>(_ body: () throws -> T) rethrows -> T {
            lock.lock(); defer { lock.unlock() }; return try body()
        }

        var snapshot: (bufferedBytes: Int, pendingRead: Bool, suspended: Bool, pendingDelivery: Bool, hasTransport: Bool) {
            locked { (buffer.count, reading != nil, suspended,
                      deliveringOpen != nil || deliveringRead != nil, session != nil || task != nil) }
        }

        func open(_ request: URLRequest, operation: Operation, continuation: CheckedContinuation<Void, Error>) {
            let complete: Completion = locked {
                if operation.isCancelled { return { continuation.resume(throwing: NativeWorkspaceEventsError.cancelled) } }
                if let failure { return { continuation.resume(throwing: failure) } }
                guard !started else { return { continuation.resume(throwing: NativeWorkspaceEventsError.busy) } }
                started = true
                expectedURL = request.url
                opening = (operation, continuation)
                let queue = OperationQueue()
                queue.maxConcurrentOperationCount = 1
                let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
                self.session = session
                task = session.dataTask(with: request)
                suspended = true
                armTimer(milliseconds: 30_000, operation: operation, opening: true)
                setRunning(true)
                return {}
            }
            complete()
        }

        func read(maxBytes: Int, waitMilliseconds: Int, operation: Operation,
                  continuation: CheckedContinuation<NativeWorkspaceEventChunk, Error>) {
            let complete: Completion = locked {
                if operation.isCancelled { return { continuation.resume(throwing: NativeWorkspaceEventsError.cancelled) } }
                if let failure { return { continuation.resume(throwing: failure) } }
                guard ready else { return { continuation.resume(throwing: NativeWorkspaceEventsError.notOpen) } }
                guard reading == nil, deliveringRead == nil else { return { continuation.resume(throwing: NativeWorkspaceEventsError.busy) } }
                reading = Read(operation: operation, maximum: maxBytes, continuation: continuation)
                if !buffer.isEmpty || eof { return deliver() }
                if waitMilliseconds == 0 { return deliver(timedOut: true) }
                armTimer(milliseconds: waitMilliseconds, operation: operation, opening: false)
                setRunning(true)
                return {}
            }
            complete()
        }

        func cancel(_ operation: Operation) {
            let complete: Completion = locked {
                operation.isCancelled = true
                guard opening?.0 === operation || reading?.operation === operation ||
                      deliveringOpen === operation || deliveringRead === operation else { return {} }
                return end(.cancelled)
            }
            complete()
        }

        /// Consuming bytes is not delivery: keep the read reservation and cancellation
        /// identity until the awaiting caller accepts them. A cancellation that wins
        /// here retires the stream rather than allowing a retry to skip consumed bytes.
        func acceptDelivery(_ operation: Operation) throws {
            try locked {
                if let failure { throw failure }
                guard deliveringOpen === operation || deliveringRead === operation else {
                    throw NativeWorkspaceEventsError.cancelled
                }
                if deliveringOpen === operation { deliveringOpen = nil }
                if deliveringRead === operation { deliveringRead = nil }
            }
        }

        func close() {
            let complete = locked { end(.closed) }
            complete()
        }

        // The following helpers run only under lock. No continuation or caller callback runs under it.
        private func setRunning(_ running: Bool) {
            guard let task, running == suspended else { return }
            suspended = !running
            if running { task.resume() } else { task.suspend() }
        }

        private func stopTimer() { timer?.cancel(); timer = nil }

        private func armTimer(milliseconds: Int, operation: Operation, opening: Bool) {
            stopTimer()
            let timer = DispatchSource.makeTimerSource()
            timer.schedule(deadline: .now() + .milliseconds(milliseconds))
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                let complete: Completion = self.locked {
                    if opening, self.opening?.0 === operation { return self.end(.timeout) }
                    if !opening, self.reading?.operation === operation { return self.deliver(timedOut: true) }
                    return {}
                }
                complete()
            }
            self.timer = timer
            timer.resume()
        }

        private func deliver(timedOut: Bool = false) -> Completion {
            guard let reading else { return {} }
            guard sequence < Int.max else { return end(.overflow) }
            stopTimer()
            setRunning(false)
            self.reading = nil
            deliveringRead = reading.operation
            let count = min(reading.maximum, buffer.count)
            let data = Data(buffer.prefix(count))
            buffer.removeFirst(count)
            let chunk = NativeWorkspaceEventChunk(sequence: sequence, data: data,
                                                  eof: eof && buffer.isEmpty, timedOut: timedOut)
            sequence += 1
            return { reading.continuation.resume(returning: chunk) }
        }

        private func end(_ error: NativeWorkspaceEventsError) -> Completion {
            guard failure == nil else { return {} }
            failure = error
            stopTimer()
            let session = self.session, task = self.task, opening = self.opening, reading = self.reading
            self.session = nil; self.task = nil; self.opening = nil; self.reading = nil
            deliveringOpen = nil; deliveringRead = nil
            expectedURL = nil; buffer = Data(); suspended = false
            return {
                // Complete our waiters without waiting for URLSession's eventual cancellation callbacks.
                opening?.1.resume(throwing: error)
                reading?.continuation.resume(throwing: error)
                task?.cancel()
                session?.invalidateAndCancel()
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            let complete: Completion = locked { self.task === task ? end(.redirect) : {} }
            completionHandler(nil)
            complete()
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            var disposition = URLSession.ResponseDisposition.cancel
            let complete: Completion = locked {
                guard task === dataTask, failure == nil, let opening else { return {} }
                guard let response = response as? HTTPURLResponse, response.url == expectedURL else { return end(.invalidResponse) }
                if response.statusCode == 401 { return end(.sessionEnded(httpStatus: response.statusCode)) }
                guard response.statusCode == 200 else { return end(.rejected) }
                guard Self.validHeaders(response), Self.validEventStreamType(response) else { return end(.invalidResponse) }
                ready = true
                self.opening = nil
                deliveringOpen = opening.0
                stopTimer()
                setRunning(false)
                disposition = .allow
                return { opening.1.resume() }
            }
            completionHandler(disposition)
            complete()
        }

        /// Post-parser checks only. URLSession has already allocated/parsed these headers;
        /// this normalized map omits wire details and CANNOT enforce HA's 16 KiB wire/header-parser
        /// allocation cap. No headers are returned (zero bytes against the 8 KiB filtered output cap).
        private static func validHeaders(_ response: HTTPURLResponse) -> Bool {
            var bytes = 0
            for (key, raw) in response.allHeaderFields {
                guard let name = key as? String, let value = raw as? String, value.utf8.count <= 2 * 1024 else { return false }
                let count = name.utf8.count + value.utf8.count + 4
                guard count <= 16 * 1024 - bytes else { return false }
                bytes += count
            }
            return true
        }

        private static func validEventStreamType(_ response: HTTPURLResponse) -> Bool {
            guard response.mimeType?.lowercased() == "text/event-stream",
                  let type = response.value(forHTTPHeaderField: "Content-Type") else { return false }
            // mimeType discards charset, while Darwin textEncodingName can retain its quotes.
            // Validate the raw declaration once, including quoting and duplicate parameters.
            var hasCharset = false
            for parameter in type.split(separator: ";", omittingEmptySubsequences: false).dropFirst() {
                let pair = parameter.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard pair.count == 2 else { return false }
                guard pair[0].trimmingCharacters(in: .whitespaces).lowercased() == "charset" else { continue }
                guard !hasCharset else { return false }
                hasCharset = true
                var value = pair[1].trimmingCharacters(in: .whitespaces)
                if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
                    value = String(value.dropFirst().dropLast())
                }
                guard value.lowercased() == "utf-8" else { return false }
            }
            return true
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            let complete: Completion = locked {
                guard task === dataTask, failure == nil, ready, !data.isEmpty else { return {} }
                // Bound application-owned unread bytes, including late callbacks after suspend.
                // Do not enqueue unbounded Tasks or copy an oversized callback into the buffer.
                guard data.count <= Self.maximumBufferedBytes - buffer.count else { return end(.overflow) }
                buffer.append(data)
                return reading == nil ? {} : deliver()
            }
            complete()
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let complete: Completion = locked {
                guard self.task === task, failure == nil else { return {} }
                if let error { return end(Self.mapFailure(error)) }
                guard ready else { return end(.invalidResponse) }
                eof = true
                self.session = nil; self.task = nil; expectedURL = nil; suspended = false
                let delivered = deliver()
                return { session.finishTasksAndInvalidate(); delivered() }
            }
            complete()
        }

        private static func mapFailure(_ error: Error) -> NativeWorkspaceEventsError {
            guard let error = error as? URLError else { return .transport }
            switch error.code {
            case .cancelled: return .cancelled
            case .timedOut: return .timeout
            case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
                 .clientCertificateRejected, .clientCertificateRequired: return .tls
            default: return .transport
            }
        }
    }
}

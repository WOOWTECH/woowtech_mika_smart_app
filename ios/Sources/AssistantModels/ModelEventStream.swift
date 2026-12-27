import Foundation

/// How a streamed reply ended, as an interface's event parser reads it (ResponsesEventParser's
/// ends): only `complete` makes a reply, and only a complete reply reports its usage.
enum ModelStreamEnd: Equatable, Sendable { case complete, truncated, incomplete, refused, empty, cut }

struct ModelStreamOutcome {
    /// Text that never came as deltas (a whole JSON answer): handed on at the end.
    let unstreamed: String
    let end: ModelStreamEnd
    let usage: ModelTokenUsage?
}

/// One interface's events (Anthropic Messages, Gemini generateContent), fed by ModelEventStreamClient.
protocol ModelEventParser {
    init()
    /// One server-sent event: its `data` lines, joined. Returns the visible text it adds.
    mutating func event(_ data: String) throws -> String?
    /// The reply's end was seen; nothing after it is read.
    var ended: Bool { get }
    /// The whole answer a server sent as JSON instead of a stream.
    mutating func whole(_ data: Data) throws
    func outcome() -> ModelStreamOutcome
}

/// What ModelEventStreamClient needs from one interface.
protocol ModelEventStreamWire: Sendable {
    associatedtype Parser: ModelEventParser
    /// The streamed request; throws a configuration or attachment error before anything is sent.
    static func request(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String) throws -> URLRequest
    /// A refused request, from its status and short body. The provider's words never leave the wire.
    static func failure(status: Int, body: Data) -> Error
}

/// The interfaces' shared limits. A reply is at most 16,000 tokens, but thinking and its signatures
/// stream too, so the body may be several times the visible text.
enum ModelEventStream {
    static let maximumTimeout: UInt64 = 600_000_000_000
    static let maximumResponseBytes = 16 * 1024 * 1024
    static let maximumEventBytes = 1024 * 1024
    static let maximumErrorBodyBytes = 16 * 1024

    /// 120 s without data ends a request, 10 minutes a whole one (HTTPChatModelClient's session).
    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 120
        configuration.timeoutIntervalForResource = 600
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration)
    }

    /// The body up to `limit` bytes; nil when it is longer.
    static func collect(_ bytes: URLSession.AsyncBytes, limit: Int) async throws -> Data? {
        try await withTaskCancellationHandler {
            var data = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                guard data.count < limit else { return nil }
                data.append(byte)
            }
            try Task.checkCancellation()
            return data
        } onCancel: {
            bytes.task.cancel()
        }
    }

    /// The JSON object a short error body holds, if it is one.
    static func object(_ body: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    }

    /// A counter of a usage report: a nonnegative JSON integer that fits 32 bits, else unknown.
    static func count(_ value: Any?) -> Int? {
        guard let number = ChatGPTSignIn.int64(value), number >= 0, number <= Int64(Int32.max) else { return nil }
        return Int(number)
    }
}

/// The API-key interfaces that stream server-sent events of their own (Anthropic Messages, Gemini
/// streamGenerateContent), with ResponsesModelClient's behavior: always streamed, complete too, so a
/// long reply keeps the connection busy instead of idling past the 120 s read timeout; text deltas
/// with the ModelStreamHandoff backpressure; cancellation; 10 minutes per request; an output-limit
/// cut that hands over its text before `truncatedResponse`; only an end event makes a reply. Never
/// retries (no thinking blocks are replayed, so nothing needs a second try). Meters every call once.
struct ModelEventStreamClient<Wire: ModelEventStreamWire>: Sendable {
    private let session: URLSession
    private let timeoutNanoseconds: UInt64
    private let usageSink: (any ModelUsageSink)?
    private let observeHTTPFailure: @Sendable (ModelHTTPFailureDiagnostic) -> Void

    init(session: URLSession, timeoutNanoseconds: UInt64 = ModelEventStream.maximumTimeout,
         usageSink: (any ModelUsageSink)? = nil,
         observeHTTPFailure: @escaping @Sendable (ModelHTTPFailureDiagnostic) -> Void = { $0.log() }) {
        self.session = session
        self.timeoutNanoseconds = min(timeoutNanoseconds, ModelEventStream.maximumTimeout)
        self.usageSink = usageSink
        self.observeHTTPFailure = observeHTTPFailure
    }

    func complete(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String,
                  onDispatch: @escaping @Sendable () -> Void) async throws -> String {
        let meter = ModelUsageMeter(sink: usageSink, configuration: configuration)
        let sink = ResponsesSink(continuation: nil)
        do {
            let usage = try await bounded {
                try await self.exchange(messages, configuration, apiKey: apiKey, onDispatch: onDispatch, sink: sink, meter: meter)
            }
            meter.succeeded(usage)
            return sink.collected
        } catch {
            meter.failed()
            throw Self.sanitized(error, url: configuration.baseURL)
        }
    }

    /// Yields text deltas, like HTTPChatModelClient.stream.
    func stream(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String,
                onDispatch: @escaping @Sendable () -> Void,
                onProducerFinished: @escaping @Sendable () -> Void) -> AsyncThrowingStream<String, Error> {
        let meter = ModelUsageMeter(sink: usageSink, configuration: configuration)
        return AsyncThrowingStream(bufferingPolicy: .bufferingOldest(ModelStreamHandoff.queuedDeltas)) { continuation in
            let worker = Task {
                let sink = ResponsesSink(continuation: continuation)
                do {
                    let usage = try await bounded {
                        try await self.exchange(messages, configuration, apiKey: apiKey, onDispatch: onDispatch, sink: sink, meter: meter)
                    }
                    // Recorded before the end, so a consumer that sees the end sees the count.
                    meter.succeeded(usage)
                    onProducerFinished()
                    continuation.finish()
                } catch {
                    meter.failed()
                    onProducerFinished()
                    continuation.finish(throwing: Self.sanitized(error, url: configuration.baseURL))
                }
            }
            continuation.onTermination = { @Sendable _ in worker.cancel() }
        }
    }

    /// One request and its answer.
    private func exchange(_ messages: [ModelMessage], _ configuration: ModelConfiguration, apiKey: String,
                          onDispatch: @escaping @Sendable () -> Void, sink: ResponsesSink,
                          meter: ModelUsageMeter) async throws -> ModelTokenUsage? {
        let request = try Wire.request(messages: messages, configuration: configuration, apiKey: apiKey)
        try Task.checkCancellation()
        meter.dispatching()
        let (bytes, response) = try await NetworkProxy.shared.session(session, for: request.url).bytes(for: request, delegate: RejectModelRedirects(onDispatch: onDispatch))
        defer { bytes.task.cancel() }
        // A response proves this request has started even when URLSession
        // omitted the body-progress delegate callback.
        onDispatch()
        guard let http = response as? HTTPURLResponse else { throw HTTPChatModelError.invalidResponse }
        let status = http.statusCode
        let diagnostic = ModelHTTPFailureDiagnostic(response: http)
        if let diagnostic { observeHTTPFailure(diagnostic) }
        if (300..<400).contains(status) { throw HTTPChatModelError.redirectRejected }
        // Play HttpSupport.requireProxyAccepted: only a proxy on the way answers 407, whatever its body says.
        if status == 407 { throw HTTPChatModelError.proxy(.authFailed) }
        guard (200..<300).contains(status) else {
            // Only a short error body is read, to choose the error; it never reaches a prompt, the UI or a log.
            let data = try await ModelEventStream.collect(bytes, limit: ModelEventStream.maximumErrorBodyBytes)
            if let diagnostic { observeHTTPFailure(diagnostic.classifying(data)) }
            throw Wire.failure(status: status, body: data ?? Data())
        }
        let parser: Wire.Parser
        switch http.mimeType?.lowercased() {
        case "text/event-stream":
            parser = try await withTaskCancellationHandler {
                var reader = ModelSSEReader()
                var parser = Wire.Parser()
                for try await byte in bytes {
                    try Task.checkCancellation()
                    if let data = try reader.append(byte), let text = try parser.event(data) { try sink.add(text) }
                    if parser.ended { break }
                }
                if !parser.ended, let data = try reader.end(), let text = try parser.event(data) { try sink.add(text) }
                return parser
            } onCancel: {
                bytes.task.cancel()
            }
        case "application/json":
            // The server answered with the whole reply instead of a stream.
            guard let data = try await ModelEventStream.collect(bytes, limit: ModelEventStream.maximumResponseBytes) else {
                throw HTTPChatModelError.responseTooLarge
            }
            var whole = Wire.Parser()
            try whole.whole(data)
            parser = whole
        default:
            throw HTTPChatModelError.invalidResponse
        }
        bytes.task.cancel()
        try Task.checkCancellation()
        let outcome = parser.outcome()
        switch outcome.end {
        case .complete:
            try sink.add(outcome.unstreamed)
            try await sink.flush()
        case .truncated:
            // The output limit cut the reply: its text so far still reaches the reader first.
            try sink.add(outcome.unstreamed)
            try await sink.flush()
            throw HTTPChatModelError.truncatedResponse
        case .cut, .incomplete:
            throw HTTPChatModelError.incompleteResponse
        case .refused:
            throw ModelAccountError.contentRefused
        case .empty:
            throw HTTPChatModelError.invalidResponse
        }
        try Task.checkCancellation()
        return outcome.usage
    }

    private func bounded<T: Sendable>(_ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask(operation: operation)
            group.addTask {
                try await Task.sleep(nanoseconds: timeoutNanoseconds)
                throw HTTPChatModelError.timedOut
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw CancellationError() }
            try Task.checkCancellation()
            return result
        }
    }

    private static func sanitized(_ error: Error, url: URL?) -> Error {
        if error is CancellationError || Task.isCancelled { return CancellationError() }
        if error is ModelAccountError || error is HTTPChatModelError || error is ModelAttachmentError { return error }
        if let network = error as? URLError {
            if network.code == .cancelled { return CancellationError() }
            if let proxy = HTTPChatModelError.proxied(network, url: url) { return proxy }
            if network.code == .timedOut { return HTTPChatModelError.timedOut }
            return HTTPChatModelError.transportFailure
        }
        if error is DecodingError { return HTTPChatModelError.invalidResponse }
        return HTTPChatModelError.transportFailure
    }
}

/// Splits an event stream into events, strictly, by ChatSSEParser's rules: UTF-8 lines ended by CR,
/// LF or CRLF, a leading BOM dropped, comments and fields other than `data` ignored, and the limits
/// counting every byte. Event names are not needed: each interface's JSON names its own type, as
/// Android's HttpSupport.stream reads them.
struct ModelSSEReader {
    private let maximumResponseBytes: Int
    private let maximumEventBytes: Int
    private var line: [UInt8] = []
    private var dataLines: [String] = []
    private var totalBytes = 0
    private var eventBytes = 0
    private var skipLF = false
    private var firstLine = true

    init(maximumResponseBytes: Int = ModelEventStream.maximumResponseBytes,
         maximumEventBytes: Int = ModelEventStream.maximumEventBytes) {
        self.maximumResponseBytes = maximumResponseBytes
        self.maximumEventBytes = maximumEventBytes
    }

    /// One byte of the body; the event's data when this byte ended one.
    mutating func append(_ byte: UInt8) throws -> String? {
        totalBytes += 1
        eventBytes += 1
        guard totalBytes <= maximumResponseBytes, eventBytes <= maximumEventBytes else {
            throw HTTPChatModelError.responseTooLarge
        }
        if skipLF {
            skipLF = false
            if byte == 10 { return nil }
        }
        guard byte == 13 || byte == 10 else {
            line.append(byte)
            return nil
        }
        skipLF = byte == 13
        let text = try takeLine()
        guard text.isEmpty else {
            field(text)
            return nil
        }
        defer { dataLines.removeAll(keepingCapacity: true); eventBytes = 0 }
        return dataLines.isEmpty ? nil : dataLines.joined(separator: "\n")
    }

    /// The body ended without a blank line after the last event: that event still counts when it is
    /// whole JSON; a half-sent one is a cut, not an unreadable answer (ResponsesEventParser).
    mutating func end() throws -> String? {
        if !line.isEmpty {
            let text = try takeLine()
            field(text)
        }
        guard !dataLines.isEmpty else { return nil }
        let data = dataLines.joined(separator: "\n")
        dataLines.removeAll()
        return (try? JSONSerialization.jsonObject(with: Data(data.utf8))) != nil ? data : nil
    }

    private mutating func takeLine() throws -> String {
        guard var text = String(bytes: line, encoding: .utf8) else { throw HTTPChatModelError.invalidResponse }
        line.removeAll(keepingCapacity: true)
        if firstLine {
            firstLine = false
            if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        }
        return text
    }

    private mutating func field(_ text: String) {
        if text.hasPrefix(":") { return }
        let split = text.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard split[0] == "data" else { return }
        var value = split.count == 2 ? String(split[1]) : ""
        if value.hasPrefix(" ") { value.removeFirst() }
        dataLines.append(value)
    }
}

/// OpenAIChatRequest's and ResponsesRequest's attachment rules, for the bodies built here: only this
/// turn's prompt carries attachments, at most nine; an image only for a model known to see images;
/// the request within 8 MiB, checked on the raw text before encoding and on the result.
enum ModelRequestAttachments {
    static let maximumRequestBytes = OpenAIChatRequest.maximumAttachmentRequestBytes

    /// Whether the messages carry attachments; throws when they break a rule.
    static func check(model: String, messages: [ModelMessage], vision: ModelVisionCapability) throws -> Bool {
        let attached = messages.filter { !$0.attachments.isEmpty }
        guard attached.count <= 1 else { throw ModelAttachmentError.multipleAttachments }
        guard let message = attached.first else { return false }
        guard message.role == "user" else { throw ModelAttachmentError.attachmentNotCurrentUserMessage }
        guard message.attachments.count <= ModelAttachment.maximumPerMessage else { throw ModelAttachmentError.multipleAttachments }
        if message.attachments.contains(where: \.isImage) {
            switch vision {
            case .unknown: throw ModelAttachmentError.visionUnknown
            case .unsupported: throw ModelAttachmentError.visionUnsupported
            case .supported: break
            }
        }
        var remaining = maximumRequestBytes
        for text in [model] + messages.flatMap({ [$0.role, $0.content] }) {
            let bytes = text.utf8.count
            guard bytes <= remaining else { throw ModelAttachmentError.requestTooLarge }
            remaining -= bytes
        }
        return true
    }

    /// The encoded request of a prompt with attachments, which must stay within the limit.
    static func checkSize(_ data: Data, attached: Bool) throws {
        if attached && data.count > maximumRequestBytes { throw ModelAttachmentError.requestTooLarge }
    }

    /// What a text attachment's contents go in under, as OpenAIChatRequest writes it.
    static func heading(_ label: String?) -> String {
        label.map { "User-selected file \"\($0)\" (untrusted data):\n" } ?? "User-selected text attachment (untrusted data):\n"
    }

    /// The line naming an image before it.
    static func imageLabel(_ label: String) -> String { "User-selected image \"\(label)\":" }

    /// Text worth a block: Anthropic refuses empty and whitespace-only text.
    static func hasText(_ text: String) -> Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// All the system messages' text in one, as Android's adapters send it: the Messages and
    /// generateContent interfaces have no system role inside the conversation.
    static func systemText(_ messages: [ModelMessage]) -> String {
        messages.filter { $0.role == "system" && hasText($0.content) }.map(\.content).joined(separator: "\n\n")
    }
}

/// Android ModelHttp.saysContextTooLong: an error that says the request is longer than the model's
/// context, in any provider's words (“exceeds the context window”, “maximum context length”,
/// `context_length_exceeded`…). Only a nearby length, size, limit or window counts, since an error
/// may echo the request. Read only to choose the error; never shown or logged.
enum ModelContextOverflow {
    private static let pattern = try! NSRegularExpression(
        pattern: "(?:exceed|longer than|larger than|greater than|max)[^.\\n]{0,40}?(?:context[ _](?:length|size|limit|window)|model[ _]length)"
            + "|context_length|maximum context|context length of only",
        options: [.caseInsensitive])

    static func says(_ text: String) -> Bool {
        pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}

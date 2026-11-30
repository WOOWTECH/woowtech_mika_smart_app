#if !MCP_SMOKE
import Foundation
import Network
@testable import AssistantMCP

/// A 2024-11-05 HTTP+SSE server over real loopback TCP, like a Python or TypeScript SDK server: GET opens the event
/// stream and names the POST address, each POST is answered 202 and its response is written to the stream.
/// No URLProtocol, TLS exception, credential or external server.
final class MCPLegacySSEFixture: @unchecked Sendable {
    struct Request: Sendable {
        let method: String
        let target: String
        let headers: [String: String]
        let body: JSONValue?

        func header(_ name: String) -> String? { headers[name.lowercased()] }
    }

    /// What the server does with one POST: events written to the stream first, then the POST's status.
    struct Plan: Sendable {
        var events: [String] = []
        var status = 202
        var closeStream = false
    }

    /// The stream's answer to one GET: its status and type, and the events written at once.
    struct Stream: Sendable {
        var status = 200
        var contentType = "text/event-stream"
        var events: [String] = [MCPLegacySSEFixture.endpointEvent("/messages?session_id=fixture-session")]
    }

    enum Failure: Error { case startup, missingRequest }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "MCP.legacySSE.fixture")
    private let stream: @Sendable (Request) -> Stream
    private let plan: @Sendable (Request) -> Plan
    // Confined to queue.
    private var connections: [NWConnection] = []
    private var streams: [NWConnection] = []
    private var starting: CheckedContinuation<URL, Error>?
    private let lock = NSLock()
    private var received: [Request] = []
    private var closedStreams = 0

    init(stream: @escaping @Sendable (Request) -> Stream = { _ in Stream() },
         plan: @escaping @Sendable (Request) -> Plan) throws {
        self.stream = stream
        self.plan = plan
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
    }

    static func endpointEvent(_ address: String) -> String { "event: endpoint\ndata: \(address)\n\n" }

    /// A JSON-RPC response to `request` as a `message` event.
    static func response(to request: Request, result: JSONValue? = nil, errorCode: Int? = nil) -> String {
        var envelope: [String: JSONValue] = ["jsonrpc": .string("2.0"), "id": request.body?["id"] ?? .null]
        if let errorCode {
            envelope["error"] = .object(["code": .number(Decimal(errorCode)), "message": .string("PRIVATE_FIXTURE_BODY")])
        } else {
            envelope["result"] = result ?? .object([:])
        }
        return message(.object(envelope))
    }

    static func message(_ value: JSONValue) -> String {
        let data = (try? JSONEncoder().encode(value)) ?? Data()
        return "event: message\ndata: " + String(decoding: data, as: UTF8.self) + "\n\n"
    }

    /// A handshake for the fixture's tools: initialize, the initialized notification and the catalogs.
    static func handshake(_ request: Request, tools: [JSONValue] = [], version: String = "2024-11-05") -> Plan? {
        switch request.body?["method"]?.stringValue {
        case "initialize":
            return Plan(events: [response(to: request, result: .object([
                "protocolVersion": .string(version), "capabilities": .object(["tools": .object([:])]),
                "serverInfo": .object(["name": .string("Fixture SSE"), "version": .string("1")])
            ]))])
        case "notifications/initialized": return Plan()
        case "tools/list": return Plan(events: [response(to: request, result: .object(["tools": .array(tools)]))])
        default: return nil
        }
    }

    var requests: [Request] {
        lock.lock(); defer { lock.unlock() }
        return received
    }

    var posts: [Request] { requests.filter { $0.method == "POST" } }
    var gets: [Request] { requests.filter { $0.method == "GET" } }

    /// Streams the client closed, or that ended here.
    var streamsClosed: Int {
        lock.lock(); defer { lock.unlock() }
        return closedStreams
    }

    func start() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                self.starting = continuation
                self.listener.stateUpdateHandler = { [weak self] state in
                    guard let self, let pending = self.starting else { return }
                    switch state {
                    case .ready:
                        self.starting = nil
                        guard let port = self.listener.port,
                              let url = URL(string: "http://127.0.0.1:\(port.rawValue)/sse") else {
                            pending.resume(throwing: Failure.startup); return
                        }
                        pending.resume(returning: url)
                    case .failed, .cancelled:
                        self.starting = nil
                        pending.resume(throwing: Failure.startup)
                    default: break
                    }
                }
                self.listener.newConnectionHandler = { [weak self] connection in
                    guard let self else { connection.cancel(); return }
                    self.connections.append(connection)
                    connection.start(queue: self.queue)
                    self.read(connection, data: Data())
                }
                self.listener.start(queue: self.queue)
            }
        }
    }

    func stop() {
        queue.sync {
            listener.cancel()
            connections.forEach { $0.cancel() }
            connections.removeAll()
            streams.removeAll()
        }
    }

    /// Writes raw text to the newest stream, as a server does between requests.
    func send(_ text: String) {
        queue.async {
            guard let stream = self.streams.last else { return }
            stream.send(content: Data(text.utf8), completion: .contentProcessed { _ in })
        }
    }

    /// Ends the newest stream, as a server that restarts does.
    func closeStream() {
        queue.async {
            guard let stream = self.streams.popLast() else { return }
            stream.cancel()
        }
    }

    func waitFor(_ condition: @escaping @Sendable (MCPLegacySSEFixture) -> Bool, timeout: TimeInterval = 10) async throws {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition(self) { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw Failure.missingRequest
    }

    // MARK: HTTP

    private func read(_ connection: NWConnection, data: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] chunk, _, done, error in
            guard let self else { connection.cancel(); return }
            var bytes = data
            bytes.append(chunk ?? Data())
            guard bytes.count <= 1_048_576 else { connection.cancel(); return }
            if let split = bytes.range(of: Data("\r\n\r\n".utf8)),
               let head = String(data: bytes[..<split.lowerBound], encoding: .utf8) {
                var lines = head.components(separatedBy: "\r\n")
                let start = lines.removeFirst().split(separator: " ")
                var headers: [String: String] = [:]
                for line in lines {
                    let parts = line.split(separator: ":", maxSplits: 1)
                    if parts.count == 2 { headers[parts[0].lowercased()] = parts[1].trimmingCharacters(in: .whitespaces) }
                }
                let length = headers["content-length"].flatMap { Int($0) } ?? 0
                if start.count >= 2, bytes.count >= split.upperBound + length {
                    let body = length > 0 ? try? JSONDecoder().decode(JSONValue.self, from: bytes.subdata(in: split.upperBound..<(split.upperBound + length))) : nil
                    let request = Request(method: String(start[0]), target: String(start[1]), headers: headers, body: body)
                    self.lock.lock()
                    self.received.append(request)
                    self.lock.unlock()
                    if request.method == "GET" { self.open(request, on: connection) } else { self.answer(request, on: connection) }
                    return
                }
            }
            guard error == nil, !done else { connection.cancel(); return }
            self.read(connection, data: bytes)
        }
    }

    private func open(_ request: Request, on connection: NWConnection) {
        let answer = stream(request)
        guard answer.status == 200 else {
            let challenge = answer.status == 401 ? "WWW-Authenticate: Bearer resource_metadata=\"https://auth.invalid/meta\"\r\n" : ""
            respond("HTTP/1.1 \(answer.status) Fixture\r\n\(challenge)Content-Length: 0\r\nConnection: close\r\n\r\n", on: connection)
            return
        }
        streams.append(connection)
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .cancelled, .failed:
                guard let self else { return }
                self.lock.lock()
                self.closedStreams += 1
                self.lock.unlock()
            default: break
            }
        }
        let head = "HTTP/1.1 200 OK\r\nContent-Type: \(answer.contentType)\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n"
        connection.send(content: Data((head + answer.events.joined()).utf8), completion: .contentProcessed { _ in })
        // Notices the client going away: a read that ends is a closed stream.
        watch(connection)
    }

    private func watch(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] _, _, done, error in
            if done || error != nil { connection.cancel(); return }
            self?.watch(connection)
        }
    }

    private func answer(_ request: Request, on connection: NWConnection) {
        let next = plan(request)
        if let stream = streams.last, !next.events.isEmpty {
            stream.send(content: Data(next.events.joined().utf8), completion: .contentProcessed { _ in })
        }
        let reason = next.status == 202 ? "Accepted" : "Fixture"
        let body = next.status == 202 ? "Accepted" : "PRIVATE_FIXTURE_BODY"
        let challenge = next.status == 401 ? "WWW-Authenticate: Bearer error=\"invalid_token\"\r\n" : ""
        respond("HTTP/1.1 \(next.status) \(reason)\r\n\(challenge)Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)", on: connection)
        if next.closeStream, let stream = streams.popLast() { stream.cancel() }
    }

    private func respond(_ text: String, on connection: NWConnection) {
        connection.send(content: Data(text.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }
}
#endif

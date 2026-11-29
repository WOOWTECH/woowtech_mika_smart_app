#if !MCP_SMOKE
import Foundation
import XCTest
@testable import AssistantMCP

/// b15: the 2024-11-05 HTTP+SSE transport (Android LegacySseMcpClient and its LegacySseMcpClientTest) over real
/// loopback sockets: the stream's endpoint, requests answered on the stream, the session ending with the stream,
/// and what is never done (retries, answering server requests, following another host).
final class MCPLegacySSETests: XCTestCase {
    private static let tool: JSONValue = .object([
        "name": .string("echo"), "inputSchema": .object(["type": .string("object")]),
        "annotations": .object(["readOnlyHint": .bool(true)])
    ])

    private func sseClient(_ url: URL, credential: MCPCredential? = nil,
                        limits: MCPLegacySSEChannel.Limits = MCPLegacySSEChannel.Limits()) -> MCPClient {
        MCPClient(endpoint: url, configuration: .ephemeral, timeout: .seconds(10), credential: credential,
                  transport: .legacySSE, channelLimits: limits)
    }

    private static func echo(_ request: MCPLegacySSEFixture.Request) -> MCPLegacySSEFixture.Plan {
        if let plan = MCPLegacySSEFixture.handshake(request, tools: [Self.tool]) { return plan }
        let text = request.body?["params"]?["arguments"]?["text"]?.stringValue ?? ""
        return .init(events: [MCPLegacySSEFixture.response(to: request, result: .object([
            "content": .array([.object(["type": .string("text"), "text": .string("ECHO " + text)])])]))])
    }

    /// Android connectsListsAndCallsOverLegacySse and requestIdsRemainUniqueAfterHandshake.
    func testConnectsListsAndCallsOverTheStream() async throws {
        let fixture = try MCPLegacySSEFixture(plan: { MCPLegacySSETests.echo($0) })
        let url = try await fixture.start()
        defer { fixture.stop() }
        let client = sseClient(url, credential: .bearer("fixture-token"))
        let info = try await client.initialize()
        XCTAssertEqual(info.protocolVersion, "2024-11-05")
        let tools = try await client.listTools()
        XCTAssertEqual(tools.map(\.name), ["echo"])
        XCTAssertEqual(tools.first?.annotations.readOnlyHint, true, "the hints are read over SSE too")
        let result = try await client.callAuthorizedTool(name: "echo", arguments: .object(["text": .string("hi")]))
        XCTAssertEqual(result["content"], .array([.object(["type": .string("text"), "text": .string("ECHO hi")])]))

        let get = try XCTUnwrap(fixture.gets.first)
        XCTAssertEqual(fixture.gets.count, 1, "one stream for the session")
        XCTAssertEqual(get.target, "/sse")
        XCTAssertEqual(get.header("Accept"), "text/event-stream")
        XCTAssertEqual(get.header("Authorization"), "Bearer fixture-token")
        let posts = fixture.posts
        XCTAssertEqual(posts.compactMap { $0.body?["method"]?.stringValue },
                       ["initialize", "notifications/initialized", "tools/list", "tools/call"])
        XCTAssertTrue(posts.allSatisfy { $0.target == "/messages?session_id=fixture-session" }, "the endpoint event's address, query kept")
        XCTAssertTrue(posts.allSatisfy { $0.header("Authorization") == "Bearer fixture-token" })
        XCTAssertTrue(posts.allSatisfy { $0.header("Mcp-Session-Id") == nil && $0.header("MCP-Protocol-Version") == nil },
                      "2024-11-05 has no session or version header")
        XCTAssertEqual(posts[0].body?["params"]?["protocolVersion"], .string("2024-11-05"), "Android asks for the legacy version")
        XCTAssertNil(posts[1].body?["id"], "the notification has no id")
        let ids = posts.compactMap { $0.body?["id"]?.stringValue }
        XCTAssertEqual(ids.count, 3)
        XCTAssertEqual(Set(ids).count, ids.count, "request ids stay unique after the handshake")
    }

    /// Android missingEndpointEventFailsRatherThanHangs.
    func testMissingEndpointFailsInsteadOfHanging() async throws {
        let fixture = try MCPLegacySSEFixture(stream: { _ in .init(events: [": no endpoint here\n\n"]) },
                                              plan: { _ in .init() })
        let url = try await fixture.start()
        defer { fixture.stop() }
        var limits = MCPLegacySSEChannel.Limits()
        limits.endpointWait = .milliseconds(300)
        let started = ContinuousClock.now
        do {
            _ = try await sseClient(url, limits: limits).initialize()
            XCTFail("a stream without an endpoint must fail")
        } catch let error as MCPError {
            XCTAssertEqual(error, .invalidResponse)
        }
        XCTAssertLessThan(started.duration(to: .now), .seconds(5), "the endpoint wait, not the 60 s deadline")
        XCTAssertTrue(fixture.posts.isEmpty, "nothing is POSTed without an endpoint")
    }

    /// Android resolveEndpoint: another host, HTTPS to HTTP, a user name or another scheme is skipped.
    func testEndpointRules() throws {
        let local = try XCTUnwrap(URL(string: "http://127.0.0.1:8123/mcp_server/sse"))
        let secure = try XCTUnwrap(URL(string: "https://mcp.example.com/sse"))
        func endpoint(_ text: String, _ base: URL) -> String? { MCPLegacySSEChannel.postEndpoint(text, base: base)?.absoluteString }
        XCTAssertEqual(endpoint(" /mcp_server/messages/abc \n", local), "http://127.0.0.1:8123/mcp_server/messages/abc")
        XCTAssertEqual(endpoint("messages?sessionId=1", secure), "https://mcp.example.com/messages?sessionId=1")
        XCTAssertEqual(endpoint("https://mcp.example.com:8443/m", secure), "https://mcp.example.com:8443/m", "another port on the same host, like Android")
        XCTAssertNil(endpoint("https://other.example.com/m", secure), "another host")
        XCTAssertNil(endpoint("http://mcp.example.com/m", secure), "HTTPS never becomes HTTP")
        XCTAssertNil(endpoint("https://user:secret@mcp.example.com/m", secure), "no user name or password")
        XCTAssertNil(endpoint("ftp://mcp.example.com/m", secure))
        XCTAssertNil(endpoint("", secure))
        XCTAssertNil(endpoint("http://localhost:8123/m", local), "the same host by name only")
        XCTAssertNil(endpoint("http://public.example.com/m", try XCTUnwrap(URL(string: "http://public.example.com/sse"))),
                     "plain HTTP stays local-only")
    }

    /// A bad endpoint is skipped and the first good one stays; server requests and notifications on the stream are
    /// never taken for a response, even with the same id, and are not answered.
    func testSkipsBadEndpointsServerRequestsAndNotifications() async throws {
        let fixture = try MCPLegacySSEFixture(stream: { _ in .init(events: [
            MCPLegacySSEFixture.endpointEvent("https://other.invalid/steal"),
            MCPLegacySSEFixture.endpointEvent("/good"),
            MCPLegacySSEFixture.endpointEvent("/later")
        ]) }, plan: { request in
            if let plan = MCPLegacySSEFixture.handshake(request) { return plan }
            let id = request.body?["id"] ?? .null
            return .init(events: [
                MCPLegacySSEFixture.message(.object(["jsonrpc": .string("2.0"), "id": id, "method": .string("ping")])),
                MCPLegacySSEFixture.message(.object(["jsonrpc": .string("2.0"), "method": .string("notifications/progress")])),
                MCPLegacySSEFixture.message(.object(["jsonrpc": .string("2.0"), "id": .string("someone-else"), "result": .object([:])])),
                "data: not json\n\n",
                MCPLegacySSEFixture.response(to: request, result: .object(["content": .array([])]))
            ])
        })
        let url = try await fixture.start()
        defer { fixture.stop() }
        let client = sseClient(url)
        _ = try await client.initialize()
        let result = try await client.callAuthorizedTool(name: "anything", arguments: .object([:]))
        XCTAssertEqual(result, .object(["content": .array([])]))
        XCTAssertTrue(fixture.posts.allSatisfy { $0.target == "/good" }, "the first usable endpoint")
        XCTAssertEqual(fixture.posts.compactMap { $0.body?["method"]?.stringValue }, ["initialize", "notifications/initialized", "tools/call"],
                       "no answer to the server's request")
    }

    /// The stream's end fails the waiting call once, with no retry, and ends the session: the handler runs and the
    /// next initialize opens a new stream.
    func testStreamEndFailsWaitingCallWithoutRetryAndEndsTheSession() async throws {
        let fixture = try MCPLegacySSEFixture(plan: { request in
            if let plan = MCPLegacySSEFixture.handshake(request) { return plan }
            return .init(closeStream: true)
        })
        let url = try await fixture.start()
        defer { fixture.stop() }
        let client = sseClient(url)
        let ended = Counter()
        await client.observeStreamEnd { ended.add() }
        _ = try await client.initialize()
        do {
            _ = try await client.callAuthorizedTool(name: "write", arguments: .object([:]))
            XCTFail("the call must fail with the stream")
        } catch let error as MCPError {
            XCTAssertEqual(error, .transportFailure)
        }
        XCTAssertEqual(fixture.posts.filter { $0.body?["method"]?.stringValue == "tools/call" }.count, 1, "never sent again")
        try await waitUntil { ended.value == 1 }
        _ = try await client.initialize()
        XCTAssertEqual(fixture.gets.count, 2, "a new stream for the next session")
        XCTAssertEqual(ended.value, 1)
    }

    /// The wrong kind of answer fails at once; a refused token asks for the sign-in the server names.
    func testRefusedOrWrongStreamsFail() async throws {
        for (stream, expected) in [(MCPLegacySSEFixture.Stream(contentType: "application/json"), MCPError.invalidResponse),
                                   (MCPLegacySSEFixture.Stream(status: 405), .httpStatus(statusCode: 405)),
                                   (MCPLegacySSEFixture.Stream(status: 401), .signInRequired)] {
            let fixture = try MCPLegacySSEFixture(stream: { _ in stream }, plan: { _ in .init() })
            let url = try await fixture.start()
            defer { fixture.stop() }
            do {
                _ = try await sseClient(url, credential: .bearer("fixed")).initialize()
                XCTFail("must fail: \(expected)")
            } catch let error as MCPError {
                XCTAssertEqual(error, expected)
            }
            XCTAssertTrue(fixture.posts.isEmpty)
        }
    }

    /// An OAuth sign-in is refreshed once after the stream or a POST refused its token, like Streamable HTTP.
    func testOAuthRefreshAfterRefusedStreamAndPost() async throws {
        let refusedPost = Counter()
        let fixture = try MCPLegacySSEFixture(stream: { request in
            request.header("Authorization") == "Bearer old" ? .init(status: 401) : .init()
        }, plan: { request in
            if request.body?["method"]?.stringValue == "tools/call", refusedPost.value == 0 {
                refusedPost.add()
                return .init(status: 401)
            }
            return MCPLegacySSETests.echo(request)
        })
        let url = try await fixture.start()
        defer { fixture.stop() }
        let tokens = Tokens(["old", "new", "newer"])
        let client = sseClient(url, credential: .oauth(tokens))
        _ = try await client.initialize()
        let result = try await client.callAuthorizedTool(name: "echo", arguments: .object(["text": .string("x")]))
        XCTAssertEqual(result["content"], .array([.object(["type": .string("text"), "text": .string("ECHO x")])]))
        XCTAssertEqual(fixture.gets.map { $0.header("Authorization") }, ["Bearer old", "Bearer new"])
        let calls = fixture.posts.filter { $0.body?["method"]?.stringValue == "tools/call" }
        XCTAssertEqual(calls.map { $0.header("Authorization") }, ["Bearer new", "Bearer newer"], "the refused call is sent once more")
        let rejected = await tokens.rejected
        XCTAssertEqual(rejected, ["old", "new"])
    }

    /// Comments keep a quiet stream alive past the read timeout; silence longer than it ends the stream.
    func testKeepalivesAndIdleTimeout() async throws {
        let fixture = try MCPLegacySSEFixture(plan: { MCPLegacySSETests.echo($0) })
        let url = try await fixture.start()
        defer { fixture.stop() }
        var limits = MCPLegacySSEChannel.Limits()
        limits.idleTimeout = 1
        let client = sseClient(url, limits: limits)
        let ended = Counter()
        await client.observeStreamEnd { ended.add() }
        _ = try await client.initialize()
        for _ in 0..<8 {
            fixture.send(": keepalive\n\n")
            try await Task.sleep(nanoseconds: 300_000_000)
        }
        XCTAssertEqual(ended.value, 0, "comments reset the read timeout")
        _ = try await client.callAuthorizedTool(name: "echo", arguments: .object(["text": .string("still")]))
        try await waitUntil(timeout: 8) { ended.value == 1 }
        XCTAssertEqual(fixture.gets.count, 1)
    }

    /// cancel() ends the session with its stream.
    func testCancelClosesTheStream() async throws {
        let fixture = try MCPLegacySSEFixture(plan: { MCPLegacySSETests.echo($0) })
        let url = try await fixture.start()
        defer { fixture.stop() }
        let client = sseClient(url)
        let ended = Counter()
        await client.observeStreamEnd { ended.add() }
        _ = try await client.initialize()
        await client.cancel()
        try await fixture.waitFor { $0.streamsClosed == 1 }
        _ = try await client.initialize()
        XCTAssertEqual(fixture.gets.count, 2)
        XCTAssertEqual(ended.value, 0, "a stream the client closed is not a stream that ended")
    }

    /// The event-stream format, and one event's bound with no bound on the stream.
    func testEventParser() throws {
        func events(_ text: String, limit: Int = 1024) throws -> [MCPSSEEvent] {
            var parser = MCPSSEEventParser(maximumEventBytes: limit)
            return try Array(text.utf8).compactMap { try parser.append($0) }
        }
        let parsed = try events("\u{feff}: hello\r\nevent: endpoint \r\ndata:/a\r\n\r\ndata: {\"x\":\ndata: 1}\rid: 7\rretry: 10\r\rdata\n\n")
        XCTAssertEqual(parsed, [MCPSSEEvent(name: "endpoint", data: Data("/a".utf8)),
                                MCPSSEEvent(name: "message", data: Data("{\"x\":\n1}".utf8)),
                                MCPSSEEvent(name: "message", data: Data())])
        XCTAssertEqual(try events("event: x\n\n"), [], "an event without data is not dispatched")
        XCTAssertThrowsError(try events("data: " + String(repeating: "x", count: 65) + "\n\n", limit: 64)) {
            XCTAssertEqual($0 as? MCPError, .responseTooLarge)
        }
        let many = String(repeating: "data: " + String(repeating: "y", count: 40) + "\n\n", count: 100)
        XCTAssertEqual(try events(many, limit: 64).count, 100, "the bound is per event")
    }

    private func waitUntil(timeout: TimeInterval = 5, _ condition: @escaping () -> Bool) async throws {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("condition not reached")
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    func add() { lock.lock(); count += 1; lock.unlock() }
}

/// An OAuth sign-in's tokens: each refusal hands out the next one.
private actor Tokens: MCPAccessTokenProviding {
    private var tokens: [String]
    private(set) var rejected: [String] = []
    init(_ tokens: [String]) { self.tokens = tokens }
    func accessToken(rejected token: String?) async throws -> String {
        if let token {
            rejected.append(token)
            if tokens.first == token { tokens.removeFirst() }
        }
        return tokens[0]
    }
}
#endif

import Foundation
import XCTest
@testable import AssistantPersistence

final class BotNativeSSEParserTests: XCTestCase {
    private func frames(_ wire: String) throws -> [BotNativeSSEParser.Frame] {
        var parser = BotNativeSSEParser()
        return try wire.utf8.compactMap { try parser.append($0) }
    }

    func testHAHelloReplayHeartbeatAndIncompleteEOF() throws {
        let parsed = try frames(": keepalive\n\ndata: {\"kind\":\"hello\",\"cursor\":\"server:9\",\"resumed\":true}\n\n" +
            "id: server:7\ndata: {\"kind\":\"message\",\"text\":\"你好\"}\n\n" +
            "data: {\"kind\":\"ping\"}\n\n" + "id: server:8\ndata: incomplete")
        XCTAssertEqual(parsed.count, 3)
        XCTAssertNil(parsed[0].id)
        XCTAssertEqual(parsed[1].id, "server:7")
        XCTAssertEqual(String(decoding: parsed[1].data, as: UTF8.self), "{\"kind\":\"message\",\"text\":\"你好\"}")
        XCTAssertNil(parsed[2].id)
    }

    func testLineBoundariesAndEmptyData() throws {
        let parsed = try frames("id: a:1\r\ndata: first\r\ndata: second\r\n\r\n" +
                                "data:\r\r" + "data: last\n\n")
        XCTAssertEqual(parsed.count, 3)
        XCTAssertEqual(parsed[0].id, "a:1")
        XCTAssertEqual(String(decoding: parsed[0].data, as: UTF8.self), "first\nsecond")
        XCTAssertTrue(parsed[1].data.isEmpty)
        XCTAssertNil(parsed[1].id)
        XCTAssertEqual(String(decoding: parsed[2].data, as: UTF8.self), "last")
    }

    func testWholeEventLimitCoversUnterminatedLinesMetadataAndEmptyDataLines() throws {
        for prefix in ["data: ", "id: ", ": ", "unknown: ", "data:\n"] {
            var parser = BotNativeSSEParser()
            var threw = false
            do {
                for byte in prefix.utf8 { _ = try parser.append(byte) }
                for _ in 0...BotNativeSSEParser.maxEventBytes { _ = try parser.append(prefix == "data:\n" ? 10 : 120) }
            } catch {
                XCTAssertEqual(error as? BotNativeError, .invalidResponse)
                threw = true
            }
            if prefix != "data:\n" { XCTAssertTrue(threw, prefix) }
            // Blank lines delimit events, so they reset the limit rather than accumulate.
            else { XCTAssertFalse(threw) }
        }
        var parser = BotNativeSSEParser()
        XCTAssertThrowsError(try { for byte in String(repeating: "data:\n", count: 200_001).utf8 { _ = try parser.append(byte) } }()) {
            XCTAssertEqual($0 as? BotNativeError, .invalidResponse)
        }
    }

    func testResumeHelloDoesNotSkipReplayOnImmediateDisconnect() {
        let old = "server:4"
        let afterHello = BotNativeHTTP.eventCursor(current: old, id: nil, kind: "hello", helloCursor: "server:9", resumed: true)
        XCTAssertEqual(afterHello, old)
        let afterReplay = BotNativeHTTP.eventCursor(current: afterHello, id: "server:5", kind: "message", helloCursor: nil, resumed: nil)
        XCTAssertEqual(afterReplay, "server:5")
        XCTAssertEqual(BotNativeHTTP.eventCursor(current: old, id: nil, kind: "hello", helloCursor: "new:12", resumed: false), "new:12")
        XCTAssertEqual(BotNativeHTTP.eventCursor(current: old, id: nil, kind: "ping", helloCursor: nil, resumed: nil), old)
        XCTAssertEqual(BotNativeHTTP.eventCursor(current: old, id: "bad\rheader", kind: "message", helloCursor: nil, resumed: nil), old)
    }
}

#if canImport(Darwin)
private final class BotSSEProtocol: URLProtocol {
    static var onStart: ((BotSSEProtocol) -> Void)?
    static var onStop: (() -> Void)?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Self.onStart?(self) }
    override func stopLoading() { Self.onStop?() }
    func respond(status: Int = 200, type: String = "text/event-stream") {
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": type])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    }
    func send(_ data: Data) { client?.urlProtocol(self, didLoad: data) }
    func finish() { client?.urlProtocolDidFinishLoading(self) }
    func fail() { client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost)) }
}

private actor SSEFrames {
    private var frames: [(String?, Data)] = []
    func append(_ id: String?, _ data: Data) { frames.append((id, data)) }
    func snapshot() -> [(String?, Data)] { frames }
}

final class BotNativeSSETransportTests: XCTestCase {
    private let token = "omb_sess_" + String(repeating: "x", count: 43)
    private func transport() -> BotNativeHTTP {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BotSSEProtocol.self]
        return BotNativeHTTP(configuration: config)
    }
    override func tearDown() {
        BotSSEProtocol.onStart = nil; BotSSEProtocol.onStop = nil
        super.tearDown()
    }

    func testRequestUsesBearerAndLastEventIDWithoutCookies() throws {
        let origin = try BotServiceOrigin("https://bot.example.com")
        let request = try transport().eventRequest(origin: origin, token: token, cursor: "server:4")
        XCTAssertEqual(request.url?.absoluteString, "https://bot.example.com/api/events?screens=off&frames=thread")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + token)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Last-Event-ID"), "server:4")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
        XCTAssertFalse(request.httpShouldHandleCookies)
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(try transport().eventRequest(origin: origin, token: token, cursor: "bad\nheader").value(forHTTPHeaderField: "Last-Event-ID"))
        XCTAssertNil(try transport().eventRequest(origin: origin, token: token, cursor: String(repeating: "a", count: 129)).value(forHTTPHeaderField: "Last-Event-ID"))
        XCTAssertThrowsError(try transport().eventRequest(origin: origin, token: "invalid", cursor: nil))
    }

    func testFragmentedStreamAndCleanDisconnect() async throws {
        let wire = Data("data: {\"kind\":\"hello\",\"cursor\":\"server:3\",\"resumed\":false}\n\nid: server:4\ndata: {\"kind\":\"message\"}\n\nid: server:5\ndata: unfinished".utf8)
        BotSSEProtocol.onStart = { stub in
            XCTAssertEqual(stub.request.value(forHTTPHeaderField: "Authorization"), "Bearer " + self.token)
            XCTAssertEqual(stub.request.value(forHTTPHeaderField: "Last-Event-ID"), "server:2")
            XCTAssertNil(stub.request.value(forHTTPHeaderField: "Cookie"))
            stub.respond()
            for byte in wire { stub.send(Data([byte])) }
            stub.finish()
        }
        let received = SSEFrames()
        try await transport().events(origin: BotServiceOrigin("https://bot.example.com"), token: token, cursor: "server:2") { id, data in
            await received.append(id, data)
        }
        let frames = await received.snapshot()
        XCTAssertEqual(frames.count, 2)
        XCTAssertNil(frames[0].0)
        XCTAssertEqual(frames[1].0, "server:4")
        XCTAssertEqual(String(decoding: frames[1].1, as: UTF8.self), "{\"kind\":\"message\"}")
    }

    func testRejectsHTTPErrorAndWrongMediaType() async throws {
        for (status, type) in [(401, "text/event-stream"), (200, "application/json")] {
            BotSSEProtocol.onStart = { stub in stub.respond(status: status, type: type); stub.finish() }
            do {
                try await transport().events(origin: BotServiceOrigin("https://bot.example.com"), token: token, cursor: nil) { _, _ in XCTFail("unexpected frame") }
                XCTFail("expected refusal")
            } catch { XCTAssertEqual(error as? BotNativeError, .unavailable) }
        }
    }

    func testCancellationStopsHeldConnection() async throws {
        let started = expectation(description: "stream started")
        let stopped = expectation(description: "transport stopped")
        BotSSEProtocol.onStart = { stub in stub.respond(); started.fulfill() }
        BotSSEProtocol.onStop = { stopped.fulfill() }
        let origin = try BotServiceOrigin("https://bot.example.com")
        let http = transport()
        let task = Task { try await http.events(origin: origin, token: self.token, cursor: nil) { _, _ in XCTFail("unexpected frame") } }
        await fulfillment(of: [started], timeout: 5)
        let finished = expectation(description: "cancelled task finished")
        let observer = Task {
            do {
                try await task.value
                XCTFail("expected cancellation")
            } catch is CancellationError {
            } catch let error as URLError where error.code == .cancelled {
            } catch {
                XCTFail("unexpected error instead of cancellation: \(type(of: error))")
            }
            finished.fulfill()
        }
        task.cancel()
        await fulfillment(of: [stopped, finished], timeout: 5)
        observer.cancel()
    }

    func testNetworkDisconnectThrows() async throws {
        BotSSEProtocol.onStart = { stub in stub.respond(); stub.fail() }
        do {
            try await transport().events(origin: BotServiceOrigin("https://bot.example.com"), token: token, cursor: nil) { _, _ in }
            XCTFail("expected disconnect")
        } catch { XCTAssertNotNil(error as? URLError) }
    }
}
#endif

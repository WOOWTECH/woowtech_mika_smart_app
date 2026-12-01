#if canImport(Darwin)
import Foundation
import XCTest
@testable import AssistantPersistence

/// URLProtocol exercises URLSession integration with synthetic responses, not real TLS or wire parsing.
private final class WorkspaceRequestProtocol: URLProtocol {
    struct Plan {
        var status = 200
        var headers: [String: String] = ["Content-Type": "application/json"]
        var body = Data("{}".utf8)
        var hold = false
        var onStart: (() -> Void)?
        var onStop: (() -> Void)?
    }
    private static let lock = NSLock()
    private static var plan = Plan()
    private static var seen: URLRequest?
    private static var starts = 0
    private var stopped: (() -> Void)?
    static func configure(_ value: Plan) {
        lock.lock(); defer { lock.unlock() }
        plan = value; seen = nil; starts = 0
    }
    static var request: URLRequest? { lock.lock(); defer { lock.unlock() }; return seen }
    static var count: Int { lock.lock(); defer { lock.unlock() }; return starts }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock()
        Self.seen = request; Self.starts += 1
        let plan = Self.plan
        Self.lock.unlock()
        stopped = plan.onStop; plan.onStart?()
        if plan.hold { return }
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: plan.status, httpVersion: nil, headerFields: plan.headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)); return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !plan.body.isEmpty { client?.urlProtocol(self, didLoad: plan.body) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { stopped?() }
}

@MainActor final class NativeWorkspaceRequestTransportTests: XCTestCase {
    private let origin = try! BotServiceOrigin("https://workspace.example.invalid")
    private let token = "omb_sess_" + String(repeating: "x", count: 43)

    override func tearDown() { WorkspaceRequestProtocol.configure(.init()); super.tearDown() }

    private func transport() -> NativeWorkspaceRequestTransport {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WorkspaceRequestProtocol.self]
        configuration.httpAdditionalHeaders = ["Cookie": "fixture=ignored", "X-Injected": "ignored"]
        return NativeWorkspaceRequestTransport(configuration: configuration)
    }
    private func route(_ method: String = "GET", _ path: String = "/api/inbox") throws -> NativeWorkspaceApprovedRoute {
        try NativeWorkspaceRoutePolicy.approve(operation: "request", method: method, target: path,
            contentType: method == "GET" ? nil : "application/json", policy: NativeWorkspaceRoutePolicy.identifier)
    }
    private func invoke(_ method: String = "GET", path: String = "/api/inbox",
                        headers: [String: String] = [:], body: Data? = nil) async throws -> NativeWorkspaceRequestTransport.Response {
        try await transport().request(origin: origin, token: token, route: route(method, path), headers: headers, body: body)
    }
    private func expect(_ expected: NativeWorkspaceRequestError, method: String = "GET", path: String = "/api/inbox",
                        headers: [String: String] = [:], body: Data? = nil) async {
        do { _ = try await invoke(method, path: path, headers: headers, body: body); XCTFail("Expected failure") }
        catch { XCTAssertEqual(error as? NativeWorkspaceRequestError, expected) }
    }

    func testConditional304PreservesETagAndRepresentationLength() async throws {
        var plan = WorkspaceRequestProtocol.Plan()
        plan.status = 304; plan.body = Data()
        plan.headers = ["ETag": "\"v1\"", "Content-Length": "999999999999999999999", "Set-Cookie": "x=private"]
        WorkspaceRequestProtocol.configure(plan)
        let response = try await invoke(headers: ["If-None-Match": "\"v1\""])
        XCTAssertEqual(response.status, 304); XCTAssertEqual(response.body, Data())
        XCTAssertEqual(response.headers["etag"], "\"v1\"")
        XCTAssertEqual(response.headers["content-length"], "999999999999999999999")
        XCTAssertNil(response.headers["set-cookie"])
        let request = try XCTUnwrap(WorkspaceRequestProtocol.request)
        XCTAssertEqual(request.value(forHTTPHeaderField: "If-None-Match"), "\"v1\"")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + token)
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie")); XCTAssertNil(request.value(forHTTPHeaderField: "X-Injected"))
        XCTAssertFalse(request.httpShouldHandleCookies)
    }

    func testUnconditionalOrPost304AndOtherRedirectsAreRejected() async throws {
        var plan = WorkspaceRequestProtocol.Plan(); plan.status = 304; plan.body = Data(); plan.headers = [:]
        WorkspaceRequestProtocol.configure(plan)
        await expect(.invalidResponse)
        WorkspaceRequestProtocol.configure(plan)
        await expect(.invalidResponse, headers: ["If-None-Match": " \t"])
        WorkspaceRequestProtocol.configure(plan)
        await expect(.invalidResponse, method: "POST", path: "/api/bots/b/read",
                     headers: ["Content-Type": "application/json", "If-None-Match": "v1"], body: Data("{}".utf8))
        plan.status = 302; plan.headers = ["Location": "https://other.example.invalid/api/inbox"]
        WorkspaceRequestProtocol.configure(plan)
        await expect(.redirectRefused)
        XCTAssertEqual(WorkspaceRequestProtocol.count, 1)
    }

    func testBodylessStatusesRequireEmptyBodyWithoutMIME() async throws {
        for status in [204, 205, 304] {
            var plan = WorkspaceRequestProtocol.Plan(); plan.status = status; plan.headers = [:]; plan.body = Data()
            WorkspaceRequestProtocol.configure(plan)
            let headers = status == 304 ? ["If-None-Match": "v1"] : [:]
            let response = try await invoke(headers: headers)
            XCTAssertEqual(response.status, status); XCTAssertTrue(response.body.isEmpty)
            plan.body = Data([1]); WorkspaceRequestProtocol.configure(plan)
            await expect(.invalidResponse, headers: headers)
        }
    }

    func testJSON403RetainsStatusAndFilteredHeadersWithoutEndingTransport() async throws {
        var plan = WorkspaceRequestProtocol.Plan(); plan.status = 403
        plan.headers = ["Content-Type": "application/json", "ETag": "v2", "Set-Cookie": "ignored=x"]
        plan.body = Data("{\"error\":\"denied\"}".utf8)
        WorkspaceRequestProtocol.configure(plan)
        let client = transport()
        let approved = try route()
        let response = try await client.request(origin: origin, token: token, route: approved, headers: [:], body: nil)
        XCTAssertEqual(response.status, 403); XCTAssertEqual(response.body, plan.body)
        XCTAssertEqual(response.headers["etag"], "v2"); XCTAssertNil(response.headers["set-cookie"])
        WorkspaceRequestProtocol.configure(.init())
        let next = try await client.request(origin: origin, token: token, route: approved, headers: [:], body: nil)
        XCTAssertEqual(next.status, 200)
    }

    func test401PreservesStatusBeforeMIMEHeadersAndBodyValidation() async throws {
        for headers in [[:], ["Content-Type": "text/html"],
                        ["Content-Type": "application/json", "Content-Length": "999999999999999999999"],
                        ["Content-Type": "text/event-stream", "ETag": String(repeating: "x", count: 2049)]] {
            var plan = WorkspaceRequestProtocol.Plan()
            plan.status = 401; plan.headers = headers
            plan.body = Data([0xff, 0x00, 0x80])
            WorkspaceRequestProtocol.configure(plan)
            await expect(.sessionEnded(httpStatus: 401))
            XCTAssertEqual(WorkspaceRequestProtocol.count, 1)
        }
    }

    func testBodyAndHeaderLimitsAndSessionProjectionGuard() async throws {
        var plan = WorkspaceRequestProtocol.Plan()
        plan.headers["Content-Length"] = String(NativeWorkspaceRoutePolicy.responseBytes + 1)
        WorkspaceRequestProtocol.configure(plan)
        await expect(.tooLarge)
        plan.headers.removeValue(forKey: "Content-Length")
        plan.body = Data(repeating: 0x20, count: NativeWorkspaceRoutePolicy.responseBytes + 1)
        WorkspaceRequestProtocol.configure(plan)
        await expect(.tooLarge)
        plan.body = Data("{}".utf8); plan.headers["ETag"] = String(repeating: "x", count: 2049)
        WorkspaceRequestProtocol.configure(plan)
        do { _ = try await invoke(); XCTFail("Oversized header accepted") }
        catch { XCTAssertEqual(error as? NativeWorkspacePolicyError, .tooLarge) }
        WorkspaceRequestProtocol.configure(.init())
        await expect(.nativeProjectionRequired, path: "/api/auth/session")
        XCTAssertEqual(WorkspaceRequestProtocol.count, 0)
    }

    func testCancellationStopsAndJoinsTask() async throws {
        let started = expectation(description: "request started")
        let stopped = expectation(description: "request stopped")
        var plan = WorkspaceRequestProtocol.Plan(); plan.hold = true
        plan.onStart = { started.fulfill() }; plan.onStop = { stopped.fulfill() }
        WorkspaceRequestProtocol.configure(plan)
        let task = Task { () -> NativeWorkspaceRequestError? in
            do { _ = try await self.invoke(); return nil }
            catch { return error as? NativeWorkspaceRequestError }
        }
        await fulfillment(of: [started], timeout: 10)
        task.cancel()
        await fulfillment(of: [stopped], timeout: 10)
        let result = await task.value
        XCTAssertEqual(result, .cancelled)
    }
}
#endif

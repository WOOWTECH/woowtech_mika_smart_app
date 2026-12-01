#if canImport(Darwin)
import Foundation
import XCTest
@testable import AssistantPersistence

/// Synthetic URLSession transport; never forwards requests to a network.
private final class BoundedRESTProtocol: URLProtocol {
    struct Plan {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
        var additionalBody = Data()
        var holdBeforeHeaders = false
        var holdAfterBody = false
        var failure: URLError.Code?
        var onStart: (() -> Void)?
        var onBody: (() -> Void)?
        var onStop: (() -> Void)?
    }
    private static let lock = NSLock()
    private static var plan = Plan()
    private static var captured: URLRequest?
    private var stopped: (() -> Void)?

    static func configure(_ value: Plan) {
        lock.lock(); defer { lock.unlock() }
        plan = value; captured = nil
    }
    static var request: URLRequest? {
        lock.lock(); defer { lock.unlock() }
        return captured
    }
    private static func capture(_ request: URLRequest) -> Plan {
        lock.lock(); defer { lock.unlock() }
        captured = request
        return plan
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let plan = Self.capture(request)
        stopped = plan.onStop
        plan.onStart?()
        if plan.holdBeforeHeaders { return }
        if let failure = plan.failure { client?.urlProtocol(self, didFailWithError: URLError(failure)); return }
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: plan.status, httpVersion: nil, headerFields: plan.headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)); return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !plan.body.isEmpty { client?.urlProtocol(self, didLoad: plan.body) }
        if !plan.additionalBody.isEmpty { client?.urlProtocol(self, didLoad: plan.additionalBody) }
        plan.onBody?()
        if !plan.holdAfterBody { client?.urlProtocolDidFinishLoading(self) }
    }
    override func stopLoading() { stopped?() }
}

@MainActor final class BotNativeRESTBoundsTests: XCTestCase {
    private let origin = try! BotServiceOrigin("https://bot.example.invalid")
    private let token = "omb_sess_" + String(repeating: "x", count: 43)
    private let limit = 2_000_000

    override func tearDown() {
        BoundedRESTProtocol.configure(.init())
        super.tearDown()
    }
    private func transport() -> BotNativeHTTP {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BoundedRESTProtocol.self]
        return BotNativeHTTP(configuration: configuration)
    }

    func testExactLimitSucceedsAndRequestKeepsBearerWithoutCookie() async throws {
        var plan = BoundedRESTProtocol.Plan()
        plan.body = Data(repeating: 120, count: limit)
        plan.headers = ["Content-Length": String(limit)]
        BoundedRESTProtocol.configure(plan)
        let result = try await transport().request(origin: origin, path: "/api/test", token: token)
        XCTAssertEqual(result, plan.body)
        let request = try XCTUnwrap(BoundedRESTProtocol.request)
        XCTAssertEqual(request.url?.absoluteString, "https://bot.example.invalid/api/test")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + token)
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        XCTAssertFalse(request.httpShouldHandleCookies)
    }

    func testOversizedDeclaredLengthStopsWithoutWaitingForBodyCompletion() async {
        let stopped = expectation(description: "oversized declared response stopped")
        let finished = expectation(description: "oversized declared response rejected")
        var plan = BoundedRESTProtocol.Plan()
        plan.headers = ["Content-Length": String(limit + 1)]
        // No body at all: the transport must reject from headers alone.
        plan.holdAfterBody = true
        plan.onStop = { stopped.fulfill() }
        BoundedRESTProtocol.configure(plan)
        let http = transport()
        let task = Task { () -> BotNativeError? in
            defer { finished.fulfill() }
            do { _ = try await http.request(origin: self.origin, path: "/api/test"); return nil }
            catch { return error as? BotNativeError }
        }
        await fulfillment(of: [finished, stopped], timeout: 10)
        task.cancel()
        let result = await task.value
        XCTAssertEqual(result, .invalidResponse)
    }

    func testOversizedUnknownLengthStopsWithoutWaitingForEnd() async {
        for headers in [[:], ["Transfer-Encoding": "chunked"]] {
            let stopped = expectation(description: "oversized stream stopped")
            let finished = expectation(description: "oversized stream rejected")
            var plan = BoundedRESTProtocol.Plan()
            plan.headers = headers
            plan.body = Data(repeating: 120, count: limit / 2)
            plan.additionalBody = Data(repeating: 120, count: limit / 2 + 1)
            plan.holdAfterBody = true
            plan.onStop = { stopped.fulfill() }
            BoundedRESTProtocol.configure(plan)
            let http = transport()
            let task = Task { () -> BotNativeError? in
                defer { finished.fulfill() }
                do { _ = try await http.request(origin: self.origin, path: "/api/test"); return nil }
                catch { return error as? BotNativeError }
            }
            await fulfillment(of: [finished, stopped], timeout: 30)
            task.cancel()
            let result = await task.value
            XCTAssertEqual(result, .invalidResponse)
        }
    }

    func testErrorStatusesAndRedirectDelegateRemainUnchanged() async throws {
        let statuses: [(Int, BotNativeError)] = [(400, .rejected), (401, .rejected), (403, .rejected),
                                                (404, .rejected), (409, .rejected), (410, .rejected),
                                                (429, .rateLimited), (302, .unavailable), (500, .unavailable)]
        for (status, expected) in statuses {
            var plan = BoundedRESTProtocol.Plan(); plan.status = status
            BoundedRESTProtocol.configure(plan)
            do { _ = try await transport().request(origin: origin, path: "/api/test"); XCTFail("Error status accepted") }
            catch { XCTAssertEqual(error as? BotNativeError, expected) }
        }
        let delegate = BotNativeBoundedREST()
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let url = try XCTUnwrap(URL(string: "https://bot.example.invalid/api/test"))
        let redirect = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: nil))
        var accepted: URLRequest? = URLRequest(url: url)
        delegate.urlSession(session, task: session.dataTask(with: url), willPerformHTTPRedirection: redirect,
                            newRequest: URLRequest(url: url)) { accepted = $0 }
        XCTAssertNil(accepted)
        var tls = BoundedRESTProtocol.Plan(); tls.failure = .serverCertificateUntrusted
        BoundedRESTProtocol.configure(tls)
        do { _ = try await transport().request(origin: origin, path: "/api/test"); XCTFail("Untrusted certificate accepted") }
        catch { XCTAssertEqual(error as? BotNativeError, .tls) }
    }

    func testCancellationStopsPendingTransportAndKeepsExistingErrorMapping() async {
        let started = expectation(description: "request started")
        let stopped = expectation(description: "request stopped")
        let finished = expectation(description: "cancelled request finished")
        var plan = BoundedRESTProtocol.Plan()
        plan.holdBeforeHeaders = true
        plan.onStart = { started.fulfill() }; plan.onStop = { stopped.fulfill() }
        BoundedRESTProtocol.configure(plan)
        let http = transport()
        let task = Task { () -> BotNativeError? in
            defer { finished.fulfill() }
            do { _ = try await http.request(origin: self.origin, path: "/api/test"); return nil }
            catch { return error as? BotNativeError }
        }
        await fulfillment(of: [started], timeout: 10)
        task.cancel()
        await fulfillment(of: [finished, stopped], timeout: 10)
        let result = await task.value
        XCTAssertEqual(result, .unavailable)
    }

    func testCancellationStopsPartialResponseAndKeepsExistingErrorMapping() async {
        let delivered = expectation(description: "partial response delivered")
        let stopped = expectation(description: "partial response stopped")
        let finished = expectation(description: "cancelled partial response finished")
        var plan = BoundedRESTProtocol.Plan()
        plan.body = Data("{".utf8); plan.holdAfterBody = true
        plan.onBody = { delivered.fulfill() }; plan.onStop = { stopped.fulfill() }
        BoundedRESTProtocol.configure(plan)
        let http = transport()
        let task = Task { () -> BotNativeError? in
            defer { finished.fulfill() }
            do { _ = try await http.request(origin: self.origin, path: "/api/test"); return nil }
            catch { return error as? BotNativeError }
        }
        await fulfillment(of: [delivered], timeout: 10)
        task.cancel()
        await fulfillment(of: [finished, stopped], timeout: 10)
        let result = await task.value
        XCTAssertEqual(result, .unavailable)
    }
}
#endif

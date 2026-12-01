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
        var onHeaders: (() -> Void)?
        var onBody: (() -> Void)?
        var onStop: (() -> Void)?
    }
    private static let lock = NSLock()
    private static var plan = Plan()
    private static var captured: URLRequest?
    private static var checks = 0
    private var stopped: (() -> Void)?

    static func configure(_ value: Plan) {
        lock.lock(); defer { lock.unlock() }
        plan = value; captured = nil; checks = 0
    }
    static var request: URLRequest? {
        lock.lock(); defer { lock.unlock() }
        return captured
    }
    static var checkCount: Int {
        lock.lock(); defer { lock.unlock() }
        return checks
    }
    private static func capture(_ request: URLRequest) -> Plan {
        lock.lock(); defer { lock.unlock() }
        captured = request
        return plan
    }
    override class func canInit(with request: URLRequest) -> Bool {
        lock.lock(); defer { lock.unlock() }
        checks += 1
        return true
    }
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
        plan.onHeaders?()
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

    func testInsecureLANIsRejectedBeforeProtocolAndPairObserver() async throws {
        BoundedRESTProtocol.configure(.init())
        let http = transport()
        #if DEBUG
        var attempts: [BotPairExchangeAttempt] = []
        http.exchangeAttemptObserver = { attempts.append($0) }
        #endif
        let lan = try BotServiceOrigin("http://192.168.2.30:8767", allowHTTPLAN: true)
        for path in ["/api/auth/pair", "/api/pair", "/api/auth/session"] {
            do {
                _ = try await http.request(origin: lan, path: path, method: "POST", body: Data("{}".utf8), token: token)
                XCTFail("Insecure native request accepted")
            } catch { XCTAssertEqual(error as? BotNativeError, .invalidResponse) }
        }
        XCTAssertNil(BoundedRESTProtocol.request)
        XCTAssertEqual(BoundedRESTProtocol.checkCount, 0)
        #if DEBUG
        XCTAssertTrue(attempts.isEmpty)
        #endif
        _ = try await http.request(origin: origin, path: "/api/auth/pair", method: "POST")
        XCTAssertNotNil(BoundedRESTProtocol.request)
        #if DEBUG
        XCTAssertEqual(attempts, [.authPair])
        #endif
    }

    func testConfigurationIsCopiedAndInheritedCredentialsAndHeadersAreRemoved() async throws {
        BoundedRESTProtocol.configure(.init())
        let original = URLSessionConfiguration.ephemeral
        original.protocolClasses = [BoundedRESTProtocol.self]
        original.httpShouldSetCookies = true
        original.httpCookieStorage = HTTPCookieStorage.shared
        original.urlCredentialStorage = URLCredentialStorage.shared
        original.urlCache = URLCache.shared
        original.httpAdditionalHeaders = ["Cookie": "fake=original", "Authorization": "Basic fake", "X-Inherited": "fake"]
        let isolated = BotNativeHTTP.isolatedConfiguration(original)
        XCTAssertFalse(isolated === original)
        XCTAssertFalse(isolated.httpShouldSetCookies)
        XCTAssertNil(isolated.httpCookieStorage)
        XCTAssertNil(isolated.urlCredentialStorage)
        XCTAssertNil(isolated.urlCache)
        XCTAssertNil(isolated.httpAdditionalHeaders)
        XCTAssertEqual(isolated.requestCachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertTrue(isolated.protocolClasses?.contains(where: { $0 == BoundedRESTProtocol.self }) == true)

        let http = BotNativeHTTP(configuration: original)
        XCTAssertTrue(original.httpShouldSetCookies)
        XCTAssertNotNil(original.httpCookieStorage)
        XCTAssertNotNil(original.urlCredentialStorage)
        XCTAssertNotNil(original.urlCache)
        XCTAssertEqual(original.httpAdditionalHeaders?["X-Inherited"] as? String, "fake")
        original.httpAdditionalHeaders = ["X-Inherited": "changed"]
        _ = try await http.request(origin: origin, path: "/api/test", token: token)
        let request = try XCTUnwrap(BoundedRESTProtocol.request)
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(request.value(forHTTPHeaderField: "X-Inherited"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + token)

        BoundedRESTProtocol.configure(.init())
        _ = try await http.request(origin: origin, path: "/api/test")
        XCTAssertNil(try XCTUnwrap(BoundedRESTProtocol.request).value(forHTTPHeaderField: "Authorization"))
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
        let headersSent = expectation(description: "synthetic headers sent")
        let stopped = expectation(description: "oversized declared response stopped")
        let finished = expectation(description: "oversized declared response rejected")
        var plan = BoundedRESTProtocol.Plan()
        plan.headers = ["Content-Length": String(limit + 1), "Content-Type": "application/json",
                        "X-Content-Type-Options": "nosniff"]
        // No body at all: the transport must reject from headers alone.
        plan.holdAfterBody = true
        plan.onHeaders = { headersSent.fulfill() }
        plan.onStop = { stopped.fulfill() }
        BoundedRESTProtocol.configure(plan)
        let http = transport()
        let task = Task { () -> BotNativeError? in
            defer { finished.fulfill() }
            do { _ = try await http.request(origin: self.origin, path: "/api/test"); return nil }
            catch { return error as? BotNativeError }
        }
        await fulfillment(of: [headersSent, finished, stopped], timeout: 10)
        task.cancel()
        let result = await task.value
        XCTAssertEqual(result, .invalidResponse)
    }

    func testCancellationOfOversizedDeclaredResponseWithoutContentType() async {
        let headersSent = expectation(description: "synthetic headers without MIME sent")
        let bodySent = expectation(description: "synthetic partial body sent")
        let stopped = expectation(description: "response without MIME stopped")
        let finished = expectation(description: "cancelled response without MIME finished")
        var plan = BoundedRESTProtocol.Plan()
        plan.headers = ["Content-Length": String(limit + 1)]
        plan.body = Data([123])
        plan.holdAfterBody = true
        plan.onHeaders = { headersSent.fulfill() }
        plan.onBody = { bodySent.fulfill() }
        plan.onStop = { stopped.fulfill() }
        BoundedRESTProtocol.configure(plan)
        let http = transport()
        let task = Task { () -> BotNativeError? in
            defer { finished.fulfill() }
            do { _ = try await http.request(origin: self.origin, path: "/api/test"); return nil }
            catch { return error as? BotNativeError }
        }
        await fulfillment(of: [headersSent, bodySent], timeout: 10)
        task.cancel()
        await fulfillment(of: [finished, stopped], timeout: 10)
        let result = await task.value
        // Header delivery may race cancellation; both mean the request ended safely.
        XCTAssertTrue(result == .unavailable || result == .invalidResponse)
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

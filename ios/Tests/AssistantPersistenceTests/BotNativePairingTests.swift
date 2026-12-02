import Foundation
import XCTest
@testable import AssistantPersistence

private final class PairingProtocol: URLProtocol {
    static var requests: [URLRequest] = []
    static var bodies: [Data?] = []
    static var response = Data()
    static var status = 200
    static var failure: URLError?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests.append(request)
        var body = request.httpBody
        if body == nil, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var bytes = Data(), buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                bytes.append(contentsOf: buffer.prefix(count))
            }
            body = bytes
        }
        Self.bodies.append(body)
        if let failure = Self.failure {
            client?.urlProtocol(self, didFailWithError: failure)
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.response)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { }
}

final class BotNativePairingTests: XCTestCase {
    private let code = "23456789ABCD"
    private let token = "omb_sess_" + String(repeating: "x", count: 43)
    private let sessionID = "e0499a88-0ebb-4913-bd6a-ad8e76b28967"

    private func transport() -> BotNativeHTTP {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PairingProtocol.self]
        return BotNativeHTTP(configuration: config)
    }

    override func setUp() {
        super.setUp()
        PairingProtocol.requests = []; PairingProtocol.bodies = []; PairingProtocol.status = 200
        PairingProtocol.failure = nil
        PairingProtocol.response = try! JSONSerialization.data(withJSONObject: ["token": token, "session": ["id": sessionID]])
    }

    func testQRAndManualProduceSameInvitationWithoutNetwork() throws {
        let qr = try BotNativeInvitation.parse("https://bot.example.com/pair#code=23456789ABCD")
        let manual = try BotNativeInvitation.manual(origin: "https://BOT.example.com/", code: "2345 6789 abcd")
        XCTAssertEqual(qr, manual)
        XCTAssertTrue(PairingProtocol.requests.isEmpty)
        for invalid in ["http://bot.example.com/pair#code=23456789ABCD", "https://bot.example.com/pair?code=23456789ABCD",
                        "https://bot.example.com/pair#code=23456789ABCD&other=x", "https://bot.example.com/pair#code=INVALID00000",
                        "https://u@bot.example.com/pair#code=23456789ABCD"] {
            XCTAssertThrowsError(try BotNativeInvitation.parse(invalid))
        }
        XCTAssertTrue(PairingProtocol.requests.isEmpty)
    }

    func testConfirmedExchangeUsesPairEndpointAndNoCookies() async throws {
        let invitation = try BotNativeInvitation.manual(origin: "https://bot.example.com", code: code)
        let saved = try await BotNativePairing.redeem(invitation, label: "Test device", http: transport())
        XCTAssertEqual(saved.sessionID, sessionID)
        XCTAssertEqual(saved.token, token)
        XCTAssertEqual(PairingProtocol.requests.count, 1)
        let request = try XCTUnwrap(PairingProtocol.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "https://bot.example.com/api/auth/pair")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        let body = try XCTUnwrap(PairingProtocol.bodies.first ?? nil)
        XCTAssertEqual(try JSONSerialization.jsonObject(with: body) as? [String: String], ["code": code, "label": "Test device"])
    }

    func testLegacyCredentialUsesItsOwnEndpointAndUnknownFieldsAreRejected() async throws {
        let legacy = "omb_pair_" + String(repeating: "y", count: 43)
        let raw = "openmausbot://pair?address=https%3A%2F%2Fbot.example.com&token=\(legacy)"
        let invitation = try BotNativeInvitation.parse(raw)
        PairingProtocol.response = try JSONSerialization.data(withJSONObject: ["token": token, "device": ["id": sessionID]])
        _ = try await BotNativePairing.redeem(invitation, label: "Test device", http: transport())
        let request = try XCTUnwrap(PairingProtocol.requests.first)
        XCTAssertEqual(request.url?.path, "/api/pair")
        let bytes = try XCTUnwrap(PairingProtocol.bodies.first ?? nil)
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: bytes) as? [String: String])
        XCTAssertEqual(body["credential"], legacy)
        XCTAssertNil(body["code"])
        XCTAssertThrowsError(try BotNativeInvitation.parse(raw + "&e2e=unknown"))
    }

    func testRejectedCodeIsNotRetriedAndBearerIsExplicit() async throws {
        PairingProtocol.status = 410
        do {
            _ = try await BotNativePairing.redeem(BotNativeInvitation.manual(origin: "https://bot.example.com", code: code), label: "Device", http: transport())
            XCTFail("Expected rejection")
        } catch { XCTAssertEqual(error as? BotNativeError, .rejected) }
        XCTAssertEqual(PairingProtocol.requests.count, 1)
        PairingProtocol.requests = []; PairingProtocol.status = 200
        _ = try await transport().request(origin: BotServiceOrigin("https://bot.example.com"), path: "/api/auth/session", token: token)
        XCTAssertEqual(PairingProtocol.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer " + token)
        XCTAssertNil(PairingProtocol.requests.first?.value(forHTTPHeaderField: "Cookie"))
    }

    @MainActor func testMalformedSuccessConsumesAttemptWithoutRetry() async throws {
        let malformed = [Data(), Data("not-json".utf8), Data("[]".utf8),
            try JSONSerialization.data(withJSONObject: ["session": ["id": sessionID]]),
            try JSONSerialization.data(withJSONObject: ["token": "invalid", "session": ["id": sessionID]]),
            try JSONSerialization.data(withJSONObject: ["token": token]),
            try JSONSerialization.data(withJSONObject: ["token": token, "session": ["id": "invalid"]]),
            try JSONSerialization.data(withJSONObject: ["token": token, "device": ["id": sessionID]])]
        for response in malformed {
            PairingProtocol.requests = []; PairingProtocol.response = response
            let attempt = BotNativePairingAttempt(try BotNativeInvitation.manual(origin: "https://bot.example.com", code: code))
            for _ in 0..<2 {
                do { _ = try await attempt.redeem(label: "Synthetic device", http: transport()); XCTFail("Expected unknown outcome") }
                catch { XCTAssertEqual(error as? BotNativeError, .pairingOutcomeUnknown) }
            }
            XCTAssertEqual(PairingProtocol.requests.count, 1)
        }
    }

    @MainActor func testNonStringTokenSuccessConsumesAttemptWithoutRetry() async throws {
        let invitation = try BotNativeInvitation.manual(origin: "https://bot.example.com", code: code)
        try await assertNonStringTokensConsumeAttempt(invitation, identityField: "session", endpoint: "/api/auth/pair")
    }

    @MainActor func testLegacyNonStringTokenSuccessConsumesAttemptWithoutRetry() async throws {
        let legacy = "omb_pair_" + String(repeating: "y", count: 43)
        let invitation = try BotNativeInvitation.parse("openmausbot://pair?address=https%3A%2F%2Fbot.example.com&token=\(legacy)")
        try await assertNonStringTokensConsumeAttempt(invitation, identityField: "device", endpoint: "/api/pair")
    }

    @MainActor private func assertNonStringTokensConsumeAttempt(
        _ invitation: BotNativeInvitation, identityField: String, endpoint: String
    ) async throws {
        // Keep the identity valid so rejection is caused by the token's JSON type.
        // An object/array containing a valid-looking token must not be unwrapped.
        let values: [(name: String, value: Any)] = [
            ("integer", 42), ("fraction", 1.5), ("object", ["value": token]),
            ("true", true), ("false", false), ("null", NSNull()), ("array", [token])
        ]
        for fixture in values {
            PairingProtocol.requests = []; PairingProtocol.bodies = []
            PairingProtocol.response = try JSONSerialization.data(withJSONObject: [
                "token": fixture.value, identityField: ["id": sessionID]
            ])
            let attempt = BotNativePairingAttempt(invitation)
            for submission in 1...2 {
                do {
                    _ = try await attempt.redeem(label: "Synthetic device", http: transport())
                    XCTFail("Expected unknown outcome for \(fixture.name), submission \(submission)")
                } catch {
                    XCTAssertEqual(error as? BotNativeError, .pairingOutcomeUnknown, fixture.name)
                }
                // Even explicit reuse of the same attempt must not send a second POST.
                XCTAssertEqual(PairingProtocol.requests.count, 1, fixture.name)
            }
            let request = try XCTUnwrap(PairingProtocol.requests.first)
            XCTAssertEqual(request.url?.path, endpoint, fixture.name)
            XCTAssertEqual(request.httpMethod, "POST", fixture.name)
        }
    }

    @MainActor func testLostResponseAndServerFailureCannotResendAttempt() async throws {
        for failure in [URLError(.networkConnectionLost), URLError(.timedOut), URLError(.cancelled)] {
            PairingProtocol.requests = []; PairingProtocol.failure = failure
            let attempt = BotNativePairingAttempt(try BotNativeInvitation.manual(origin: "https://bot.example.com", code: code))
            for _ in 0..<2 {
                do { _ = try await attempt.redeem(label: "Synthetic device", http: transport()); XCTFail("Expected unknown outcome") }
                catch { XCTAssertEqual(error as? BotNativeError, .pairingOutcomeUnknown) }
            }
            XCTAssertEqual(PairingProtocol.requests.count, 1)
        }
        PairingProtocol.failure = nil
        for status in [500, 503] {
            PairingProtocol.requests = []; PairingProtocol.status = status
            let attempt = BotNativePairingAttempt(try BotNativeInvitation.manual(origin: "https://bot.example.com", code: code))
            for _ in 0..<2 {
                do { _ = try await attempt.redeem(label: "Synthetic device", http: transport()); XCTFail("Expected unknown outcome") }
                catch { XCTAssertEqual(error as? BotNativeError, .pairingOutcomeUnknown) }
            }
            XCTAssertEqual(PairingProtocol.requests.count, 1)
        }
    }

    @MainActor func testConcurrentConfirmationSpendsOnlyOneAttempt() async throws {
        let attempt = BotNativePairingAttempt(try BotNativeInvitation.manual(origin: "https://bot.example.com", code: code))
        let http = transport()
        let submissions = (0..<2).map { _ in
            Task { @MainActor () -> Result<BotNativeCredential, Error> in
                do { return .success(try await attempt.redeem(label: "Synthetic device", http: http)) }
                catch { return .failure(error) }
            }
        }
        var successes = 0, refusals = 0
        for submission in submissions {
            switch await submission.value {
            case .success(let credential): successes += 1; XCTAssertEqual(credential.sessionID, sessionID)
            case .failure(let error): refusals += 1; XCTAssertEqual(error as? BotNativeError, .pairingOutcomeUnknown)
            }
        }
        XCTAssertEqual(successes, 1); XCTAssertEqual(refusals, 1)
        XCTAssertEqual(PairingProtocol.requests.count, 1)
    }

    @MainActor func testCancelBeforeConfirmationHasZeroRequestsAndExplicitNewAttemptWorks() async throws {
        let invitation = try BotNativeInvitation.manual(origin: "https://bot.example.com", code: code)
        let cancelled = BotNativePairingAttempt(invitation)
        cancelled.cancel()
        do { _ = try await cancelled.redeem(label: "Synthetic device", http: transport()); XCTFail("Expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertTrue(PairingProtocol.requests.isEmpty)
        // A separate, explicitly confirmed invitation is a separate attempt.
        let fresh = BotNativePairingAttempt(invitation)
        _ = try await fresh.redeem(label: "Synthetic device", http: transport())
        XCTAssertEqual(PairingProtocol.requests.count, 1)
    }

    @MainActor func testCancelledTaskBeforeExchangeHasZeroRequests() async throws {
        let attempt = BotNativePairingAttempt(try BotNativeInvitation.manual(origin: "https://bot.example.com", code: code))
        let task = Task { @MainActor in try await attempt.redeem(label: "Synthetic device", http: transport()) }
        task.cancel()
        do { _ = try await task.value; XCTFail("Expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertTrue(PairingProtocol.requests.isEmpty)
    }

    @MainActor func testMalformedLegacySuccessAlsoConsumesAttempt() async throws {
        let legacy = "omb_pair_" + String(repeating: "y", count: 43)
        let invitation = try BotNativeInvitation.parse("openmausbot://pair?address=https%3A%2F%2Fbot.example.com&token=\(legacy)")
        // The auth-pair response has the wrong identity field for the legacy route.
        let attempt = BotNativePairingAttempt(invitation)
        for _ in 0..<2 {
            do { _ = try await attempt.redeem(label: "Synthetic device", http: transport()); XCTFail("Expected unknown outcome") }
            catch { XCTAssertEqual(error as? BotNativeError, .pairingOutcomeUnknown) }
        }
        XCTAssertEqual(PairingProtocol.requests.count, 1)
        XCTAssertEqual(PairingProtocol.requests.first?.url?.path, "/api/pair")
    }

    #if DEBUG
    @MainActor func testDiagnosticCountsOnlyTheTwoExchangeAttempts() async throws {
        let http = transport()
        var attempts: [BotPairExchangeAttempt] = []
        http.exchangeAttemptObserver = { attempts.append($0) }
        let origin = try BotServiceOrigin("https://bot.example.com")
        _ = try await http.request(origin: origin, path: "/api/auth/session", token: token)
        XCTAssertTrue(attempts.isEmpty)
        PairingProtocol.status = 410
        for path in ["/api/auth/pair", "/api/pair"] {
            do {
                _ = try await http.request(origin: origin, path: path, method: "POST", body: Data("{}".utf8))
                XCTFail("Expected rejected exchange")
            } catch { XCTAssertEqual(error as? BotNativeError, .rejected) }
        }
        XCTAssertEqual(attempts, [.authPair, .legacyPair])
        XCTAssertEqual(PairingProtocol.requests.count, 3)
    }
    #endif
}

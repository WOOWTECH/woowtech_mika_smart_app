import Foundation
import XCTest
@testable import AssistantPersistence

private final class PairingProtocol: URLProtocol {
    static var requests: [URLRequest] = []
    static var bodies: [Data?] = []
    static var response = Data()
    static var status = 200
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

import Foundation
import XCTest
@testable import AssistantPersistence

private final class VerificationProtocol: URLProtocol {
    static var requests: [URLRequest] = []
    static var responses: [(Int, Data)] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests.append(request)
        guard !Self.responses.isEmpty else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return
        }
        let (status, data) = Self.responses.removeFirst()
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class BotNativeVerificationTests: XCTestCase {
    private let origin = try! BotServiceOrigin("https://bot.example.com")
    private let credential = BotNativeCredential(token: "omb_sess_" + String(repeating: "x", count: 43),
                                                sessionID: "e0499a88-0ebb-4913-bd6a-ad8e76b28967")
    private var session: [String: Any] {
        ["kind": "session", "via": "bearer", "id": credential.sessionID,
         "scopes": ["client"], "environmentId": "test-environment"]
    }
    private func bytes(_ value: Any) throws -> Data { try JSONSerialization.data(withJSONObject: value) }
    private func http() -> BotNativeHTTP {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [VerificationProtocol.self]
        return BotNativeHTTP(configuration: configuration)
    }
    override func setUp() {
        super.setUp(); VerificationProtocol.requests = []; VerificationProtocol.responses = []
    }

    func testVerificationRequiresSessionAndBoundedAuthenticatedList() async throws {
        VerificationProtocol.responses = [(200, try bytes(session)), (200, try bytes(["bots": [["id": "bot-1", "threadId": "thread-1", "name": "Assistant"]]]))]
        let result = try await BotNativeVerification.connection(origin: origin, credential: credential, http: http())
        XCTAssertEqual(result.origin, origin)
        XCTAssertEqual(result.credential.environmentID, "test-environment")
        XCTAssertEqual(VerificationProtocol.requests.map { $0.url?.path }, ["/api/auth/session", "/api/bots"])
        XCTAssertEqual(VerificationProtocol.requests.last?.url?.query, "messages=1")
        for request in VerificationProtocol.requests {
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + credential.token)
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        }
    }

    func testEmptyBotListIsAValidNewWorkspace() async throws {
        VerificationProtocol.responses = [(200, try bytes(session)), (200, try bytes(["bots": []]))]
        _ = try await BotNativeVerification.connection(origin: origin, credential: credential, http: http())
        XCTAssertEqual(VerificationProtocol.requests.count, 2)
    }

    func testHTTP200WithWrongIdentityOrAuthorizationCannotEstablishConnection() async throws {
        let invalidFields: [(String, Any)] = [("kind", "owner"), ("via", "cookie"), ("id", UUID().uuidString),
                                             ("scopes", ["admin"]), ("environmentId", "bad environment")]
        for (key, value) in invalidFields {
            var invalid = session; invalid[key] = value
            VerificationProtocol.requests = []
            VerificationProtocol.responses = [(200, try bytes(invalid))]
            do {
                _ = try await BotNativeVerification.connection(origin: origin, credential: credential, http: http())
                XCTFail("Invalid identity must not establish a connection")
            } catch { XCTAssertEqual(error as? BotNativeError, .rejected) }
            XCTAssertEqual(VerificationProtocol.requests.count, 1)
        }
    }

    func testRevokedBearerAndMalformedBotListDoNotPassVerification() async throws {
        let responses: [(Int, Data)] = [
            (401, try bytes(["error": "unauthorized"])),
            (200, try bytes(["ok": true])),
            (200, try bytes(["bots": [["id": "bot-1", "name": "missing thread"]]])),
            (200, Data(repeating: 32, count: 2_000_001))
        ]
        for response in responses {
            VerificationProtocol.requests = []
            VerificationProtocol.responses = [(200, try bytes(session)), response]
            do {
                _ = try await BotNativeVerification.connection(origin: origin, credential: credential, http: http())
                XCTFail("Unusable bot API must not establish a connection")
            } catch { XCTAssertNotNil(error as? BotNativeError) }
            XCTAssertEqual(VerificationProtocol.requests.count, 2)
        }
    }

    func testEnvironmentCannotChangeDuringRevalidation() async throws {
        VerificationProtocol.responses = [(200, try bytes(session))]
        let bound = BotNativeCredential(token: credential.token, sessionID: credential.sessionID, environmentID: "other-environment")
        do {
            _ = try await BotNativeVerification.session(origin: origin, credential: bound, http: http())
            XCTFail("Environment mismatch must fail")
        } catch { XCTAssertEqual(error as? BotNativeError, .rejected) }
    }

    func testOfflineVerificationDoesNotRetry() async throws {
        do {
            _ = try await BotNativeVerification.connection(origin: origin, credential: credential, http: http())
            XCTFail("Offline transport must fail")
        } catch { XCTAssertEqual(error as? BotNativeError, .unavailable) }
        XCTAssertEqual(VerificationProtocol.requests.count, 1)
    }
}

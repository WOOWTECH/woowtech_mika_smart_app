import Foundation
import XCTest
@testable import AssistantPersistence

final class NativeWorkspaceProtocolTests: XCTestCase {
    private func hello(_ changes: [String: Any] = [:]) -> [String: Any] {
        var body: [String: Any] = ["v": 1, "id": "1", "op": "hello", "args": ["rendererProtocol": 1]]
        changes.forEach { body[$0.key] = $0.value }
        return body
    }

    private func error(_ body: Any) -> NativeWorkspaceError? {
        do { _ = try NativeWorkspaceEnvelope(body: body); return nil }
        catch { return error as? NativeWorkspaceError }
    }

    func testHelloRequiresExactEnvelopeAndProtocol() throws {
        let valid = try NativeWorkspaceEnvelope(body: hello())
        XCTAssertEqual(valid.operation, "hello")
        XCTAssertNil(valid.context)
        XCTAssertEqual(error(hello(["origin": "https://example.com"])), .invalidRequest)
        XCTAssertEqual(error(hello(["context": UUID().uuidString])), .invalidRequest)
        XCTAssertEqual(error(hello(["args": ["rendererProtocol": 1, "extra": true]])), .invalidRequest)
        XCTAssertEqual(error(hello(["args": ["rendererProtocol": true]])), .invalidRequest)
        XCTAssertEqual(error(hello(["v": true])), .invalidRequest)
        XCTAssertEqual(error(hello(["v": 2])), .unsupportedVersion)
        XCTAssertEqual(error(hello(["args": ["rendererProtocol": 2]])), .unsupportedVersion)
    }

    func testIDsAreOneTo64ASCIIBytesAndContextIsRequiredAfterHello() throws {
        for id in ["", String(repeating: "x", count: 65), "漢"] {
            XCTAssertEqual(error(hello(["id": id])), .invalidRequest)
        }
        XCTAssertNotNil(try? NativeWorkspaceEnvelope(body: hello(["id": String(repeating: "x", count: 64)])))
        let context = UUID()
        var body: [String: Any] = ["v": 1, "id": "request", "op": "future", "args": [:], "context": context.uuidString]
        XCTAssertEqual(try NativeWorkspaceEnvelope(body: body).context, context)
        body.removeValue(forKey: "context")
        XCTAssertEqual(error(body), .invalidRequest)
        body["context"] = "not-a-uuid"
        XCTAssertEqual(error(body), .invalidRequest)
        body["context"] = context.uuidString; body["origin"] = "https://forged.example"
        XCTAssertEqual(error(body), .invalidRequest)
    }

    func testOnlyFixedDraftErrorsAreExposed() {
        let values: [NativeWorkspaceError] = [.unsupportedVersion, .untrustedFrame, .staleContext, .sessionEnded,
            .environmentChanged, .forbiddenRoute, .invalidRequest, .busy, .tooLarge, .cancelled,
            .tlsFailure, .redirectRefused, .networkFailure, .unsupportedOperation, .unsupportedMediaType, .unsupportedRoutePolicy]
        XCTAssertEqual(Set(values.map(\.rawValue)), Set(["UNSUPPORTED_VERSION", "UNTRUSTED_FRAME", "STALE_CONTEXT",
            "SESSION_ENDED", "ENVIRONMENT_CHANGED", "FORBIDDEN_ROUTE", "INVALID_REQUEST", "BUSY", "TOO_LARGE",
            "CANCELLED", "TLS_FAILURE", "REDIRECT_REFUSED", "NETWORK_FAILURE", "UNSUPPORTED_OPERATION",
            "UNSUPPORTED_MEDIA_TYPE", "UNSUPPORTED_ROUTE_POLICY"]))
    }

    func testLocalLimitsAndUnadvertisedCapabilities() {
        let result = NativeWorkspaceHello(context: UUID())
        XCTAssertEqual(result.routePolicy, "woow.native-workspace.core.v1.1")
        XCTAssertTrue(result.capabilities.isEmpty)
        let limits = result.limits
        XCTAssertEqual([limits.requestBytes, limits.responseBytes, limits.chunkBytes, limits.fileBytes, limits.absoluteBytes],
                       [1_048_576, 2_097_152, 65_536, 67_108_864, 104_857_600])
        XCTAssertEqual([limits.transfers, limits.requests, limits.events, limits.queuedSSEBytes, limits.sseFrameBytes],
                       [2, 8, 1, 262_144, 1_048_576])
        XCTAssertEqual([limits.timeoutMilliseconds, limits.idleMilliseconds, limits.requestHeaderBytes,
                        limits.responseHeaderBytes, limits.headerValueBytes], [30_000, 60_000, 4_096, 8_192, 2_048])
    }
}

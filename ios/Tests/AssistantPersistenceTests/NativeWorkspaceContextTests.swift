import Foundation
import XCTest
@testable import AssistantPersistence

@MainActor final class NativeWorkspaceContextTests: XCTestCase {
    private let web = UUID(), service = UUID(), profile = UUID()
    private let origin = try! BotServiceOrigin("https://example.com")

    private func snapshot(web: UUID? = nil, main: Bool = true, origin: BotServiceOrigin? = nil,
                          generation: UInt64 = 1, service: UUID? = nil, profile: UUID? = nil,
                          enabled: Bool = true) -> NativeWorkspaceSnapshot {
        NativeWorkspaceSnapshot(webViewID: web ?? self.web, isMainFrame: main, origin: origin ?? self.origin,
                                generation: generation, selectedServiceID: service ?? self.service,
                                selectedProfileID: profile ?? self.profile, selectedEnabled: enabled)
    }

    private func model() throws -> NativeWorkspaceContext {
        try NativeWorkspaceContext(webViewID: web, origin: origin, generation: 1, serviceID: service, profileID: profile,
                                   independentlyVerifiedProfile: NativeWorkspaceProtocolProfile.core)
    }

    private func hello() throws -> NativeWorkspaceEnvelope {
        try NativeWorkspaceEnvelope(body: ["v": 1, "id": "hello", "op": "hello", "args": ["rendererProtocol": 1,
            "routePolicy": NativeWorkspaceProtocolProfile.core]])
    }

    private func request(_ id: String, _ context: UUID) throws -> NativeWorkspaceEnvelope {
        try NativeWorkspaceEnvelope(body: ["v": 1, "id": id, "op": "future", "context": context.uuidString, "args": [:]])
    }

    private func accepted<T>(_ decision: NativeWorkspaceDecision<T>, file: StaticString = #filePath, line: UInt = #line) throws -> T {
        switch decision {
        case .accepted(let value): return value
        case .rejected(let error, _): XCTFail("Unexpected error: \(error)", file: file, line: line); throw error
        }
    }

    private func rejected<T>(_ decision: NativeWorkspaceDecision<T>, _ expected: NativeWorkspaceError,
                             file: StaticString = #filePath, line: UInt = #line) -> [NativeWorkspaceTicket] {
        switch decision {
        case .accepted: XCTFail("Expected rejection", file: file, line: line); return []
        case .rejected(let error, let tickets): XCTAssertEqual(error, expected, file: file, line: line); return tickets
        }
    }

    func testOnlyTrustedSelectedMainFrameCanCreateContext() throws {
        let model = try model()
        rejected(model.checkSource(snapshot(main: false)), .untrustedFrame)
        _ = try accepted(model.checkSource(snapshot()))
        rejected(model.hello(try hello(), snapshot: snapshot(main: false)), .untrustedFrame)
        rejected(model.hello(try hello(), snapshot: snapshot(web: UUID())), .untrustedFrame)
        rejected(model.hello(try hello(), snapshot: snapshot(origin: try BotServiceOrigin("https://other.example"))), .untrustedFrame)
        let opaque = NativeWorkspaceSnapshot(webViewID: web, isMainFrame: true, origin: nil, generation: 1,
                                             selectedServiceID: service, selectedProfileID: profile, selectedEnabled: true)
        rejected(model.hello(try hello(), snapshot: opaque), .untrustedFrame)
        let context = try accepted(model.hello(try hello(), snapshot: snapshot())).context
        rejected(model.hello(try hello(), snapshot: snapshot()), .invalidRequest)
        XCTAssertNotEqual(context, UUID(uuidString: "00000000-0000-0000-0000-000000000000"))
    }

    func testInvalidSelectionAndGenerationEndContext() throws {
        for changed in [snapshot(generation: 2), snapshot(service: UUID()), snapshot(profile: UUID()), snapshot(enabled: false)] {
            let model = try model()
            let context = try accepted(model.hello(try hello(), snapshot: snapshot())).context
            let ticket = try accepted(model.admit(try request("one", context), snapshot: snapshot()))
            let expected: NativeWorkspaceError = changed.generation == 2 ? .staleContext : .sessionEnded
            XCTAssertEqual(rejected(model.complete(ticket, snapshot: changed), expected), [ticket])
            rejected(model.complete(ticket, snapshot: snapshot()), .sessionEnded)
            XCTAssertTrue(model.invalidate().isEmpty)
        }
    }

    func testSourceGuardInvalidatesPendingBeforeBodyIsRead() throws {
        let model = try model()
        let context = try accepted(model.hello(try hello(), snapshot: snapshot())).context
        let ticket = try accepted(model.admit(try request("one", context), snapshot: snapshot()))
        XCTAssertEqual(rejected(model.checkSource(snapshot(generation: 2)), .staleContext), [ticket])
        rejected(model.complete(ticket, snapshot: snapshot()), .sessionEnded)
    }

    func testInflightLimitDuplicateIDAndCompletionExactlyOnce() throws {
        let model = try model()
        let context = try accepted(model.hello(try hello(), snapshot: snapshot())).context
        var tickets: [NativeWorkspaceTicket] = []
        for index in 0..<8 {
            tickets.append(try accepted(model.admit(try request("\(index)", context), snapshot: snapshot())))
        }
        rejected(model.admit(try request("0", context), snapshot: snapshot()), .invalidRequest)
        rejected(model.admit(try request("ninth", context), snapshot: snapshot()), .busy)
        _ = try accepted(model.complete(tickets[0], snapshot: snapshot()))
        rejected(model.complete(tickets[0], snapshot: snapshot()), .staleContext)
        let replacement = try accepted(model.admit(try request("0", context), snapshot: snapshot()))
        rejected(model.complete(tickets[0], snapshot: snapshot()), .staleContext)
        _ = try accepted(model.complete(replacement, snapshot: snapshot()))
        XCTAssertEqual(Set(model.invalidate()), Set(tickets.dropFirst()))
        rejected(model.complete(tickets[1], snapshot: snapshot()), .sessionEnded)
    }

    func testUntrustedFrameDoesNotInvalidateLegitimateInflightWork() throws {
        let model = try model()
        let context = try accepted(model.hello(try hello(), snapshot: snapshot())).context
        let ticket = try accepted(model.admit(try request("one", context), snapshot: snapshot()))
        rejected(model.complete(ticket, snapshot: snapshot(main: false)), .untrustedFrame)
        _ = try accepted(model.complete(ticket, snapshot: snapshot()))
    }

    func testExplicitInvalidationRequiresNewContextAndOldContextCannotAdmit() throws {
        let first = try model()
        rejected(first.admit(try request("one", UUID()), snapshot: snapshot()), .staleContext)
        let old = try accepted(first.hello(try hello(), snapshot: snapshot())).context
        let ticket = try accepted(first.admit(try request("one", old), snapshot: snapshot()))
        XCTAssertEqual(first.invalidate(), [ticket])
        rejected(first.complete(ticket, snapshot: snapshot()), .sessionEnded)
        let next = try NativeWorkspaceContext(webViewID: web, origin: origin, generation: 2, serviceID: service, profileID: profile,
                                              independentlyVerifiedProfile: NativeWorkspaceProtocolProfile.core)
        let fresh = try accepted(next.hello(try hello(), snapshot: snapshot(generation: 2))).context
        XCTAssertNotEqual(old, fresh)
        rejected(next.admit(try request("one", old), snapshot: snapshot(generation: 2)), .staleContext)
    }

    func testHTTPOriginCannotCreatePolicy() throws {
        let insecure = try BotServiceOrigin("http://192.168.2.10", allowHTTPLAN: true)
        XCTAssertThrowsError(try NativeWorkspaceContext(webViewID: web, origin: insecure, generation: 1,
                                                         serviceID: service, profileID: profile,
                                                         independentlyVerifiedProfile: NativeWorkspaceProtocolProfile.core))
    }

    func testNativeProfileMustBeIndependentlySelectedBeforeHello() throws {
        for invalid in ["", "wrong"] {
            XCTAssertThrowsError(try NativeWorkspaceContext(webViewID: web, origin: origin, generation: 1, serviceID: service,
                                                             profileID: profile, independentlyVerifiedProfile: invalid)) {
                XCTAssertEqual($0 as? NativeWorkspaceError, .unsupportedRoutePolicy)
            }
        }
        let context = try model()
        let result = try accepted(context.hello(try hello(), snapshot: snapshot()))
        XCTAssertEqual(result.routePolicy, NativeWorkspaceProtocolProfile.core)
        XCTAssertTrue(result.operations.isEmpty)
    }
}

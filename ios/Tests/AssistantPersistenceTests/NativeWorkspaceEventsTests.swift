import Foundation
import XCTest
@testable import AssistantPersistence

#if canImport(Darwin)
final class NativeWorkspaceEventsTests: XCTestCase {
    private let token = "omb_sess_" + String(repeating: "x", count: 43)

    func testFixedRouteCursorAndIsolatedConfiguration() async throws {
        let fixture = try EventsFixture()
        let configuration = fixture.configuration
        configuration.httpAdditionalHeaders = ["Cookie": "synthetic=discard", "Authorization": "discard"]
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        let events = NativeWorkspaceEvents(configuration: configuration)
        defer { events.close() }
        // Mutation after init must not leak into the copied configuration either.
        configuration.httpAdditionalHeaders = ["X-After-Init": "discard"]
        let cursor = String(repeating: "c", count: 128)
        try await events.open(origin: fixture.origin, token: token, lastEventID: cursor)
        let request = try XCTUnwrap(fixture.requests.first)
        XCTAssertEqual(request.url?.absoluteString, fixture.origin.value + "/api/events?screens=off&frames=thread")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Last-Event-ID"), cursor)
        // Do not print even synthetic Authorization values in failure diagnostics.
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + token)
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(request.value(forHTTPHeaderField: "X-After-Init"))
        XCTAssertFalse(request.httpShouldHandleCookies)
        XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertNil(request.httpBody)
        XCTAssertEqual(fixture.requests.count, 1)
        XCTAssertTrue(events.snapshot.suspended)
        XCTAssertFalse(events.snapshot.pendingRead)
    }

    func testInvalidInputsNeverStartTransportAndEmptyCursorIsOmitted() async throws {
        let fixture = try EventsFixture()
        let events = NativeWorkspaceEvents(configuration: fixture.configuration)
        defer { events.close() }
        for cursor in [String(repeating: "c", count: 129), String(repeating: "中", count: 43),
                       "bad\rheader", "bad\nheader", "bad\u{0}header", "bad\u{7f}header", "bad\u{2028}header"] {
            await assertError(.invalidArgument) {
                try await events.open(origin: fixture.origin, token: self.token, lastEventID: cursor)
            }
        }
        await assertError(.invalidArgument) {
            try await events.open(origin: fixture.origin, token: "invalid", lastEventID: nil)
        }
        await assertError(.notOpen) { try await events.read(waitMilliseconds: 0) }
        for (maximum, wait) in [(0, 0), (-1, 0), (65_537, 0), (1, -1), (1, 15_001)] {
            await assertError(.invalidArgument) { try await events.read(maxBytes: maximum, waitMilliseconds: wait) }
        }
        XCTAssertTrue(fixture.requests.isEmpty)
        try await events.open(origin: fixture.origin, token: token, lastEventID: "")
        XCTAssertNil(fixture.requests.first?.value(forHTTPHeaderField: "Last-Event-ID"))
    }

    func testOptionalWindowPathIsPreservedWithHeaderOnlyCursor() async throws {
        let fixture = try EventsFixture()
        let events = NativeWorkspaceEvents(configuration: fixture.configuration)
        defer { events.close() }
        let path = "/api/events?screens=off&frames=thread&window=1"
        try await events.open(origin: fixture.origin, token: token, lastEventID: "fixture:7", path: path)
        let request = try XCTUnwrap(fixture.requests.first)
        XCTAssertEqual(request.url?.absoluteString, fixture.origin.value + path)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Last-Event-ID"), "fixture:7")
        XCTAssertEqual(fixture.requests.count, 1)
        XCTAssertTrue(events.snapshot.suspended)
    }

    func testUnapprovedEventPathsNeverStartTransport() async throws {
        let fixture = try EventsFixture()
        let events = NativeWorkspaceEvents(configuration: fixture.configuration)
        defer { events.close() }
        let base = "/api/events?screens=off&frames=thread"
        for path in ["/api/events", base + "&since=fixture:7", base + "&window=0", base + "&window=2",
                     base + "&window=1&since=fixture:7", base + "&window=1&window=1", base + "&extra=1",
                     base + "&%77indow=1", base + "#fragment", base + "&window=1#fragment",
                     "/api/events?frames=thread&screens=off", "/api/events?screens=on&frames=thread",
                     "/api/events?screens=off&frames=all", "https://elsewhere.invalid" + base] {
            await assertError(.invalidArgument, context: path) {
                try await events.open(origin: fixture.origin, token: self.token, lastEventID: nil, path: path)
            }
        }
        XCTAssertTrue(fixture.requests.isEmpty)
    }

    func testRejectsOptedInHTTPLANBeforeCreatingRequest() async throws {
        let fixture = try EventsFixture(httpLAN: true)
        XCTAssertTrue(fixture.origin.insecureLAN)
        let events = NativeWorkspaceEvents(configuration: fixture.configuration)
        defer { events.close() }
        await assertError(.invalidArgument) {
            try await events.open(origin: fixture.origin, token: self.token, lastEventID: nil)
        }
        XCTAssertTrue(fixture.requests.isEmpty)
    }

    func testRawChineseFramesAndIncompleteEOFRemainByteExact() async throws {
        let fixture = try EventsFixture()
        let events = NativeWorkspaceEvents(configuration: fixture.configuration)
        defer { events.close() }
        try await events.open(origin: fixture.origin, token: token, lastEventID: nil)
        let wire = Data(": heartbeat\r\nid: 7\r\ndata: 中文🙂\r\n\r\ndata: next\n\nid: 8\ndata: 未完成".utf8)
        let first = Task { try await events.read(maxBytes: 1, waitMilliseconds: 5_000) }
        try await waitFor { events.snapshot.pendingRead }
        // Deliberately split both UTF-8 scalars and SSE delimiters at the producer.
        for byte in wire { fixture.send(Data([byte])) }
        fixture.finish()
        var chunks = [try await first.value]
        for _ in 0...wire.count {
            if chunks.last?.eof == true { break }
            chunks.append(try await events.read(maxBytes: 1, waitMilliseconds: 1_000))
        }
        XCTAssertEqual(chunks.reduce(into: Data()) { $0.append($1.data) }, wire)
        XCTAssertTrue(chunks.allSatisfy { $0.data.count <= 1 && !$0.timedOut })
        XCTAssertEqual(chunks.map(\.sequence), Array(0..<chunks.count))
        XCTAssertEqual(chunks.last?.eof, true)
        let afterEOF = try await events.read(waitMilliseconds: 0)
        XCTAssertEqual(afterEOF.sequence, chunks.count)
        XCTAssertTrue(afterEOF.eof)
        XCTAssertTrue(afterEOF.data.isEmpty)
        XCTAssertFalse(afterEOF.timedOut)
    }

    func testTimeoutAndZeroPollSuspendWithoutClosing() async throws {
        let fixture = try EventsFixture()
        let events = NativeWorkspaceEvents(configuration: fixture.configuration)
        defer { events.close() }
        try await events.open(origin: fixture.origin, token: token, lastEventID: nil)
        let poll = try await events.read(waitMilliseconds: 0)
        XCTAssertEqual(poll.sequence, 0)
        XCTAssertTrue(poll.timedOut && poll.data.isEmpty && !poll.eof)
        XCTAssertTrue(events.snapshot.suspended)
        let pending = Task { try await events.read(waitMilliseconds: 150) }
        try await waitFor { events.snapshot.pendingRead }
        XCTAssertFalse(events.snapshot.suspended)
        let timeout = try await pending.value
        XCTAssertEqual(timeout.sequence, 1)
        XCTAssertTrue(timeout.timedOut && timeout.data.isEmpty && !timeout.eof)
        XCTAssertTrue(events.snapshot.suspended)
        XCTAssertFalse(events.snapshot.pendingRead)
        let next = Task { try await events.read(waitMilliseconds: 5_000) }
        try await waitFor { events.snapshot.pendingRead }
        fixture.send(Data([0xff, 0x00, 0x80])) // Invalid UTF-8 is still opaque, valid raw transport data.
        let chunk = try await next.value
        XCTAssertEqual(chunk.sequence, 2)
        XCTAssertEqual(chunk.data, Data([0xff, 0x00, 0x80]))
        XCTAssertFalse(chunk.timedOut || chunk.eof)
        XCTAssertTrue(events.snapshot.suspended)
    }

    func testOnePendingReadAndOneOpenPerInstance() async throws {
        let fixture = try EventsFixture()
        let events = NativeWorkspaceEvents(configuration: fixture.configuration)
        defer { events.close() }
        try await events.open(origin: fixture.origin, token: token, lastEventID: nil)
        let pending = Task { try await events.read(waitMilliseconds: 15_000) }
        try await waitFor { events.snapshot.pendingRead }
        await assertError(.busy) { try await events.read(waitMilliseconds: 0) }
        await assertError(.busy) {
            try await events.open(origin: fixture.origin, token: self.token, lastEventID: nil)
        }
        fixture.send(Data("data: one\n\n".utf8))
        let chunk = try await pending.value
        XCTAssertEqual(chunk.sequence, 0) // Refused concurrent operations do not consume sequence.
        XCTAssertEqual(chunk.data, Data("data: one\n\n".utf8))
        XCTAssertEqual(fixture.requests.count, 1)
    }

    func testMaximumBufferedCallbackDrainsIn64KiBChunks() async throws {
        let fixture = try EventsFixture()
        let events = NativeWorkspaceEvents(configuration: fixture.configuration)
        defer { events.close() }
        try await events.open(origin: fixture.origin, token: token, lastEventID: nil)
        let wire = Data(repeating: 0xa5, count: 256 * 1024)
        let first = Task { try await events.read(waitMilliseconds: 5_000) }
        try await waitFor { events.snapshot.pendingRead }
        fixture.send(wire)
        var chunks = [try await first.value]
        var received = chunks[0].data
        while received.count < wire.count, chunks.count < 512 {
            XCTAssertLessThanOrEqual(events.snapshot.bufferedBytes, 256 * 1024)
            let chunk = try await events.read(waitMilliseconds: 1_000)
            chunks.append(chunk)
            received.append(chunk.data)
            if chunk.timedOut { break }
        }
        XCTAssertEqual(received, wire)
        XCTAssertTrue(chunks.allSatisfy { !$0.timedOut && $0.data.count <= 65_536 })
        XCTAssertEqual(chunks.map(\.sequence), Array(0..<chunks.count))
        XCTAssertEqual(events.snapshot.bufferedBytes, 0)
        XCTAssertTrue(events.snapshot.suspended)
    }

    func testOversizedCallbackFailsClosedWithoutRetainingBuffer() async throws {
        let fixture = try EventsFixture()
        let events = NativeWorkspaceEvents(configuration: fixture.configuration)
        defer { events.close() }
        try await events.open(origin: fixture.origin, token: token, lastEventID: nil)
        let pending = Task { try await events.read(waitMilliseconds: 5_000) }
        try await waitFor { events.snapshot.pendingRead }
        fixture.send(Data(repeating: 0x61, count: 256 * 1024 + 1))
        await assertError(.overflow) { try await pending.value }
        XCTAssertEqual(events.snapshot.bufferedBytes, 0)
        XCTAssertFalse(events.snapshot.pendingRead)
        await assertError(.overflow) { try await events.read(waitMilliseconds: 0) }
        try await waitFor { fixture.stopCount > 0 }
    }

    func testCloseResolvesPendingOpenAndRejectsReopen() async throws {
        let fixture = try EventsFixture(automaticallyRespond: false)
        let events = NativeWorkspaceEvents(configuration: fixture.configuration)
        defer { events.close() }
        let finished = expectation(description: "pending open closed")
        let opening = Task {
            await self.assertError(.closed) {
                try await events.open(origin: fixture.origin, token: self.token, lastEventID: nil)
            }
            finished.fulfill()
        }
        defer { opening.cancel() }
        try await waitFor { fixture.requests.count == 1 }
        events.close()
        events.close()
        await fulfillment(of: [finished], timeout: 2)
        try await waitFor { fixture.stopCount > 0 }
        await assertError(.closed) {
            try await events.open(origin: fixture.origin, token: self.token, lastEventID: nil)
        }
    }

    func testCloseResolvesPendingReadWithoutWaitingForServer() async throws {
        let fixture = try EventsFixture()
        let events = NativeWorkspaceEvents(configuration: fixture.configuration)
        defer { events.close() }
        try await events.open(origin: fixture.origin, token: token, lastEventID: nil)
        let finished = expectation(description: "pending read closed")
        let reading = Task {
            await self.assertError(.closed) { try await events.read(waitMilliseconds: 15_000) }
            finished.fulfill()
        }
        defer { reading.cancel() }
        try await waitFor { events.snapshot.pendingRead }
        events.close()
        await fulfillment(of: [finished], timeout: 2)
        XCTAssertEqual(events.snapshot.bufferedBytes, 0)
        XCTAssertFalse(events.snapshot.pendingRead)
        try await waitFor { fixture.stopCount > 0 }
        await assertError(.closed) { try await events.read(waitMilliseconds: 0) }
    }

    func testCancellationTerminatesPendingOpenAndPendingRead() async throws {
        for cancelDuringOpen in [true, false] {
            let fixture = try EventsFixture(automaticallyRespond: !cancelDuringOpen)
            let events = NativeWorkspaceEvents(configuration: fixture.configuration)
            defer { events.close() }
            if !cancelDuringOpen { try await events.open(origin: fixture.origin, token: token, lastEventID: nil) }
            let finished = expectation(description: "cancelled operation resolved")
            let operation = Task {
                await self.assertError(.cancelled) {
                    if cancelDuringOpen {
                        try await events.open(origin: fixture.origin, token: self.token, lastEventID: nil)
                    } else {
                        _ = try await events.read(waitMilliseconds: 15_000)
                    }
                }
                finished.fulfill()
            }
            try await waitFor { cancelDuringOpen ? fixture.requests.count == 1 : events.snapshot.pendingRead }
            operation.cancel()
            await fulfillment(of: [finished], timeout: 2)
            try await waitFor { fixture.stopCount > 0 }
            await assertError(.cancelled) { try await events.read(waitMilliseconds: 0) }
        }
    }

    func testCloseBeforeOpenNeverStartsTransport() async throws {
        let fixture = try EventsFixture()
        let events = NativeWorkspaceEvents(configuration: fixture.configuration)
        events.close()
        await assertError(.closed) {
            try await events.open(origin: fixture.origin, token: self.token, lastEventID: nil)
        }
        XCTAssertTrue(fixture.requests.isEmpty)
    }

    func testCancellationAfterTransportCompletionRetiresUndeliveredOpenAndRead() async throws {
        for target in [NativeWorkspaceEvents.Delivery.open, .read] {
            let fixture = try EventsFixture()
            let entered = expectation(description: "transport result awaiting delivery")
            let gate = EventsDeliveryGate(entered: entered)
            let events = NativeWorkspaceEvents(configuration: fixture.configuration) { kind in
                if kind == target { await gate.pause() }
            }
            defer { events.close() }
            if target == .read { try await events.open(origin: fixture.origin, token: token, lastEventID: nil) }
            let operation = Task {
                if target == .open {
                    try await events.open(origin: fixture.origin, token: self.token, lastEventID: nil)
                } else {
                    _ = try await events.read(maxBytes: 1, waitMilliseconds: 5_000)
                }
            }
            defer { operation.cancel() }
            if target == .read {
                try await waitFor { events.snapshot.pendingRead }
                fixture.send(Data([1, 2]))
            }
            await fulfillment(of: [entered], timeout: 5)
            XCTAssertTrue(events.snapshot.pendingDelivery)
            if target == .read { XCTAssertEqual(events.snapshot.bufferedBytes, 1) }
            operation.cancel()
            XCTAssertFalse(events.snapshot.hasTransport)
            XCTAssertFalse(events.snapshot.pendingDelivery)
            XCTAssertEqual(events.snapshot.bufferedBytes, 0)
            await gate.release()
            await assertError(.cancelled) { try await operation.value }
            await assertError(.cancelled) { try await events.read(waitMilliseconds: 0) }
            try await waitFor { fixture.stopCount > 0 }
        }
    }

    @MainActor func testUndeliveredReadReservesStreamAndDocumentCloseRejectsLateBytes() async throws {
        let fixture = try EventsFixture()
        let web = UUID(), service = UUID(), profile = UUID()
        func snapshot(_ generation: UInt64) -> NativeWorkspaceSnapshot {
            NativeWorkspaceSnapshot(webViewID: web, isMainFrame: true, origin: fixture.origin, generation: generation,
                                    selectedServiceID: service, selectedProfileID: profile, selectedEnabled: true)
        }
        let context = try NativeWorkspaceContext(webViewID: web, origin: fixture.origin, generation: 1,
            serviceID: service, profileID: profile, independentlyVerifiedProfile: NativeWorkspaceProtocolProfile.core)
        let hello = try NativeWorkspaceEnvelope(body: ["v": 1, "id": "hello", "op": "hello",
            "args": ["rendererProtocol": 1, "routePolicy": NativeWorkspaceProtocolProfile.core]])
        guard case .accepted(let opened) = context.hello(hello, snapshot: snapshot(1)) else {
            return XCTFail("trusted context failed to open")
        }
        let envelope = try NativeWorkspaceEnvelope(body: ["v": 1, "id": "read", "op": "events.read",
            "context": opened.context.uuidString, "args": [:]])
        guard case .accepted(let ticket) = context.admit(envelope, snapshot: snapshot(1)) else {
            return XCTFail("read ticket was not admitted")
        }
        let entered = expectation(description: "read consumed bytes before document switch")
        let gate = EventsDeliveryGate(entered: entered)
        let events = NativeWorkspaceEvents(configuration: fixture.configuration) { kind in
            if kind == .read { await gate.pause() }
        }
        defer { events.close() }
        try await events.open(origin: fixture.origin, token: token, lastEventID: nil)
        let reading = Task { try await events.read(waitMilliseconds: 5_000) }
        defer { reading.cancel() }
        try await waitFor { events.snapshot.pendingRead }
        fixture.send(Data([42]))
        await fulfillment(of: [entered], timeout: 5)
        await assertError(.busy) { try await events.read(waitMilliseconds: 0) }
        // Exercise the real generation gate. The product caller must perform this
        // ordering; this persistence test does not enable the App's HTTP path.
        switch context.checkSource(snapshot(2)) {
        case .rejected(let error, let invalidated):
            XCTAssertEqual(error, .staleContext)
            XCTAssertEqual(invalidated, [ticket])
        case .accepted: XCTFail("document change must retire its ticket")
        }
        events.close()
        await gate.release()
        await assertError(.closed) { try await reading.value }
        XCTAssertFalse(events.snapshot.pendingDelivery)
        XCTAssertFalse(events.snapshot.hasTransport)
        try await waitFor { fixture.stopCount > 0 }
        XCTAssertTrue(context.invalidate().isEmpty)
    }

    func testEOFReleasesTransportWithoutExplicitClose() async throws {
        let fixture = try EventsFixture()
        let events = NativeWorkspaceEvents(configuration: fixture.configuration)
        defer { events.close() }
        try await events.open(origin: fixture.origin, token: token, lastEventID: nil)
        let reading = Task { try await events.read(maxBytes: 1, waitMilliseconds: 5_000) }
        defer { reading.cancel() }
        try await waitFor { events.snapshot.pendingRead }
        fixture.send(Data([1, 2, 3]))
        fixture.finish()
        let first = try await reading.value
        // Drain while URLSession processes EOF; no close() is needed to release it.
        var bytes = first.data
        var eof = first.eof
        for _ in 0..<4 where !eof {
            let chunk = try await events.read(maxBytes: 1, waitMilliseconds: 1_000)
            bytes.append(chunk.data)
            eof = chunk.eof
        }
        XCTAssertTrue(eof)
        XCTAssertEqual(bytes, Data([1, 2, 3]))
        XCTAssertFalse(events.snapshot.hasTransport)
        XCTAssertFalse(events.snapshot.suspended)
        XCTAssertFalse(events.snapshot.pendingRead)
        XCTAssertFalse(events.snapshot.pendingDelivery)
        let afterEOF = try await events.read(waitMilliseconds: 0)
        XCTAssertTrue(afterEOF.eof)
        XCTAssertTrue(afterEOF.data.isEmpty)
        XCTAssertEqual(fixture.requests.count, 1)
    }

    func testPreCancelledOperationsDoNotStartOrCancelAnotherRead() async throws {
        let fixture = try EventsFixture()
        let events = NativeWorkspaceEvents(configuration: fixture.configuration)
        defer { events.close() }
        let cancelledOpen = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await self.assertError(.cancelled) {
                try await events.open(origin: fixture.origin, token: self.token, lastEventID: nil)
            }
        }
        await cancelledOpen.value
        XCTAssertTrue(fixture.requests.isEmpty)
        try await events.open(origin: fixture.origin, token: token, lastEventID: nil)
        let pending = Task { try await events.read(waitMilliseconds: 5_000) }
        try await waitFor { events.snapshot.pendingRead }
        let cancelledRead = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await self.assertError(.cancelled) { try await events.read(waitMilliseconds: 0) }
        }
        await cancelledRead.value
        XCTAssertTrue(events.snapshot.pendingRead)
        fixture.send(Data([42]))
        let chunk = try await pending.value
        XCTAssertEqual(chunk.data, Data([42]))
        XCTAssertEqual(chunk.sequence, 0)
    }

    func testRequiresHTTP200SSEMimeAndExactResponseURL() async throws {
        for (label, status, headers, wrongURL, expected) in [
            ("unauthorized", 401, ["Content-Type": "text/event-stream"], false, NativeWorkspaceEventsError.sessionEnded(httpStatus: 401)),
            ("unauthorized HTML", 401, ["Content-Type": "text/html"], false, .sessionEnded(httpStatus: 401)),
            ("unauthorized missing MIME", 401, [:], false, .sessionEnded(httpStatus: 401)),
            ("wrong URL unauthorized", 401, [:], true, .invalidResponse),
            ("forbidden", 403, ["Content-Type": "text/html"], false, .rejected),
            ("no content", 204, ["Content-Type": "text/event-stream"], false, .rejected),
            ("JSON MIME", 200, ["Content-Type": "application/json"], false, .invalidResponse),
            ("missing Content-Type", 200, [:], false, .invalidResponse),
            ("different response URL", 200, ["Content-Type": "text/event-stream"], true, .invalidResponse)
        ] {
            let fixture = try EventsFixture(automaticallyRespond: false)
            let events = NativeWorkspaceEvents(configuration: fixture.configuration)
            defer { events.close() }
            let opening = Task { try await events.open(origin: fixture.origin, token: self.token, lastEventID: nil) }
            try await waitFor { fixture.requests.count == 1 }
            fixture.respond(status: status, headers: headers,
                            url: wrongURL ? URL(string: "https://wrong.invalid/api/events") : nil)
            // Without Content-Type, CFNetwork can defer response delivery while sniffing MIME.
            // These refusal fixtures must finish a response, not leave a header-only stream hanging.
            if status != 204 { fixture.send(Data("data: fixture\n\n".utf8)) }
            fixture.finish()
            await assertError(expected, context: label) { try await opening.value }
        }
    }

    func test401StopsOnlyItsConnectionAndDiscardsErrorBody() async throws {
        let fixture = try EventsFixture(automaticallyRespond: false)
        let events = NativeWorkspaceEvents(configuration: fixture.configuration)
        defer { events.close() }
        let siblingFixture = try EventsFixture()
        let sibling = NativeWorkspaceEvents(configuration: siblingFixture.configuration)
        defer { sibling.close() }
        try await sibling.open(origin: siblingFixture.origin, token: token, lastEventID: nil)

        let opening = Task { try await events.open(origin: fixture.origin, token: self.token, lastEventID: nil) }
        try await waitFor { fixture.requests.count == 1 }
        fixture.respond(status: 401, headers: ["Content-Type": "text/html", "X-Large": String(repeating: "x", count: 2049)])
        fixture.send(Data([0xff, 0x00, 0x80]))
        await assertError(.sessionEnded(httpStatus: 401)) { try await opening.value }
        try await waitFor { fixture.stopCount > 0 }
        XCTAssertEqual(events.snapshot.bufferedBytes, 0)
        XCTAssertFalse(events.snapshot.pendingRead)
        XCTAssertFalse(events.snapshot.suspended)

        // Context-wide retirement belongs to the future session owner. A sibling that
        // received HTTP 200 must not acquire the failed connection's HTTP status.
        let reading = Task { try await sibling.read(waitMilliseconds: 5_000) }
        try await waitFor { sibling.snapshot.pendingRead }
        sibling.close()
        await assertError(.closed) { try await reading.value }
        try await waitFor { siblingFixture.stopCount > 0 }
        XCTAssertEqual(sibling.snapshot.bufferedBytes, 0)
        XCTAssertFalse(sibling.snapshot.pendingRead)
    }

    func testPostParserHeaderBudgets() async throws {
        let mime = ["Content-Type": "text/event-stream; charset=utf-8"]
        var totalTooLarge = mime
        for index in 0..<17 { totalTooLarge["X-Header-\(index)"] = String(repeating: "a", count: 1024) }
        let valueTooLarge = mime.merging(["X-Large": String(repeating: "a", count: 2049)]) { _, new in new }
        for headers in [valueTooLarge, totalTooLarge] {
            let fixture = try EventsFixture(automaticallyRespond: false)
            let events = NativeWorkspaceEvents(configuration: fixture.configuration)
            defer { events.close() }
            let opening = Task { try await events.open(origin: fixture.origin, token: self.token, lastEventID: nil) }
            try await waitFor { fixture.requests.count == 1 }
            fixture.respond(headers: headers)
            await assertError(.invalidResponse) { try await opening.value }
        }
        let fixture = try EventsFixture(automaticallyRespond: false)
        let events = NativeWorkspaceEvents(configuration: fixture.configuration)
        defer { events.close() }
        let opening = Task { try await events.open(origin: fixture.origin, token: self.token, lastEventID: nil) }
        try await waitFor { fixture.requests.count == 1 }
        fixture.respond(headers: mime.merging(["X-Boundary": String(repeating: "a", count: 2048)]) { _, new in new })
        try await opening.value
        XCTAssertTrue(events.snapshot.suspended)
        // These are parsed HTTPURLResponse limits, not a claim about URLSession's header parser memory.
    }

    func testRejectsNonUTF8AndAmbiguousCharsetButAcceptsQuotedUTF8() async throws {
        for parameter in ["charset=iso-8859-1", "charset=utf-16", "charset=\"UTF-16\"", "charset=",
                          "charset=\"utf-8", "charset=utf-8\"",
                          "charset=utf-8; charset=iso-8859-1", "charset=utf-8; charset=utf-8"] {
            let fixture = try EventsFixture(automaticallyRespond: false)
            let events = NativeWorkspaceEvents(configuration: fixture.configuration)
            defer { events.close() }
            let opening = Task { try await events.open(origin: fixture.origin, token: self.token, lastEventID: nil) }
            try await waitFor { fixture.requests.count == 1 }
            fixture.respond(headers: ["Content-Type": "text/event-stream; " + parameter])
            fixture.send(Data("data: fixture\n\n".utf8))
            fixture.finish()
            await assertError(.invalidResponse, context: parameter) { try await opening.value }
        }
        for parameter in ["charset=utf-8", "charset=\"utf-8\"", "CHARSET=\"UTF-8\""] {
            let fixture = try EventsFixture(automaticallyRespond: false)
            let events = NativeWorkspaceEvents(configuration: fixture.configuration)
            defer { events.close() }
            let opening = Task { try await events.open(origin: fixture.origin, token: self.token, lastEventID: nil) }
            try await waitFor { fixture.requests.count == 1 }
            fixture.respond(headers: ["Content-Type": "text/event-stream; " + parameter])
            try await opening.value
            XCTAssertTrue(events.snapshot.suspended, parameter)
        }
    }

    func testRejectsSameOriginAndCrossOriginRedirectsWithoutFollowing() async throws {
        for sameOrigin in [true, false] {
            let fixture = try EventsFixture(automaticallyRespond: false)
            let events = NativeWorkspaceEvents(configuration: fixture.configuration)
            defer { events.close() }
            let opening = Task { try await events.open(origin: fixture.origin, token: self.token, lastEventID: nil) }
            try await waitFor { fixture.requests.count == 1 }
            fixture.redirect(to: URL(string: (sameOrigin ? fixture.origin.value : "https://elsewhere.invalid") + "/next")!)
            await assertError(.redirect) { try await opening.value }
            XCTAssertEqual(fixture.requests.count, 1)
        }
    }

    func testTransportErrorsAreFixedCategories() async throws {
        for (code, expected) in [(URLError.Code.networkConnectionLost, NativeWorkspaceEventsError.transport),
                                 (.timedOut, .timeout), (.serverCertificateUntrusted, .tls)] {
            let fixture = try EventsFixture()
            let events = NativeWorkspaceEvents(configuration: fixture.configuration)
            defer { events.close() }
            try await events.open(origin: fixture.origin, token: token, lastEventID: nil)
            let pending = Task { try await events.read(waitMilliseconds: 5_000) }
            try await waitFor { events.snapshot.pendingRead }
            fixture.fail(code)
            await assertError(expected) { try await pending.value }
            await assertError(expected) { try await events.read(waitMilliseconds: 0) }
        }
    }

    private func assertError<T>(_ expected: NativeWorkspaceEventsError, context: String = "", file: StaticString = #filePath, line: UInt = #line,
                                _ action: () async throws -> T) async {
        do {
            _ = try await action()
            XCTFail("Expected fixed transport error: " + context, file: file, line: line)
        } catch {
            XCTAssertEqual(error as? NativeWorkspaceEventsError, expected, context, file: file, line: line)
        }
    }

    private func waitFor(file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition() {
            guard Date() < deadline else {
                XCTFail("Fixture condition timed out", file: file, line: line)
                throw FixtureError.deadline
            }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
    }
    private enum FixtureError: Error { case deadline }
}

private actor EventsDeliveryGate {
    let entered: XCTestExpectation
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false

    init(entered: XCTestExpectation) { self.entered = entered }
    func pause() async {
        // An unexpected second delivery should fail the busy assertion, not hang
        // the test or overwrite the first continuation when testing a regression.
        guard !released, continuation == nil else { return }
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            entered.fulfill()
        }
    }
    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}

/// Per-test UUID host routing avoids a mutable global onStart shared across parallel test cases.
/// URLProtocol is synthetic: it does not prove TCP backpressure or TLS trust evaluation.
private final class EventsFixture {
    let origin: BotServiceOrigin
    private let host: String
    private let automaticallyRespond: Bool
    private let queue = DispatchQueue(label: "NativeWorkspaceEventsTests.fixture")
    private let lock = NSLock()
    private var stub: EventsProtocol?
    private var recordedRequests: [URLRequest] = []
    private var stops = 0

    init(automaticallyRespond: Bool = true, httpLAN: Bool = false) throws {
        self.automaticallyRespond = automaticallyRespond
        host = UUID().uuidString.lowercased() + (httpLAN ? ".local" : ".invalid")
        origin = try BotServiceOrigin((httpLAN ? "http://" : "https://") + host, allowHTTPLAN: httpLAN)
        EventsProtocol.register(host: host, fixture: self)
    }
    deinit { EventsProtocol.unregister(host: host) }

    var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [EventsProtocol.self]
        return configuration
    }
    var requests: [URLRequest] { lock.lock(); defer { lock.unlock() }; return recordedRequests }
    var stopCount: Int { lock.lock(); defer { lock.unlock() }; return stops }

    func start(_ stub: EventsProtocol) {
        queue.async {
            self.lock.lock()
            self.stub = stub
            self.recordedRequests.append(stub.request)
            self.lock.unlock()
            if self.automaticallyRespond { stub.respond() }
        }
    }
    func stop() {
        queue.async {
            self.lock.lock(); self.stops += 1; self.stub = nil; self.lock.unlock()
        }
    }
    private func emit(_ action: @escaping (EventsProtocol) -> Void) {
        queue.async {
            self.lock.lock(); let stub = self.stub; self.lock.unlock()
            if let stub { action(stub) }
        }
    }
    func respond(status: Int = 200, headers: [String: String] = ["Content-Type": "text/event-stream"], url: URL? = nil) {
        emit { $0.respond(status: status, headers: headers, url: url) }
    }
    func send(_ data: Data) { emit { $0.client?.urlProtocol($0, didLoad: data) } }
    func finish() { emit { $0.client?.urlProtocolDidFinishLoading($0) } }
    func fail(_ code: URLError.Code) { emit { $0.client?.urlProtocol($0, didFailWithError: URLError(code)) } }
    func redirect(to url: URL) {
        emit { stub in
            let response = HTTPURLResponse(url: stub.request.url!, statusCode: 307, httpVersion: nil,
                                           headerFields: ["Location": url.absoluteString])!
            stub.client?.urlProtocol(stub, wasRedirectedTo: URLRequest(url: url), redirectResponse: response)
        }
    }
}

private final class EventsProtocol: URLProtocol {
    private struct WeakFixture { weak var value: EventsFixture? }
    private static let lock = NSLock()
    private static var fixtures: [String: WeakFixture] = [:]
    static func register(host: String, fixture: EventsFixture) {
        lock.lock(); defer { lock.unlock() }; fixtures[host] = WeakFixture(value: fixture)
    }
    static func unregister(host: String) { lock.lock(); defer { lock.unlock() }; fixtures.removeValue(forKey: host) }
    private static func fixture(_ request: URLRequest) -> EventsFixture? {
        lock.lock(); defer { lock.unlock() }; return fixtures[request.url?.host ?? ""]?.value
    }
    // Intercept unknown hosts too: a bug must fail locally instead of reaching the network.
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let fixture = Self.fixture(request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)); return
        }
        fixture.start(self)
    }
    override func stopLoading() { Self.fixture(request)?.stop() }
    func respond(status: Int = 200, headers: [String: String] = ["Content-Type": "text/event-stream"], url: URL? = nil) {
        let response = HTTPURLResponse(url: url ?? request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    }
}
#endif

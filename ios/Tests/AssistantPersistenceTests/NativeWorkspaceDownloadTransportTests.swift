#if canImport(Darwin)
import Foundation
import XCTest
@testable import AssistantPersistence

/// URLProtocol and private local files are synthetic, not TLS or HA tests.
final class NativeWorkspaceDownloadTransportTests: XCTestCase {
    private let token = "omb_sess_" + String(repeating: "x", count: 43)

    func testBearerPostStagesAndReadsExactOpaqueBytes() async throws {
        let f = try await DownloadFixture()
        defer { f.clean() }
        let data = Data(repeating: 0xab, count: 65_539)
        f.body = data
        f.headers = ["Content-Type": "text/csv; charset=utf-8", "Content-Length": String(data.count),
                     "Content-Disposition": "attachment; filename*=UTF-8''%E6%B8%A5%E5%B1%8B.csv"]
        let result = try await f.open(token: token)
        XCTAssertEqual(result.filename, "渥屋.csv")
        XCTAssertEqual(result.byteCount, data.count)
        XCTAssertEqual(result.contentType, "text/csv; charset=utf-8")
        let seen = try XCTUnwrap(f.seenRequest)
        XCTAssertEqual(seen.url?.absoluteString, f.origin.value + "/api/threads/thread-1/messages/message_1/file")
        XCTAssertEqual(seen.httpMethod, "POST")
        XCTAssertTrue(seen.value(forHTTPHeaderField: "Authorization") == "Bearer " + token)
        XCTAssertFalse(seen.httpShouldHandleCookies)
        XCTAssertNil(seen.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(seen.value(forHTTPHeaderField: "X-Untrusted"))
        XCTAssertEqual(try JSONSerialization.jsonObject(with: XCTUnwrap(f.seenBody)) as? [String: String], ["path": "../synthetic/%2F.csv"])
        let first = try await f.store.read(result.handle, in: f.context, sequence: 0)
        let second = try await f.store.read(result.handle, in: f.context, sequence: 1)
        XCTAssertFalse(first.eof)
        XCTAssertTrue(second.eof)
        XCTAssertEqual(first.data + second.data, data)
        try await f.store.cancel(result.handle, in: f.context)
        XCTAssertEqual(try f.stagedFileCount(), 0)
    }

    func testMissingLengthIsMeasuredIncludingZero() async throws {
        for data in [Data(), Data([0, 255, 1, 2])] {
            let f = try await DownloadFixture()
            f.body = data
            f.headers = ["Content-Type": "application/octet-stream"]
            let result = try await f.open(token: token)
            XCTAssertEqual(result.byteCount, data.count)
            XCTAssertEqual(result.filename, "download")
            let read = try await f.store.read(result.handle, in: f.context, sequence: 0)
            XCTAssertEqual(read.data, data)
            XCTAssertTrue(read.eof)
            try await f.store.cancel(result.handle, in: f.context)
            f.clean()
        }
    }

    func testStatusAndUnsafeMimeNeverStageErrorBodies() async throws {
        for (status, expected) in [(401, NativeWorkspaceDownloadError.sessionEnded(httpStatus: 401)),
                                   (403, .downloadRefused(httpStatus: 403)), (206, .unexpectedStatus(httpStatus: 206)),
                                   (302, .redirectRefused), (404, .unexpectedStatus(httpStatus: 404))] {
            let f = try await DownloadFixture()
            f.status = status
            f.body = Data("{not-even-json".utf8)
            do { _ = try await f.open(token: token); XCTFail("must reject status") }
            catch { XCTAssertEqual(error as? NativeWorkspaceDownloadError, expected) }
            XCTAssertEqual(try f.stagedFileCount(), 0)
            f.clean()
        }
        for contentType in ["text/html", "image/svg+xml", "", "application/unknown"] {
            let f = try await DownloadFixture()
            f.headers = ["Content-Type": contentType]
            do { _ = try await f.open(token: token); XCTFail("must reject content type") }
            catch { XCTAssertEqual(error as? NativeWorkspaceDownloadError, .unsupportedMediaType) }
            XCTAssertEqual(try f.stagedFileCount(), 0)
            f.clean()
        }
    }

    func testObserved401SurvivesCancellationDuringOwnedFileCleanup() async throws {
        let clock = CleanupCancellationClock()
        let f = try await DownloadFixture(clock: { clock.now() })
        defer { f.clean() }
        f.status = 401
        f.headers = ["Content-Type": "text/html"]
        f.body = Data([0xff, 0x00, 0x80])
        // begin() finishes before URLProtocol starts. The next store clock read is
        // cancel(handle)'s lookup after the actual response has entered catch.
        f.onStart = { _ in clock.arm() }
        let operation = Task { try await f.open(token: self.token) }
        do { _ = try await operation.value; XCTFail("401 returned a download handle") }
        catch { XCTAssertEqual(error as? NativeWorkspaceDownloadError, .sessionEnded(httpStatus: 401)) }
        XCTAssertTrue(clock.cancelledCurrentTask)
        XCTAssertTrue(operation.isCancelled)
        XCTAssertEqual(try f.stagedFileCount(), 0)
        // Both shared slots are reusable after this failed request's cleanup.
        let first = try await f.store.begin(in: f.context)
        let second = try await f.store.begin(in: f.context)
        try await f.store.cancel(first, in: f.context)
        try await f.store.cancel(second, in: f.context)
        XCTAssertEqual(try f.stagedFileCount(), 0)
    }

    func testContentTypeUsesCoreGrammarAndPreservesOpaqueBytes() async throws {
        let valid = ["text/csv", "text/csv; charset=utf-8", "text/csv\t;\tcharset\t=\tUTF-8", "application/pdf"]
        for value in valid {
            let f = try await DownloadFixture()
            f.headers = ["Content-Type": value]
            f.body = Data([0, 255, 1])
            let result = try await f.open(token: token)
            XCTAssertEqual(result.contentType, value)
            let chunk = try await f.store.read(result.handle, in: f.context, sequence: 0)
            XCTAssertEqual(chunk.data, f.body)
            XCTAssertTrue(chunk.eof)
            try await f.store.cancel(result.handle, in: f.context)
            f.clean()
        }
        let invalid = ["text/csv;charset=iso-8859-1", "text/csv;charset=utf-8;extra=x", "text/csv;foo=bar",
                       "text/csv;charset=\"utf-8\"", "text/csv;charset=utf8", "text/csv;", "image/svg+xml"]
        for value in invalid {
            let f = try await DownloadFixture()
            f.headers = ["Content-Type": value]
            do { _ = try await f.open(token: token); XCTFail("unsupported MIME parameters must be rejected") }
            catch { XCTAssertEqual(error as? NativeWorkspaceDownloadError, .unsupportedMediaType) }
            XCTAssertEqual(try f.stagedFileCount(), 0)
            f.clean()
        }
    }

    func testMaterializedResponseHeaderLimitsAtExactBoundaries() throws {
        // Both budgets include the UTF-8 field name, value and four bytes of
        // delimiter overhead. The unexposed value is only subject to 16 KiB.
        func size(_ fields: [String: String]) -> Int {
            fields.reduce(0) { $0 + $1.key.utf8.count + $1.value.utf8.count + 4 }
        }
        func check(_ fields: [String: String]) throws -> [String: String] {
            let erased = Dictionary(uniqueKeysWithValues: fields.map { (AnyHashable($0.key), $0.value as Any) })
            return try NativeWorkspaceDownloadTransport.responseHeaders(erased)
        }
        var exposed = ["Content-Type": "application/octet-stream", "ETag": String(repeating: "e", count: 2048),
                       "Cache-Control": String(repeating: "c", count: 2048),
                       "X-Content-Type-Options": String(repeating: "n", count: 2048), "Content-Disposition": ""]
        exposed["Content-Disposition"] = String(repeating: "d", count: 8192 - size(exposed))
        XCTAssertEqual(size(exposed), 8192)
        XCTAssertNoThrow(try check(exposed))
        exposed["Content-Disposition"]! += "d"
        XCTAssertThrowsError(try check(exposed)) { XCTAssertEqual($0 as? NativeWorkspaceDownloadError, .tooLarge) }

        let single = ["Content-Type": "application/octet-stream", "ETag": String(repeating: "e", count: 2048)]
        XCTAssertNoThrow(try check(single))
        var oversized = single
        oversized["ETag"]! += "e"
        XCTAssertThrowsError(try check(oversized)) { XCTAssertEqual($0 as? NativeWorkspaceDownloadError, .tooLarge) }

        var materialized = ["Content-Type": "application/octet-stream", "X-Private-Fill": ""]
        materialized["X-Private-Fill"] = String(repeating: "x", count: 16_384 - size(materialized))
        XCTAssertEqual(size(materialized), 16_384)
        let filtered = try check(materialized)
        XCTAssertNil(filtered["x-private-fill"])
        materialized["X-Private-Fill"]! += "x"
        XCTAssertThrowsError(try check(materialized)) { XCTAssertEqual($0 as? NativeWorkspaceDownloadError, .tooLarge) }

        XCTAssertThrowsError(try check(["ETag": "one", "etag": "two"])) {
            XCTAssertEqual($0 as? NativeWorkspaceDownloadError, .invalidResponse)
        }
    }

    func testURLProtocolRejectsOversizedHeadersBeforeStaging() async throws {
        let cases: [[String: String]] = [
            ["Content-Type": "application/octet-stream", "ETag": String(repeating: "e", count: 2049)],
            ["Content-Type": "application/octet-stream", "ETag": String(repeating: "e", count: 2048),
             "Cache-Control": String(repeating: "c", count: 2048), "Content-Disposition": String(repeating: "d", count: 2048),
             "X-Content-Type-Options": String(repeating: "n", count: 2048)],
            ["Content-Type": "application/octet-stream", "X-Private-Fill": String(repeating: "x", count: 16_384)]
        ]
        for headers in cases {
            let f = try await DownloadFixture()
            f.headers = headers
            do { _ = try await f.open(token: token); XCTFail("oversized response headers must fail") }
            catch { XCTAssertEqual(error as? NativeWorkspaceDownloadError, .tooLarge) }
            XCTAssertEqual(try f.stagedFileCount(), 0)
            f.clean()
        }
    }

    func testURLProtocolAllowsExactHeaderBudgets() async throws {
        func size(_ fields: [String: String]) -> Int {
            fields.reduce(0) { $0 + $1.key.utf8.count + $1.value.utf8.count + 4 }
        }
        let single = ["Content-Type": "application/octet-stream", "ETag": String(repeating: "e", count: 2048)]
        var exposed = ["Content-Type": "application/octet-stream", "ETag": String(repeating: "e", count: 2048),
                       "Cache-Control": String(repeating: "c", count: 2048),
                       "X-Content-Type-Options": String(repeating: "n", count: 2048), "Content-Disposition": ""]
        exposed["Content-Disposition"] = String(repeating: "d", count: 8192 - size(exposed))
        var materialized = ["Content-Type": "application/octet-stream", "X-Private-Fill": ""]
        materialized["X-Private-Fill"] = String(repeating: "x", count: 16_384 - size(materialized))
        XCTAssertEqual(size(exposed), 8192)
        XCTAssertEqual(size(materialized), 16_384)
        for headers in [single, exposed, materialized] {
            let f = try await DownloadFixture()
            f.headers = headers
            f.body = Data([0, 255, 1])
            let result = try await f.open(token: token)
            let chunk = try await f.store.read(result.handle, in: f.context, sequence: 0)
            XCTAssertEqual(chunk.data, f.body)
            XCTAssertTrue(chunk.eof)
            try await f.store.cancel(result.handle, in: f.context)
            f.clean()
        }
    }

    func testFixedAuthErrorsTakePrecedenceOverUntrustedHeaders() async throws {
        for (status, expected) in [(401, NativeWorkspaceDownloadError.sessionEnded(httpStatus: 401)),
                                   (403, .downloadRefused(httpStatus: 403)), (302, .redirectRefused)] {
            let f = try await DownloadFixture()
            f.status = status
            f.headers = ["Content-Type": "text/html", "ETag": String(repeating: "e", count: 2049)]
            do { _ = try await f.open(token: token); XCTFail("non-200 response must fail") }
            catch { XCTAssertEqual(error as? NativeWorkspaceDownloadError, expected) }
            XCTAssertEqual(try f.stagedFileCount(), 0)
            f.clean()
        }
    }

    func testLengthChecksRejectOverflowAndTruncationAndCleanUp() async throws {
        for (header, body, limit, expected) in [("9", Data([1]), 8, NativeWorkspaceDownloadError.tooLarge),
                                                ("2", Data([1, 2, 3]), 8, .lengthMismatch),
                                                ("not-a-number", Data([1]), 8, .lengthMismatch)] {
            let f = try await DownloadFixture(limit: limit)
            f.headers = ["Content-Type": "application/octet-stream", "Content-Length": header]
            f.body = body
            do { _ = try await f.open(token: token); XCTFail("must reject invalid length") }
            catch { XCTAssertEqual(error as? NativeWorkspaceDownloadError, expected) }
            XCTAssertEqual(try f.stagedFileCount(), 0)
            f.clean()
        }
        let f = try await DownloadFixture(limit: 8)
        defer { f.clean() }
        f.body = Data(repeating: 7, count: 9)
        f.headers = ["Content-Type": "application/octet-stream"]
        do { _ = try await f.open(token: token); XCTFail("must cap unknown-length stream") }
        catch { XCTAssertEqual(error as? NativeWorkspaceDownloadError, .tooLarge) }
        XCTAssertEqual(try f.stagedFileCount(), 0)
    }

    func testTruncatedDeclaredBodyDoesNotReturnAHandle() async throws {
        let f = try await DownloadFixture()
        defer { f.clean() }
        f.headers = ["Content-Type": "application/octet-stream", "Content-Length": "4"]
        f.body = Data([1, 2])
        do { _ = try await f.open(token: token); XCTFail("truncated body must not succeed") }
        catch {
            // URLSession may report a transport interruption before exposing EOF.
            let actual = error as? NativeWorkspaceDownloadError
            XCTAssertTrue(actual == .lengthMismatch || actual == .networkFailure)
        }
        XCTAssertEqual(try f.stagedFileCount(), 0)
    }

    func testInvalidCredentialDoesNotStartTransport() async throws {
        let f = try await DownloadFixture()
        defer { f.clean() }
        do { _ = try await f.open(token: "invalid"); XCTFail("invalid credential accepted") }
        catch { XCTAssertEqual(error as? NativeWorkspaceDownloadError, .invalidRequest) }
        XCTAssertNil(f.seenRequest)
        XCTAssertEqual(try f.stagedFileCount(), 0)
    }

    func testRedirectDelegateRefusesNewRequest() async throws {
        let f = try await DownloadFixture()
        defer { f.clean() }
        let transport = try NativeWorkspaceDownloadTransport(store: f.store)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let original = URL(string: "https://example.invalid/source")!
        let next = URLRequest(url: URL(string: "https://example.invalid/other")!)
        let response = HTTPURLResponse(url: original, statusCode: 302, httpVersion: nil, headerFields: nil)!
        let called = expectation(description: "redirect decision")
        transport.urlSession(session, task: session.dataTask(with: original), willPerformHTTPRedirection: response,
                             newRequest: next) { request in
            XCTAssertNil(request)
            called.fulfill()
        }
        await fulfillment(of: [called], timeout: 1)
    }

    func testCancellationReleasesOwnedStageAndStopsTransport() async throws {
        let f = try await DownloadFixture()
        defer { f.clean() }
        f.body = Data(repeating: 1, count: 65_536)
        f.headers = ["Content-Type": "application/octet-stream"]
        f.holdAfterBody = true
        let started = expectation(description: "synthetic response delivered")
        let stopped = expectation(description: "synthetic transport cancelled")
        f.onBody = { started.fulfill() }
        f.onStop = { stopped.fulfill() }
        let task = Task { try await f.open(token: self.token) }
        await fulfillment(of: [started], timeout: 5)
        for _ in 0..<500 {
            if try f.stagedFileCount() == 1 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(try f.stagedFileCount(), 1, "exercise cancellation after staging starts")
        task.cancel()
        do { _ = try await task.value; XCTFail("cancelled download must not return handle") }
        catch { XCTAssertEqual(error as? NativeWorkspaceDownloadError, .cancelled) }
        await fulfillment(of: [stopped], timeout: 5)
        XCTAssertEqual(try f.stagedFileCount(), 0)
    }

    func testTwoTransferSlotsAndContextIsolation() async throws {
        let f = try await DownloadFixture()
        defer { f.clean() }
        let first = try await f.open(token: token)
        let second = try await f.open(token: token)
        do { _ = try await f.open(token: token); XCTFail("third transfer must be refused") }
        catch { XCTAssertEqual(error as? NativeWorkspaceTransferStore.Failure, .capacity) }
        let other = await f.store.openContext()
        do { _ = try await f.store.read(first.handle, in: other, sequence: 0); XCTFail("cross-context read") }
        catch { XCTAssertEqual(error as? NativeWorkspaceTransferStore.Failure, .unknownHandle) }
        try await f.store.cancel(first.handle, in: f.context)
        let replacement = try await f.open(token: token)
        try await f.store.cancel(second.handle, in: f.context)
        try await f.store.cancel(replacement.handle, in: f.context)
        try await f.store.closeContext(other)
    }

    func testContextClosureStopsDownloadsWaitingForHeadersAndBody() async throws {
        for waitingForHeaders in [true, false] {
            let f = try await DownloadFixture()
            defer { f.clean() }
            f.holdBeforeResponse = waitingForHeaders
            f.holdAfterBody = true
            f.body = Data(repeating: 7, count: NativeWorkspaceTransferStore.chunkLimit)
            let started = expectation(description: "download reached transport")
            let stopped = expectation(description: "context closure stopped transport")
            let finished = expectation(description: "context closure resolved download")
            f.onStart = { _ in started.fulfill() }
            f.onStop = { stopped.fulfill() }
            let operation = Task {
                do { _ = try await f.open(token: self.token); XCTFail("retired context returned a handle") }
                catch { XCTAssertEqual(error as? NativeWorkspaceDownloadError, .cancelled) }
                finished.fulfill()
            }
            defer { operation.cancel() }
            await fulfillment(of: [started], timeout: 5)
            if !waitingForHeaders {
                for _ in 0..<500 {
                    if try f.stagedFileSizes() == [f.body.count] { break }
                    try await Task.sleep(nanoseconds: 10_000_000)
                }
                XCTAssertEqual(try f.stagedFileSizes(), [f.body.count])
            }
            // No Task.cancel(): the existing context retirement API owns cleanup,
            // even when the server sends neither another byte nor EOF.
            try await f.store.closeContext(f.context)
            await fulfillment(of: [stopped, finished], timeout: 5)
            operation.cancel() // bounded cleanup even when a regression fails expectations
            await operation.value
            XCTAssertEqual(try f.stagedFileCount(), 0)
            let replacement = await f.store.openContext()
            let file = try await f.store.begin(in: replacement)
            try await f.store.append(Data([9]), sequence: 0, to: file, in: replacement)
            try await f.store.finish(file, in: replacement)
            let chunk = try await f.store.read(file, in: replacement, sequence: 0)
            XCTAssertEqual(chunk.data, Data([9]))
            try await f.store.closeContext(replacement)
        }
    }

    func testIdleExpiryStopsPendingTransportAndReleasesBothTransferSlots() async throws {
        let clock = DownloadExpiryClock()
        let f = try await DownloadFixture(clock: { clock.now() })
        defer { f.clean() }
        f.holdBeforeResponse = true
        let started = expectation(description: "pending headers")
        let stopped = expectation(description: "expiry stopped producer")
        let finished = expectation(description: "expired download settled")
        f.onStart = { _ in started.fulfill() }
        f.onStop = { stopped.fulfill() }
        let operation = Task {
            do { _ = try await f.open(token: self.token); XCTFail("expired download returned a handle") }
            catch { XCTAssertEqual(error as? NativeWorkspaceDownloadError, .cancelled) }
            finished.fulfill()
        }
        defer { operation.cancel() }
        await fulfillment(of: [started], timeout: 5)
        clock.advanceToExpiry()
        let expired = await f.store.expireIdle()
        XCTAssertEqual(expired, 1)
        let first = try await f.store.begin(in: f.context)
        let second = try await f.store.begin(in: f.context)
        await fulfillment(of: [stopped, finished], timeout: 5)
        operation.cancel()
        await operation.value
        // The old producer's eventual catch/cleanup cannot erase replacement handles.
        XCTAssertEqual(try f.stagedFileCount(), 2)
        try await f.store.finish(first, in: f.context)
        try await f.store.finish(second, in: f.context)
        try await f.store.closeContext(f.context)
        XCTAssertEqual(try f.stagedFileCount(), 0)
    }

    func testPendingResponsesReserveUploadAndDownloadSlotsBeforeNetwork() async throws {
        let f = try await DownloadFixture()
        defer { f.clean() }
        f.holdBeforeResponse = true
        let initial = expectation(description: "two downloads reached synthetic transport")
        initial.expectedFulfillmentCount = 2
        let replacementStarted = expectation(description: "replacement reached synthetic transport")
        f.onStart = { count in
            if count <= 2 { initial.fulfill() }
            else if count == 3 { replacementStarted.fulfill() }
        }
        let first = Task { try await f.open(token: self.token) }
        let second = Task { try await f.open(token: self.token) }
        defer { first.cancel(); second.cancel() }
        await fulfillment(of: [initial], timeout: 5)
        XCTAssertEqual(f.startCount, 2)
        XCTAssertEqual(try f.stagedFileCount(), 2, "two empty protected files reserve capacity")
        XCTAssertEqual(try f.stagedFileSizes(), [0, 0], "no response bytes may be staged before HTTP 200")
        do { _ = try await f.open(token: token); XCTFail("third download must fail before network") }
        catch { XCTAssertEqual(error as? NativeWorkspaceTransferStore.Failure, .capacity) }
        do { _ = try await f.store.begin(in: f.context); XCTFail("upload shares the same two slots") }
        catch { XCTAssertEqual(error as? NativeWorkspaceTransferStore.Failure, .capacity) }
        XCTAssertEqual(f.startCount, 2, "capacity failure must not start a request")

        first.cancel()
        do { _ = try await first.value; XCTFail("cancelled pending download returned a handle") }
        catch { XCTAssertEqual(error as? NativeWorkspaceDownloadError, .cancelled) }
        let upload = try await f.store.begin(in: f.context)
        do { _ = try await f.open(token: token); XCTFail("upload reservation must count against downloads") }
        catch { XCTAssertEqual(error as? NativeWorkspaceTransferStore.Failure, .capacity) }
        XCTAssertEqual(f.startCount, 2)
        try await f.store.cancel(upload, in: f.context)

        let replacement = Task { try await f.open(token: self.token) }
        defer { replacement.cancel() }
        await fulfillment(of: [replacementStarted], timeout: 5)
        XCTAssertEqual(f.startCount, 3, "released capacity permits a new request")
        second.cancel(); replacement.cancel()
        for task in [second, replacement] {
            do { _ = try await task.value; XCTFail("cancelled download returned a handle") }
            catch { XCTAssertEqual(error as? NativeWorkspaceDownloadError, .cancelled) }
        }
        XCTAssertEqual(try f.stagedFileCount(), 0)
    }
}

private final class DownloadExpiryClock {
    private let lock = NSLock()
    private var value: TimeInterval = 0
    func now() -> TimeInterval { lock.lock(); defer { lock.unlock() }; return value }
    func advanceToExpiry() { lock.lock(); value = NativeWorkspaceTransferStore.idleSeconds; lock.unlock() }
}

/// Uses the store's existing clock seam to cancel the calling task during cleanup,
/// without sleeps, a second runner, or a new production transport callback.
private final class CleanupCancellationClock {
    private let lock = NSLock()
    private var armed = false
    private var cancelled = false
    func arm() { lock.lock(); armed = true; lock.unlock() }
    var cancelledCurrentTask: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    func now() -> TimeInterval {
        lock.lock(); defer { lock.unlock() }
        if armed {
            armed = false
            withUnsafeCurrentTask { task in
                cancelled = task != nil
                task?.cancel()
            }
        }
        return ProcessInfo.processInfo.systemUptime
    }
}

private final class DownloadFixture {
    let root: URL
    let origin: BotServiceOrigin
    let store: NativeWorkspaceTransferStore
    let context: NativeWorkspaceTransferStore.Context
    let host: String
    var status = 200
    var headers: [String: String] = ["Content-Type": "application/octet-stream"]
    var body = Data([1, 2, 3])
    var holdBeforeResponse = false
    var holdAfterBody = false
    var onStart: ((Int) -> Void)?
    var onBody: (() -> Void)?
    var onStop: (() -> Void)?
    var seenRequest: URLRequest?
    var seenBody: Data?
    private let observationLock = NSLock()
    private var observedStarts = 0
    var startCount: Int {
        observationLock.lock(); defer { observationLock.unlock() }
        return observedStarts
    }
    let limit: Int

    init(limit: Int = NativeWorkspaceTransferStore.defaultLimit, clock: (() -> TimeInterval)? = nil) async throws {
        let hostName = UUID().uuidString.lowercased() + ".example.invalid"
        let testRoot = FileManager.default.temporaryDirectory.appendingPathComponent("download-test-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: testRoot, withIntermediateDirectories: false)
        let testStore: NativeWorkspaceTransferStore
        #if DEBUG && targetEnvironment(simulator)
        // Synthetic URLProtocol bytes only. Keep production/default protection
        // strict; this fixture says nothing about device encryption or TLS.
        testStore = try NativeWorkspaceTransferStore(simulatedDataProtectionFixtureRoot: testRoot,
            limit: limit, clock: clock ?? { ProcessInfo.processInfo.systemUptime })
        #else
        if let clock { testStore = try NativeWorkspaceTransferStore(root: testRoot, limit: limit, clock: clock) }
        else { testStore = try NativeWorkspaceTransferStore(root: testRoot, limit: limit) }
        #endif
        self.limit = limit
        host = hostName
        root = testRoot
        origin = try BotServiceOrigin("https://" + hostName)
        store = testStore
        context = await testStore.openContext()
        DownloadProtocol.register(self, for: hostName)
    }
    func open(token: String) async throws -> NativeWorkspaceDownloadTransport.Result {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DownloadProtocol.self]
        configuration.httpAdditionalHeaders = ["Cookie": "synthetic=discard", "X-Untrusted": "discard"]
        let transport = try NativeWorkspaceDownloadTransport(store: store, configuration: configuration, maximumBytes: limit)
        let body = try JSONSerialization.data(withJSONObject: ["path": "../synthetic/%2F.csv"])
        let request = try NativeWorkspaceDownloadRequest(threadID: "thread-1", messageID: "message_1", requestJSON: body)
        return try await transport.open(origin: origin, token: token, request: request, context: context)
    }
    func stagedFileCount() throws -> Int {
        try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .reduce(0) { count, directory in count + ((try? FileManager.default.contentsOfDirectory(atPath: directory.path).count) ?? 0) }
    }
    func stagedFileSizes() throws -> [Int] {
        let directories = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        let files = try directories.flatMap { try FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) }
        return try files.map { file in
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            guard let size = attributes[.size] as? NSNumber else { throw CocoaError(.fileReadUnknown) }
            return size.intValue
        }.sorted()
    }
    func recordStart(_ request: URLRequest, body: Data?) {
        observationLock.lock()
        seenRequest = request; seenBody = body
        observedStarts += 1
        let count = observedStarts
        observationLock.unlock()
        onStart?(count)
    }
    func clean() {
        DownloadProtocol.unregister(host)
        try? FileManager.default.removeItem(at: root)
    }
}

private final class DownloadProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var fixtures: [String: DownloadFixture] = [:]
    static func register(_ fixture: DownloadFixture, for host: String) {
        lock.lock(); defer { lock.unlock() }; fixtures[host] = fixture
    }
    static func unregister(_ host: String) {
        lock.lock(); defer { lock.unlock() }; fixtures.removeValue(forKey: host)
    }
    private static func fixture(_ host: String?) -> DownloadFixture? {
        lock.lock(); defer { lock.unlock() }; return host.flatMap { fixtures[$0] }
    }
    override class func canInit(with request: URLRequest) -> Bool { fixture(request.url?.host) != nil }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let f = Self.fixture(request.url?.host), let url = request.url else { return }
        var requestBody: Data?
        if let body = request.httpBody { requestBody = body }
        else if let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var body = Data(), buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(contentsOf: buffer.prefix(count))
            }
            requestBody = body
        }
        f.recordStart(request, body: requestBody)
        if f.holdBeforeResponse { return }
        let response = HTTPURLResponse(url: url, statusCode: f.status, httpVersion: nil, headerFields: f.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !f.body.isEmpty { client?.urlProtocol(self, didLoad: f.body) }
        f.onBody?()
        if !f.holdAfterBody { client?.urlProtocolDidFinishLoading(self) }
    }
    override func stopLoading() { Self.fixture(request.url?.host)?.onStop?() }
}
#endif

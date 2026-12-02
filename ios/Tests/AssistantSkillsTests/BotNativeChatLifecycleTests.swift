#if DEBUG && targetEnvironment(simulator) && canImport(WoowAssistant)
import AssistantPersistence
import Combine
import Foundation
import XCTest
@testable import WoowAssistant

/// Exercises the App's actual model, verifier, REST client and isolated workspace.
/// Parent integration requires internal NativeChatModel/NativeBot/NativeChatError and
/// init(service:workspace:httpForTesting:). No additional state getters are needed.
/// URLProtocol gates establish request/cancellation ordering, not TLS or socket proof.
/// They cannot force a cancelled private send task to defer cleanup until a newer
/// send has started: BotNativeBoundedREST resumes cancellation immediately.
@MainActor final class BotNativeChatLifecycleTests: XCTestCase {
    private static let session = "/api/auth/session"
    private static let events = "/api/events?screens=off&frames=thread"
    private static let send = "/api/bots/bot-a/messages"
    private static func messages(_ bot: String) -> String { "/api/threads/thread-\(bot)/messages?limit=50" }
    private static let bots: [String: Any] = ["bots": [
        ["id": "bot-a", "name": "Assistant A", "threadId": "thread-a"],
        ["id": "bot-b", "name": "Assistant B", "threadId": "thread-b"]
    ]]
    private static func page(_ id: String) -> [String: Any] {
        ["messages": [["id": id, "role": "bot", "kind": "text", "text": "Synthetic " + id]]]
    }

    private func fixture() throws -> Fixture {
        let fixture = try Fixture()
        addTeardownBlock { await fixture.close() }
        return fixture
    }

    private func request(_ f: Fixture, _ path: String, method: String = "GET", index: Int = 0,
                         file: StaticString = #filePath, line: UInt = #line) async throws -> PendingRequest {
        let arrived = f.wire.watch(method: method, path: path, index: index)
        await fulfillment(of: [arrived], timeout: 5)
        return try XCTUnwrap(f.wire.request(method: method, path: path, index: index),
                             "Expected synthetic request did not start", file: file, line: line)
    }

    /// Each response is released only after its real HTTP request arrives. Holding
    /// SSE before headers makes startup completion observable without refresh events.
    private func finishStartup(_ f: Fixture, index: Int = 0) async throws {
        try await request(f, Self.session, index: index).respond(f.sessionJSON)
        try await request(f, BotNativeVerification.botListPath, index: index).respond(Self.bots)
        try await request(f, Self.messages("a"), index: index).respond(Self.page("ready-\(index)"))
        _ = try await request(f, Self.events, index: index)
    }

    func testSwitchDuringSessionVerificationLoadsNewSelectionWithoutLosingDraft() async throws {
        let f = try fixture()
        f.start()
        let verification = try await request(f, Self.session)
        f.model.select("bot-b")
        f.model.draft = "draft entered while verification is pending"
        try verification.respond(f.sessionJSON)
        try await request(f, BotNativeVerification.botListPath).respond(Self.bots)
        try await request(f, Self.messages("b")).respond(Self.page("selected-b"))
        _ = try await request(f, Self.events)

        XCTAssertEqual(f.model.selected, "bot-b")
        XCTAssertEqual(f.model.bots.map(\.id), ["bot-a", "bot-b"])
        XCTAssertEqual(f.model.messages.map(\.id), ["selected-b"])
        XCTAssertEqual(f.model.draft, "draft entered while verification is pending")
        XCTAssertNil(f.model.error)
        XCTAssertFalse(f.model.sending)
        XCTAssertEqual(f.wire.count(path: Self.messages("a")), 0)
        XCTAssertEqual(f.wire.count(path: Self.session), 1, "selection must not restart session verification")
    }

    func testSwitchDuringInitialMessageFetchRejectsOldPageAndPreservesNewError() async throws {
        let f = try fixture()
        f.start()
        try await request(f, Self.session).respond(f.sessionJSON)
        try await request(f, BotNativeVerification.botListPath).respond(Self.bots)
        let oldPage = try await request(f, Self.messages("a"))
        f.model.select("bot-b")
        f.model.draft = "new conversation draft"
        let refreshFailed = expectation(description: "new conversation refresh failed")
        var observedFailure = false
        let observation = f.model.$error.sink { error in
            if case .refresh? = error, !observedFailure {
                observedFailure = true
                refreshFailed.fulfill()
            }
        }
        defer { observation.cancel() }
        // Same public callback used by the screen after selection changes.
        f.model.scheduleRefresh()
        try await request(f, BotNativeVerification.botListPath, index: 1).respond([:], status: 503)
        await fulfillment(of: [refreshFailed], timeout: 5)
        try oldPage.respond(Self.page("stale-a"))
        _ = try await request(f, Self.events) // start() has processed the old response

        XCTAssertEqual(f.model.selected, "bot-b")
        XCTAssertTrue(f.model.messages.isEmpty)
        XCTAssertEqual(f.model.draft, "new conversation draft")
        guard case .refresh? = f.model.error else { return XCTFail("old startup cleared the newer error") }
    }

    func testAlreadyCancelledRunCannotInvalidateStartedRunAndSubsequentSend() async throws {
        let f = try fixture()
        f.start()
        try await finishStartup(f)
        f.model.draft = "send from the surviving run"
        let gate = MainActorGate()
        var sendingTransitions: [Bool] = []
        let observation = f.model.$sending.dropFirst().sink { sendingTransitions.append($0) }
        defer { observation.cancel() }
        let cancelledInvocation = Task { @MainActor in
            await gate.wait()
            XCTAssertTrue(Task.isCancelled, "run must be invoked after cancellation, not race cancellation")
            await f.model.run()
        }
        defer { cancelledInvocation.cancel(); gate.release() }
        await fulfillment(of: [gate.entered], timeout: 5)
        // The cancellation-insensitive gate keeps run() from being entered until
        // the task's cancellation bit is set. No executor timing or sleep is used.
        cancelledInvocation.cancel()
        gate.release()
        await cancelledInvocation.value

        XCTAssertTrue(sendingTransitions.isEmpty, "a rejected run must not call stop() on the current run")
        XCTAssertEqual(f.model.selected, "bot-a")
        XCTAssertEqual(f.model.messages.map(\.id), ["ready-0"])
        XCTAssertEqual(f.model.draft, "send from the surviving run")
        XCTAssertNil(f.model.error)
        XCTAssertEqual(f.wire.count(path: Self.session), 1)
        XCTAssertEqual(f.wire.count(path: Self.events), 1)

        // Selection/messages alone survive stop(); a real successful POST and
        // refresh additionally prove that active state and credentials survived.
        f.model.beginSend()
        let send = try await request(f, Self.send, method: "POST")
        XCTAssertEqual(try send.jsonBody()["text"] as? String, "send from the surviving run")
        XCTAssertTrue(f.model.sending)
        let finished = expectation(description: "surviving run completed its send")
        var completed = false
        let completion = f.model.$sending.dropFirst().sink { sending in
            if !sending, !completed { completed = true; finished.fulfill() }
        }
        defer { completion.cancel() }
        try send.respond(["ok": true])
        try await request(f, BotNativeVerification.botListPath, index: 1).respond(Self.bots)
        try await request(f, Self.messages("a"), index: 1).respond(Self.page("surviving-run-send"))
        await fulfillment(of: [finished], timeout: 5)
        XCTAssertEqual(sendingTransitions, [true, false])
        XCTAssertEqual(f.model.messages.map(\.id), ["surviving-run-send"])
        XCTAssertEqual(f.model.draft, "")
        XCTAssertFalse(f.model.sending)
        XCTAssertNil(f.model.error)
        XCTAssertEqual(f.wire.count(path: Self.send, method: "POST"), 1)
    }

    func testRetryCancelsPendingSendAndLeavesFreshSendAndCleanupUsable() async throws {
        let f = try fixture()
        let firstRun = f.start()
        try await finishStartup(f)
        var sendingTransitions: [Bool] = []
        let observation = f.model.$sending.dropFirst().sink { sendingTransitions.append($0) }
        defer { observation.cancel() }
        f.model.draft = "old unconfirmed send"
        f.model.beginSend()
        let oldSend = try await request(f, Self.send, method: "POST")
        XCTAssertTrue(f.model.sending)

        // Retry recreates SwiftUI's .task(id:): cancel the prior run, then enter
        // run() again. Its stop() must retire the independent pending send task.
        firstRun.cancel()
        f.start()
        let verification = try await request(f, Self.session, index: 1)
        await fulfillment(of: [oldSend.stopped], timeout: 5)
        await firstRun.value // Its terminal generation-specific stop must spare the replacement.
        XCTAssertFalse(f.model.sending)
        XCTAssertEqual(f.model.draft, "old unconfirmed send")
        XCTAssertNil(f.model.error)
        f.model.draft = "new send after Retry"
        try verification.respond(f.sessionJSON)
        try await request(f, BotNativeVerification.botListPath, index: 1).respond(Self.bots)
        try await request(f, Self.messages("a"), index: 1).respond(Self.page("retry-ready"))
        _ = try await request(f, Self.events, index: 1)
        XCTAssertEqual(f.model.draft, "new send after Retry")
        XCTAssertNil(f.model.error)

        // Cancellation of the old run and startup of its replacement may each
        // reset sending before this point. Count only the new send's lifetime;
        // a late old-generation stop/defer must not publish into this interval.
        sendingTransitions.removeAll()
        f.model.beginSend()
        let freshSend = try await request(f, Self.send, method: "POST", index: 1)
        XCTAssertTrue(f.model.sending)
        XCTAssertEqual(try freshSend.jsonBody()["text"] as? String, "new send after Retry")
        XCTAssertEqual(try freshSend.jsonBody()["threadId"] as? String, "thread-a")
        let requestIdentity = f.model.latestRequest
        f.model.beginSend()
        XCTAssertEqual(f.model.latestRequest, requestIdentity, "a pending send still owns the send slot")

        let sent = expectation(description: "fresh send completed its refresh and cleanup")
        var completed = false
        let completion = f.model.$sending.dropFirst().sink { sending in
            if !sending, !completed { completed = true; sent.fulfill() }
        }
        defer { completion.cancel() }
        try freshSend.respond(["ok": true])
        try await request(f, BotNativeVerification.botListPath, index: 2).respond(Self.bots)
        try await request(f, Self.messages("a"), index: 2).respond(Self.page("after-fresh-send"))
        await fulfillment(of: [sent], timeout: 5)
        XCTAssertFalse(f.model.sending)
        XCTAssertEqual(f.model.draft, "")
        XCTAssertEqual(f.model.messages.map(\.id), ["after-fresh-send"])
        XCTAssertNil(f.model.error)
        XCTAssertEqual(sendingTransitions, [true, false])
        XCTAssertEqual(f.wire.count(path: Self.send, method: "POST"), 2)
        f.model.draft = "send slot released"
        f.model.beginSend()
        let finalSend = try await request(f, Self.send, method: "POST", index: 2)
        XCTAssertTrue(f.model.sending, "fresh completion must release the private send task slot")
        f.model.stop()
        await fulfillment(of: [finalSend.stopped], timeout: 5)
    }

    @MainActor private final class MainActorGate {
        let entered = XCTestExpectation(description: "cancelled invocation reached the gate before run")
        private var continuation: CheckedContinuation<Void, Never>?
        private var released = false

        func wait() async {
            guard !released else { return }
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                entered.fulfill()
            }
        }
        func release() {
            released = true
            let waiting = continuation
            continuation = nil
            waiting?.resume()
        }
    }

    @MainActor private final class Fixture {
        let root: URL
        let vaultKeys: LearningKeychainStore
        let nativeKeys: LearningKeychainStore
        let wire: Wire
        let model: NativeChatModel
        let sessionJSON: [String: Any]
        private var runs: [Task<Void, Never>] = []

        init() throws {
            let id = UUID().uuidString
            root = FileManager.default.temporaryDirectory.appendingPathComponent("native-chat-lifecycle-" + id)
            vaultKeys = LearningKeychainStore(service: "io.woowtech.assistant.chat-lifecycle.vault." + id)
            nativeKeys = LearningKeychainStore(service: "io.woowtech.assistant.chat-lifecycle.session." + id)
            wire = Wire(host: id.lowercased() + ".example.invalid")
            let sessionID = UUID().uuidString
            let environment = "synthetic-lifecycle-environment"
            sessionJSON = ["kind": "session", "via": "bearer", "id": sessionID,
                           "scopes": ["client"], "environmentId": environment]
            do {
                let store = BotWorkspaceStore(vault: EncryptedLearningFile(url: root.appendingPathComponent("workspace.vault"),
                                                                          keys: vaultKeys), nativeKeys: nativeKeys)
                var service = try BotServiceRecord(name: "Synthetic lifecycle service", address: "https://" + wire.host)
                service.nativePairing = true; service.nativeVerified = true
                // Install synthetic persisted input; run() still executes the real
                // BotNativeVerification.session and bindNativeEnvironment paths.
                let credential = try JSONSerialization.data(withJSONObject: [
                    "token": "omb_sess_" + String(repeating: "x", count: 43), "sessionID": sessionID,
                    "environmentID": environment
                ])
                try nativeKeys.insert(credential, id: service.profileID.uuidString)
                try store.change { try $0.registry.add(service) }
                let configuration = URLSessionConfiguration.ephemeral
                configuration.protocolClasses = [ChatLifecycleProtocol.self]
                model = NativeChatModel(service: service, workspace: store,
                                        httpForTesting: BotNativeHTTP(configuration: configuration))
            } catch {
                ChatLifecycleProtocol.unregister(host: wire.host)
                try? nativeKeys.removeAll(except: ""); try? vaultKeys.removeAll(except: "")
                try? FileManager.default.removeItem(at: root)
                throw error
            }
        }
        @discardableResult func start() -> Task<Void, Never> {
            let task = Task { await model.run() }
            runs.append(task)
            return task
        }
        func close() async {
            model.stop()
            runs.forEach { $0.cancel() }
            for run in runs { await run.value }
            ChatLifecycleProtocol.unregister(host: wire.host)
            do {
                try nativeKeys.removeAll(except: ""); try vaultKeys.removeAll(except: "")
                if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
            } catch { XCTFail("Could not clean isolated lifecycle fixture") }
        }
    }
}

private final class PendingRequest: @unchecked Sendable {
    let stopped = XCTestExpectation(description: "held URLProtocol request cancelled")
    private let loader: URLProtocol
    private let body: Data?
    private let queue = DispatchQueue(label: "BotNativeChatLifecycleTests.response")
    private var ended = false

    init(loader: URLProtocol, body: Data?) { self.loader = loader; self.body = body }
    func respond(_ json: [String: Any], status: Int = 200) throws {
        let data = try JSONSerialization.data(withJSONObject: json)
        queue.async {
            guard !self.ended else { return }
            self.ended = true
            let response = HTTPURLResponse(url: self.loader.request.url!, statusCode: status, httpVersion: nil,
                                           headerFields: ["Content-Type": "application/json"])!
            self.loader.client?.urlProtocol(self.loader, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.loader.client?.urlProtocol(self.loader, didLoad: data)
            self.loader.client?.urlProtocolDidFinishLoading(self.loader)
        }
    }
    func cancel() {
        queue.async {
            guard !self.ended else { return }
            self.ended = true
            self.stopped.fulfill()
        }
    }
    func jsonBody() throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(body)) as? [String: Any])
    }
}

private final class Wire: @unchecked Sendable {
    let host: String
    private let lock = NSLock()
    private var requests: [String: [PendingRequest]] = [:]
    private var loaders: [ObjectIdentifier: PendingRequest] = [:]
    private var waiting: [String: [(Int, XCTestExpectation)]] = [:]

    init(host: String) { self.host = host; ChatLifecycleProtocol.register(self) }
    private func key(_ method: String, _ path: String) -> String { method + " " + path }
    func watch(method: String, path: String, index: Int) -> XCTestExpectation {
        let result = XCTestExpectation(description: "\(method) \(path) request \(index)")
        lock.lock()
        let key = key(method, path)
        let arrived = (requests[key]?.count ?? 0) > index
        if !arrived { waiting[key, default: []].append((index, result)) }
        lock.unlock()
        if arrived { result.fulfill() }
        return result
    }
    func request(method: String, path: String, index: Int) -> PendingRequest? {
        lock.lock(); defer { lock.unlock() }
        let list = requests[key(method, path)] ?? []
        return list.indices.contains(index) ? list[index] : nil
    }
    func count(path: String, method: String = "GET") -> Int {
        lock.lock(); defer { lock.unlock() }; return requests[key(method, path)]?.count ?? 0
    }
    func start(_ loader: URLProtocol, body: Data?) {
        let url = loader.request.url!
        let key = key(loader.request.httpMethod ?? "GET", url.path + (url.query.map { "?" + $0 } ?? ""))
        let request = PendingRequest(loader: loader, body: body)
        lock.lock()
        requests[key, default: []].append(request)
        loaders[ObjectIdentifier(loader)] = request
        let count = requests[key]!.count
        let ready = (waiting[key] ?? []).filter { $0.0 < count }
        waiting[key] = (waiting[key] ?? []).filter { $0.0 >= count }
        lock.unlock()
        ready.forEach { $0.1.fulfill() }
    }
    func stop(_ loader: URLProtocol) {
        lock.lock(); let request = loaders[ObjectIdentifier(loader)]; lock.unlock()
        request?.cancel()
    }
}

/// Per-instance UUID routing; even an unexpected host is intercepted and fails
/// locally. No test request can fall through to an actual service.
private final class ChatLifecycleProtocol: URLProtocol {
    private struct WeakWire { weak var value: Wire? }
    private static let lock = NSLock()
    private static var wires: [String: WeakWire] = [:]
    static func register(_ wire: Wire) { lock.lock(); wires[wire.host] = WeakWire(value: wire); lock.unlock() }
    static func unregister(host: String) { lock.lock(); wires.removeValue(forKey: host); lock.unlock() }
    private static func wire(for request: URLRequest) -> Wire? {
        lock.lock(); defer { lock.unlock() }; return wires[request.url?.host ?? ""]?.value
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let wire = Self.wire(for: request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)); return
        }
        var body = request.httpBody
        if body == nil, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var bytes = Data(), buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                bytes.append(contentsOf: buffer.prefix(count))
            }
            body = bytes
        }
        wire.start(self, body: body)
    }
    override func stopLoading() { Self.wire(for: request)?.stop(self) }
}
#endif

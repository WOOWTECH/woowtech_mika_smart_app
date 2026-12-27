#if PROFILE_CHAT_APP_STANDALONE || canImport(WoowAssistant)
import AssistantBrowser
import AssistantMemory
import AssistantModels
import AssistantMCP
import AssistantPersistence
import AssistantSkills
import Combine
import Foundation
#if !PROFILE_CHAT_APP_STANDALONE
import XCTest
@testable import WoowAssistant
#endif

// Compile alongside unchanged App sources using check_profile_chat_app.py.
// Only external model replies and key stores are synthetic. No production
// defaults, Keychain, network, view automation, or private OS APIs are used.
private struct CheckFailure: Error { let check: String }

private final class SyntheticKeys: LearningKeyStore {
    var values: [String: Data] = [:]
    var failReads = false
    func read(id: String) throws -> Data? {
        if failReads { throw LearningFileError.unavailable }
        return values[id]
    }
    func insert(_ key: Data, id: String) throws { values[id] = key }
    func remove(id: String) throws { values.removeValue(forKey: id) }
    func removeAll(except id: String) throws { values = values.filter { $0.key == id } }
}

private final class SyntheticCredentials: ModelCredentialStoring {
    private var values: [String: String] = [:]
    func read(account: String) throws -> String? { values[account] }
    func insert(_ key: String, account: String) throws { values[account] = key }
    func remove(account: String) throws { values.removeValue(forKey: account) }
    func removeAll() throws { values = [:] }
}

private actor ModelGate {
    private var released = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    // Intentionally lets a model response arrive AFTER cancellation. The actual
    // ChatSession must reject it; the test then joins that original App task.
    func wait() async {
        await withCheckedContinuation { continuation in
            if released { continuation.resume() } else { waiters.append(continuation) }
        }
    }
    func release() {
        released = true
        let pending = waiters; waiters = []
        for waiter in pending { waiter.resume() }
    }
}

private actor ScriptedModel: ChatModelClient {
    struct Response: Sendable {
        let text: String?
        let gate: ModelGate?
        init(_ text: String?, gate: ModelGate? = nil) { self.text = text; self.gate = gate }
    }
    private let responses: [Response]
    private(set) var requests: [[ModelMessage]] = []
    init(_ responses: [Response]) { self.responses = responses }
    func complete(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String) async throws -> String {
        let index = requests.count
        requests.append(messages)
        guard index < responses.count else { throw CheckFailure(check: "Unexpected extra model request") }
        let response = responses[index]
        if let gate = response.gate { await gate.wait() }
        guard let text = response.text else { throw URLError(.networkConnectionLost) }
        return text
    }
}
extension ScriptedModel: ReferenceDispatchBoundChatModelClient {
    func complete(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String,
                  onDispatch: @escaping @Sendable () -> Void) async throws -> String {
        onDispatch() // Synthetic in-process request, never a real transport.
        return try await complete(messages: messages, configuration: configuration, apiKey: apiKey)
    }
}

/// Separate gates model the producer before and after its dispatch event.
/// Waiting deliberately ignores cancellation so tests can observe lease ownership.
private actor BoundedCompleteProbe: ReferenceDispatchBoundChatModelClient {
    let before = ModelGate(), after = ModelGate()
    let failBeforeDispatch: Bool
    private(set) var entered = 0, dispatched = 0, finished = 0
    private(set) var lastMessages: [ModelMessage] = []
    init(failBeforeDispatch: Bool = false) { self.failBeforeDispatch = failBeforeDispatch }
    func complete(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String) async throws -> String {
        try await complete(messages: messages, configuration: configuration, apiKey: apiKey, onDispatch: {})
    }
    func complete(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String,
                  onDispatch: @escaping @Sendable () -> Void) async throws -> String {
        entered += 1; lastMessages = messages
        defer { finished += 1 }
        await before.wait()
        try Task.checkCancellation()
        if failBeforeDispatch { throw URLError(.cannotConnectToHost) }
        dispatched += 1; onDispatch()
        await after.wait()
        return #"{"action":"finish","answer":"synthetic"}"#
    }
}

private final class BoundedStreamProbe: StructuredStreamingChatModelClient, ReferenceDispatchBoundStreamingChatModelClient, @unchecked Sendable {
    let before = ModelGate(), after = ModelGate()
    let failBeforeDispatch: Bool
    private let lock = NSLock()
    private var counters = (entered: 0, dispatched: 0, finished: 0)
    init(failBeforeDispatch: Bool = false) { self.failBeforeDispatch = failBeforeDispatch }
    var state: (entered: Int, dispatched: Int, finished: Int) { lock.lock(); defer { lock.unlock() }; return counters }
    private func record(_ change: (inout (entered: Int, dispatched: Int, finished: Int)) -> Void) {
        lock.lock(); defer { lock.unlock() }; change(&counters)
    }
    func complete(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String) async throws -> String {
        throw CheckFailure(check: "stream probe must not downgrade")
    }
    func complete(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String,
                  onDispatch: @escaping @Sendable () -> Void) async throws -> String {
        throw CheckFailure(check: "stream probe must not downgrade")
    }
    func stream(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String) -> AsyncThrowingStream<String, Error> {
        stream(messages: messages, configuration: configuration, apiKey: apiKey, onDispatch: {}, onProducerFinished: {})
    }
    func stream(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String,
                onDispatch: @escaping @Sendable () -> Void,
                onProducerFinished: @escaping @Sendable () -> Void) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let producer = Task {
                self.record { $0.entered += 1 }
                await self.before.wait()
                do {
                    try Task.checkCancellation()
                    if self.failBeforeDispatch { throw URLError(.cannotConnectToHost) }
                    onDispatch(); self.record { $0.dispatched += 1 }
                    await self.after.wait()
                    continuation.yield(#"{"action":"finish","answer":"synthetic"}"#)
                    onProducerFinished(); self.record { $0.finished += 1 }; continuation.finish()
                } catch {
                    onProducerFinished(); self.record { $0.finished += 1 }; continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { @Sendable _ in producer.cancel() }
        }
    }
}

private struct SyntheticMCPEndpoint: MCPEndpointStoring {
    func load() throws -> URL? { URL(string: "https://mcp-learning.example.invalid/fixture") }
    func save(endpoint: String) throws { throw MCPSettingsError.invalidEndpoint }
    func remove() throws {}
}

/// Actual MCPSession discovery/selection and runner dispatch; only the external
/// transport is synthetic. It cannot edit learning data or approve proposals.
private actor LearningMCPServer: MCPDiscovering {
    private(set) var calls: [JSONValue] = []
    private(set) var reads: [String] = []
    private let resultText: String
    private let resourcesEnabled: Bool
    init(resultText: String = "Actual synthetic server result", resourcesEnabled: Bool = false) {
        self.resultText = resultText; self.resourcesEnabled = resourcesEnabled
    }
    func initialize() async throws -> MCPServerInfo {
        MCPServerInfo(protocolVersion: "2025-03-26", capabilities: resourcesEnabled ? ["tools", "resources"] : ["tools"])
    }
    func listTools() async throws -> [MCPTool] {
        [MCPTool(name: "synthetic_read", inputSchema: .object(["type": .string("object")]))]
    }
    func listResources() async throws -> [MCPResource] {
        resourcesEnabled ? [MCPResource(uri: "fixture://synthetic", name: "synthetic")] : []
    }
    func callAuthorizedTool(name: String, arguments: JSONValue) async throws -> JSONValue {
        try Task.checkCancellation()
        guard name == "synthetic_read" else { throw MCPError.invalidRequest }
        calls.append(arguments)
        return .object(["isError": .bool(false), "content": .array([
            .object(["type": .string("text"), "text": .string(resultText)])])])
    }
    func readResource(uri: String) async throws -> JSONValue {
        try Task.checkCancellation()
        guard resourcesEnabled && uri == "fixture://synthetic" else { throw MCPError.invalidRequest }
        reads.append(uri)
        return .object(["contents": .array([.object(["uri": .string(uri), "text": .string(resultText)])])])
    }
    func cancel() async {}
}

/// A handshake that waits for the test: a server slower than the request's budget.
private actor SlowMCPServer: MCPDiscovering {
    let gate = ModelGate()
    func initialize() async throws -> MCPServerInfo {
        await gate.wait()
        return .init(protocolVersion: "2025-03-26", capabilities: ["tools"])
    }
    func listTools() async throws -> [MCPTool] { [.init(name: "slow_read", inputSchema: .object(["type": .string("object")]))] }
    func listResources() async throws -> [MCPResource] { [] }
    func callAuthorizedTool(name: String, arguments: JSONValue) async throws -> JSONValue { throw MCPError.invalidRequest }
    func readResource(uri: String) async throws -> JSONValue { throw MCPError.invalidRequest }
    func cancel() async {}
}

/// Resources only, in server order. Nothing is read in discovery.
private actor ListedResourcesMCPServer: MCPDiscovering {
    let resources: [MCPResource]
    init(_ resources: [MCPResource]) { self.resources = resources }
    func initialize() async throws -> MCPServerInfo { .init(protocolVersion: "2025-03-26", capabilities: ["resources"]) }
    func listTools() async throws -> [MCPTool] { [] }
    func listResources() async throws -> [MCPResource] { resources }
    func callAuthorizedTool(name: String, arguments: JSONValue) async throws -> JSONValue { throw MCPError.invalidRequest }
    func readResource(uri: String) async throws -> JSONValue { throw MCPError.invalidRequest }
    func cancel() async {}
}

/// Holds the actual async executor open even after cancellation. A returned
/// method has no detached producer, matching the MCPDiscovering contract.
private actor GatedMCPServer: MCPDiscovering {
    let gate = ModelGate()
    let fail: Bool
    private(set) var entered = 0, sent = 0, finished = 0
    init(fail: Bool = false) { self.fail = fail }
    func initialize() async throws -> MCPServerInfo { .init(protocolVersion: "2025-03-26", capabilities: ["tools", "resources"]) }
    func listTools() async throws -> [MCPTool] { [.init(name: "synthetic_read", inputSchema: .object(["type": .string("object")]))] }
    func listResources() async throws -> [MCPResource] { [.init(uri: "fixture://synthetic", name: "synthetic")] }
    func callAuthorizedTool(name: String, arguments: JSONValue) async throws -> JSONValue { try await execute(resource: false) }
    func readResource(uri: String) async throws -> JSONValue { try await execute(resource: true) }
    private func execute(resource: Bool) async throws -> JSONValue {
        entered += 1
        defer { finished += 1 }
        await gate.wait()
        try Task.checkCancellation()
        if fail { throw MCPError.invalidResponse }
        sent += 1
        return resource ? .object(["contents": .array([])]) : .object(["isError": .bool(false), "content": .array([])])
    }
    func cancel() async {}
}

#if DEBUG
// Observation only: all responses still come from the actual App UI fixture.
private actor RecordingUIModel: ChatModelClient {
    private let client = UITestChatModelClient()
    private(set) var requests: [[ModelMessage]] = []
    func complete(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String) async throws -> String {
        requests.append(messages)
        return try await client.complete(messages: messages, configuration: configuration, apiKey: apiKey)
    }
}
extension RecordingUIModel: ReferenceDispatchBoundChatModelClient {
    func complete(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String,
                  onDispatch: @escaping @Sendable () -> Void) async throws -> String {
        onDispatch()
        return try await complete(messages: messages, configuration: configuration, apiKey: apiKey)
    }
}
#endif

@MainActor private final class Environment {
    let root: URL
    let file: URL
    let keys = SyntheticKeys()
    let defaultsName = "io.woowtech.profile-chat-check." + UUID().uuidString
    let defaults: UserDefaults
    let store: LearningStore
    let repository: ModelSettingsRepository

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("woow-profile-chat-" + UUID().uuidString)
        file = root.appendingPathComponent("learning.vault")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defaults = UserDefaults(suiteName: defaultsName)!
        repository = ModelSettingsRepository(defaults: defaults, credentials: SyntheticCredentials())
        _ = try repository.save(baseURL: "https://profile-check.example.invalid/v1", model: "synthetic", newKey: "synthetic-not-a-key")
        store = LearningStore(vault: EncryptedLearningFile(url: file, keys: keys))
        guard store.available, store.updatePreferences({ $0.useMemory = true; $0.autoRemember = false }) else {
            throw CheckFailure(check: "Create isolated real encrypted store")
        }
    }
    func close() throws {
        defaults.removePersistentDomain(forName: defaultsName)
        try FileManager.default.removeItem(at: root)
    }
    func reopen() -> LearningStore { LearningStore(vault: EncryptedLearningFile(url: file, keys: keys)) }
    func bytes() throws -> Data { try Data(contentsOf: file) }
    func session(_ client: any ChatModelClient) -> ChatSession {
        ChatSession(learning: store, repository: repository, client: client)
    }
    // Real atomic file replacement failure; never changes the production writer.
    func blockWrite() throws {
        try FileManager.default.moveItem(at: file, to: root.appendingPathComponent("saved.vault"))
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
    }
    func restoreWrite() throws {
        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: root.appendingPathComponent("saved.vault"), to: file)
    }
}

#if PROFILE_CHAT_APP_STANDALONE
@main
#endif
private enum CheckProfileChatApp {
    @MainActor static var assertions = 0
    @MainActor static var groups: [String: Int] = [:]
    @MainActor static var longChatObservation: [String: Int] = [:]
    static let text = "Prefer jasmine tea"
    static let utterance = "Please remember Prefer jasmine tea"
    static let proposal = #"{"action":"profile_edit","arguments":{"op":"add","text":"Prefer jasmine tea","quote":"Please remember Prefer jasmine tea"}}"#
    static let finished = #"{"action":"finish","answer":"Synthetic answer after commit"}"#

    @MainActor static func check(_ condition: @autoclosure () throws -> Bool, _ name: String) throws {
        assertions += 1
        if try !condition() { throw CheckFailure(check: name) }
    }
    /// Like the Play build the question is in the conversation from the moment
    /// it is sent and the input bar empties; a turn without an answer ends as
    /// 沒有完成 (with its reason) or 已停止。
    @MainActor static func ended(_ session: ChatSession, _ outcome: ArchivedConversationTurn.Outcome) -> Bool {
        session.entries.last?.role == "assistant" && session.entries.last?.outcome == outcome
    }
    @MainActor static func until(_ name: String, _ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !(await condition()) {
            guard ContinuousClock.now < deadline else { throw CheckFailure(check: name + " did not reach state") }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
    }
    @MainActor static func task(_ session: ChatSession) throws -> Task<Void, Never> {
        // Read-only observation of the exact private App Task, so cancellation
        // checks wait for late completion rather than only isSubmitting=false.
        guard let task = Mirror(reflecting: session).children.first(where: { $0.label == "request" })?.value as? Task<Void, Never> else {
            throw CheckFailure(check: "Observe original ChatSession request task")
        }
        return task
    }
    @MainActor static func start(_ session: ChatSession, draft: String = utterance) throws -> Task<Void, Never> {
        session.draft = draft
        try check(session.canSend, "Synthetic settings load through real initializer")
        session.send()
        return try task(session)
    }
    /// Like the Play build, learning data changed while a reply is pending
    /// never stops it, whether the user or the model's own tool changed it.
    @MainActor static func sameStoreChangesKeepReplies() async throws {
        for mcp in [false, true] {
            for change in ["delete", "replace", "add", "memory", "skills"] {
                let env = try Environment(); defer { try? env.close() }
                try check(env.store.mutateProfile { try $0.add(text: "Private synthetic preference") }, "seed profile for same-store race")
                let model = ScriptedModel([.init(finished)]), session = env.session(model)
                let connection = mcp ? try await connectedMCP(LearningMCPServer()) : nil
                defer { connection?.disconnect() }
                let running = try connection.map { try startMCP(session, connection: $0, draft: "synthetic question") }
                    ?? start(session, draft: "synthetic question")
                switch change {
                case "delete": try check(env.store.deleteProfileReference(segment: "Private synthetic preference"), "delete same-store profile")
                case "replace": try check(env.store.replaceProfileReference(segment: "Private synthetic preference", replacement: "changed"), "replace same-store profile")
                case "add": try check(env.store.mutateProfile { try $0.add(text: "Another synthetic record") }, "add same-store profile")
                case "memory": try check(env.store.mutateMemory { _ = try $0.add(kind: .fact, content: "Synthetic concurrent record") }, "change same-store memory")
                default: try check(env.store.mutateSkills { _ in }, "change same-store skill generation")
                }
                await running.value
                let requests = await model.requests
                try check(requests.count == 1 && session.entries.last?.content == "Synthetic answer after commit"
                          && session.draft.isEmpty && session.chatError == nil,
                          "a same-store change does not stop the reply: \(mcp) \(change)")
            }
        }
        for change in ["delete", "replace", "add", "memory", "cancel"] {
            let env = try Environment(); defer { try? env.close() }
            try check(env.store.mutateProfile { try $0.add(text: "Private synthetic preference") }, "seed multi-round profile")
            let server = LearningMCPServer(), connection = try await connectedMCP(server)
            defer { connection.disconnect() }
            let secondRead = #"{"action":"call_tool","name":"mcp_00000000__synthetic_read","arguments":{"round":2}}"#
            let model = ScriptedModel([.init(remoteRead), .init(secondRead), .init(finished)])
            let session = env.session(model)
            // Change the context at the second dispatch intent.
            var changed = false
            let subscription = session.$mcpActivity.sink { message in
                guard !changed, message?.contains("MCP 嘗試呼叫 2 次") == true else { return }
                // Set the latch before cancel(), whose publications can reenter.
                changed = true
                switch change {
                case "delete": changed = env.store.deleteProfileReference(segment: "Private synthetic preference")
                case "replace": changed = env.store.replaceProfileReference(segment: "Private synthetic preference", replacement: "changed")
                case "add": changed = env.store.mutateProfile { try $0.add(text: "Another synthetic record") }
                case "memory": changed = env.store.mutateMemory { _ = try $0.add(kind: .fact, content: "Synthetic concurrent record") }
                default: session.cancel()
                }
            }
            defer { subscription.cancel() }
            let running = try startMCP(session, connection: connection, draft: "synthetic question")
            await running.value
            let after = await model.requests, calls = await server.calls
            try check(changed, "\(change) happened at the second dispatch")
            try check(after.allSatisfy { $0.contains { $0.content.contains("Private synthetic preference") } },
                      "every model request keeps the context captured at send")
            if change == "cancel" {
                try check(after.count == 2 && calls.count == 1 && ended(session, .cancelled) && session.draft.isEmpty,
                          "an explicit cancel still stops before the second dispatch and leaves 已停止。")
            } else {
                try check(after.count == 3 && calls.count == 2 && session.entries.last?.content == "Synthetic answer after commit"
                          && session.draft.isEmpty && session.chatError == nil,
                          "the multi-round turn continues and publishes after \(change)")
            }
        }
        for mcp in [false, true] {
            let env = try Environment(); defer { try? env.close() }
            try check(env.store.mutateProfile { try $0.add(text: "Private synthetic preference") }, "seed reentrant edit")
            let model = ScriptedModel([.init(proposal), .init(finished)]), session = env.session(model)
            let connection = mcp ? try await connectedMCP(LearningMCPServer()) : nil
            defer { connection?.disconnect() }
            var removed = false
            let subscription = session.$profileReceipt.compactMap { $0 }.sink { _ in
                removed = env.store.deleteProfileReference(segment: "Private synthetic preference")
            }
            defer { subscription.cancel() }
            let running = try connection.map { try startMCP(session, connection: $0) } ?? start(session)
            await running.value
            let requests = await model.requests
            try check(removed && requests.count == 2 && session.profileReceipt?.applied == true
                      && session.entries.last?.content == "Synthetic answer after commit" && session.chatError == nil,
                      "a deletion during the model's own profile_edit does not stop the reply")
            try check(env.reopen().profile.snapshot().entries.map(\.text) == [text] && session.draft.isEmpty,
                      "the deletion and the applied addition both stay durable")
        }
    }
    #if DEBUG
    @MainActor static func mcpHeldCallKeepsMemoryWritable() async throws {
        let args = ["app", "-UITestMode", "-UITestNamespace", UUID().uuidString,
                    "-UITestMCPFixture", "-UITestMCPLeaseHold"]
        try check(UITestMCPLeaseControl.enabled(arguments: args), "fixture requires valid isolated UI mode")
        try check(!UITestMCPLeaseControl.enabled(arguments: args.filter { $0 != "-UITestMCPFixture" }), "fixture rejects missing MCP mode")
        try check(!UITestMCPLeaseControl.enabled(arguments: args + ["-LiveModelUITest"]), "fixture rejects live mode")
        try check(!UITestMCPLeaseControl.enabled(arguments: args + ["-UITestMCPLeaseHold"]), "fixture rejects duplicate flag")
        let env = try Environment(); defer { try? env.close() }
        let fixture = UITestMCPFixture(arguments: args)
        let connection = MCPSession(repository: SyntheticMCPEndpoint(), clientFactory: { _ in fixture })
        connection.connect()
        defer { connection.disconnect() }
        try await until("fixture discovery") { !connection.isBusy }
        try check(connection.phase == .connected, "actual fixture discovery completes")
        connection.selectTool("fixture_echo", enabled: true)
        let command = #"{"action":"call_tool","name":"mcp_00000000__fixture_echo","arguments":{"text":"hello"}}"#
        let model = ScriptedModel([.init(command), .init(finished)]), session = env.session(model)
        let running = try startMCP(session, connection: connection)
        try await until("fixture holds actual executor with no approval") { UITestMCPLeaseControl.shared.isHolding }
        // Like the Play build, a held MCP call does not lock learning data.
        try check(env.store.updatePreferences { $0.useMemory = false }, "the memory switch saves while the executor is held")
        try check(!env.reopen().memory.preferences.useMemory, "the change is encrypted and durable")
        UITestMCPLeaseControl.shared.release()
        await running.value
        try check(session.mcpSteps.count == 1 && session.entries.count == 2 && session.chatError == nil,
                  "the held turn still finishes after the change")
        let wait = Task { @MainActor in try await UITestMCPLeaseControl.shared.wait() }
        try await until("fixture cancellation gate") { UITestMCPLeaseControl.shared.isHolding }
        wait.cancel()
        do { try await wait.value; throw CheckFailure(check: "cancelled fixture must throw") }
        catch is CancellationError { }
        try check(!UITestMCPLeaseControl.shared.isHolding, "fixture cancellation releases continuation")
    }
    #endif

    @MainActor static func mcpCallsSurviveLearningChanges() async throws {
        let resourceCommand = #"{"action":"read_resource","uri":"fixture://synthetic"}"#
        // Change learning data at the precise .executing event, for both
        // operations and both same-store and peer-store writes. Like the Play
        // build, only an explicit cancel stops the dispatch.
        for resource in [false, true] {
            for change in ["same", "peer", "cancel"] {
                let env = try Environment(); defer { try? env.close() }
                try check(env.store.mutateProfile { try $0.add(text: "Private synthetic preference") }, "seed post-event profile")
                let peer = env.reopen(), server = LearningMCPServer(resourcesEnabled: true)
                let connection = try await connectedMCP(server)
                defer { connection.disconnect() }
                let model = ScriptedModel([.init(resource ? resourceCommand : remoteRead), .init(finished)])
                let session = env.session(model)
                var changed = false
                let subscription = session.$mcpActivity.sink { message in
                    guard !changed, message?.contains("MCP 嘗試呼叫 1 次") == true else { return }
                    // Set the latch before cancel(), whose publications can reenter.
                    changed = true
                    if change == "same" { changed = env.store.deleteProfileReference(segment: "Private synthetic preference") }
                    else if change == "peer" { changed = peer.updatePreferences { $0.useMemory = false } }
                    else { session.cancel() }
                }
                defer { subscription.cancel() }
                let running = try startMCP(session, connection: connection, draft: "synthetic question")
                await running.value
                let calls = await server.calls, reads = await server.reads, requests = await model.requests
                try check(changed, "post-event \(change) happened")
                if change == "cancel" {
                    try check(calls.isEmpty && reads.isEmpty && requests.count == 1
                              && session.draft.isEmpty && ended(session, .cancelled),
                              "an explicit cancel still prevents the dispatch and leaves 已停止。")
                } else {
                    try check((resource ? reads.count : calls.count) == 1 && requests.count == 2
                              && session.entries.count == 2 && session.draft.isEmpty && session.chatError == nil,
                              "post-event \(change) does not stop the \(resource ? "resource" : "tool") dispatch")
                }
                if change == "same" { try check(env.reopen().profile.snapshot().entries.isEmpty, "same-store deletion remains durable") }
                if change == "peer" { try check(!env.reopen().memory.preferences.useMemory, "peer disable remains durable") }
            }
        }
        // A producer may suspend before actual dispatch and ignore cancellation.
        // Learning data stays writable from both instances while it runs.
        for resource in [false, true] {
            for mode in ["success", "failure", "cancel"] {
                let env = try Environment(); defer { try? env.close() }
                try check(env.store.mutateProfile { try $0.add(text: "Private synthetic preference") }, "seed in-flight profile")
                let server = GatedMCPServer(fail: mode == "failure")
                let connection = try await connectedMCP(server)
                defer { connection.disconnect() }
                // An empty result from an untrusted tool is a possible change. Android asks once
                // for verification before accepting the answer; resource reads do not need it.
                let model = ScriptedModel([.init(resource ? resourceCommand : remoteRead), .init(finished), .init(finished)])
                let session = env.session(model), running = try startMCP(session, connection: connection, draft: "synthetic question")
                try await until("executor entered with no approval") { await server.entered == 1 }
                if mode == "cancel" { session.cancel() }
                try check(env.store.deleteProfileReference(segment: "Private synthetic preference"), "same-store write succeeds during executor")
                let peer = env.reopen()
                try check(peer.available && peer.updatePreferences { $0.useMemory = false }, "a peer store can write during executor")
                let sentBefore = await server.sent
                try check(sentBefore == 0, "producer has not sent while gate remains closed")
                await server.gate.release()
                await running.value
                try await until("executor returned") { await server.finished == 1 }
                let sent = await server.sent, requests = await model.requests
                try check(sent == (mode == "success" ? 1 : 0), "\(mode) executor dispatch count")
                let reopened = env.reopen()
                try check(reopened.profile.snapshot().entries.isEmpty && !reopened.memory.preferences.useMemory,
                          "both writes made during the executor are durable")
                if mode == "success" {
                    let expectedCalls = resource ? 2 : 3
                    try check(requests.count == expectedCalls && session.entries.count == 2 && session.chatError == nil,
                              "the turn completes after the changes (requests=\(requests.count), entries=\(session.entries.count), error=\(session.chatError != nil))")
                    if !resource {
                        try check(requests.last?.last?.content.contains("result of the last action has not been read") == true,
                                  "an unread untrusted tool result prompts one verification before the answer")
                    }
                } else if mode == "failure" {
                    // Like Android, a failed request goes back to the model as an error result.
                    try check(requests.count == 2 && session.mcpSteps.count == 1 && session.mcpSteps[0].isError
                              && session.entries.count == 2 && session.draft.isEmpty,
                              "failure emits no invented result; the model answers from the error")
                } else {
                    try check(requests.count == 1 && ended(session, .cancelled) && session.draft.isEmpty,
                              "\(mode) emits no invented result and ends without an answer")
                }
            }
        }
    }
    /// Like the Play build, a change to learning data, here from a second
    /// store instance, never stops or hides a chat reply. Only the memory
    /// extraction after the reply stays bound to what it read.
    @MainActor static func chatRepliesIgnoreLearningChanges() async throws {
        for mcp in [false, true] {
            let env = try Environment(); defer { try? env.close() }
            try check(env.store.mutateProfile { try $0.add(text: "Private synthetic preference") }, "seed private context")
            let peer = env.reopen(), model = ScriptedModel([.init(finished)]), session = env.session(model)
            let connection = mcp ? try await connectedMCP(LearningMCPServer()) : nil
            defer { connection?.disconnect() }
            let running = try connection.map { try startMCP(session, connection:$0, draft:"synthetic question") }
                ?? start(session, draft:"synthetic question")
            try check(peer.updatePreferences { $0.useMemory = false }, "peer turns memory off before dispatch")
            await running.value
            let count = await model.requests.count
            try check(count == 1 && session.entries.count == 2 && session.draft.isEmpty && session.chatError == nil,
                      "an ordinary or MCP reply still dispatches and publishes after the change")
        }
        do {
            let env=try Environment(); defer { try? env.close() }
            try check(env.store.mutateProfile { try $0.add(text:"Private synthetic preference") }, "publication fixture saves profile")
            let peer=env.reopen(), session=env.session(ScriptedModel([.init(finished)]))
            var peerSaveAfterPublication = false
            let observation = session.$isSubmitting.dropFirst().sink { submitting in
                if !submitting { peerSaveAfterPublication = peer.updatePreferences { $0.useMemory = false } }
            }
            let running=try start(session,draft:"synthetic question"); await running.value
            withExtendedLifetime(observation) {}
            try check(peerSaveAfterPublication && session.entries.count == 2,
                      "reply is published before completion observers, which can save")
        }
        do {
            let env=try Environment(); defer { try? env.close() }
            try check(env.store.mutateProfile { try $0.add(text:"Private synthetic preference") }, "pre-stream race saves profile")
            let peer=env.reopen(), probe=BoundedStreamProbe(), session=env.session(probe)
            let running=try start(session,draft:"synthetic question")
            try check(peer.updatePreferences { $0.useMemory = false }, "peer disables before stream producer starts")
            try await until("stream producer still starts") { probe.state.entered == 1 }
            await probe.before.release(); await probe.after.release()
            await running.value
            try check(probe.state.dispatched == 1 && session.entries.count == 2, "the stream still dispatches and publishes")
        }
        // Learning data stays writable while a structured or plain stream
        // producer runs; cancellation or failure still publishes nothing.
        for (plain, cancel) in [(false, true), (true, true), (false, false), (true, false)] {
            let env = try Environment(); defer { try? env.close() }
            if plain {
                try check(env.store.updatePreferences { $0.useMemory = false }, "plain fixture disables memory")
                let skill = """
                ---
                name: reference-guide
                description: reference guide
                ---
                ## Entry
                Reference page.
                ## Steps
                Read reference.
                ## Pitfalls
                Missing evidence.
                ## Success criteria
                Grounded answer.
                ## When to stop
                Ask the user.
                """
                try check(env.store.mutateSkills { state in
                    let draft = try state.importMarkdown(skill, availableToolNames: [])
                    _ = try state.approveDraft(id:draft.id, availableToolNames: [])
                }, "plain fixture saves personal skill")
                try check(env.store.contextMessages(for:"reference guide").contains { $0.content.contains("reference-guide") },
                          "plain fixture includes a personal reference")
            } else {
                try check(env.store.mutateProfile { try $0.add(text:"Private synthetic preference") }, "stream fixture saves profile")
            }
            let peer=env.reopen(), probe=BoundedStreamProbe(failBeforeDispatch:!cancel), session=env.session(probe)
            let running=try start(session,draft:"reference guide")
            try await until("stream producer entered") { probe.state.entered == 1 }
            try check(peer.updatePreferences { $0.autoRemember.toggle() }, "a peer can write while the stream producer runs")
            if cancel { session.cancel() }
            await probe.before.release()
            try await until("cancelled stream producer finished") { probe.state.finished == 1 }
            await running.value
            try check(probe.state.dispatched == 0 && ended(session, cancel ? .cancelled : .failed),
                      "cancelled or failed stream never dispatches or publishes")
        }
        // A model response arriving after a peer's post-dispatch change is
        // still published.
        do {
            let env=try Environment(); defer { try? env.close() }
            try check(env.store.mutateProfile { try $0.add(text:"Private synthetic preference") }, "late response fixture saves profile")
            let peer=env.reopen(), probe=BoundedStreamProbe(), session=env.session(probe)
            let running=try start(session,draft:"synthetic question")
            try await until("late stream entered") { probe.state.entered == 1 }
            await probe.before.release()
            try await until("late stream dispatched") { probe.state.dispatched == 1 }
            try check(peer.updatePreferences { $0.useMemory = false }, "peer change allowed after dispatch")
            await probe.after.release(); await running.value
            try check(session.entries.count == 2 && session.draft.isEmpty, "the late stream result is published")
        }
        for fail in [false, true] {
            let env=try Environment(); defer { try? env.close() }
            try check(env.store.mutateProfile { try $0.add(text:"Private synthetic preference") }, "complete fixture saves profile")
            let peer=env.reopen(), probe=BoundedCompleteProbe(failBeforeDispatch:fail), session=env.session(probe)
            let running=try start(session,draft:"synthetic question")
            try await until("complete producer entered") { await probe.entered == 1 }
            try check(peer.updatePreferences { $0.useMemory = false }, "a peer can write while the complete producer runs")
            if !fail { session.cancel() }
            await probe.before.release(); await probe.after.release(); await running.value
            let sent=await probe.dispatched, done=await probe.finished
            try check(sent == 0 && done == 1 && ended(session, fail ? .failed : .cancelled), "cancel or failure never dispatches or publishes")
        }
        for mcp in [false, true] {
            let env=try Environment(); defer { try? env.close() }
            try check(env.store.mutateProfile { try $0.add(text:"Private synthetic preference") }, "late complete fixture saves profile")
            let peer=env.reopen(), probe=BoundedCompleteProbe(), session=env.session(probe)
            let connection = mcp ? try await connectedMCP(LearningMCPServer()) : nil
            defer { connection?.disconnect() }
            let running = try connection.map { try startMCP(session,connection:$0,draft:"synthetic question") }
                ?? start(session,draft:"synthetic question")
            try await until("late complete entered") { await probe.entered == 1 }
            await probe.before.release()
            try await until("late complete dispatched") { await probe.dispatched == 1 }
            try check(peer.updatePreferences { $0.useMemory = false }, "peer change allowed after complete dispatch")
            await probe.after.release(); await running.value
            try check(session.entries.count == 2 && session.draft.isEmpty, "the late ordinary or MCP reply is published")
        }
        // With MCP offered, the chat's own model call is not MCP work yet:
        // leaving the app (cancelMCP) keeps that reply going; a stop ends it.
        for stop in [true, false] {
            let env=try Environment(); defer { try? env.close() }
            try check(env.store.mutateProfile { try $0.add(text:"Private synthetic preference") }, "MCP producer fixture saves profile")
            let peer=env.reopen(), probe=BoundedCompleteProbe(), session=env.session(probe)
            let connection=try await connectedMCP(LearningMCPServer()); defer { connection.disconnect() }
            let running=try startMCP(session,connection:connection,draft:"synthetic question")
            try await until("MCP producer entered") { await probe.entered == 1 }
            if stop { session.cancel() } else { session.cancelMCP() }
            try check(peer.updatePreferences { $0.useMemory = false }, "a peer can write while the chat producer runs")
            await probe.before.release(); await probe.after.release(); await running.value
            try await until("chat producer finished") { await probe.finished == 1 }
            let sent=await probe.dispatched
            if stop {
                try check(sent == 0 && ended(session, .cancelled), "a stopped chat producer sends nothing")
            } else {
                try check(sent == 1 && session.entries.count == 2 && session.entries.last?.outcome == nil,
                          "leaving the app before any MCP step keeps the chat reply")
            }
        }
        do {
            let env=try Environment(); defer { try? env.close() }
            try check(env.store.updatePreferences { $0.autoRemember = true }, "enable synthetic extraction")
            try check(env.store.mutateMemory { _ = try $0.add(kind:.preference, content:"Prefer jasmine tea") }, "seed related personal memory")
            let peer=env.reopen(), probe=BoundedCompleteProbe()
            env.store.rememberAfterReply(utterance:utterance, conversationID:"synthetic", expectedGeneration:env.store.generation,
                client:probe, configuration:.init(baseURL:URL(string:"https://example.invalid/v1")!,model:"synthetic"), apiKey:"synthetic")
            try check(peer.updatePreferences { $0.useMemory = false }, "peer disables before extraction producer starts")
            try await until("stale extraction finishes") { !env.store.isLearning }
            let entered=await probe.entered
            try check(entered == 0, "stale related memory never reaches extraction model")
        }
        do {
            let env=try Environment(); defer { try? env.close() }
            try check(env.store.updatePreferences { $0.autoRemember = true }, "enable extraction control")
            try check(env.store.mutateMemory { _ = try $0.add(kind:.preference, content:"Prefer jasmine tea") }, "seed extraction control memory")
            let probe=BoundedCompleteProbe()
            env.store.rememberAfterReply(utterance:utterance, conversationID:"synthetic", expectedGeneration:env.store.generation,
                client:probe, configuration:.init(baseURL:URL(string:"https://example.invalid/v1")!,model:"synthetic"), apiKey:"synthetic")
            try await until("control extraction reaches producer") { await probe.entered == 1 }
            let sent = await probe.lastMessages
            let related = sent.compactMap { message -> [[String:Any]]? in
                guard let data = message.content.data(using:.utf8),
                      let object = try? JSONSerialization.jsonObject(with:data) as? [String:Any] else { return nil }
                return object["related"] as? [[String:Any]]
            }.flatMap { $0 }
            try check(related.contains { ($0["content"] as? String) == "Prefer jasmine tea" }, "control extraction carries related memory")
            env.store.cancelLearning(); await probe.before.release(); await probe.after.release()
            try await until("control extraction producer finishes") { await probe.finished == 1 }
        }
    }
    @MainActor static func prepared(_ store: LearningStore) throws -> UserProfileToolReview {
        try UserProfileToolRequest.parse(#"{"op":"add","text":"Prefer jasmine tea","quote":"Please remember Prefer jasmine tea"}"#)
            .prepare(state: store.profile, utterances: [utterance])
    }
    @MainActor static func rejected(_ expected: UserProfileToolError, _ action: () throws -> Void) throws {
        do { try action(); throw CheckFailure(check: "Transaction should reject") }
        catch let error as UserProfileToolError { try check(error == expected, "Exact transaction rejection") }
    }
    @MainActor static func group(_ name: String, _ body: () async throws -> Void) async throws {
        let before = assertions
        do { try await body() }
        catch let error as CheckFailure { throw CheckFailure(check: name + ": " + error.check) }
        groups[name] = assertions - before
    }

    @MainActor static func transactionChecks() async throws {
        let env = try Environment(); defer { try? env.close() }
        let initial = env.store.profile, bytes = try env.bytes(), generation = env.store.generation
        let pending = try prepared(env.store)
        try check(env.store.profile == initial && (try env.bytes()) == bytes, "Preparing is not permission or a write")
        let receipt = try env.store.commitProfileTool(pending, expectedGeneration: generation)
        try check(receipt.applied && receipt.effective == "next_run", "Actual committed receipt semantics")
        try check(receipt.id == env.store.profile.snapshot().entries.first?.id, "Receipt references actual persisted entry")
        try check(env.reopen().profile == env.store.profile, "Authenticated reopen restores exact profile revision")
        try check(!String(decoding: env.bytes(), as: UTF8.self).contains(text), "Saved profile is ciphertext")
        let savedBytes = try env.bytes(), saved = env.store.profile
        try rejected(.staleRevision) { _ = try env.store.commitProfileTool(pending, expectedGeneration: generation) }
        try check((try env.bytes()) == savedBytes && env.store.profile == saved, "Replay changes neither disk nor publication")

        let fresh = try Environment(); defer { try? fresh.close() }
        let stale = try prepared(fresh.store), oldGeneration = fresh.store.generation
        try check(fresh.store.mutateProfile { try $0.add(text: "Prefer quiet hotels") }, "Concurrent real manual profile write")
        let current = fresh.store.profile, currentBytes = try fresh.bytes()
        try rejected(.staleRevision) { _ = try fresh.store.commitProfileTool(stale, expectedGeneration: oldGeneration) }
        try check(fresh.store.profile == current && (try fresh.bytes()) == currentBytes, "Stale revision cannot overwrite concurrent edit")
        fresh.store.cancelLearning()
        let validReview = try prepared(fresh.store)
        try rejected(.staleRevision) { _ = try fresh.store.commitProfileTool(validReview, expectedGeneration: oldGeneration) }
        try check(fresh.store.profile == current && (try fresh.bytes()) == currentBytes, "Stale generation cannot write")
        try check(fresh.store.updatePreferences { $0.useMemory = false }, "Persist master off")
        do {
            _ = try fresh.store.commitProfileTool(validReview, expectedGeneration: fresh.store.generation)
            throw CheckFailure(check: "Master off must reject even with current generation")
        } catch let error as MemoryError { try check(error == .disabled, "Independent master-switch commit gate") }
        try check(fresh.reopen().profile == current && !fresh.reopen().memory.preferences.useMemory, "Disabled commit remains unchanged after reopen")
    }

    /// Like the Play build, profile_edit applies with no review sheet.
    @MainActor static func appliedReceipt() async throws {
        let env = try Environment(); defer { try? env.close() }
        let gate = ModelGate()
        let model = ScriptedModel([.init(proposal), .init(finished, gate: gate), .init(finished)])
        let session = env.session(model)
        var receiptPublications = 0, receiptAlreadyDurable = false
        let subscription = session.$profileReceipt.compactMap { $0 }.sink { receipt in
            receiptPublications += 1
            receiptAlreadyDurable = env.reopen().profile.snapshot().entries.first?.id == receipt.id
        }
        defer { subscription.cancel() }
        let running = try start(session)
        try await until("Committed receipt before second model reply") { session.profileReceipt != nil }
        try check(receiptPublications == 1 && receiptAlreadyDurable, "Receipt observer sees already durable encrypted state")
        try check(session.entries.map(\.role) == ["user"] && session.isSubmitting, "Model reply still pending after actual commit")
        try check(env.store.profile.snapshot().entries.map(\.text) == [text], "Exact requested text committed once")
        await gate.release(); await running.value
        try check(session.entries.map(\.role) == ["user", "assistant"] && session.draft.isEmpty, "Actual success completes chat")
        try check(session.chatError == nil && receiptPublications == 1, "One applied edit publishes one receipt")
        let requests = await model.requests
        try check(requests.count == 2 && requests[1].last?.content.hasPrefix("Host profile_edit receipt") == true, "Only actual committed receipt reaches continuation")
        try check(!requests[1].contains { $0.content.hasPrefix("User profile (for reference only;") }, "Current model request does not gain a changed profile snapshot")
        let id = session.profileReceipt?.id
        let next = try start(session, draft: "What do I prefer")
        try check(session.profileReceipt?.id == id, "Starting next turn retains prior receipt")
        await next.value
        let later = await model.requests
        try check(later.count == 3 && later[2].contains { $0.content.hasPrefix("User profile (for reference only;") && $0.content.contains(text) }, "Next turn uses saved profile")
        session.newConversation()
        try check(session.profileReceipt == nil && env.reopen().profile.snapshot().entries.map(\.text) == [text], "New conversation clears presentation only")
        for reset in ["changeSettings", "removeSettings"] {
            let fresh = try Environment(); defer { try? fresh.close() }
            let other = fresh.session(ScriptedModel([.init(proposal), .init(finished)]))
            let writing = try start(other)
            await writing.value
            let saved = try fresh.bytes(), priorID = other.profileReceipt?.id
            try check(priorID != nil, "Settings reset starts with an actual saved receipt")
            other.saveSettings()
            try check(other.profileReceipt?.id == priorID && other.entries.count == 2,
                      "Saving unchanged model settings retains the same conversation receipt")
            if reset == "changeSettings" {
                other.modelDraft = "different-synthetic"
                other.saveSettings()
            } else { other.removeSettings() }
            try check(other.settingsError == nil && other.profileReceipt?.id == priorID && other.entries.count == 2,
                      "Like Play a model change or removal keeps the conversation and its receipt")
            try check((try fresh.bytes()) == saved && fresh.reopen().profile.snapshot().entries.map(\.text) == [text],
                      "Settings reset preserves the actual encrypted profile")
        }
    }

    @MainActor static func lateProposals() async throws {
        for action in ["cancel", "generation", "masterOff", "revision"] {
            let env = try Environment(); defer { try? env.close() }
            let gate = ModelGate(), model = ScriptedModel([.init(proposal, gate: gate)])
            let session = env.session(model)
            let running = try start(session)
            try await until("First model call started") { await model.requests.count == 1 }
            switch action {
            case "cancel": session.cancel()
            case "generation": env.store.cancelLearning()
            case "masterOff": try check(env.store.updatePreferences { $0.useMemory = false }, "Master off before proposal")
            default: try check(env.store.mutateProfile { try $0.add(text: "Prefer quiet hotels") }, "Revision changes before proposal")
            }
            let before = env.store.profile, bytes = try env.bytes()
            await gate.release(); await running.value
            try check(session.profileReceipt == nil && ended(session, action == "cancel" ? .cancelled : .failed) && session.draft.isEmpty,
                      action + " rejects a stale late proposal; the turn ends without an answer")
            try check(env.store.profile == before && (try env.bytes()) == bytes, action + " late model cannot write")
        }
    }

    @MainActor static func failedWrites() async throws {
        for failure in ["filesystem", "keyRead"] {
            let env = try Environment(); defer { try? env.close() }
            let gate = ModelGate(), model = ScriptedModel([.init(proposal, gate: gate)])
            let session = env.session(model), original = env.store.profile, bytes = try env.bytes()
            var publications = 0
            let subscription = session.$profileReceipt.compactMap { $0 }.sink { _ in publications += 1 }
            defer { subscription.cancel() }
            let running = try start(session)
            try await until("Proposal request started") { await model.requests.count == 1 }
            if failure == "filesystem" { try env.blockWrite() } else { env.keys.failReads = true }
            await gate.release(); await running.value
            try check(publications == 0 && session.profileReceipt == nil, failure + " cannot publish receipt")
            try check(env.store.profile == original, failure + " leaves original published state")
            try check(ended(session, .failed) && session.draft.isEmpty, failure + " shows 沒有完成 without a false answer")
            if failure == "filesystem" { try env.restoreWrite() } else { env.keys.failReads = false }
            try check((try env.bytes()) == bytes && env.reopen().profile == original, failure + " preserves original ciphertext and relaunch state")
            let requests = await model.requests
            try check(requests.count == 1, failure + " emits no host receipt or follow-up call")
        }
    }

    @MainActor static func postCommitFailure() async throws {
        for action in ["disconnect", "cancel"] {
            let env = try Environment(); defer { try? env.close() }
            let gate = ModelGate()
            let model = ScriptedModel([.init(proposal), .init(nil, gate: gate)])
            let session = env.session(model)
            let running = try start(session)
            try await until("Second model call started") { await model.requests.count == 2 }
            let id = session.profileReceipt?.id, bytes = try env.bytes()
            try check(id != nil && env.reopen().profile.snapshot().entries.first?.id == id, "Commit durable before simulated post-commit failure")
            if action == "cancel" { session.cancel() }
            await gate.release(); await running.value
            try check(session.profileReceipt?.id == id && (try env.bytes()) == bytes, action + " preserves actual saved receipt and ciphertext")
            try check(ended(session, action == "cancel" ? .cancelled : .failed) && session.draft.isEmpty, action + " does not invent final response")
            if action == "disconnect" {
                try check(session.entries.last?.content.contains("個人檔案已儲存") == true, "Post-commit disconnection explains durable side effect")
            }
            try check(env.reopen().profile.snapshot().entries.map(\.text) == [text], action + " preserves exactly one saved change")
        }
    }

    @MainActor static func groundingAndOrdinary() async throws {
        let env = try Environment(); defer { try? env.close() }
        let model = ScriptedModel([.init(proposal), .init(finished)])
        let session = env.session(model), bytes = try env.bytes()
        let running = try start(session, draft: "Explain how profile review works")
        await running.value
        try check(session.profileReceipt == nil && session.entries.last?.outcome == nil
                  && session.entries.last?.content == "Synthetic answer after commit",
                  "Model quote cannot stand in for actual submitted request; the model hears why and still answers")
        try check((try env.bytes()) == bytes, "Unrelated model proposal cannot write")

        let disabled = try Environment(); defer { try? disabled.close() }
        try check(disabled.store.updatePreferences { $0.useMemory = false }, "Master off before send")
        let plainModel = ScriptedModel([.init("Ordinary synthetic reply")])
        let plain = disabled.session(plainModel), plainTask = try start(plain, draft: "Hello")
        await plainTask.value
        let plainRequests = await plainModel.requests
        try check(plain.entries.last?.content == "Ordinary synthetic reply" && plain.profileReceipt == nil, "Master-off ordinary response remains ordinary")
        try check(plainRequests.count == 1 && !plainRequests[0].contains { $0.content.hasPrefix("Ordinary chat with an available profile_edit tool.") }, "Disabled tool is not offered")

        #if DEBUG
        let fixture = try Environment(); defer { try? fixture.close() }
        let ordinary = fixture.session(UITestChatModelClient())
        let ordinaryTask = try start(ordinary, draft: "合成普通問題")
        await ordinaryTask.value
        try check(ordinary.entries.last?.content == "測試回覆：合成普通問題" && ordinary.chatError == nil, "Actual DEBUG ordinary fixture wraps finish command correctly")
        try check(ordinary.profileReceipt == nil, "Ordinary fixture never claims profile mutation")
        let failedTask = try start(ordinary, draft: "[fixture:error-once]")
        await failedTask.value
        try check(ended(ordinary, .failed) && ordinary.draft.isEmpty, "Actual DEBUG fixture error survives structured wrapper")
        let waitingTask = try start(ordinary, draft: "[fixture:wait]")
        ordinary.cancel(); await waitingTask.value
        try check(!ordinary.isSubmitting && ended(ordinary, .cancelled), "Actual DEBUG fixture remains cancellable")
        #endif
    }

    @MainActor static func priorReceiptAndFailedNewWrite() async throws {
        let env = try Environment(); defer { try? env.close() }
        let nextProposal = proposal.replacingOccurrences(of: "jasmine", with: "green")
        let gate = ModelGate()
        let model = ScriptedModel([.init(proposal), .init(finished), .init(nextProposal, gate: gate)])
        let session = env.session(model)
        var publications = 0
        let subscription = session.$profileReceipt.compactMap { $0 }.sink { _ in publications += 1 }
        defer { subscription.cancel() }
        let first = try start(session)
        await first.value
        let oldID = session.profileReceipt?.id, saved = env.store.profile, bytes = try env.bytes()
        try check(oldID != nil && publications == 1, "First run committed one actual receipt")
        let second = try start(session, draft: utterance.replacingOccurrences(of: "jasmine", with: "green"))
        try await until("Second proposal requested") { await model.requests.count == 3 }
        try check(session.profileReceipt?.id == oldID, "Existing receipt survives an unrelated new turn")
        try env.blockWrite()
        await gate.release(); await second.value
        try env.restoreWrite()
        try check(publications == 1 && session.profileReceipt?.id == oldID, "Failed new write never republishes a receipt")
        try check(env.store.profile == saved && env.reopen().profile == saved && (try env.bytes()) == bytes,
                  "Failed new write preserves only the previous committed state")
        try check(ended(session, .failed) && session.entries.last?.content.contains("但後續模型回覆未完成") == false,
                  "Old receipt must not misclassify a new failed write as a completed write followed by model failure")
    }

    @MainActor static func twentyTurnContextWindow() async throws {
        let env = try Environment(); defer { try? env.close() }
        try check(env.store.memory.preferences.useMemory && !env.store.memory.preferences.autoRemember,
                  "Long chat uses profile flow with automatic memory extraction disabled")
        try check(env.store.mutateProfile { try $0.add(text: "Prefer quiet hotels") },
                  "Long chat includes one real persisted profile context")
        let context = env.store.contextMessages(for: "Synthetic context check")
        try check(context.count == 1, "One complete current reference message reserves a window slot")
        let prompts = (1...20).map { "  合成本輪 \($0)：保留完整原話。\n第二行與尾端空白 \($0)  " }
        let answers = (1...20).map { "合成回覆 \($0)" }
        let responses = try answers.map { answer in
            ScriptedModel.Response(String(decoding: try JSONSerialization.data(withJSONObject:
                ["action": "finish", "answer": answer]), as: UTF8.self))
        }
        let model = ScriptedModel(responses), session = env.session(model)
        for index in prompts.indices {
            let running = try start(session, draft: prompts[index])
            await running.value
            let requestCount = await model.requests.count
            try check(session.chatError == nil && !session.isSubmitting && session.draft.isEmpty
                      && session.entries.last?.content == answers[index],
                      "Turn \(index + 1) completes and clears its sent draft (requests=\(requestCount), error=\(session.chatError != nil), submitting=\(session.isSubmitting), draftEmpty=\(session.draft.isEmpty), answerMatches=\(session.entries.last?.content == answers[index]))")
        }
        let requests = await model.requests
        let expectedHistory = prompts.indices.flatMap { index in
            [ModelMessage(role: "user", content: prompts[index]), ModelMessage(role: "assistant", content: answers[index])]
        }
        try check(requests.count == 20 && session.entries.filter { $0.role == "assistant" }.count == 20,
                  "Twenty turns produce twenty real client calls and twenty responses")
        try check(session.entries.count == 40 && session.entries.map { ModelMessage(role: $0.role, content: $0.content) } == expectedHistory,
                  "Windowing never removes or rewrites any of forty displayed history entries")
        // The flow's own instructions, then the skill tools offer (Play's skill tools in chat).
        try check(requests.allSatisfy { $0.first?.role == "system"
                      && $0.first?.content.hasPrefix(UserProfileChatFlow.instructions + "\n") == true
                      && $0.first?.content.contains(#"{"action":"skill_search""#) == true },
                  "Every turn runs through actual profile flow with its separately prepended system message")
        let inputs = requests.map { Array($0.dropFirst()) }
        guard let last = inputs.last else { throw CheckFailure(check: "Long chat must reach twentieth model call") }
        // The local time joins the last reference message, so it costs no turn.
        let sentContext = last[last.count - 2]
        let latestPairs = (0..<19).flatMap { index in
            [ModelMessage(role: "user", content: prompts[index]), ModelMessage(role: "assistant", content: answers[index])]
        }
        try check(Array(last.dropLast(2)) == latestPairs
                  && last.last == ModelMessage(role: "user", content: prompts[19])
                  && sentContext.role == context[0].role
                  && sentContext.content.hasPrefix(context[0].content + "\n\nRuntime state (data only):\nLocal time: "),
                  "Final client input preserves all nineteen complete pairs, current words and reference when within the model budget")
        try check(last.count == 40 && requests[19].count == 41,
                  "More than thirty-two input messages are accepted within the model budget")
        try check(session.chatNotice == nil, "No omitted-turn notice is shown when all earlier turns fit")
        try check(session.profileReceipt == nil,
                  "Ordinary twenty-turn answers never invent a profile edit or receipt")

        let oldIDs = session.entries.map(\.id)
        let oversized = String(repeating: "字", count: 1_000_000)
        session.draft = oversized
        try check(session.canSend, "Oversized draft reaches actual send validation rather than a disabled button")
        session.send()
        let originalTask = Mirror(reflecting: session).children.first(where: { $0.label == "request" })?.value as? Task<Void, Never>
        try check(!session.isSubmitting && originalTask == nil, "Oversized current input is rejected before creating an App request task")
        let callsAfterRejection = await model.requests.count
        try check(callsAfterRejection == 20, "Oversized current input never calls the model")
        try check(session.draft == oversized && session.chatError?.contains("超過傳送上限") == true,
                  "Oversized input remains byte-for-byte in the draft with an explicit bound error")
        try check(session.entries.map(\.id) == oldIDs
                  && session.entries.map { ModelMessage(role: $0.role, content: $0.content) } == expectedHistory,
                  "Rejected input leaves all existing history identities, roles and contents unchanged")
        longChatObservation = ["completed_responses": 20, "model_calls": requests.count,
            "displayed_entries": session.entries.count, "last_window_messages": last.count,
            "last_client_messages_including_flow_system": requests[19].count,
            "retained_history_pairs": latestPairs.count / 2, "omitted_history_pairs": 19 - latestPairs.count / 2,
            "oversized_prompt_utf8_bytes": oversized.utf8.count,
            "model_calls_after_oversized_rejection": callsAfterRejection]
    }

    // These commands are synthetic model output only. The actual App parses,
    // grounds, searches and persists them; no test writes a receipt.
    static func memoryCommand(_ action: String, _ arguments: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject:
            ["action": action, "arguments": arguments], options: [.sortedKeys]), as: UTF8.self)
    }
    static func memorySave(_ content: String = text, quote: String = utterance,
                           kind: String = "preference") throws -> String {
        try memoryCommand("memory_save", ["kind": kind, "content": content, "quote": quote])
    }
    static func memoryEdit(_ id: UUID, quote: String, content: String? = nil) throws -> String {
        var args: [String: Any] = ["op": content == nil ? "delete" : "update", "id": id.uuidString, "quote": quote]
        if let content { args["content"] = content }
        return try memoryCommand("memory_edit", args)
    }
    @MainActor static func memoryReceipt(_ session: ChatSession) throws -> MemoryToolReceipt {
        guard let value = session.memoryReceipt else { throw CheckFailure(check: "Actual memory receipt required") }
        return value
    }

    @MainActor static func connectedMCP(_ server: any MCPDiscovering) async throws -> MCPSession {
        let connection = MCPSession(repository: SyntheticMCPEndpoint(), clientFactory: { _ in server })
        connection.connect()
        try await until("Actual synthetic MCP discovery") { !connection.isBusy }
        try check(connection.phase == .connected, "Real MCPSession completes discovery")
        connection.selectTool("synthetic_read", enabled: true)
        try check(connection.canUseInConversation && connection.tools.map(\.name) == ["synthetic_read"],
                  "Local tools are not fabricated remote catalog entries")
        return connection
    }

    /// Like the Play build there is no MCP switch: the request offers the
    /// connected server's catalog, and the model's first MCP command starts the
    /// MCP step. The wrapped session's tools are named mcp_00000000__<tool>.
    @MainActor static func startMCP(_ session: ChatSession, connection: MCPSession,
                                   draft: String = utterance, record: MCPServerRecord? = nil) throws -> Task<Void, Never> {
        session.draft = draft
        let servers = record.map { MCPServers(sessions: [($0, connection)]) } ?? MCPServers(single: connection)
        servers.onConnectionChange = { [weak session] in session?.cancelMCP() }
        try check(session.canSend, "Actual settings allow mixed MCP turn")
        session.send(mcp: servers)
        return try task(session)
    }

    static let remoteTool = "mcp_00000000__synthetic_read"
    static let remoteRead = #"{"action":"call_tool","name":"mcp_00000000__synthetic_read","arguments":{}}"#

    /// Like the Play build, neither the selected remote call nor the local
    /// memory write waits for an approval.
    @MainActor static func mcpRemoteCallThenMemorySave() async throws {
        let env = try Environment(); defer { try? env.close() }
        let server = LearningMCPServer(), connection = try await connectedMCP(server)
        defer { connection.disconnect() }
        let model = ScriptedModel([.init(remoteRead), .init(try memorySave()), .init(finished)])
        let session = env.session(model), running = try startMCP(session, connection: connection)
        await running.value
        let dispatched = await server.calls
        try check(dispatched == [.object([:])] && session.mcpSteps.map(\.proposal.action) == [.callTool(name: remoteTool, arguments: .object([:]))],
                  "The selected remote call ran once with its exact arguments and no approval")
        try check(session.mcpStepOwners[session.mcpSteps[0].proposal.id] == MCPStepOwner(server: "Synthetic MCP", target: "synthetic_read"),
                  "The results list names the server and its own tool name")
        try check(env.store.memory.memories.map(\.content) == [text] && env.store.memory.memories.first?.source.quote == utterance,
                  "Local authority is the current user draft")
        let receipt = try memoryReceipt(session), requests = await model.requests
        let calls = await server.calls.count
        try check(session.chatError == nil && session.entries.count == 2 && session.draft.isEmpty,
                  "Mixed remote/local turn delivers a final answer")
        try check(calls == 1 && requests.count == 3 && session.mcpSteps.count == 1,
                  "Local write is not sent to MCP or counted as a remote result")
        try check(env.reopen().memory.memories.first?.id == receipt.id && env.store.notes == [receipt.note],
                  "Local receipt follows durable encrypted memory and preserves undo note")
        try check(requests[1].contains { $0.content.contains("Actual synthetic server result") },
                  "The next model decision receives the actual remote output")
        try check(requests[2].last?.content.contains(receipt.id.uuidString) == true,
                  "The final model request receives the actual committed ID")
        env.store.undo(receipt.note)
        try check(env.reopen().memory.memories.isEmpty, "MCP conversation memory uses the actual durable undo path")
    }

    /// Like Android, a server slower than the request's budget is left out and
    /// named; the other server's tools are offered and its call goes to it.
    /// The slow connection goes on for a later request.
    @MainActor static func mcpSlowServerDoesNotBlockTheOthers() async throws {
        let env = try Environment(); defer { try? env.close() }
        let fast = LearningMCPServer(), slow = SlowMCPServer()
        let first = MCPSession(repository: SyntheticMCPEndpoint(), clientFactory: { _ in fast })
        let second = MCPSession(repository: SyntheticMCPEndpoint(), clientFactory: { _ in slow })
        let servers = MCPServers(sessions: [
            (MCPServerRecord(id: UUID(uuidString: "0A000000-0000-4000-8000-000000000001")!, name: "Fast", enabled: true, legacy: false), first),
            (MCPServerRecord(id: UUID(uuidString: "0B000000-0000-4000-8000-000000000002")!, name: "Slow", enabled: true, legacy: false), second)])
        servers.connectionBudgetNanoseconds = 300_000_000
        let started = ContinuousClock.now
        guard let catalog = await servers.chatCatalog() else { throw CheckFailure(check: "The fast server is offered") }
        try check(ContinuousClock.now - started < .seconds(5), "The slow server does not hold the request past the budget")
        try check(catalog.unavailable == ["Slow"] && catalog.catalog.tools.map(\.name) == ["mcp_0a000000__synthetic_read"],
                  "The slow server is named and left out; the fast server's tool is offered")
        try check(first.phase == .connected && second.phase == .connecting, "The slow connection goes on")
        let model = ScriptedModel([.init(#"{"action":"call_tool","name":"mcp_0a000000__synthetic_read","arguments":{}}"#),
                                   .init(finished)])
        let session = env.session(model)
        session.draft = "synthetic question"
        try check(session.canSend, "Actual settings allow the request")
        session.send(mcp: servers)
        let running = try task(session)
        await running.value
        let calls = await fast.calls
        try check(calls.count == 1 && session.entries.count == 2 && session.entries.last?.outcome == nil
                  && session.mcpUnavailableServers == ["Slow"], "The request answers with the fast server and names the slow one")
        await slow.gate.release()
        try await until("The slow server connects later") { second.phase == .connected }
        let later = await servers.chatCatalog()
        try check(later?.unavailable.isEmpty == true && later?.catalog.tools.count == 2,
                  "The next request uses both servers")
        first.disconnect(); second.disconnect()
    }

    /// There is no remote approval to refuse any more; a later remote failure
    /// still cannot erase an already committed profile receipt.
    @MainActor static func mcpProfileReceiptSurvivesRemoteFailure() async throws {
        let env = try Environment(); defer { try? env.close() }
        let server = GatedMCPServer(fail: true), connection = try await connectedMCP(server)
        defer { connection.disconnect() }
        await server.gate.release()
        let model = ScriptedModel([.init(proposal), .init(remoteRead)])
        let session = env.session(model), running = try startMCP(session, connection: connection)
        await running.value
        let entered = await server.entered, sent = await server.sent, requests = await model.requests
        // The memory chat saved the profile, then started the MCP step after the receipt.
        try check(entered == 1 && sent == 0 && session.mcpSteps.count == 1 && session.mcpSteps[0].isError,
                  "The later remote call ran with no approval, failed once, went back as an error and was not retried")
        try check(requests.count == 3 && requests[2].first?.content.contains("already committed its one local change") == true,
                  "The MCP step knows the chat's one local change is used")
        try check(session.profileReceipt != nil && env.reopen().profile.snapshot().entries.first?.text == text,
                  "Later remote failure cannot erase an already committed profile receipt")
        try check(ended(session, .failed) && session.entries.last?.content.contains("已儲存") == true && session.draft.isEmpty,
                  "Post-commit failure explains saved state under 沒有完成")
    }

    @MainActor static func mcpMemorySearchDeleteAndFences() async throws {
        do {
            let env = try Environment(); defer { try? env.close() }
            try check(env.store.mutateMemory { _ = try $0.add(kind: .preference, content: text, keywords: ["jasmine"]) },
                      "Seed through actual manual memory transaction")
            guard let id = env.store.memory.memories.first?.id else { throw CheckFailure(check: "Manual memory ID") }
            let server = LearningMCPServer(), connection = try await connectedMCP(server)
            defer { connection.disconnect() }
            let quote = "Delete Prefer jasmine tea"
            let model = ScriptedModel([.init(try memoryCommand("memory_search", ["query": "jasmine"])),
                                       .init(try memoryEdit(id, quote: quote)), .init(finished)])
            let session = env.session(model), running = try startMCP(session, connection: connection, draft: quote)
            await running.value
            let receipt = try memoryReceipt(session), calls = await server.calls.count
            let requests = await model.requests
            try check(requests.count == 3 && requests[1].last?.content.contains(id.uuidString) == true,
                      "MCP local search returns the actual stable ID before the edit")
            // Like the Play build, the model's own delete does not stop its reply.
            try check(session.chatError == nil && session.entries.count == 2 && env.reopen().memory.memories.isEmpty && calls == 0,
                      "Search/delete is durable and the reply continues to its final answer")
            env.store.undo(receipt.note)
            try check(env.reopen().memory.memories.first?.id == id, "Undo restores the same entry after MCP delete")
        }
        // The local write applies when the proposal arrives; these happen
        // while the model is still producing it.
        for action in ["cancel", "masterOff", "generation", "revision", "writeFailure"] {
            let env = try Environment(); defer { try? env.close() }
            let server = LearningMCPServer(), connection = try await connectedMCP(server)
            defer { connection.disconnect() }
            let gate = ModelGate(), model = ScriptedModel([.init(try memorySave(), gate: gate)])
            let session = env.session(model), running = try startMCP(session, connection: connection)
            try await until("Local proposal requested") { await model.requests.count == 1 }
            switch action {
            case "cancel": session.cancel()
            case "masterOff": try check(env.store.updatePreferences { $0.useMemory = false }, "Disable before the MCP local write")
            case "generation": try check(env.store.clearAll(), "Clear real learning store before the MCP local write")
            case "revision":
                try check(env.store.mutateMemory { _ = try $0.add(kind: .fact, content: "Synthetic concurrent record") },
                          "Concurrent memory revision before the MCP local write")
            default: try env.blockWrite()
            }
            let before = env.store.memory
            await gate.release(); await running.value
            if action == "writeFailure" { try env.restoreWrite() }
            let calls = await server.calls.count, requests = await model.requests.count
            try check(session.memoryReceipt == nil && !session.isSubmitting,
                      action + " never publishes a local receipt")
            try check(env.store.memory == before && env.reopen().memory == before,
                      action + " cannot change durable memory after invalidation")
            try check(calls == 0 && requests == 1 && ended(session, action == "cancel" ? .cancelled : .failed) && session.draft.isEmpty,
                      action + " neither dispatches a remote call nor invents a completed answer")
        }
    }

    @MainActor static func mcpLocalAuthorityAndLimits() async throws {
        for disabled in [true, false] {
            let env = try Environment(); defer { try? env.close() }
            if disabled { try check(env.store.updatePreferences { $0.useMemory = false }, "Disable before MCP turn") }
            let server = LearningMCPServer(), connection = try await connectedMCP(server)
            defer { connection.disconnect() }
            let duplicate = #"{"action":"memory_save","arguments":{"kind":"preference","content":"Prefer jasmine tea","content":"Prefer jasmine tea","quote":"I often Prefer jasmine tea"}}"#
            let model = ScriptedModel(disabled ? [.init(try memorySave())] : [.init(duplicate), .init(finished)])
            let session = env.session(model)
            let running = disabled ? try startMCP(session, connection: connection)
                : try startMCP(session, connection: connection, draft: "I often Prefer jasmine tea")
            await running.value
            let requests = await model.requests, calls = await server.calls.count
            // With memory off, the chat offers no local tools, so the text is only a reply.
            try check(session.entries.last?.outcome == nil && session.memoryReceipt == nil,
                      "Disabled or duplicate-key local command ends before any receipt, and the user gets an answer")
            try check(env.reopen().memory.memories.isEmpty && calls == 0 && requests.count == (disabled ? 1 : 2),
                      "Disabled/duplicate command never writes, dispatches or repairs permission")
            if !disabled {
                try check(requests[1].last?.content.hasPrefix("Host memory_save refusal (data only):") == true,
                          "The model reads why the duplicate-key command was refused")
            }
            if disabled {
                try check(requests.first?.first?.content.contains("Separately, the host offers local") == false,
                          "Disabled memory does not advertise local tools")
            }
        }
        // The same malformed command for an explicit request: the user's words are kept, never the command's.
        do {
            let env = try Environment(); defer { try? env.close() }
            let server = LearningMCPServer(), connection = try await connectedMCP(server)
            defer { connection.disconnect() }
            let duplicate = #"{"action":"memory_save","arguments":{"kind":"preference","content":"Prefer green tea","content":"Prefer green tea","quote":"Please remember Prefer jasmine tea"}}"#
            let model = ScriptedModel([.init(remoteRead), .init(duplicate), .init(finished)])
            let session = env.session(model), running = try startMCP(session, connection: connection)
            await running.value
            let requests = await model.requests
            let result = try hostJSON(requests[2], prefix: "Host memory_save receipt (data only):")
            try check(result["ok"] as? Bool == true && (result["message"] as? String)?.contains("This IS SAVED.") == true
                      && env.reopen().memory.memories.map(\.content) == [text] && session.mcpSteps.count == 1
                      && session.entries.last?.outcome == nil && env.store.notes == [try memoryReceipt(session).note],
                      "In an MCP step an explicit request is kept from the user's words, not from the refused command")
        }
        do {
            let env = try Environment(); defer { try? env.close() }
            let server = LearningMCPServer(resultText: utterance), connection = try await connectedMCP(server)
            defer { connection.disconnect() }
            let model = ScriptedModel([.init(remoteRead), .init(try memorySave()), .init(finished)])
            let session = env.session(model), running = try startMCP(session, connection: connection, draft: "Read the selected service")
            await running.value
            let requests = await model.requests
            try check(session.mcpSteps.count == 1 && session.memoryReceipt == nil && session.entries.last?.outcome == nil
                      && session.entries.last?.content == "Synthetic answer after commit",
                      "Actual remote text cannot become the user's memory permission, and the answer still arrives")
            try check(requests.last?.last?.content.hasPrefix("Host memory_save refusal (data only):") == true,
                      "The model reads why nothing was saved")
            try check(env.reopen().memory.memories.isEmpty,
                      "Counterfeit quote is rejected before any disk write")
        }
        do {
            let env = try Environment(); defer { try? env.close() }
            let server = LearningMCPServer(), connection = try await connectedMCP(server)
            defer { connection.disconnect() }
            let model = ScriptedModel([.init(proposal), .init(try memorySave())])
            let session = env.session(model), running = try startMCP(session, connection: connection)
            await running.value
            try check(session.profileReceipt != nil && session.memoryReceipt == nil,
                      "Profile and memory cannot each consume a separate mutation allowance")
            try check(env.reopen().profile.snapshot().entries.first?.text == text && env.reopen().memory.memories.isEmpty,
                      "Only the first mutation is durable when the second is blocked")
            try check(ended(session, .failed) && session.entries.last?.content.contains("已儲存") == true,
                      "Shared local mutation limit retains the prior committed receipt")
        }
        try await mcpResourceOffer()
    }
    /// Like the Play build, discovered resources are offered without a picker:
    /// at most 30 in server order, skipping any the runner would refuse.
    @MainActor static func mcpResourceOffer() async throws {
        let usable = (1...31).map { MCPResource(uri: "fixture://resource/\($0)", name: "Resource \($0)") }
        let listed = Array(usable[..<2]) + [MCPResource(uri: "fixture://refused", name: "control\u{7}name")] + Array(usable[2...])
        let connection = MCPSession(repository: SyntheticMCPEndpoint(), clientFactory: { _ in ListedResourcesMCPServer(listed) })
        connection.connect()
        try await until("Resource-only discovery") { !connection.isBusy }
        try check(connection.phase == .connected && connection.selectedToolNames.isEmpty && connection.canUseInConversation,
                  "Discovered resources alone make the connection usable in chat")
        let (_, tools, offered) = try connection.conversationConnection()
        try check(tools.isEmpty && offered.map(\.uri) == (1...30).map { "fixture://resource/\($0)" },
                  "The first 30 usable resources are offered in order; a refused one is skipped")
        connection.disconnect()
        try check(connection.resources.isEmpty && !connection.canUseInConversation, "Disconnect clears the offered resources")
    }
    @MainActor static func hostJSON(_ messages: [ModelMessage], prefix: String) throws -> [String: Any] {
        guard let body = messages.last?.content, body.hasPrefix(prefix + "\n"),
              let value = try JSONSerialization.jsonObject(with: Data(body.dropFirst(prefix.count + 1).utf8)) as? [String: Any]
        else { throw CheckFailure(check: "Actual host result has expected JSON envelope") }
        return value
    }
    @MainActor static func appliedMemory(_ session: ChatSession, task running: Task<Void, Never>) async throws -> MemoryToolReceipt {
        await running.value
        try check(session.chatError == nil && session.draft.isEmpty,
                  "Ordinary memory turn applies its write and completes without an error")
        return try memoryReceipt(session)
    }

    @MainActor static func memorySaveSearchEditUndo() async throws {
        let env = try Environment(); defer { try? env.close() }
        try check(!env.store.memory.preferences.autoRemember && env.store.memory.preferences.useMemory,
                  "Explicit ordinary tools are exercised with automatic extraction off")
        let gate = ModelGate(), model = ScriptedModel([.init(try memorySave()), .init(finished, gate: gate)])
        let session = env.session(model)
        var publications = 0, durable = false
        let subscription = session.$memoryReceipt.compactMap { $0 }.sink { receipt in
            publications += 1
            durable = env.reopen().memory.memories.first?.id == receipt.id
        }
        defer { subscription.cancel() }
        // Like the Play build, memory_save applies with no review.
        let running = try start(session)
        try await until("Actual memory commit before final response") { await model.requests.count == 2 }
        let receipt = try memoryReceipt(session), id = receipt.id
        try check(publications == 1 && durable && session.entries.map(\.role) == ["user"], "Memory receipt publishes only after encrypted durability")
        try check(receipt.ok && receipt.status == .active && receipt.note.kind == .added && receipt.note.undoToken != nil,
                  "Saved memory receipt carries actual active state and undo token")
        try check(env.store.notes == [receipt.note] && env.reopen().memory == env.store.memory,
                  "Published note and authenticated reopen reflect one actual transaction")
        try check(env.store.memory.memories.first?.source.quote == utterance
                  && env.store.memory.memories.first?.source.conversationID != nil,
                  "Explicit tool preserves current quote and actual conversation provenance")
        try check(!String(decoding: env.bytes(), as: UTF8.self).contains(text), "Ordinary memory persists as ciphertext")
        let requests = await model.requests
        let result = try hostJSON(requests[1], prefix: "Host memory_save receipt (data only):")
        try check(result["id"] as? String == id.uuidString && result["status"] as? String == "active"
                  && result["note"] == nil && result["undoToken"] == nil,
                  "Model receives actual saved ID and status without UI undo authority")
        try check(publications == 1, "One memory write publishes one receipt")
        await gate.release(); await running.value
        let completedCalls = await model.requests.count
        try check(completedCalls == 2 && !env.store.isLearning && session.entries.count == 2,
                  "Explicit save works without starting automatic extraction")

        for op in ["update", "delete"] {
            let quote = op == "update" ? "Update Prefer jasmine tea to Prefer green tea" : "Delete Prefer jasmine tea"
            let next = op == "update" ? "Prefer green tea" : nil
            let editModel = ScriptedModel([.init(try memoryCommand("memory_search", ["query": "jasmine tea"])),
                .init(try memoryEdit(id, quote: quote, content: next)), .init(finished)])
            let editing = env.session(editModel), editTask = try start(editing, draft: quote)
            await editTask.value
            let calls = await editModel.requests
            let search = try hostJSON(calls[1], prefix: "Host memory_search result (data only):")
            let items = search["memories"] as? [[String: Any]]
            try check(items?.count == 1 && items?.first?["id"] as? String == id.uuidString
                      && items?.first?["content"] as? String == text,
                      "Update/delete uses the real host search result with one exact persisted ID")
            let edited = try memoryReceipt(editing)
            // Like the Play build, the model's own edit or delete never stops its reply.
            try check(editing.chatError == nil && editing.draft.isEmpty && editing.entries.count == 2 && calls.count == 3,
                      "An applied edit or delete continues to the model's final answer")
            try check(edited.id == id && edited.op == op && edited.note.kind == (op == "update" ? .updated : .forgot),
                      "Edit receipt preserves stable target identity and exact operation")
            try check(env.reopen().memory.memories.first?.content == next && env.store.notes == [edited.note],
                      "Actual edited/deleted state and undo card follow encrypted transaction")
            let undoNote: MemoryNote
            if op == "delete" {
                try check(edited.deleted == true, "Deletion has an actual deletion receipt")
                let previousPreference = env.store.memory.preferences.learnSkills
                try check(env.store.updatePreferences { $0.learnSkills = !previousPreference },
                          "Persist unrelated preference change after actual tool deletion")
                try check(env.reopen().memory.memories.isEmpty
                          && env.reopen().memory.preferences.learnSkills == !previousPreference,
                          "Preference transaction preserves deletion and persists the changed preference")
                try check(env.store.notes.contains(edited.note),
                          "Preference change must retain deleted memory undo card despite absent record ID")
                guard let visibleNote = env.store.notes.first(where: { $0.undoToken == edited.note.undoToken }) else {
                    throw CheckFailure(check: "Deletion undo must remain reachable from actual published notes")
                }
                undoNote = visibleNote
            } else { undoNote = edited.note }
            env.store.undo(undoNote)
            try check(env.store.error == nil && env.reopen().memory.memories.first?.content == text
                      && env.reopen().memory.memories.first?.id == id, "Actual App undo durably restores the exact original record")
            try check(env.store.notes.isEmpty, "Successful undo removes its presentation card")
            let undoneBytes = try env.bytes()
            env.store.undo(edited.note)
            try check((try env.bytes()) == undoneBytes && env.store.error != nil, "Replayed undo cannot change the restored record")
        }
        try check(env.reopen().profile.entries.isEmpty && env.reopen().skills == env.store.skills,
                  "Ordinary memory tools preserve sibling encrypted profile and skill state")
    }

    @MainActor static func memoryProcedureReview() async throws {
        for accept in [false, true] {
            let env = try Environment(); defer { try? env.close() }
            let content = "整理資料先列來源", quote = "以後整理資料先列來源"
            let session = env.session(ScriptedModel([.init(try memorySave(content, quote: quote, kind: "procedure")), .init(finished)]))
            let receipt = try await appliedMemory(session, task: start(session, draft: quote))
            try check(receipt.status == .pending && receipt.note.pendingID == receipt.id && env.store.canReviewMemory(receipt.note),
                      "A procedure write leaves a separately reviewable pending procedure")
            try check(env.reopen().memory.memories.first?.status == .pending
                      && env.store.memory.context(goal: content).usedIDs.isEmpty,
                      "Encrypted pending procedure is excluded from model context")
            if !accept {
                env.store.rejectPendingMemory(receipt.note)
                try check(env.store.error == nil && env.reopen().memory.memories.isEmpty && env.store.notes.isEmpty,
                          "Rejecting a newly written procedure durably removes it")
                continue
            }
            env.store.approvePendingMemory(receipt.note)
            try check(env.reopen().memory.memories.first?.status == .active && env.store.notes.isEmpty,
                      "Separate procedure approval activates and persists it")
            try check(env.store.memory.context(goal: content).usedIDs == [receipt.id], "Only approved procedure enters future context")
            for reapprove in [false, true] {
                let updated = "整理資料先核對來源", updateQuote = "更新為整理資料先核對來源"
                let model = ScriptedModel([.init(try memoryCommand("memory_search", ["query": "整理資料"])),
                    .init(try memoryEdit(receipt.id, quote: updateQuote, content: updated)), .init(finished)])
                let editing = env.session(model)
                let task = try start(editing, draft: updateQuote)
                await task.value
                let changed = try memoryReceipt(editing), calls = await model.requests
                try check(calls.count == 3 && editing.chatError == nil && editing.draft.isEmpty,
                          "The model's own procedure update continues to its final answer")
                try check(changed.status == .pending && env.store.canReviewMemory(changed.note)
                          && env.reopen().memory.memories.first?.status == .pending,
                          "Tool update of an active procedure requires separate reapproval")
                try check(env.store.memory.context(goal: updated).usedIDs.isEmpty,
                          "Updated procedure cannot enter context while reapproval is pending")
                if reapprove { env.store.approvePendingMemory(changed.note) }
                else { env.store.rejectPendingMemory(changed.note) }
                try check(env.store.error == nil && env.reopen().memory.memories.first?.id == receipt.id
                          && env.reopen().memory.memories.first?.content == (reapprove ? updated : content)
                          && env.reopen().memory.memories.first?.status == .active,
                          "Reapproval persists new procedure; rejection restores the earlier approved procedure")
                try check(env.store.notes.isEmpty, "Resolved procedure review removes its pending card")
            }
        }
    }

    /// An explicit 「請記住：…」 whose command was refused or could not be read (small main models,
    /// and once a larger one, iPhone runs of 285 and 287) is kept from the user's own words when
    /// it happens, so the model reads that it is saved and the answer matches 記住了. Commands
    /// that could not be read twice still get an answer, in one plain call with no command.
    @MainActor static func explicitRememberAfterRefusedSave() async throws {
        let said = "請記住：我喜歡喝無糖綠茶。", words = "我喜歡喝無糖綠茶", plainReply = "好的，我記住了。"
        let ungrounded = try memorySave("使用者喜歡無糖綠茶", quote: "我喜歡無糖綠茶")
        let duplicate = #"{"action":"memory_save","arguments":{"kind":"preference","content":"喜歡紅茶","content":"喜歡紅茶","quote":"我喜歡喝無糖綠茶"}}"#
        let profile = #"{"action":"profile_edit","arguments":{"op":"add","text":"喜歡紅茶","quote":"我喜歡紅茶"}}"#
        let search = #"{"action":"memory_search","arguments":{"query":""}}"#
        let edit = try memoryEdit(UUID(), quote: said, content: "喜歡紅茶")
        let unreadable = #"{"action":"memory_save","args":{"content":"喜歡紅茶"}}"#
        struct Case { let said: String, replies: [String], auto: Bool, kept: Bool, plain: Bool }
        var cases: [Case] = [ungrounded, duplicate, profile, search, edit].flatMap { command in
            [false, true].map { Case(said: said, replies: [command, finished], auto: $0, kept: true, plain: false) }
        }
        cases += [Case(said: said, replies: [unreadable, unreadable, plainReply], auto: false, kept: true, plain: true),
                  Case(said: said, replies: [unreadable, unreadable, #"{"action":"finish","answer":"好的，我記住了。"}"#], auto: true, kept: true, plain: true),
                  Case(said: "我喜歡喝無糖綠茶。", replies: [unreadable, unreadable, plainReply], auto: false, kept: false, plain: true),
                  Case(said: "我喜歡喝無糖綠茶。", replies: [ungrounded, finished], auto: true, kept: false, plain: false),
                  Case(said: "請記住我的密碼是 abcd1234", replies: [try memorySave("密碼是 abcd1234", quote: "密碼是 abcd1234"), finished], auto: true, kept: false, plain: false)]
        // No command came at all (已記錄 without one): the words are kept after the answer, with
        // automatic remembering off too. Words the profile already took are not kept twice.
        // An answer that declined to keep it is not overridden.
        let declined = #"{"action":"finish","answer":"抱歉，這個我不能幫你記。"}"#
        let profileEdit = #"{"action":"profile_edit","arguments":{"op":"add","text":"我喜歡喝無糖綠茶","quote":"我喜歡喝無糖綠茶"}}"#
        for (draft, replies, auto, expected) in [(said, [finished], false, [words]), ("我喜歡喝無糖綠茶。", [finished], false, []),
                                                 (said, [finished, #"{"ops":[]}"#], true, [words]),
                                                 (said, [profileEdit, finished], false, []), (said, [profileEdit, finished, #"{"ops":[]}"#], true, []),
                                                 ("請記住我的密碼是 abcd1234", [finished], false, []), ("記住我的提款卡 PIN 是 4829", [finished], false, []),
                                                 (said, [declined], false, []), (said, [declined, #"{"ops":[]}"#], true, [])] as [(String, [String], Bool, [String])] {
            let env = try Environment(); defer { try? env.close() }
            try check(env.store.updatePreferences { $0.autoRemember = auto }, "Automatic remembering set for an answer without a command")
            let model = ScriptedModel(replies.map { ScriptedModel.Response($0) }), session = env.session(model)
            let running = try start(session, draft: draft)
            await running.value
            await env.store.memoryOrganizingFinished()
            let count = await model.requests.count, memories = env.store.memory.memories
            try check(count == replies.count && session.entries.last?.outcome == nil && session.memoryReceipt == nil
                      && memories.map(\.content) == expected && env.store.notes.count == expected.count
                      && env.reopen().memory == env.store.memory,
                      "An explicit 請記住 without a command is kept once, after the answer: \(draft) \(auto) \(replies.count)")
        }
        for (index, c) in cases.enumerated() {
            let env = try Environment(); defer { try? env.close() }
            try check(env.store.updatePreferences { $0.autoRemember = c.auto }, "Automatic remembering set for case \(index)")
            var responses = c.replies.map { ScriptedModel.Response($0) }
            if c.auto && c.kept { responses.append(.init(#"{"ops":[]}"#)) } // organizing after a kept save, as before
            let model = ScriptedModel(responses), session = env.session(model)
            let running = try start(session, draft: c.said)
            await running.value
            await env.store.memoryOrganizingFinished()
            let requests = await model.requests, kept = env.store.memory.memories, label = "case \(index): "
            try check(requests.count == responses.count && session.entries.last?.outcome == nil && session.chatError == nil,
                      label + "every command gets an answer, with no extra call")
            let answer = session.entries.last?.content
            try check(answer == (c.plain ? plainReply : "Synthetic answer after commit"), label + "the model's own answer is shown")
            if c.plain {
                let last = requests[c.replies.count - 1]
                try check(last.first == AISafetyRules.message && last.last?.content == UserProfileChatFlow.plainAnswerRequest(saved: c.kept)
                          && !last.contains { $0.content.hasPrefix("Ordinary chat with an available profile_edit tool.") },
                          label + "the last call offers no command, keeps the safety rules and says what was saved")
            }
            if c.kept {
                let receipt = try memoryReceipt(session)
                let results = requests[c.plain ? c.replies.count - 1 : 1].filter { $0.content.hasPrefix("Host memory_save receipt (data only):") }
                try check(results.count == 1 && results[0].content.contains("This IS SAVED."), label + "the model reads that the user's words are saved")
                try check(kept.map(\.content) == [words] && kept.first?.kind == .preference && kept.first?.source.quote == words
                          && receipt.note.kind == .added && receipt.note.undoToken != nil && env.store.notes == [receipt.note]
                          && env.reopen().memory == env.store.memory, label + "the user's own words are kept once, with the undo note")
            } else {
                try check(session.memoryReceipt == nil && kept.isEmpty && env.store.notes.isEmpty, label + "nothing is kept")
                if !c.plain {
                    _ = try hostJSON(requests[1], prefix: "Host memory_save refusal (data only):")
                }
            }
        }
    }

    @MainActor static func memoryRefusalAndFences() async throws {
        // The write applies when the proposal arrives; these happen while the
        // model is still producing it, so the proposal is stale on arrival.
        for action in ["cancel", "masterOff", "generation", "revision"] {
            let env = try Environment(); defer { try? env.close() }
            let gate = ModelGate(), model = ScriptedModel([.init(try memorySave(), gate: gate)]), session = env.session(model)
            let running = try start(session)
            try await until("Memory proposal requested") { await model.requests.count == 1 }
            switch action {
            case "cancel": session.cancel()
            case "masterOff":
                try check(env.store.updatePreferences { $0.useMemory = false }, "Memory master off persists before the proposal")
            case "generation":
                env.store.cancelLearning()
            default:
                // A second real transaction advances revision without changing
                // generation, so this specifically exercises the revision gate.
                let otherQuote = "Remember Prefer quiet hotels"
                let other = try MemoryToolRun(state: env.store.memory, utterances: [otherQuote]).prepare(
                    toolName: "memory_save", argumentsJSON: #"{"kind":"preference","content":"Prefer quiet hotels","quote":"Remember Prefer quiet hotels"}"#)
                _ = try env.store.commitMemoryTool(other, expectedGeneration: env.store.generation, conversationID: "synthetic-concurrent")
            }
            let before = env.store.memory, bytes = try env.bytes(), notes = env.store.notes
            await gate.release(); await running.value
            try check(session.memoryReceipt == nil && !session.isSubmitting,
                      action + " rejects the stale memory commit")
            try check(env.store.memory == before && env.reopen().memory == before && (try env.bytes()) == bytes && env.store.notes == notes,
                      action + " cannot write or overwrite concurrent memory/notes")
            try check(ended(session, action == "cancel" ? .cancelled : .failed) && session.draft.isEmpty,
                      action + " ends without inventing a final answer")
            let calls = await model.requests.count
            try check(calls == 1, action + " emits no fabricated host receipt or continuation call")
        }
        let env = try Environment(); defer { try? env.close() }
        let run = MemoryToolRun(state: env.store.memory, utterances: [utterance])
        let prepared = try run.prepare(toolName: "memory_save", argumentsJSON:
            #"{"kind":"preference","content":"Prefer jasmine tea","quote":"Please remember Prefer jasmine tea"}"#)
        let generation = env.store.generation
        _ = try env.store.commitMemoryTool(prepared, expectedGeneration: generation, conversationID: "synthetic")
        let saved = env.store.memory, bytes = try env.bytes()
        do {
            _ = try env.store.commitMemoryTool(prepared, expectedGeneration: generation, conversationID: "synthetic")
            throw CheckFailure(check: "Memory transaction replay must reject")
        } catch let error as MemoryToolError { try check(error == .staleRevision, "Actual transaction rejects replayed memory revision") }
        try check(env.reopen().memory == saved && (try env.bytes()) == bytes, "Replayed memory transaction leaves disk unchanged")
        try check(env.store.updatePreferences { $0.useMemory = false }, "Disable memory for independent commit gate")
        let disabled = try env.bytes()
        do {
            _ = try env.store.commitMemoryTool(prepared, expectedGeneration: env.store.generation, conversationID: "synthetic")
            throw CheckFailure(check: "Disabled memory transaction must reject")
        } catch let error as MemoryToolError { try check(error == .disabled, "Commit checks master switch even with current generation") }
        try check((try env.bytes()) == disabled, "Disabled direct transaction writes no ciphertext")
        try check(env.store.updatePreferences { $0.useMemory = true }, "Enable memory again for the skill save gate")
        let skillGeneration = env.store.generation
        try check(env.store.clearAll(), "Clear all while a reply that may save a skill is running")
        let cleared = try env.bytes()
        do {
            _ = try env.store.commitChatSkillSave("---\nname: tea-notes\ndescription: Tea notes\n---\n# Tea notes\n",
                                                  version: nil, expectedGeneration: skillGeneration,
                                                  availableToolNames: [], builtinNames: [])
            throw CheckFailure(check: "Chat skill save after Clear all must reject")
        } catch let error as SkillChatSaveError {
            try check(error == .storageChanged, "Chat skill save from a reply started before Clear all is refused")
        }
        try check((try env.bytes()) == cleared && env.store.skills.installed.isEmpty,
                  "Refused chat skill save leaves the cleared store unchanged")
    }

    /// Same shared encrypted file as the attachment-fixture negative control:
    /// a second store changes it while the actual ChatSession waits for the
    /// model's proposal, so the write that follows must not overwrite it.
    @MainActor static func crossInstanceApprovalAndCancellation() async throws {
        for scenario in ["memory", "profile", "cancel"] {
            let env = try Environment(); defer { try? env.close() }
            let command = scenario == "profile" ? proposal : try memorySave()
            let gate = ModelGate(), model = ScriptedModel([.init(command, gate: gate), .init(finished)])
            let session = env.session(model), running = try start(session)
            try await until("Proposal requested") { await model.requests.count == 1 }
            let other = env.reopen()
            try check(other.updatePreferences { $0.useMemory = false }, "second store disables memory")
            let current = other.memory, ciphertext = try env.bytes(), keyIDs = Set(env.keys.values.keys)
            if scenario == "cancel" { session.cancel() }
            await gate.release(); await running.value
            let disk = env.reopen()
            try check(!disk.memory.preferences.useMemory && disk.memory == current && disk.memory.memories.isEmpty,
                      scenario + " retains newer master switch and no stale memory")
            try check(disk.profile.entries.isEmpty && (try env.bytes()) == ciphertext && Set(env.keys.values.keys) == keyIDs,
                      scenario + " leaves newer ciphertext, profile and keys unchanged")
            try check(session.memoryReceipt == nil && session.profileReceipt == nil
                      && ended(session, scenario == "cancel" ? .cancelled : .failed) && session.draft.isEmpty,
                      scenario + " creates no receipt and ends without an answer")
            let requests = await model.requests.count
            try check(requests == 1, scenario + " never retries or emits a fabricated receipt")
            if scenario != "cancel" {
                try check(session.entries.last?.content.contains("資料已變更") == true, "conflict tells user to reload and re-confirm")
            }
        }
        let env = try Environment(); defer { try? env.close() }
        let stale = env.reopen()
        try check(env.store.mutateProfile { try $0.add(text: "Prefer quiet hotels") }, "newer profile persisted")
        let current = try env.bytes(), keys = Set(env.keys.values.keys)
        try check(!stale.updatePreferences { $0.useMemory = false }, "stale preferences cannot overwrite profile")
        try check(!stale.mutateWeb { _, _ in }, "stale website writer cannot overwrite profile")
        try check(!stale.clearAll(), "stale clear cannot remove newer data or rotate key")
        try check((try env.bytes()) == current && Set(env.keys.values.keys) == keys &&
                  env.reopen().profile.snapshot().entries.first?.text == "Prefer quiet hotels",
                  "all stale writes preserve exact ciphertext, keys and newer profile")
        try check(stale.error?.contains("重新讀取") == true, "stale clear reports conflict")
        stale.reload()
        try check(stale.updatePreferences { $0.useMemory = false }, "explicit reload permits fresh action")
        try check(!env.reopen().memory.preferences.useMemory && env.reopen().profile.snapshot().entries.first?.text == "Prefer quiet hotels",
                  "fresh action preserves sibling profile")

        let contextEnv = try Environment(); defer { try? contextEnv.close() }
        try check(contextEnv.store.mutateProfile { try $0.add(text: "Private synthetic preference") }, "seed profile")
        let contextOther = contextEnv.reopen()
        try check(contextOther.updatePreferences { $0.useMemory = false }, "other store disables profile context")
        let contextModel = ScriptedModel([.init("fresh synthetic answer")]), contextSession = contextEnv.session(contextModel)
        contextSession.draft = "synthetic question"; contextSession.send()
        let contextRequests = await contextModel.requests.count
        try check(contextRequests == 0 && !contextSession.isSubmitting && contextSession.draft == "synthetic question" && !contextEnv.store.available,
                  "detected stale context stops send and preserves draft")
        try check(contextSession.chatError?.contains("重新讀取") == true, "chat reports stale context conflict")
        try check(contextEnv.store.error?.contains("重新讀取") == true, "stale context requests reload")

        let damagedEnv = try Environment(); defer { try? damagedEnv.close() }
        try Data("synthetic corrupt ciphertext".utf8).write(to: damagedEnv.file, options: .atomic)
        damagedEnv.store.reload()
        try check(damagedEnv.store.available && damagedEnv.store.setAsideNotice != nil
                  && (try? damagedEnv.bytes()) == nil, "corrupt vault is set aside and the store starts empty, like Play")
        let corruptPeer = damagedEnv.reopen()
        try check(damagedEnv.store.clearAll(), "explicit recovery clear rotates corrupt vault")
        let recovered = try damagedEnv.bytes(), recoveredKeys = Set(damagedEnv.keys.values.keys)
        try check(!corruptPeer.clearAll(), "stale recovery confirmation cannot clear newer vault")
        try check((try damagedEnv.bytes()) == recovered && Set(damagedEnv.keys.values.keys) == recoveredKeys,
                  "stale recovery preserves newer ciphertext and keys")

        let emptyRoot = FileManager.default.temporaryDirectory.appendingPathComponent("woow-learning-empty-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: emptyRoot) }
        let emptyFile = emptyRoot.appendingPathComponent("learning.vault"), emptyKeys = SyntheticKeys()
        func emptyStore() -> LearningStore { LearningStore(vault: EncryptedLearningFile(url: emptyFile, keys: emptyKeys)) }
        let first = emptyStore(), second = emptyStore()
        try check(first.available && second.available, "both instances initially see an absent vault")
        try check(first.updatePreferences { $0.useMemory = false }, "first instance creates encrypted vault")
        let created = try Data(contentsOf: emptyFile), createdKeys = Set(emptyKeys.values.keys)
        try check(!second.mutateProfile { try $0.add(text: "Stale synthetic write") }, "second instance cannot overwrite newly created vault")
        try check((try Data(contentsOf: emptyFile)) == created && Set(emptyKeys.values.keys) == createdKeys,
                  "absent-to-present conflict preserves exact bytes and keys")

        let busyEnv = try Environment(); defer { try? busyEnv.close() }
        let run = MemoryToolRun(state: busyEnv.store.memory, utterances: [utterance])
        let pending = try run.prepare(toolName: "memory_save", argumentsJSON:
            #"{"kind":"preference","content":"Prefer jasmine tea","quote":"Please remember Prefer jasmine tea"}"#)
        let busyBytes = try busyEnv.bytes(), busyKeys = Set(busyEnv.keys.values.keys)
        let locker = EncryptedLearningFile(url: busyEnv.file, keys: busyEnv.keys)
        try locker.withExclusiveAccess {
            do {
                _ = try busyEnv.store.commitMemoryTool(pending, expectedGeneration: busyEnv.store.generation,
                                                       conversationID: "synthetic")
                throw CheckFailure(check: "held lock must not block or allow commit")
            } catch LearningFileError.busy { assertions += 1 }
            try check(busyEnv.store.error?.contains("正在其他位置") == true, "busy status is actionable")
            try check((try busyEnv.bytes()) == busyBytes && Set(busyEnv.keys.values.keys) == busyKeys,
                      "busy lock leaves ciphertext and keys unchanged")
        }
        _ = try busyEnv.store.commitMemoryTool(pending, expectedGeneration: busyEnv.store.generation,
                                               conversationID: "synthetic")
        try check(busyEnv.reopen().memory.memories.count == 1, "review can be committed after unchanged lock is released")
    }

    @MainActor static func memorySearchGrounding() async throws {
        for scenario in ["noSearch", "guessedID", "emptySearch", "negatedEdit", "foreignQuote"] {
            let env = try Environment(); defer { try? env.close() }
            try check(env.store.mutateMemory { _ = try $0.add(kind: .preference, content: text) }, "Seed one real encrypted search candidate")
            let id = env.store.memory.memories[0].id
            let quote = "Update Prefer jasmine tea to Prefer green tea"
            let prompt = scenario == "foreignQuote" ? "Explain memory search" : scenario == "negatedEdit" ? "Do not " + quote : quote
            var responses: [ScriptedModel.Response] = []
            if scenario != "noSearch" {
                responses.append(.init(try memoryCommand("memory_search", ["query": scenario == "emptySearch" ? "unmatchedsynthetic" : "jasmine tea"])))
            }
            responses.append(.init(try memoryEdit(scenario == "guessedID" ? UUID() : id, quote: quote, content: "Prefer green tea")))
            responses.append(.init(finished))
            let model = ScriptedModel(responses), session = env.session(model)
            let running = try start(session, draft: prompt)
            let before = env.store.memory, bytes = try env.bytes() // After legitimate context markUsed.
            await running.value
            try check(session.memoryReceipt == nil && session.entries.last?.outcome == nil
                      && session.entries.last?.content == "Synthetic answer after commit",
                      scenario + " cannot reach a write with an ungrounded target or request; the user still gets an answer")
            try check((try env.bytes()) == bytes && env.reopen().memory == before && env.store.notes.isEmpty,
                      scenario + " writes nothing after context capture")
            let requests = await model.requests
            if scenario != "noSearch" {
                let result = try hostJSON(requests[1], prefix: "Host memory_search result (data only):")
                let found = result["memories"] as? [[String: Any]]
                try check(found?.count == (scenario == "emptySearch" ? 0 : 1),
                          "Negative edit case observes its actual bounded search result")
                if scenario != "emptySearch" {
                    try check(found?.first?["id"] as? String == id.uuidString,
                              "Guessed or ungrounded edit is tested against a successfully searched real ID")
                }
            }
            try check(requests.count == responses.count && session.draft.isEmpty
                      && requests.last?.last?.content.hasPrefix("Host memory_edit refusal (data only):") == true,
                      scenario + " tells the model why, without retries or fabricated success")
        }
    }

    @MainActor static func memoryWriteFailureAndPriorReceipt() async throws {
        for failure in ["filesystem", "keyRead", "priorReceipt"] {
            let env = try Environment(); defer { try? env.close() }
            let secondQuote = "Please remember Prefer green tea"
            let gate = ModelGate()
            let model = ScriptedModel(failure == "priorReceipt"
                ? [.init(try memorySave()), .init(finished), .init(try memorySave("Prefer green tea", quote: secondQuote), gate: gate)]
                : [.init(try memorySave(), gate: gate)])
            let session = env.session(model)
            var publications = 0
            let subscription = session.$memoryReceipt.compactMap { $0 }.sink { _ in publications += 1 }
            defer { subscription.cancel() }
            if failure == "priorReceipt" { _ = try await appliedMemory(session, task: start(session)) }
            let oldReceipt = session.memoryReceipt, oldEntries = session.entries.map(\.id)
            let prompt = failure == "priorReceipt" ? secondQuote : utterance
            let running = try start(session, draft: prompt)
            try await until("Failing write proposal requested") { await model.requests.count == (failure == "priorReceipt" ? 3 : 1) }
            let before = env.store.memory, bytes = try env.bytes(), notes = env.store.notes, count = publications
            if failure == "keyRead" { env.keys.failReads = true } else { try env.blockWrite() }
            await gate.release(); await running.value
            if failure == "keyRead" { env.keys.failReads = false } else { try env.restoreWrite() }
            try check(publications == count && session.memoryReceipt?.id == oldReceipt?.id,
                      failure + " never publishes a receipt for a failed memory write")
            try check(env.store.memory == before && env.reopen().memory == before && (try env.bytes()) == bytes && env.store.notes == notes,
                      failure + " preserves ciphertext, published memory and any earlier undo card")
            let reason = session.entries.last?.content ?? ""
            try check(ended(session, .failed) && (reason.contains("學習資料無法儲存") || reason.contains("重新讀取"))
                      && !reason.contains("後續模型回覆未完成"),
                      failure + " reports actual storage failure, not a network error or a committed new write")
            try check(Array(session.entries.map(\.id).prefix(oldEntries.count)) == oldEntries
                      && session.entries.count == oldEntries.count + 2 && session.draft.isEmpty,
                      failure + " keeps the history; the failed turn follows it")
            let calls = await model.requests.count
            try check(calls == (failure == "priorReceipt" ? 3 : 1), failure + " emits no continuation receipt after failed persistence")
        }
    }

    @MainActor static func memoryPostCommitAndLateCancellation() async throws {
        for action in ["disconnect", "cancel"] {
            let env = try Environment(); defer { try? env.close() }
            let gate = ModelGate(), model = ScriptedModel([.init(try memorySave()), .init(nil, gate: gate)])
            let session = env.session(model), running = try start(session)
            try await until("Memory receipt committed before disconnected final reply") { await model.requests.count == 2 }
            let receipt = try memoryReceipt(session), bytes = try env.bytes()
            if action == "cancel" { session.cancel() }
            await gate.release(); await running.value
            try check(session.memoryReceipt?.id == receipt.id && env.store.notes == [receipt.note] && (try env.bytes()) == bytes,
                      action + " after commit preserves real saved memory receipt and undo card")
            try check(env.reopen().memory.memories.map(\.content) == [text]
                      && ended(session, action == "cancel" ? .cancelled : .failed) && session.draft.isEmpty,
                      action + " preserves one durable memory without fabricating a completed reply")
            if action == "disconnect" {
                try check(session.entries.last?.content.contains("記憶修改已儲存") == true,
                          "Post-commit memory error acknowledges actual saved side effect")
            }
            env.store.undo(receipt.note)
            try check(env.store.error == nil && env.reopen().memory.memories.isEmpty, "Post-commit disconnect/cancel still permits real durable undo")
        }
        for phase in ["beforeSearch", "afterSearch", "beforeSave"] {
            let env = try Environment(); defer { try? env.close() }
            try check(env.store.mutateMemory { _ = try $0.add(kind: .preference, content: text) }, "Seed late-response memory candidate")
            let gate = ModelGate(), id = env.store.memory.memories[0].id
            let quote = "Update Prefer jasmine tea to Prefer green tea"
            let search = try memoryCommand("memory_search", ["query": "jasmine tea"])
            let responses: [ScriptedModel.Response]
            if phase == "beforeSave" { responses = [.init(try memorySave("Prefer green tea", quote: quote), gate: gate)] }
            else if phase == "beforeSearch" { responses = [.init(search, gate: gate)] }
            else { responses = [.init(search), .init(try memoryEdit(id, quote: quote, content: "Prefer green tea"), gate: gate)] }
            let model = ScriptedModel(responses), session = env.session(model), running = try start(session, draft: quote)
            try await until("Delayed memory response reached actual client") { await model.requests.count == responses.count }
            let before = env.store.memory, bytes = try env.bytes()
            session.cancel()
            await gate.release(); await running.value // Join the original task, not just isSubmitting.
            try check(session.memoryReceipt == nil && ended(session, .cancelled) && session.draft.isEmpty,
                      phase + " late response cannot resurrect a cancelled memory flow")
            try check(env.reopen().memory == before && (try env.bytes()) == bytes && env.store.notes.isEmpty,
                      phase + " late response cannot write or publish a note")
            let calls = await model.requests.count
            try check(calls == responses.count, phase + " cancellation prevents any following model call")
        }
    }

    @MainActor static func skillSaveSkipsDuplicateExtraction() async throws {
        let markdown = """
        ---
        name: order-coffee
        display: 點咖啡
        description: 使用者要照常點咖啡時用
        aliases: ["點咖啡"]
        ---
        ## 入口
        先問要哪一家店。
        ## 步骤
        1. 選擇咖啡。
        ## 容易出错的地方
        不要重複下單。
        ## 怎样算办成
        拿到訂單編號。
        ## 什么时候停下交给用户
        要付款的時候。
        """
        for succeeds in [true, false] {
            let env = try Environment(); defer { try? env.close() }
            try check(env.store.updatePreferences { $0.autoRemember = true }, "enable extraction")
            let quote = "把點咖啡的做法存成技能"
            let command = try memoryCommand("skill_save", ["markdown": succeeds ? markdown : "invalid", "quote": quote])
            let extraction = #"{"ops":[{"op":"add","kind":"procedure","content":"點咖啡的做法","quote":"點咖啡的做法"}]}"#
            let model = ScriptedModel([.init(command), .init(finished), .init(extraction)])
            let session = env.session(model)
            let task = try start(session, draft: quote)
            await task.value
            await env.store.memoryOrganizingFinished()
            let calls = await model.requests.count
            if succeeds {
                try check(env.reopen().skills.installed.count == 1, "successful skill save is durable")
                try check(env.reopen().memory.memories.isEmpty && calls == 2, "successful skill save does not create a duplicate pending procedure")
            } else {
                try check(env.reopen().skills.installed.isEmpty && env.reopen().memory.memories.count == 1 && calls == 3,
                          "failed skill save still permits ordinary extraction")
            }
        }
    }

    @MainActor static func memoryNotesThroughExtraction() async throws {
        for outcome in ["newMemory", "empty", "failure", "cancel"] {
            let env = try Environment(); defer { try? env.close() }
            try check(env.store.updatePreferences { $0.autoRemember = true }, "Enable actual background extraction")
            let quote = "我喜歡喝茶，也喜歡散步", content = "我喜歡喝茶"
            let extracted = #"{"ops":[{"op":"add","kind":"preference","content":"我喜歡散步","quote":"喜歡散步"}]}"#
            let gate = ModelGate()
            let reply = outcome == "failure" ? nil : outcome == "empty" ? #"{"ops":[]}"# : extracted
            let model = ScriptedModel([.init(try memorySave(content, quote: quote)), .init(finished), .init(reply, gate: gate)])
            let session = env.session(model)
            let receipt = try await appliedMemory(session, task: start(session, draft: quote))
            try await until("Actual background extractor started") { await model.requests.count == 3 }
            guard let extraction = Mirror(reflecting: env.store).children.first(where: { $0.label == "extraction" })?.value as? Task<Void, Never> else {
                throw CheckFailure(check: "Observe actual background extraction task")
            }
            let before = env.store.memory, bytes = try env.bytes()
            try check(env.store.isLearning && env.store.notes == [receipt.note], "Tool undo card exists while actual extraction is pending")
            if outcome == "cancel" { env.store.cancelLearning() }
            await gate.release(); await extraction.value
            try check(!env.store.isLearning && session.memoryReceipt?.id == receipt.id && session.entries.count == 2,
                      outcome + " extraction cannot erase actual chat receipt or delivered reply")
            try check(env.store.notes.contains(receipt.note), outcome + " background extraction preserves the tool's undo card")
            if outcome == "newMemory" {
                try check(env.reopen().memory.memories.map(\.content) == [content, "我喜歡散步"] && env.store.notes.count == 2,
                          "Actual extractor adds a different durable record without replacing the tool card")
            } else {
                try check(env.reopen().memory == before && (try env.bytes()) == bytes && env.store.notes == [receipt.note],
                          outcome + " extraction leaves committed memory and ciphertext unchanged")
            }
            let calls = await model.requests
            try check(calls.count == 3 && calls[2].count == 2 && calls[2][0].content.hasPrefix("Propose durable personal memories"),
                      "Third call is the actual separate MemoryExtractor, not a fabricated tool continuation")
            env.store.undo(receipt.note)
            try check(env.store.error == nil && env.reopen().memory.memories.map(\.content) == (outcome == "newMemory" ? ["我喜歡散步"] : []),
                      outcome + " original tool undo remains effective after background extraction")
        }
    }

    /// Like Android's RunLearning: a reply whose own tool forgot a memory is not
    /// organized again. On the iPhone the organizer read the same words and then
    /// forgot the similar memory the person had kept.
    @MainActor static func toolForgetSkipsExtraction() async throws {
        for path in ["chat", "mcp"] {
            let env = try Environment(); defer { try? env.close() }
            try check(env.store.updatePreferences { $0.autoRemember = true }, path + ": enable background extraction")
            try check(env.store.mutateMemory {
                _ = try $0.add(kind: .preference, content: "Prefer jasmine tea", keywords: ["tea"])
                _ = try $0.add(kind: .preference, content: "Prefer green tea", keywords: ["tea"])
            }, path + ": seed two similar memories")
            guard let jasmine = env.store.memory.memories.first(where: { $0.content == "Prefer jasmine tea" })?.id else {
                throw CheckFailure(check: path + ": jasmine memory ID")
            }
            let quote = "Please forget my tea preference, the jasmine one"
            // What the organizer answered on the iPhone: the same words, aimed at what was left.
            let organizer = ##"{"ops":[{"op":"forget","target":"#1","quote":"forget my tea preference"}]}"##
            let model = ScriptedModel([.init(try memoryCommand("memory_search", ["query": "tea"])),
                                       .init(try memoryEdit(jasmine, quote: quote)), .init(finished), .init(organizer)])
            let connection = path == "mcp" ? try await connectedMCP(LearningMCPServer()) : nil
            defer { connection?.disconnect() }
            let session = env.session(model)
            let running: Task<Void, Never>
            if let connection { running = try startMCP(session, connection: connection, draft: quote) }
            else { running = try start(session, draft: quote) }
            await running.value
            try await until(path + ": background learning idle") { !env.store.isLearning }
            let calls = await model.requests
            try check(session.chatError == nil && session.entries.count == 2 && calls.count == 3,
                      path + ": after its tool forgot a memory, the reply ends without an organizer request")
            try check(env.reopen().memory.memories.map(\.content) == ["Prefer green tea"],
                      path + ": only the memory the person named is forgotten")
        }
    }

    #if DEBUG
    @MainActor static func actualUIFixtureMCPLearning() async throws {
        let env = try Environment(); defer { try? env.close() }
        let client = RecordingUIModel()
        let connection = MCPSession(repository: SyntheticMCPEndpoint(), clientFactory: { _ in UITestMCPFixture() })
        connection.connect()
        try await until("Actual MCP UI fixture discovery") { !connection.isBusy }
        try check(connection.phase == .connected, "Actual fixture discovers its real selected catalog")
        connection.selectTool("fixture_echo", enabled: true)
        defer { connection.disconnect() }
        let prompt = "[fixture:mcp-memory] Remember preference Prefer jasmine tea"
        // The UI fixture model names the tool of fixture server A.
        let session = env.session(client), running = try startMCP(session, connection: connection, draft: prompt,
                                                                    record: MCPFixtureServer.a.record)
        await running.value
        try check(session.mcpSteps.map(\.proposal.action) == [.callTool(name: UITestMCPFixture.modelName("fixture_echo"),
                                                                           arguments: .object(["text": .string("hello")]))],
                  "Actual fixture remote call ran with unchanged arguments and no approval")
        let saved = env.reopen().memory.memories.first
        try check(saved?.source.quote == prompt && saved?.content == text && saved?.keywords == ["jasmine", "tea"],
                  "Actual mixed fixture memory quote/content/keywords match UI contract")
        let receipt = try memoryReceipt(session), requests = await client.requests
        try check(session.chatError == nil && session.entries.last?.content == "MCP 記憶流程已完成。",
                  "Actual fixture final answer requires a committed receipt")
        try check(requests.count == 3 && session.mcpSteps.count == 1 && env.reopen().memory.memories.first?.id == receipt.id,
                  "Actual mixed fixture passed real remote execution and encrypted local transaction")
        env.store.undo(receipt.note)
        try check(env.reopen().memory.memories.isEmpty, "Actual fixture memory undo persists")
    }

    @MainActor static func actualUIFixtureMemoryEdits() async throws {
        let env = try Environment(); defer { try? env.close() }
        let client = RecordingUIModel(), session = env.session(client)
        let cases: [(String, MemoryToolOperation, [String])] = [
            ("Remember preference Prefer jasmine tea", .add, [text]),
            ("Update Prefer jasmine tea to Prefer coffee", .update, ["Prefer coffee"]),
            ("Delete Prefer coffee", .delete, []),
        ]
        var savedID: UUID?
        for (prompt, operation, expected) in cases {
            let callOffset = await client.requests.count
            let running = try start(session, draft: prompt)
            await running.value
            try check(env.reopen().memory.memories.map(\.content) == expected,
                      "Actual memory fixture operation survives authenticated encrypted reopen")
            let requests = await client.requests
            let receipt = try memoryReceipt(session)
            if operation == .add { savedID = receipt.id }
            try check(receipt.id == savedID && receipt.op == (operation == .add ? nil : operation.rawValue) && env.store.notes == [receipt.note],
                      "Actual fixture retains durable receipt and undo card")
            if operation != .add {
                let found = try hostJSON(requests[callOffset + 1], prefix: "Host memory_search result (data only):")
                let items = found["memories"] as? [[String: Any]]
                try check(items?.count == 1 && items?.first?["id"] as? String == savedID?.uuidString,
                          "Actual fixture edit ID comes from the sole real host search result")
            }
            // Like the Play build, every applied change continues to the final answer.
            try check(session.entries.last?.content == "記憶工具已完成。" && session.chatError == nil && session.draft.isEmpty
                      && requests.count - callOffset == (operation == .add ? 2 : 3),
                      "Fixture change continues with the committed receipt")
            if operation == .add {
                let result = try hostJSON(requests.last!, prefix: "Host memory_save receipt (data only):")
                try check(result["id"] as? String == savedID?.uuidString, "Additive fixture continues with the committed ID")
            }
            if operation == .update {
                try check(env.reopen().memory.memories.first?.keywords == ["coffee"],
                          "Actual update fixture persists its grounded replacement keywords")
            }
            if operation == .delete {
                guard let card = env.store.notes.first(where: { $0.undoToken == receipt.note.undoToken }) else {
                    throw CheckFailure(check: "Actual fixture deletion has a user-reachable undo card")
                }
                env.store.undo(card)
                try check(env.store.error == nil && env.reopen().memory.memories.first?.id == savedID
                          && env.reopen().memory.memories.first?.content == "Prefer coffee" && env.store.notes.isEmpty,
                          "Actual fixture deletion can be durably undone through its published card")
            }
        }
        for approveProcedure in [false, true] {
            let fresh = try Environment(); defer { try? fresh.close() }
            let model = RecordingUIModel(), other = fresh.session(model)
            let prompt = "Remember procedure Check invoices before paying", content = "Check invoices before paying"
            let running = try start(other, draft: prompt)
            await running.value
            let receipt = try memoryReceipt(other)
            try check(receipt.status == .pending && fresh.reopen().memory.memories.first?.content == content
                      && fresh.reopen().memory.memories.first?.source.quote == content
                      && fresh.store.canReviewMemory(receipt.note) && fresh.store.memory.context(goal: content).usedIDs.isEmpty,
                      "Actual fixture write persists a separately pending procedure excluded from future context")
            try check(other.entries.last?.content == "記憶工具已完成。" && other.chatError == nil,
                      "Actual procedure fixture final answer follows durable write receipt")
            if approveProcedure { fresh.store.approvePendingMemory(receipt.note) }
            else { fresh.store.rejectPendingMemory(receipt.note) }
            try check(fresh.store.error == nil && fresh.store.notes.isEmpty,
                      "Actual procedure separate approval/refusal resolves its pending card")
            try check(fresh.reopen().memory.memories.map(\.content) == (approveProcedure ? [content] : [])
                      && fresh.store.memory.context(goal: content).usedIDs == (approveProcedure ? [receipt.id] : []),
                      "Actual fixture procedure becomes usable only after separate approval; rejection removes it")
            let requests = await model.requests
            try check(requests.count == 2, "Procedure approval/refusal adds no fabricated fixture model calls")
        }
    }

    @MainActor static func actualUIFixtureEdits() async throws {
        let env = try Environment(); defer { try? env.close() }
        let session = env.session(UITestChatModelClient())
        let cases: [(String, [String])] = [
            ("Remember Prefer tea", ["Prefer tea"]),
            ("Replace Prefer tea with Prefer walks", ["Prefer walks"]),
            ("Delete Prefer walks", []),
        ]
        for (prompt, expected) in cases {
            let running = try start(session, draft: prompt)
            await running.value
            try check(env.reopen().profile.snapshot().entries.map(\.text) == expected, "Actual fixture operation survives encrypted reopen")
            // Like the Play build, profile_edit applies with no review and the
            // reply continues, for additions and destructive changes alike.
            try check(session.profileReceipt?.applied == true && session.entries.last?.content == "個人檔案工具已完成。"
                      && session.chatError == nil && session.draft.isEmpty,
                      "Fixture change applies and resumes to the final answer")
        }
        try check(env.store.profile.entries.count == 2 && env.store.profile.entries.allSatisfy { $0.status == .superseded },
                  "Fixture replace/delete retain the actual profile history")
        try check(session.profileReceipt != nil && session.profileReceipt?.id == nil,
                  "Delete still publishes successful receipt without a new entry ID")
    }
    #endif

    #if PROFILE_CHAT_APP_STANDALONE
    /// Play's RunLearning for chat (RunLearning.kt:85-157): a web task's steps as
    /// executed actions, a judged-done task drafted under 待確認 with Play's note,
    /// and skill outcomes (regular after a done run, paused after failures).
    @MainActor static func chatLearningLikePlay() async throws {
        let env = try Environment(); defer { try? env.close() }
        let url = URL(string: "https://shop.example.invalid/jackets")!
        let site = "shop.example.invalid"
        let steps = [
            ChatWebStep(id: 1, kind: .open, site: site, title: "Jackets", url: url, succeeded: true),
            ChatWebStep(id: 2, kind: .read, site: site, title: "Jackets", url: url, succeeded: true),
            ChatWebStep(id: 3, kind: .tap, site: site, title: "Menu", url: url, succeeded: true),
            ChatWebStep(id: 4, kind: .type, site: site, title: "Search box", url: url, succeeded: true),
            ChatWebStep(id: 5, kind: .select, site: site, title: "Size", url: url, succeeded: true),
            ChatWebStep(id: 6, kind: .scroll, site: site, title: "", url: url, succeeded: true),
            ChatWebStep(id: 7, kind: .back, site: site, title: "Shop", url: url, succeeded: true),
            ChatWebStep(id: 8, kind: .confirm, site: site, title: "Order", url: nil, succeeded: true),
        ]
        let read = "Order status: the size M jacket is in stock and ready to ship."
        let result = ChatWebTaskResult(status: .succeeded, answer: "The size M jacket is in stock.", reason: nil, stop: nil,
                                       error: nil, sources: [], pagesRead: [], steps: steps, modelCalls: 4, evidence: [2: read])
        let actions = ChatWebLearningEvidence.actions(from: result)
        try check(actions.map(\.toolName) == ["web_navigate", "web_read_page", "web_tap", "web_type_text", "web_select",
                                               "web_scroll", "web_back"], "steps map to Play's web tools; a confirmation is no action")
        try check(actions[1].kind == .observation && actions[1].result == read && actions[1].observedURL == url,
                  "a read keeps what was read, with its page")
        try check(actions.filter { $0.kind != .observation }.allSatisfy { !$0.result.isEmpty && $0.observedURL == nil },
                  "an action has a result to count and no page of its own")
        try check(SkillLearningService.countedActions(actions) == 6, "six distinct actions count toward Play's five")
        let judge = #"{"outcome":"done","reason":"In stock.","evidence":[{"actionID":"step-2","quote":"the size M jacket is in stock and ready to ship"}]}"#
        let draft = """
        ---
        name: check-stock
        description: 查商品有沒有現貨
        ---
        ## 入口
        打開商店頁。
        ## 步骤
        1. 用 `web_tap` 打開選單。
        ## 容易出错的地方
        - 尺寸要選對。
        ## 怎样算办成
        - 看到現貨字樣。
        ## 什么时候停下交给用户
        - 要付款的時候。
        """
        let configuration = ModelConfiguration(baseURL: URL(string: "https://profile-check.example.invalid/v1")!, model: "synthetic")
        let model = ScriptedModel([.init(judge), .init(draft)])
        let assessment = try await SkillLearningService(client: model).assess(goal: "那件外套 M 號有沒有貨",
            answer: result.answer ?? "", actions: actions, state: env.store.skills,
            availableToolNames: ChatWebCommand.toolNames, configuration: configuration, apiKey: "synthetic-not-a-key")
        try check(assessment.proposal != nil, "a judged-done web task of five or more actions is drafted (Play's Eligibility)")
        try check(!env.store.applyChatLearning(assessment, availableToolNames: ChatWebCommand.toolNames, builtinNames: [],
                                               expectedGeneration: UUID()) && env.store.skills.pending.isEmpty,
                  "a reply from before Clear all or another change learns nothing")

        // Through the chat session: a short task or one the user finished asks
        // nothing; the full one is judged and drafted in the background.
        let quiet = ScriptedModel([]), session = env.session(quiet)
        let short = ChatWebTaskResult(status: .succeeded, answer: "In stock.", reason: nil, stop: nil, error: nil,
                                      sources: [], pagesRead: [], steps: Array(steps.prefix(4)), modelCalls: 2, evidence: [2: read])
        let interrupted = ChatWebTaskResult(status: .succeeded, answer: "In stock.", reason: nil, stop: nil, error: nil,
                                            sources: [], pagesRead: [], steps: steps, modelCalls: 4, evidence: [2: read],
                                            userInterrupted: true)
        for ended in [short, interrupted] {
            session.learnFromWebTask(ended, goal: "那件外套 M 號有沒有貨", generation: env.store.generation,
                                     client: quiet, configuration: configuration, key: "synthetic-not-a-key")
        }
        for _ in 0..<20 { await Task.yield() }
        let quietRequests = await quiet.requests
        try check(quietRequests.isEmpty, "below five actions, or with the user's part, no judge request")
        let learning = ScriptedModel([.init(judge), .init(draft)])
        session.learnFromWebTask(result, goal: "那件外套 M 號有沒有貨", generation: env.store.generation,
                                 client: learning, configuration: configuration, key: "synthetic-not-a-key")
        try await until("the judged task is learned") { env.store.skills.pending.count == 1 }
        let learningRequests = await learning.requests
        try check(learningRequests.count == 2, "one judge and one draft request")
        guard let pending = env.store.skills.pending.first, env.store.skills.pending.count == 1 else {
            throw CheckFailure(check: "one learned draft under 待確認")
        }
        try check(pending.source == .learned && env.store.skills.installed.isEmpty, "a draft waits for the user, never auto-installed")
        try check(env.store.skillNotes.map(\.kind) == [.learned(draftID: pending.id, description: "查商品有沒有現貨")],
                  "Play's skill_learned note with the draft to open")
        try check(env.reopen().skills == env.store.skills, "the draft is written before it is shown")
        env.store.requestPendingSkills()
        try check(env.store.pendingSkillsRequest != nil, "看看 asks the memory page for 待確認")
        env.store.pendingSkillsShown()
        try check(env.store.pendingSkillsRequest == nil, "the page takes the request once")

        try check(env.store.mutateSkills { _ = try $0.approveDraft(id: pending.id, availableToolNames: LearningStore.skillToolNames) },
                  "accept the draft to try it")
        let trial = env.store.skills.installed[0]
        try check(trial.status == .trial, "an accepted draft starts on trial")
        let used = SkillUsedReference(name: trial.name, fingerprint: trial.fingerprint, followed: true)
        env.store.clearSkillNotes()
        try check(!env.store.recordChatSkillOutcomes([used], evidence: SkillRunEvidence(end: .succeeded, outcome: .done,
                  wasRead: true, followed: true), expectedGeneration: UUID()) && env.store.skills.installed[0].status == .trial,
                  "a stale outcome is not recorded")
        try check(env.store.recordChatSkillOutcomes([used], evidence: SkillRunEvidence(end: .succeeded, outcome: .done,
                  wasRead: true, followed: true), expectedGeneration: env.store.generation), "done outcome recorded")
        try check(env.store.skills.installed[0].status == .active, "a done run turns a trial skill regular")
        try check(env.store.skillNotes.map(\.kind) == [.verified(name: "check-stock")], "Play's skill_verified note")
        let failed = SkillRunEvidence(end: .failed, failureKind: .stepLimit, wasRead: true, followed: true)
        env.store.clearSkillNotes()
        _ = env.store.recordChatSkillOutcomes([used], evidence: failed, expectedGeneration: env.store.generation)
        try check(env.store.skills.installed[0].status == .active && env.store.skillNotes.isEmpty, "one failure keeps it in use")
        _ = env.store.recordChatSkillOutcomes([used], evidence: failed, expectedGeneration: env.store.generation)
        try check(env.store.skills.installed[0].status == .suspended && env.store.skillNotes.map(\.kind) == [.suspended],
                  "it pauses after it kept failing, with Play's skill_suspended note")
        try check(env.reopen().skills == env.store.skills, "outcomes are written before they are shown")
        try check(env.store.clearAll() && env.store.skillNotes.isEmpty, "Clear all drops the notes")
    }

    @MainActor static func main() async {
        do {
            if ProcessInfo.processInfo.environment["WOOW_CHAT_CONTEXT_ONLY"] == "1" {
                #if DEBUG
                try await group("mcpHeldCallKeepsMemoryWritable", mcpHeldCallKeepsMemoryWritable)
                #endif
                try await group("mcpCallsSurviveLearningChanges", mcpCallsSurviveLearningChanges)
                try await group("sameStoreChangesKeepReplies", sameStoreChangesKeepReplies)
                try await group("chatRepliesIgnoreLearningChanges", chatRepliesIgnoreLearningChanges)
                let data = try JSONSerialization.data(withJSONObject: ["passed": assertions, "failed": 0,
                    "groups": groups, "native_ui_executed": false, "real_encrypted_files": true], options: [.sortedKeys])
                print(String(decoding: data, as: UTF8.self)); return
            }
            if ProcessInfo.processInfo.environment["WOOW_CROSS_INSTANCE_ONLY"] == "1" {
                try await group("crossInstanceApprovalAndCancellation", crossInstanceApprovalAndCancellation)
                let data = try JSONSerialization.data(withJSONObject: ["passed": assertions, "failed": 0,
                    "groups": groups, "native_ui_executed": false, "real_encrypted_files": true], options: [.sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                return
            }
            try await group("encryptedTransaction", transactionChecks)
            try await group("appliedDurableReceipt", appliedReceipt)
            try await group("lateProposals", lateProposals)
            try await group("actualWriteFailure", failedWrites)
            try await group("postCommitFailure", postCommitFailure)
            try await group("groundingAndOrdinaryChat", groundingAndOrdinary)
            try await group("priorReceiptAndFailedNewWrite", priorReceiptAndFailedNewWrite)
            try await group("twentyTurnContextWindow", twentyTurnContextWindow)
            try await group("memorySaveSearchEditUndo", memorySaveSearchEditUndo)
            try await group("memoryProcedureReview", memoryProcedureReview)
            try await group("memoryRefusalAndFences", memoryRefusalAndFences)
            try await group("explicitRememberAfterRefusedSave", explicitRememberAfterRefusedSave)
            try await group("crossInstanceApprovalAndCancellation", crossInstanceApprovalAndCancellation)
            #if DEBUG
            try await group("mcpHeldCallKeepsMemoryWritable", mcpHeldCallKeepsMemoryWritable)
            #endif
            try await group("mcpCallsSurviveLearningChanges", mcpCallsSurviveLearningChanges)
            try await group("sameStoreChangesKeepReplies", sameStoreChangesKeepReplies)
            try await group("chatRepliesIgnoreLearningChanges", chatRepliesIgnoreLearningChanges)
            try await group("memorySearchGrounding", memorySearchGrounding)
            try await group("chatLearningLikePlay", chatLearningLikePlay)
            try await group("memoryWriteFailureAndPriorReceipt", memoryWriteFailureAndPriorReceipt)
            try await group("memoryPostCommitAndLateCancellation", memoryPostCommitAndLateCancellation)
            try await group("skillSaveSkipsDuplicateExtraction", skillSaveSkipsDuplicateExtraction)
            try await group("memoryNotesThroughExtraction", memoryNotesThroughExtraction)
            try await group("toolForgetSkipsExtraction", toolForgetSkipsExtraction)
            try await group("mcpRemoteCallThenMemorySave", mcpRemoteCallThenMemorySave)
            try await group("mcpSlowServerDoesNotBlockTheOthers", mcpSlowServerDoesNotBlockTheOthers)
            try await group("mcpProfileReceiptSurvivesRemoteFailure", mcpProfileReceiptSurvivesRemoteFailure)
            try await group("mcpMemorySearchDeleteAndFences", mcpMemorySearchDeleteAndFences)
            try await group("mcpLocalAuthorityAndLimits", mcpLocalAuthorityAndLimits)
            #if DEBUG
            try await group("actualUIFixtureEdits", actualUIFixtureEdits)
            try await group("actualUIFixtureMemoryEdits", actualUIFixtureMemoryEdits)
            try await group("actualUIFixtureMCPLearning", actualUIFixtureMCPLearning)
            #endif
            let data = try JSONSerialization.data(withJSONObject: ["passed": assertions, "failed": 0,
                "groups": groups, "long_chat": longChatObservation,
                "native_ui_executed": false, "real_encrypted_files": true], options: [.sortedKeys])
            print(String(decoding: data, as: UTF8.self))
        } catch {
            // Only bounded labels are printable; no arbitrary service errors,
            // credentials, messages, or filesystem paths enter the report.
            let label = (error as? CheckFailure)?.check ?? "Unexpected synthetic check error"
            fputs("FAIL: " + label + "\n", stderr)
            exit(1)
        }
    }
    #endif
}

#if !PROFILE_CHAT_APP_STANDALONE
final class ProfileChatAppIntegrationTests: XCTestCase {
    @MainActor func testSkillSaveSkipsDuplicateExtraction() async throws { try await CheckProfileChatApp.skillSaveSkipsDuplicateExtraction() }
    @MainActor func testChatRepliesIgnoreLearningChanges() async throws { try await CheckProfileChatApp.chatRepliesIgnoreLearningChanges() }
    @MainActor func testCrossInstanceApprovalAndCancellation() async throws {
        try await CheckProfileChatApp.crossInstanceApprovalAndCancellation()
    }
    @MainActor func testEncryptedTransactionRevisionGenerationAndMasterSwitch() async throws {
        try await CheckProfileChatApp.transactionChecks()
    }
    @MainActor func testAppliedDurableReceipt() async throws {
        try await CheckProfileChatApp.appliedReceipt()
    }
    @MainActor func testLateProposalsCannotWrite() async throws {
        try await CheckProfileChatApp.lateProposals()
    }
    @MainActor func testActualWriteFailureDoesNotPublishReceipt() async throws {
        try await CheckProfileChatApp.failedWrites()
    }
    @MainActor func testPostCommitFailureRetainsReceipt() async throws {
        try await CheckProfileChatApp.postCommitFailure()
    }
    @MainActor func testGroundingAndOrdinaryChat() async throws {
        try await CheckProfileChatApp.groundingAndOrdinary()
    }
    @MainActor func testPriorReceiptAndFailedNewWrite() async throws {
        try await CheckProfileChatApp.priorReceiptAndFailedNewWrite()
    }
    @MainActor func testTwentyTurnContextWindowRejectsOversizedCurrentInput() async throws {
        try await CheckProfileChatApp.twentyTurnContextWindow()
    }
    @MainActor func testMemorySaveSearchEditAndDurableUndo() async throws {
        try await CheckProfileChatApp.memorySaveSearchEditUndo()
    }
    @MainActor func testSameStoreChangesKeepReplies() async throws {
        try await CheckProfileChatApp.sameStoreChangesKeepReplies()
    }
    @MainActor func testMCPCallsSurviveLearningChanges() async throws {
        try await CheckProfileChatApp.mcpCallsSurviveLearningChanges()
    }
    #if DEBUG
    @MainActor func testMCPHeldCallKeepsMemoryWritable() async throws {
        try await CheckProfileChatApp.mcpHeldCallKeepsMemoryWritable()
    }
    #endif
    @MainActor func testMemoryProcedureApprovalRejectionAndReapproval() async throws {
        try await CheckProfileChatApp.memoryProcedureReview()
    }
    @MainActor func testMemoryRefusalCancellationRevisionAndMasterSwitch() async throws {
        try await CheckProfileChatApp.memoryRefusalAndFences()
    }
    @MainActor func testExplicitRememberAfterRefusedSave() async throws {
        try await CheckProfileChatApp.explicitRememberAfterRefusedSave()
    }
    @MainActor func testMemorySearchAndCurrentUtteranceGrounding() async throws {
        try await CheckProfileChatApp.memorySearchGrounding()
    }
    @MainActor func testMemoryWriteFailureNeverPublishesReceipt() async throws {
        try await CheckProfileChatApp.memoryWriteFailureAndPriorReceipt()
    }
    @MainActor func testMemoryPostCommitReceiptAndLateCancellation() async throws {
        try await CheckProfileChatApp.memoryPostCommitAndLateCancellation()
    }
    @MainActor func testMCPRemoteCallThenMemorySave() async throws {
        try await CheckProfileChatApp.mcpRemoteCallThenMemorySave()
    }
    @MainActor func testMCPSlowServerDoesNotBlockTheOthers() async throws {
        try await CheckProfileChatApp.mcpSlowServerDoesNotBlockTheOthers()
    }
    @MainActor func testMCPProfileReceiptSurvivesRemoteFailure() async throws {
        try await CheckProfileChatApp.mcpProfileReceiptSurvivesRemoteFailure()
    }
    @MainActor func testMCPLocalAuthorityAndSharedMutationLimit() async throws {
        try await CheckProfileChatApp.mcpLocalAuthorityAndLimits()
    }
    @MainActor func testMCPLocalSearchDeleteAndInvalidationFences() async throws {
        try await CheckProfileChatApp.mcpMemorySearchDeleteAndFences()
    }
    @MainActor func testMemoryToolNotesSurviveActualBackgroundExtraction() async throws {
        try await CheckProfileChatApp.memoryNotesThroughExtraction()
    }
    @MainActor func testToolForgetSkipsBackgroundExtraction() async throws {
        try await CheckProfileChatApp.toolForgetSkipsExtraction()
    }
    #if DEBUG
    @MainActor func testActualUIFixtureEdits() async throws {
        try await CheckProfileChatApp.actualUIFixtureEdits()
    }
    @MainActor func testActualUIFixtureMCPLearning() async throws {
        try await CheckProfileChatApp.actualUIFixtureMCPLearning()
    }
    @MainActor func testActualUIFixtureMemoryEdits() async throws {
        try await CheckProfileChatApp.actualUIFixtureMemoryEdits()
    }
    #endif
}
#endif
#endif

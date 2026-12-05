#if DEBUG && targetEnvironment(simulator) && WOOWTECHBOT
import AssistantPersistence
import Foundation

/// A closed, opt-in pairing transport. It cannot be enabled on devices or in Release.
enum BotNativePairingUITestFixture {
    static let flag = "-UITestNativePairSynthetic"
    static let diagnosticsFlag = "-UITestNativePairDiagnostics"
    static let chatFlag = "-UITestNativeChatSynthetic"
    static let historyFlag = "-UITestNativeLongHistory"
    static let historyInvitationFlag = "-UITestNativeHistoryInvitationPreset"
    static let manualReplyFlag = "-UITestNativeManualReply"
    static let origin = "https://pairing.example.invalid"
    static let code = "23456789ABCD"
    static let token = "omb_sess_" + String(repeating: "x", count: 43)
    static let sessionID = "E0499A88-0EBB-4913-BD6A-AD8E76B28967"
    static let environmentID = "synthetic-environment"
    static let chatPrompt = "Hello native fixture"
    static let chatReply = "Synthetic reply confirmed"
    private static let botID = "synthetic_bot"
    private static let threadID = "synthetic_thread"

    enum Invalid: Error { case arguments, origin }

    private static func namespace(arguments: [String]) throws -> UUID? {
        let wantsChat = arguments.contains(where: { $0.hasPrefix(chatFlag) })
        let wantsHistory = arguments.contains(where: { $0.hasPrefix(historyFlag) })
        let wantsHistoryInvitation = arguments.contains(where: { $0.hasPrefix(historyInvitationFlag) })
        let wantsManualReply = arguments.contains(where: { $0.hasPrefix(manualReplyFlag) })
        // Incomplete diagnostic intent is invalid, not ordinary product mode:
        // storage and transport must never silently choose their live defaults.
        guard wantsChat || wantsHistory || wantsHistoryInvitation || wantsManualReply || arguments.contains(where: { $0.hasPrefix(flag) || $0.hasPrefix(diagnosticsFlag) }) else { return nil }
        let required = [flag, "-UITestMode", "-UITestNamespace", diagnosticsFlag]
        guard required.allSatisfy({ item in arguments.filter { $0 == item }.count == 1 }),
              required.allSatisfy({ item in arguments.filter { $0.hasPrefix(item) }.count == 1 }),
              (!wantsHistory || (wantsChat && arguments.filter { $0 == historyFlag }.count == 1 &&
                                  arguments.filter { $0.hasPrefix(historyFlag) }.count == 1)),
              (!wantsHistoryInvitation || (wantsHistory && arguments.filter { $0 == historyInvitationFlag }.count == 1 &&
                                            arguments.filter { $0.hasPrefix(historyInvitationFlag) }.count == 1)),
              (!wantsChat || (arguments.filter { $0 == chatFlag }.count == 1 &&
                              arguments.filter { $0.hasPrefix(chatFlag) }.count == 1)),
              (!wantsManualReply || (wantsHistory && arguments.filter { $0 == manualReplyFlag }.count == 1 &&
                                     arguments.filter { $0.hasPrefix(manualReplyFlag) }.count == 1)),
              !arguments.contains(where: { $0.hasPrefix("-Live") || $0.hasPrefix("-UITestLegacyServices") }),
              let index = arguments.firstIndex(of: "-UITestNamespace"), arguments.indices.contains(index + 1),
              let id = UUID(uuidString: arguments[index + 1]),
              id.uuidString.lowercased() == arguments[index + 1].lowercased() else { throw Invalid.arguments }
        return id
    }

    /// Fixed fake input for the history test's setup, never a credential,
    /// automatic exchange or caller-supplied input. Ordinary synthetic pairing
    /// tests still type both fields; this case still confirms/redeems/saves.
    static func preparedHistoryInvitation(arguments: [String]) throws -> (origin: String, code: String)? {
        guard arguments.contains(where: { $0.hasPrefix(historyInvitationFlag) }) else { return nil }
        guard try namespace(arguments: arguments) != nil else { throw Invalid.arguments }
        return (origin, code)
    }

    fileprivate static func chatEnabled(arguments: [String]) throws -> Bool {
        let wantsChat = arguments.contains(where: { $0.hasPrefix(chatFlag) })
        guard wantsChat || arguments.contains(where: { $0.hasPrefix(flag) || $0.hasPrefix(historyFlag) || $0.hasPrefix(manualReplyFlag) }) else { return false }
        guard try namespace(arguments: arguments) != nil else { throw Invalid.arguments }
        return wantsChat
    }

    fileprivate static func fixtureToken(arguments: [String]) throws -> String {
        guard try chatEnabled(arguments: arguments) else { return token }
        guard let id = try namespace(arguments: arguments) else { throw Invalid.arguments }
        return "omb_sess_" + id.uuidString.replacingOccurrences(of: "-", with: "").lowercased() + String(repeating: "x", count: 11)
    }

    static func keychainService(arguments: [String]) throws -> String? {
        guard let id = try namespace(arguments: arguments) else { return nil }
        return "io.woowtech.assistant.native-pair-fixture." + id.uuidString
    }

    static func http(arguments: [String], origin: BotServiceOrigin) throws -> BotNativeHTTP? {
        guard try namespace(arguments: arguments) != nil else { return nil }
        guard origin.value == Self.origin else { throw Invalid.origin }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BotNativePairingFixtureProtocol.self]
        return BotNativeHTTP(configuration: configuration)
    }

    /// One binding owns one isolated chat transcript; the synthetic bearer is
    /// unique to this test namespace and never forwarded outside URLProtocol.
    static func chatBinding(arguments: [String], origin: BotServiceOrigin) throws -> BotNativeChatFixtureBinding? {
        guard try chatEnabled(arguments: arguments) else { return nil }
        guard origin.value == Self.origin else { throw Invalid.origin }
        return try BotNativeChatFixtureBinding(token: fixtureToken(arguments: arguments),
            historyNamespace: arguments.contains(historyFlag) ? namespace(arguments: arguments) : nil,
            manualReply: arguments.contains(manualReplyFlag))
    }

    /// Even an invalid fixture configuration must never fall back to the network.
    static func offlineHTTP() -> BotNativeHTTP {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BotNativePairingFixtureProtocol.self]
        return BotNativeHTTP(configuration: configuration)
    }

    fileprivate static var syntheticBot: [String: String] {
        ["id": botID, "threadId": threadID, "name": "Fixture Assistant"]
    }
}

/// URLProtocol instances are per task, so the binding owns the state across the
/// model's separate sessions. Tokens are synthetic, unique per namespace, and
/// the binding removes its entry when the model releases it.
final class BotNativeChatFixtureBinding {
    let http: BotNativeHTTP
    private let token: String
    private let state: BotNativeChatFixtureState

    var hasManualReply: Bool { state.manualReply }
    func releaseReply() { state.releaseReply() }

    fileprivate init(token: String, historyNamespace: UUID?, manualReply: Bool) throws {
        let state = BotNativeChatFixtureState(historyNamespace: historyNamespace, manualReply: manualReply)
        guard BotNativeChatFixtureRegistry.bind(token, state: state) else { throw BotNativePairingUITestFixture.Invalid.arguments }
        self.token = token; self.state = state
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BotNativePairingFixtureProtocol.self]
        self.http = BotNativeHTTP(configuration: configuration)
    }

    deinit { BotNativeChatFixtureRegistry.unbind(token, state: state) }
}

private final class BotNativeChatFixtureState {
    private let lock = NSLock()
    private let history: Bool
    private let defaults: UserDefaults?
    private var sentAt: Date?
    let manualReply: Bool
    private var replyReleased = false
    init(historyNamespace: UUID?, manualReply: Bool) {
        self.manualReply = manualReply
        history = historyNamespace != nil
        defaults = historyNamespace.flatMap { UserDefaults(suiteName: "io.woowtech.native-chat-fixture." + $0.uuidString) }
        sentAt = defaults?.object(forKey: "sentAt") as? Date
        replyReleased = defaults?.bool(forKey: "replyReleased") ?? false
    }
    func releaseReply() {
        lock.lock(); defer { lock.unlock() }
        guard manualReply, sentAt != nil, !replyReleased else { return }
        replyReleased = true; defaults?.set(true, forKey: "replyReleased")
    }
    func sendOnce() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard sentAt == nil else { return false }
        sentAt = Date(); defaults?.set(sentAt, forKey: "sentAt"); return true
    }
    func messages() -> [[String: String]] {
        lock.lock(); defer { lock.unlock() }
        var rows: [[String: String]] = history ? (1...50).map { index in
            let text = index == 12 ? "```\n" + (1...200).map { "history code line \($0)" }.joined(separator: "\n") + "\n```"
                : "History message \(index)"
            return ["id": "history_\(index)", "role": "bot", "kind": "text", "text": text]
        } : []
        guard let sentAt else { return rows }
        rows.append(["id": "synthetic_user_1", "role": "user", "kind": "text", "text": BotNativePairingUITestFixture.chatPrompt])
        if manualReply ? replyReleased : (!history || Date().timeIntervalSince(sentAt) >= 15) {
            rows.append(["id": "synthetic_bot_1", "role": "bot", "kind": "text", "text": BotNativePairingUITestFixture.chatReply])
        }
        return Array(rows.suffix(50))
    }
}

private enum BotNativeChatFixtureRegistry {
    private static let lock = NSLock()
    private static var states: [String: BotNativeChatFixtureState] = [:]
    static func bind(_ token: String, state: BotNativeChatFixtureState) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard states[token] == nil else { return false }
        states[token] = state; return true
    }
    static func get(_ token: String) -> BotNativeChatFixtureState? {
        lock.lock(); defer { lock.unlock() }; return states[token]
    }
    static func unbind(_ token: String, state: BotNativeChatFixtureState) {
        lock.lock(); defer { lock.unlock() }
        if states[token] === state { states.removeValue(forKey: token) }
    }
}

/// Captures every request in this session and fails closed for every unexpected request.
/// It never forwards a request, persists a request, or logs a body or credential.
private final class BotNativePairingFixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == "https", components.host == "pairing.example.invalid", components.port == nil,
              components.user == nil, components.password == nil, components.fragment == nil,
              request.value(forHTTPHeaderField: "Cookie") == nil else { return fail() }
        let arguments = ProcessInfo.processInfo.arguments
        guard let token = try? BotNativePairingUITestFixture.fixtureToken(arguments: arguments),
              let chatEnabled = try? BotNativePairingUITestFixture.chatEnabled(arguments: arguments) else { return fail() }
        let payload: [String: Any]
        let status: Int
        switch (request.httpMethod, components.path, components.query) {
        case ("GET", "/api/events", "screens=off&frames=thread"):
            guard chatEnabled, request.value(forHTTPHeaderField: "Authorization") == "Bearer " + token,
                  let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                 headerFields: ["Content-Type": "text/event-stream"]) else { return fail() }
            // Finite fixture streams exercise the model's ordinary reconnect and
            // refresh path. No network, timer or extra test-only UI command.
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("data: {\"kind\":\"hello\"}\n\n".utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        case ("POST", "/api/auth/pair", nil):
            guard request.value(forHTTPHeaderField: "Authorization") == nil,
                  let body = body(), let object = try? JSONSerialization.jsonObject(with: body) as? [String: String],
                  Set(object.keys) == Set(["code", "label"]), let code = object["code"],
                  let label = object["label"], !label.isEmpty, label.utf8.count <= 256 else { return fail() }
            if code == BotNativePairingUITestFixture.code {
                status = 200; payload = ["token": token, "session": ["id": BotNativePairingUITestFixture.sessionID]]
            } else { status = 410; payload = ["error": "rejected"] }
        case ("GET", "/api/auth/session", nil):
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer " + token else { return fail() }
            status = 200; payload = ["kind": "session", "via": "bearer", "id": BotNativePairingUITestFixture.sessionID,
                                     "scopes": ["client"], "environmentId": BotNativePairingUITestFixture.environmentID]
        case ("GET", "/api/bots", "messages=1"):
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer " + token else { return fail() }
            status = 200; payload = ["bots": chatEnabled ? [BotNativePairingUITestFixture.syntheticBot] : []]
        case ("GET", "/api/threads/synthetic_thread/messages", "limit=50"):
            guard chatEnabled, request.value(forHTTPHeaderField: "Authorization") == "Bearer " + token,
                  let state = BotNativeChatFixtureRegistry.get(token) else { return fail() }
            status = 200; payload = ["messages": state.messages()]
        case ("POST", "/api/bots/synthetic_bot/messages", nil):
            guard chatEnabled, request.value(forHTTPHeaderField: "Authorization") == "Bearer " + token,
                  let state = BotNativeChatFixtureRegistry.get(token), let data = body(),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: String],
                  Set(object.keys) == Set(["text", "threadId", "sendId"]),
                  object["text"] == BotNativePairingUITestFixture.chatPrompt,
                  object["threadId"] == "synthetic_thread", let sendID = object["sendId"], UUID(uuidString: sendID) != nil,
                  state.sendOnce() else { return fail() }
            status = 200; payload = ["ok": true]
        default: return fail()
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                             headerFields: ["Content-Type": "application/json"]) else { return fail() }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    private func body() -> Data? {
        if let data = request.httpBody { return data.count <= 2048 ? data : nil }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open(); defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 512)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count < 0 { return nil }
            if count == 0 { return data }
            guard data.count + count <= 2048 else { return nil }
            data.append(contentsOf: buffer.prefix(count))
        }
    }

    private func fail() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}
#endif

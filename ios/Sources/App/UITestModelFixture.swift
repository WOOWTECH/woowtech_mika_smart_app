#if DEBUG
import AssistantBrowser
import AssistantMCP
import AssistantModels
import AssistantSkills
import Foundation

// DEBUG-only UI-test API. Release builds contain neither this client nor these switches.
// -UITestMode: replace HTTPChatModelClient; never contact a model provider.
// -UITestNamespace <UUID>: dedicated defaults suite, Keychain service and providers file for this test.
// -UITestResetStorage: clear only that test namespace at launch; omit to test relaunch.
// -UITestTranscriptFixture: preconfigure a synthetic model and consent; requires -UITestMode
// and the valid UUID namespace above. Does not seed or enable MCP.
// -UITestLongHistoryFixture -UITestLongHistoryTurns <999|1000>: seed a bounded synthetic
// encrypted archive on reset; relaunch without reset before opening it through the drawer.
// -UITestKeychainWriteFailure: fail writes before changing the test Keychain/config.
// -UITestUsageFixture: synthetic Token usage rows in the namespace's ledger (seedUsage).
// Prompts: [fixture:wait] waits cancellably; [fixture:error-once] fails once per launch.
// [fixture:wait-short] answers after 8 s, for words sent while a reply runs.
// A new chat whose first message has [fixture:title] is titled 測試標題; others get no title.
// [fixture:usage] reports synthetic token usage for its reply.
// Every other prompt returns "測試回覆：<prompt>". Keys entered by tests are dummy strings.
enum UITestModelFixture {
    /// Plain chat sends the identity line and safety rules first (AISafetyRules); the
    /// fixtures below tell requests apart by what follows them.
    static func withoutPlainChatRules(_ messages: [ModelMessage]) -> [ModelMessage] {
        messages.first == AISafetyRules.message ? Array(messages.dropFirst()) : messages
    }
    @MainActor static func repository(arguments: [String]) -> ModelSettingsRepository {
        let longHistory: UITestLongHistoryFixture.Configuration?
        do { longHistory = try UITestLongHistoryFixture.resolve(arguments: arguments) }
        catch { preconditionFailure("Long-history fixture requires isolated transcript UI-test arguments") }
        guard let flag = arguments.firstIndex(of: "-UITestNamespace"),
              arguments.indices.contains(flag + 1),
              let namespace = UUID(uuidString: arguments[flag + 1]) else {
            preconditionFailure("-UITestMode requires an isolated -UITestNamespace UUID")
        }
        let name = "io.woowtech.assistant.uitest.\(namespace.uuidString)"
        guard let defaults = UserDefaults(suiteName: name) else {
            preconditionFailure("Cannot create isolated UI test defaults")
        }
        let keychain = KeychainModelCredentials(service: name)
        let providers = ModelProvidersFile.live(scope: "uitest-" + namespace.uuidString)
        if arguments.contains("-UITestResetStorage") {
            do { try keychain.removeAll(); try providers.remove() }
            catch { preconditionFailure("Cannot reset isolated UI test Keychain or providers") }
            defaults.removePersistentDomain(forName: name)
        }
        let credentials: any ModelCredentialStoring = arguments.contains("-UITestKeychainWriteFailure")
            ? FailingWrites(base: keychain) : keychain
        let repository = ModelSettingsRepository(defaults: defaults, credentials: credentials, providers: providers)
        if ["-UITestMCPFixture", "-UITestMCPServers", "-UITestMCPLegacyServer", ChatWebTaskFixture.flag].contains(where: { arguments.contains($0) }) {
            // A configured model the user already agreed to share content with.
            do {
                _ = try repository.save(baseURL: "https://model.example.invalid/v1", model: "fixture", newKey: "fixture-not-a-key")
                try repository.recordConsentForMain()
            }
            catch { preconditionFailure("Cannot configure isolated MCP conversation fixture") }
        } else if arguments.contains("-UITestMode"), arguments.contains("-UITestTranscriptFixture") {
            // Synthetic transcript-test setup only: dummy endpoint/key and synthetic consent
            // in the validated namespace. UITestChatModelClient supplies replies in-process;
            // this is not evidence of a real provider connection or user consent.
            do {
                _ = try repository.save(baseURL: "https://model.example.invalid/v1", model: "fixture", newKey: "fixture-not-a-key")
                try repository.recordConsentForMain()
            }
            catch { preconditionFailure("Cannot configure isolated transcript model fixture") }
        }
        if let longHistory {
            do { try UITestLongHistoryFixture.prepare(longHistory, arguments: arguments, repository: repository) }
            catch { preconditionFailure("Cannot prepare isolated synthetic long-history archive") }
        }
        return repository
    }

    static let usageFlag = "-UITestUsageFixture"

    /// The usage page's fixture, written once into an empty ledger: the main provider's model 2 hours and 3 days
    /// ago (one call there without usage), and a deleted provider 5 days ago. 24 hours: 1.23 萬 Token;
    /// 7 days: 6.58 萬 Token, 8000 cache hits, 4 calls.
    static func seedUsage(_ ledger: ModelUsageLedger, repository: ModelSettingsRepository, now: Date = Date()) {
        guard ledger.snapshot().rows.isEmpty else { return }
        let provider = (try? repository.document())?.providers.first
        let id = provider?.id.uuidString ?? "uitest-provider", name = provider?.name ?? "Fixture"
        func add(hoursAgo: Double, _ providerID: String, _ providerName: String, _ model: String, _ usage: ModelTokenUsage?) {
            ledger.record(providerID: providerID, providerName: providerName, model: model, purpose: .chat, usage: usage,
                          dispatched: true, at: now.addingTimeInterval(-hoursAgo * 3_600))
        }
        add(hoursAgo: 2, id, name, "fixture", ModelTokenUsage(inputTokens: 12_000, outputTokens: 345, cachedInputTokens: 8_000))
        add(hoursAgo: 72, id, name, "fixture", ModelTokenUsage(inputTokens: 50_000, outputTokens: 2_000))
        add(hoursAgo: 72, id, name, "fixture", nil)
        add(hoursAgo: 120, "uitest-deleted", "Old provider", "old-model", ModelTokenUsage(inputTokens: 1_000, outputTokens: 500))
        try? ledger.flush()
    }

    private struct FailingWrites: ModelCredentialStoring {
        let base: KeychainModelCredentials
        func read(account: String) throws -> String? { try base.read(account: account) }
        func insert(_ key: String, account: String) throws { throw ModelSettingsError.unavailableKeychain }
        func remove(account: String) throws { try base.remove(account: account) }
        func removeAll() throws { try base.removeAll() }
        func allAccounts() throws -> Set<String>? { try base.allAccounts() }
    }
}

/// Opt-in only. Resolve before constructing any ChatSession storage; neither
/// a prompt nor an endpoint can enable this fixture. Release has no such API.
struct UITestChatStreamingConfiguration {
    static let flag = "-UITestChatStreaming"
    let namespace: UUID
    private init(namespace: UUID) { self.namespace = namespace }
    enum Invalid: Error { case arguments }
    static func resolve(arguments: [String]) throws -> Self? {
        guard arguments.contains(where: { $0.hasPrefix(flag) }) else { return nil }
        let allowed = [flag, "-UITestMode", "-UITestNamespace", "-UITestResetStorage"]
        guard arguments.filter({ $0 == flag }).count == 1,
              arguments.filter({ $0 == "-UITestMode" }).count == 1,
              arguments.filter({ $0 == "-UITestNamespace" }).count == 1,
              arguments.filter({ $0 == "-UITestResetStorage" }).count <= 1,
              !arguments.contains(where: { $0.hasPrefix("-Live") }),
              !arguments.contains(where: { $0.hasPrefix("-UITest") && !allowed.contains($0) }),
              let index = arguments.firstIndex(of: "-UITestNamespace"), arguments.indices.contains(index + 1),
              let namespace = UUID(uuidString: arguments[index + 1]),
              namespace.uuidString.lowercased() == arguments[index + 1].lowercased() else { throw Invalid.arguments }
        return Self(namespace: namespace)
    }
}

struct UITestStreamingChatModelClient: StructuredStreamingChatModelClient {
    private let completeClient = UITestChatModelClient()
    private let sleep: @Sendable (UInt64) async throws -> Void
    init(configuration: UITestChatStreamingConfiguration,
         sleep: @escaping @Sendable (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }) {
        self.sleep = sleep
    }
    func complete(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String) async throws -> String {
        // Keep the existing structured dispatcher path intact.
        try await completeClient.complete(messages: messages, configuration: configuration, apiKey: apiKey)
    }
    func stream(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String) -> AsyncThrowingStream<String, Error> {
        stream(messages: messages, configuration: configuration, apiKey: apiKey, onDispatch: {}, onProducerFinished: {})
    }
    func stream(messages input: [ModelMessage], configuration: ModelConfiguration, apiKey: String,
                onDispatch: @escaping @Sendable () -> Void,
                onProducerFinished: @escaping @Sendable () -> Void) -> AsyncThrowingStream<String, Error> {
        let messages = UITestChatModelClient.withoutSkillOffer(input)
        return AsyncThrowingStream { continuation in
            let worker = Task {
                defer { onProducerFinished() }
                do {
                    try Task.checkCancellation()
                    onDispatch() // Controlled synthetic fixture dispatch.
                    let messages = UITestModelFixture.withoutPlainChatRules(messages)
                    let prompt = messages.last?.content ?? ""
                    if messages.first?.role == "system",
                       messages.first?.content.hasPrefix("Ordinary chat with an available profile_edit tool.") == true {
                        if messages.last?.role == "user", prompt == "[fixture:structured-stream-complete]" {
                            continuation.yield("{\"action\":\"finish\",\"answer\":\"結構化串流：第一段")
                            // Allow the native test to open the drawer, check
                            // the disabled archive entry, and close it before completion.
                            try await sleep(30_000_000_000)
                            try Task.checkCancellation()
                            continuation.yield("；完整回覆。\"}")
                        } else {
                            // Preserve the existing closed profile/memory fixture
                            // commands. The App still parses the complete JSON
                            // and runs its normal host checks before effects.
                            let command = try await completeClient.complete(
                                messages: messages, configuration: configuration, apiKey: apiKey)
                            try Task.checkCancellation()
                            continuation.yield(command)
                        }
                        continuation.finish()
                        return
                    }
                    guard messages.allSatisfy({ $0.role == "user" || $0.role == "assistant" }),
                          ["[fixture:stream-complete]", "[fixture:stream-cancel]", "[fixture:stream-markdown]",
                           "[fixture:stream-scroll]", "[fixture:stream-noop]", "[fixture:stream-return]"].contains(prompt) else {
                        throw HTTPChatModelError.invalidConfiguration
                    }
                    if prompt == "[fixture:stream-noop]" {
                        continuation.yield("短回覆；等待下一段。")
                        try await sleep(40_000_000_000)
                        try Task.checkCancellation()
                        let lines = (0..<80).map { "第\($0)行：新增內容仍應追隨。" }.joined(separator: "\n")
                        continuation.yield("\n" + lines + "\nSCROLL_NOOP_GROW_END")
                        try await sleep(15_000_000_000)
                        try Task.checkCancellation()
                        continuation.finish()
                        return
                    }
                    if prompt == "[fixture:stream-return]" {
                        let lines = (0..<80).map { "第\($0)行：閱讀位置及回到底部。" }.joined(separator: "\n")
                        continuation.yield(lines + "\nRETURN_FIRST_END")
                        try await sleep(35_000_000_000)
                        try Task.checkCancellation()
                        continuation.yield("\nRETURN_SECOND_END\n" + lines)
                        try await sleep(25_000_000_000)
                        try Task.checkCancellation()
                        continuation.yield("\nRETURN_THIRD_END\n" + lines)
                        try await sleep(15_000_000_000)
                        try Task.checkCancellation()
                        continuation.finish()
                        return
                    }
                    if prompt == "[fixture:stream-scroll]" {
                        let lines = (0..<80).map { "第\($0)行：閱讀較早內容時不要跳到底部。" }.joined(separator: "\n")
                        continuation.yield(lines + "\nSCROLL_FIRST_END")
                        try await sleep(45_000_000_000)
                        try Task.checkCancellation()
                        continuation.yield("\nSCROLL_SECOND_END\n" + lines)
                        try await sleep(25_000_000_000)
                        try Task.checkCancellation()
                        continuation.finish()
                        return
                    }
                    if prompt == "[fixture:stream-markdown]" {
                        continuation.yield("# 標題\n\n**粗體")
                        try await Task.sleep(nanoseconds: 12_000_000_000)
                        try Task.checkCancellation()
                        continuation.yield("** 與 [連結](https://example.org)\n\n- 第一項\n- 第二項")
                        continuation.finish()
                        return
                    }
                    continuation.yield("串流測試：第一段")
                    // Fixed transport timing only; no host deadline, approval,
                    // storage, preferences, URL or model authority is changed.
                    try await Task.sleep(nanoseconds: prompt == "[fixture:stream-complete]"
                        ? 30_000_000_000 : 60_000_000_000)
                    try Task.checkCancellation()
                    continuation.yield("；完整回覆。")
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { @Sendable _ in worker.cancel() }
        }
    }
}

actor UITestChatModelClient: ChatModelClient {
    private var failedOnce = false

    /// Plain chat now offers the skill tools and the web task commands in a
    /// leading system message; the closed fixtures answer as before and start
    /// a skill tool never, a web task only for the web fixture prompts.
    static func withoutSkillOffer(_ messages: [ModelMessage]) -> [ModelMessage] {
        guard let first = messages.first, first.role == "system",
              first.content.hasPrefix(ChatSkillPrompts.plainChatLead) || first.content.hasPrefix(ChatWebTaskPrompts.entryLead)
        else { return messages }
        return Array(messages.dropFirst())
    }

    func complete(messages input: [ModelMessage], configuration: ModelConfiguration, apiKey: String) async throws -> String {
        // MCP first: its prompts also use a skill tool or start a web task in the MCP step.
        if let reply = UITestMCPFixtureModel.reply(to: input) { return reply }
        if input.first?.role == "system", input.first?.content.contains(ChatWebTaskPrompts.entryLead) == true,
           !(input.first?.content.hasPrefix("Ordinary chat with an available profile_edit tool.") ?? true),
           let entry = ChatWebTaskUITestModel.entry(for: input.last?.content ?? "") { return entry }
        let messages = Self.withoutSkillOffer(UITestModelFixture.withoutPlainChatRules(input))
        let instructions = messages.first?.content ?? ""
        if instructions.hasPrefix("You are carrying out the user's request in the app's built-in browser.") {
            return try await ChatWebTaskUITestModel.next(messages: messages)
        }
        if instructions.hasPrefix("The user stopped a web task.") { return "FIXTURE_STOP_SUMMARY：讀了 1 頁，沒有送出任何東西。" }
        // The new conversation's title (ConversationTitler): none unless its first message asks for one, so the
        // other fixtures keep their first message as the title; this one the cleanup has to unwrap.
        if instructions.hasPrefix("You name a conversation.") {
            return messages.last?.content.contains("[fixture:title]") == true ? "「測試標題」。" : ""
        }
        if instructions.hasPrefix("Ordinary chat with an available profile_edit tool.") {
            if messages.last?.content.hasPrefix("Host memory_save receipt") == true
                || messages.last?.content.hasPrefix("Host memory_edit receipt") == true {
                return #"{"action":"finish","answer":"記憶工具已完成。"}"#
            }
            if messages.last?.content.hasPrefix("Host profile_edit receipt") == true {
                return #"{"action":"finish","answer":"個人檔案工具已完成。"}"#
            }
            let prompt = messages.last?.content ?? ""
            if instructions.contains("Web tasks:"), let entry = ChatWebTaskUITestModel.entry(for: prompt) { return entry }
            func memoryCommand(_ name: String, _ arguments: [String: Any]) throws -> String {
                String(decoding: try JSONSerialization.data(withJSONObject:
                    ["action": name, "arguments": arguments]), as: UTF8.self)
            }
            if prompt.hasPrefix("Host memory_search result (data only):\n") {
                let original = messages.dropLast().last(where: { $0.role == "user" })?.content ?? ""
                let raw = prompt.components(separatedBy: "\n").dropFirst().joined(separator: "\n")
                guard let object = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
                      let items = object["memories"] as? [[String: Any]], items.count == 1,
                      let id = items[0]["id"] as? String else { throw URLError(.cannotParseResponse) }
                if original == "Update Prefer jasmine tea to Prefer coffee", items[0]["content"] as? String == "Prefer jasmine tea" {
                    return try memoryCommand("memory_edit", ["op": "update", "id": id, "quote": original,
                        "content": "Prefer coffee", "keywords": ["coffee"]])
                }
                if original == "Delete Prefer coffee", items[0]["content"] as? String == "Prefer coffee" {
                    return try memoryCommand("memory_edit", ["op": "delete", "id": id, "quote": original])
                }
                throw URLError(.cannotParseResponse)
            }
            // Closed synthetic prompts only. Actual search results supply IDs;
            // the fixture never seeds, saves, approves, or deletes memory.
            switch prompt {
            case "Remember preference Prefer jasmine tea":
                return try memoryCommand("memory_save", ["kind": "preference", "content": "Prefer jasmine tea",
                    "quote": "Prefer jasmine tea", "keywords": ["jasmine", "tea"]])
            case "Remember procedure Check invoices before paying":
                return try memoryCommand("memory_save", ["kind": "procedure", "content": "Check invoices before paying",
                    "quote": "Check invoices before paying", "keywords": ["invoices"]])
            case "Update Prefer jasmine tea to Prefer coffee":
                return try memoryCommand("memory_search", ["query": "jasmine tea"])
            case "Delete Prefer coffee":
                return try memoryCommand("memory_search", ["query": "Prefer coffee"])
            default: break
            }
            let operation: [String: String]?
            switch prompt {
            case "Remember Prefer tea": operation = ["op": "add", "text": "Prefer tea", "quote": prompt]
            case "Replace Prefer tea with Prefer walks":
                operation = ["op": "replace", "match": "Prefer tea", "text": "Prefer walks", "quote": prompt]
            case "Delete Prefer walks": operation = ["op": "delete", "match": "Prefer walks", "quote": prompt]
            default: operation = nil
            }
            if let operation {
                // An actual proposal only; the fixture never applies or stores
                // it. The App's own checks and persistence remain required.
                return String(decoding: try JSONSerialization.data(withJSONObject:
                    ["action": "profile_edit", "arguments": operation]), as: UTF8.self)
            }
            let answer = try await complete(messages: Array(messages.dropFirst()), configuration: configuration, apiKey: apiKey)
            return String(decoding: try JSONSerialization.data(withJSONObject: ["action": "finish", "answer": answer]), as: UTF8.self)
        }
        if instructions.hasPrefix("You research the currently open website") {
            if messages.contains(where: { $0.content.contains("[fixture:wait]") }) {
                try await Task.sleep(nanoseconds: 60_000_000_000)
            }
            let raw = messages.last?.content.components(separatedBy: "\n").dropFirst().joined(separator: "\n") ?? ""
            let page = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]
            let path = (page?["url"] as? String).flatMap(URL.init(string:))?.lastPathComponent ?? "start"
            let names = ["start", "alpha", "beta", "gamma", "delta"]
            if let index = names.firstIndex(of: path) { return "{\"action\":\"open\",\"linkID\":\(index)}" }
            return #"{"action":"finish","answer":"WOOW_WEB_GUIDE: five sections reviewed."}"#
        }
        if instructions.hasPrefix("Assess whether the final answer") {
            return #"{"outcome":"done","reason":"The observed pages support the answer.","evidence":[{"actionID":"action-0","quote":"WOOW_WEB_GUIDE"}]}"#
        }
        if instructions.hasPrefix("Draft a reusable") {
            return """
            ---
            name: website-research
            description: Research a website and compare its guide sections.
            ---
            ## Entry
            Open the requested public website.
            ## Steps
            Use `browser_inspect` and `browser_open_link` to read relevant guide sections.
            ## Pitfalls
            Stop when the pages change or evidence is missing.
            ## Success criteria
            Give a grounded summary with page sources.
            ## When to stop
            Ask the user when the requested scope changes.
            """
        }
        if instructions.hasPrefix("Answer the user's website research goal") { return "WOOW_WEB_GUIDE: five sections reviewed." }
        // Extraction is a separate system-instructed call; ordinary UI fixtures
        // intentionally create no learned records. Real behavior has a live suite.
        if messages.first?.role == "system" {
            if messages.last?.content.contains("[fixture:remember") == true {
                return "{\"ops\":[{\"op\":\"add\",\"kind\":\"preference\",\"content\":\"用戶喜歡喝茶\",\"quote\":\"我喜歡喝茶\"}]}"
            }
            return "{\"ops\":[]}"
        }
        let prompt = messages.last?.content ?? ""
        if prompt.hasPrefix("[fixture:remember-after-delay]") {
            try await Task.sleep(nanoseconds: 45_000_000_000)
        } else if prompt == "[fixture:wait]" {
            try await Task.sleep(nanoseconds: 60_000_000_000)
        } else if prompt == "[fixture:wait-short]" {
            try await Task.sleep(nanoseconds: 8_000_000_000)
        } else {
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        try Task.checkCancellation()
        if prompt == "[fixture:usage]" {
            // What a provider would report for this reply: the turn's line and the chat's total show it.
            ModelUsageScope.reply(ModelTokenUsage(inputTokens: 12_000, outputTokens: 345, cachedInputTokens: 8_000))
        }
        if prompt == "[fixture:error-once]", !failedOnce {
            failedOnce = true
            throw URLError(.cannotConnectToHost)
        }
        // Attachment fixtures report what actually reached the model request.
        let attached = messages.last(where: { !$0.attachments.isEmpty })?.attachments ?? []
        let summary = attached.isEmpty ? ""
            : "｜收到附件 \(attached.count) 個（圖片 \(attached.filter(\.isImage).count)）"
        return "測試回覆：\(prompt)" + summary
    }
}
#endif

#if DEBUG
extension UITestChatModelClient: ReferenceDispatchBoundChatModelClient {
    func complete(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String,
                  onDispatch: @escaping @Sendable () -> Void) async throws -> String {
        // Synthetic clients only: this point is the controlled dispatch event.
        onDispatch()
        return try await complete(messages: messages, configuration: configuration, apiKey: apiKey)
    }
}
extension UITestStreamingChatModelClient: ReferenceDispatchBoundStreamingChatModelClient {
    func complete(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String,
                  onDispatch: @escaping @Sendable () -> Void) async throws -> String {
        // Synthetic clients only: this point is the controlled dispatch event.
        onDispatch()
        return try await complete(messages: messages, configuration: configuration, apiKey: apiKey)
    }
}
#endif

#if DEBUG
/// What the Debug model fixture answers while MCP is offered: a chat's first
/// MCP command, then the MCP step's next command, a web task or a skill tool,
/// from closed prompts only. It never writes or approves anything itself: the
/// App's own checks and dispatch still run.
enum UITestMCPFixtureModel {
    static let memoryPrompt = "[fixture:mcp-memory] Remember preference Prefer jasmine tea"
    static let profilePrompt = "[fixture:mcp-profile] Please remember Prefer jasmine tea"
    static let twoServersPrompt = "[fixture:mcp-two] hello"
    static let webPrompt = "[fixture:mcp-web]"
    static let skillPrompt = "[fixture:mcp-skill]"
    static let skillFirstPrompt = "[fixture:mcp-after-skill]"
    static let prompts: Set<String> = ["[fixture:mcp] hello", "[fixture:mcp-resource]", "[fixture:mcp-error]",
                                       memoryPrompt, profilePrompt, twoServersPrompt, webPrompt, skillPrompt, skillFirstPrompt]
    static let runnerLead = "You operate selected MCP tools"

    static func reply(to input: [ModelMessage]) -> String? {
        guard let system = input.first, system.role == "system" else { return nil }
        let instructions = system.content
        let latest = input.last?.content ?? ""
        let prompt = input.last(where: { $0.role == "user" && prompts.contains($0.content) })?.content
        let results = input.filter { $0.role == "user" && $0.content.hasPrefix("MCP execution result") }
        if instructions.hasPrefix(runnerLead) {
            return next(prompt: prompt ?? "", latest: latest, results: results)
        }
        guard let prompt else { return nil }
        // A plain or memory chat that offers the MCP catalog.
        guard instructions.contains(MCPCombinedCatalog.entryLead), input.last?.role == "user" else { return nil }
        if prompt == profilePrompt, instructions.hasPrefix("Ordinary chat with an available profile_edit tool.") {
            // The profile change first, then MCP after the host's receipt.
            if latest.hasPrefix("Host profile_edit receipt") { return call(echo, "hello") }
            guard latest == prompt else { return nil }
            return json(["action": "profile_edit", "arguments": ["op": "add", "text": "Prefer jasmine tea", "quote": prompt]])
        }
        guard latest == prompt else { return nil }
        switch prompt {
        case "[fixture:mcp-resource]": return #"{"action":"read_resource","uri":"fixture://guide"}"#
        case "[fixture:mcp-error]": return call(echo, "error")
        case skillFirstPrompt: return skillSearch
        default: return call(echo, "hello")
        }
    }

    private static var skillSearch: String { json(["action": "skill_search", "arguments": ["query": "fixture"]]) }

    /// The MCP step's next command.
    private static func next(prompt: String, latest: String, results: [ModelMessage]) -> String {
        switch prompt {
        case memoryPrompt:
            if latest.hasPrefix("Host memory_save receipt") { return finish("MCP 記憶流程已完成。") }
            if latest.hasPrefix("MCP execution result") {
                return json(["action": "memory_save", "arguments": ["kind": "preference", "content": "Prefer jasmine tea",
                                                                    "quote": memoryPrompt, "keywords": ["jasmine", "tea"]]])
            }
            return call(echo, "hello")
        case profilePrompt:
            if latest.hasPrefix("MCP execution result") { return finish("MCP 個人檔案流程已完成。") }
            return call(echo, "hello")
        case twoServersPrompt:
            // The same tool name on both servers: the second call goes to server B.
            if results.count == 1, latest.hasPrefix("MCP execution result") { return call(echoB, "hello") }
            if results.count >= 2 { return finish(results.map(resultText).joined(separator: " | ")) }
            return call(echo, "hello")
        case webPrompt:
            guard latest.hasPrefix("MCP execution result") else { return call(echo, "hello") }
            return ChatWebTaskUITestModel.entry(for: webPrompt) ?? finish("FIXTURE_NO_WEB_TASK")
        case skillPrompt:
            // The step goes on after a skill tool, with the MCP results it has.
            if latest.hasPrefix("Host skill_search result") {
                return finish("FIXTURE_SKILL_AFTER_MCP：" + (results.last.map(resultText) ?? "no MCP result"))
            }
            guard latest.hasPrefix("MCP execution result") else { return call(echo, "hello") }
            return skillSearch
        case skillFirstPrompt:
            // A skill tool first: the MCP tools are still there afterwards.
            if latest.hasPrefix("Host skill_search result") { return call(echo, "hello") }
            guard latest.hasPrefix("MCP execution result"), let last = results.last else { return skillSearch }
            return finish("FIXTURE_MCP_AFTER_SKILL：" + resultText(last))
        case "[fixture:mcp-resource]":
            if latest.hasPrefix("MCP execution result") { return finish(resultText(results.last!)) }
            return #"{"action":"read_resource","uri":"fixture://guide"}"#
        case "[fixture:mcp-error]":
            if latest.hasPrefix("MCP execution result") { return finish(resultText(results.last!)) }
            return call(echo, "error")
        default:
            if latest.hasPrefix("MCP execution result"), let last = results.last { return finish(resultText(last)) }
            return call(echo, "hello")
        }
    }

    static var echo: String { UITestMCPFixture.modelName("fixture_echo") }
    static var echoB: String { UITestMCPFixture.modelName("fixture_echo", on: .b) }

    static func call(_ name: String, _ text: String) -> String {
        json(["action": "call_tool", "name": name, "arguments": ["text": text]])
    }

    static func finish(_ answer: String) -> String { json(["action": "finish", "answer": answer]) }

    /// The first text of a result as the model read it.
    static func resultText(_ message: ModelMessage) -> String {
        let raw = message.content.components(separatedBy: "\n").dropFirst().joined(separator: "\n")
        guard let payload = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] else { return "Missing fixture result" }
        if let text = payload["text"] as? String { return text }
        let body = payload["result"] as? [String: Any]
        let parts = (body?["content"] ?? body?["contents"]) as? [[String: Any]]
        return parts?.first?["text"] as? String ?? "Missing fixture result"
    }

    private static func json(_ object: [String: Any]) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data(), as: UTF8.self)
    }
}
#endif

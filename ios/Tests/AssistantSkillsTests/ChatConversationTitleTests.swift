#if os(iOS) && canImport(WoowAssistant)
import AssistantModels
import AssistantPersistence
import Foundation
import XCTest
@testable import WoowAssistant

/// b2 自動對話標題 in the App's chat (Android ConversationTitler.ensure and TaskService.nameConversation @ea52da87):
/// which conversations are titled, from which model and words, and that a name given meanwhile wins. The titler's
/// own prompt and cleanup are in ConversationTitlerTests. Runs in the App host (the Xcode test target).
@MainActor final class ChatConversationTitleTests: XCTestCase {
    private actor Gate {
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private var open = false
        func pass() async {
            if open { return }
            await withCheckedContinuation { waiters.append($0) }
        }
        func release() { open = true; waiters.forEach { $0.resume() }; waiters = [] }
    }

    /// Answers every chat turn at once and title requests as told; records both.
    private final class TitleModel: ChatModelClient, @unchecked Sendable {
        enum Title { case reply(String), fail, gated(String, Gate) }
        struct Request { let model: String; let messages: [ModelMessage] }
        private let lock = NSLock()
        private let title: Title
        /// Only this model answers title requests; the others fail.
        private let titleModel: String?
        private var titleRequests: [Request] = [], chatRequests: [Request] = []
        init(title: Title, onlyFrom titleModel: String? = nil) { self.title = title; self.titleModel = titleModel }
        var titles: [Request] { lock.lock(); defer { lock.unlock() }; return titleRequests }
        var chats: [Request] { lock.lock(); defer { lock.unlock() }; return chatRequests }
        private func remember(_ request: Request, title: Bool) {
            lock.lock(); if title { titleRequests.append(request) } else { chatRequests.append(request) }; lock.unlock()
        }

        func complete(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String) async throws -> String {
            let request = Request(model: configuration.model, messages: messages)
            guard messages.first?.content.hasPrefix("You name a conversation.") == true else {
                remember(request, title: false)
                return "回覆：" + (messages.last?.content ?? "")
            }
            remember(request, title: true)
            if let titleModel, configuration.model != titleModel { throw URLError(.cannotConnectToHost) }
            switch title {
            case .reply(let text): return text
            case .fail: throw URLError(.cannotConnectToHost)
            case .gated(let text, let gate):
                await gate.pass()
                return text
            }
        }
    }

    private final class Keys: LearningKeyStore {
        var values: [String: Data] = [:]
        func read(id: String) throws -> Data? { values[id] }
        func insert(_ key: Data, id: String) throws { values[id] = key }
        func remove(id: String) throws { values.removeValue(forKey: id) }
        func removeAll(except id: String) throws { values = values.filter { $0.key == id } }
    }

    private final class Credentials: ModelCredentialStoring {
        var values: [String: String] = [:]
        func read(account: String) throws -> String? { values[account] }
        func insert(_ key: String, account: String) throws { values[account] = key }
        func remove(account: String) throws { values.removeValue(forKey: account) }
        func removeAll() throws { values = [:] }
    }

    private struct Failure: Error { let message: String }

    /// An isolated repository with an agreed main model, memory off, and an empty archive.
    @MainActor private final class Environment {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("woow-title-" + UUID().uuidString)
        let suite = "woow.title.check." + UUID().uuidString
        let defaults: UserDefaults
        let repository: ModelSettingsRepository
        let learning: LearningStore
        let archive: ConversationArchiveStore

        init() throws {
            guard let defaults = UserDefaults(suiteName: suite) else { throw Failure(message: "isolated defaults") }
            self.defaults = defaults
            repository = ModelSettingsRepository(defaults: defaults, credentials: Credentials())
            _ = try repository.save(baseURL: "https://title-main.example.invalid/v1", model: "main-model", newKey: "synthetic-not-a-key")
            // The user agreed to share content with this provider (App Review 5.1.2(i)).
            try repository.recordConsentForMain()
            learning = LearningStore(vault: EncryptedLearningFile(url: root.appendingPathComponent("learning.vault"), keys: Keys()))
            guard learning.updatePreferences({ $0.useMemory = false }) else { throw Failure(message: "isolated learning") }
            archive = ConversationArchiveStore(vault: EncryptedLearningFile(url: root.appendingPathComponent("archive.vault"), keys: Keys()))
        }

        func session(_ model: TitleModel, titles: Bool = true) -> ChatSession {
            let session = ChatSession(learning: learning, repository: repository, client: model, archive: archive)
            session.namesNewConversations = titles
            return session
        }

        func record(_ session: ChatSession) -> ArchivedConversation? {
            archive.conversations.first { $0.id.uuidString == session.conversationID }
        }

        func close() { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
    }

    private func wait(_ what: String, timeout: TimeInterval = 10, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { throw Failure(message: "timed out waiting for " + what) }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    private func send(_ text: String, in session: ChatSession, savedTurns: Int, _ e: Environment) async throws {
        session.draft = text
        session.attemptSend()
        XCTAssertNil(session.chatError)
        try await wait("turn \(savedTurns) saved") { !session.isSubmitting && e.record(session)?.turns.count == savedTurns }
    }

    func testModelContextPersistsThroughFileRepositoryAndSessionReload() throws {
        let e = try Environment(); defer { e.close() }
        let credentials = Credentials()
        let providersURL = e.root.appendingPathComponent("context-providers.json")
        let repository = ModelSettingsRepository(defaults: e.defaults, credentials: credentials,
                                                 providers: ModelProvidersFile(url: providersURL))
        // Match the UI failure's synthetic ChatGPT account and listed model.
        let account = ChatGPTSession(clientId: "fixture-client", sub: "fixture-user",
                                     accessToken: "fixture-access-not-a-token", refreshToken: "fixture-refresh-not-a-token",
                                     scopes: [ChatGPTSignIn.planScope])
        let provider = try repository.connectAccount(.chatGPT, session: account, models: [ListedModel(id: "gpt-fixture", vision: true)])
        let ref = ModelRef(providerID: provider.id, model: "gpt-fixture")
        _ = try repository.chooseMain(ref, typed: false, verified: false, consentedAt: Date())
        let model = TitleModel(title: .fail)
        let session = ChatSession(learning: e.learning, repository: repository, client: model, archive: e.archive)
        let settings = ModelContextSettings(windowTokens: 32_000, triggerTokens: 20_000)

        XCTAssertEqual(session.providerDocument.contextSettings(for: ref), ModelContextSettings())
        XCTAssertTrue(session.setModelContext(settings, for: ref))
        XCTAssertEqual(try XCTUnwrap(repository.document()).contextSettings(for: ref), settings)
        XCTAssertEqual(session.providerDocument.contextSettings(for: ref), settings)
        session.reloadProviders()
        XCTAssertEqual(session.providerDocument.contextSettings(for: ref), settings)

        let reopened = ModelSettingsRepository(defaults: e.defaults, credentials: credentials,
                                               providers: ModelProvidersFile(url: providersURL))
        XCTAssertEqual(try XCTUnwrap(reopened.document()).contextSettings(for: ref), settings)
        let reloadedSession = ChatSession(learning: e.learning, repository: reopened, client: model, archive: e.archive)
        XCTAssertEqual(reloadedSession.providerDocument.contextSettings(for: ref), settings)
    }

    func testTheFirstTurnTitlesTheChatOnceFromItsOwnWords() async throws {
        let e = try Environment(); defer { e.close() }
        let model = TitleModel(title: .reply("「附近的川菜」"))
        let session = e.session(model)
        // Android sends the first message's words only: not its attachment lines.
        await session.addAttachments(ChatAttachmentUITestFixture.pickedFiles())
        XCTAssertEqual(session.pendingAttachments.count, 2)
        try await send("幫我看看附近評分最高的川菜", in: session, savedTurns: 1, e)
        try await wait("title") { e.record(session)?.customTitle == "附近的川菜" }
        XCTAssertEqual(model.titles.count, 1)
        XCTAssertEqual(model.titles.first?.model, "main-model")
        XCTAssertEqual(model.titles.first?.messages.map(\.role), ["system", "user"])
        XCTAssertEqual(model.titles.first?.messages.last?.content, "<message>\n幫我看看附近評分最高的川菜\n</message>")
        XCTAssertEqual(e.record(session)?.title, "附近的川菜")

        try await send("再推薦一家", in: session, savedTurns: 2, e)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(model.titles.count, 1, "a conversation is titled once")
        XCTAssertEqual(e.record(session)?.customTitle, "附近的川菜")
    }

    func testTheLightModelIsAskedBeforeTheMainOne() async throws {
        let e = try Environment(); defer { e.close() }
        let light = try e.repository.addProvider(name: "Light", baseURL: "https://title-light.example.invalid/v1", sessionHeader: nil,
                                                 keyRequired: true, key: "light-not-a-key", model: nil, tested: false,
                                                 consentedAt: Date())
        try e.repository.chooseRole(.light, .model(ModelRef(providerID: light.providerID, model: "light-model")),
                                    typed: true, verified: false, consentedAt: Date())
        let model = TitleModel(title: .reply("訂高鐵票"), onlyFrom: "light-model")
        let session = e.session(model)
        try await send("訂明天的高鐵票", in: session, savedTurns: 1, e)
        try await wait("title") { e.record(session)?.customTitle == "訂高鐵票" }
        XCTAssertEqual(model.titles.map(\.model), ["light-model"])
        XCTAssertEqual(model.chats.map(\.model), ["main-model"])
    }

    func testAFailedTitleWritesNothing() async throws {
        let e = try Environment(); defer { e.close() }
        let model = TitleModel(title: .fail)
        let session = e.session(model)
        try await send("查天氣", in: session, savedTurns: 1, e)
        try await wait("title request") { model.titles.count == 1 }
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertNil(e.record(session)?.customTitle)
        XCTAssertEqual(e.record(session)?.title, "查天氣")
    }

    func testANameGivenMeanwhileWins() async throws {
        let e = try Environment(); defer { e.close() }
        let gate = Gate()
        let model = TitleModel(title: .gated("天氣", gate))
        let session = e.session(model)
        try await send("查天氣", in: session, savedTurns: 1, e)
        try await wait("title request") { model.titles.count == 1 }
        let id = try XCTUnwrap(e.record(session)?.id)
        try e.archive.rename(id: id, expectedTitle: nil, to: "我的天氣")
        await gate.release()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(e.record(session)?.customTitle, "我的天氣")
    }

    func testAQuotePickedBeforeTheTitleStillSends() async throws {
        let e = try Environment(); defer { e.close() }
        let gate = Gate()
        let model = TitleModel(title: .gated("天氣", gate))
        let session = e.session(model)
        try await send("查天氣", in: session, savedTurns: 1, e)
        let reply = try XCTUnwrap(session.entries.last)
        let conversation = try XCTUnwrap(UUID(uuidString: session.conversationID))
        XCTAssertTrue(session.selectQuote(messageID: reply.id, expectedContent: reply.content, in: conversation))
        await gate.release()
        try await wait("title") { e.record(session)?.customTitle == "天氣" }
        try await send("再說一次", in: session, savedTurns: 2, e)
        XCTAssertNil(session.chatError)
        XCTAssertEqual(model.chats.count, 2)
        XCTAssertTrue(model.chats.last?.messages.last?.content.hasPrefix(ConversationQuote.Source.assistant.rawValue) == true)
    }

    func testNoTitleWhenTurnedOff() async throws {
        let e = try Environment(); defer { e.close() }
        let model = TitleModel(title: .reply("天氣"))
        let session = e.session(model, titles: false)
        try await send("查天氣", in: session, savedTurns: 1, e)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertTrue(model.titles.isEmpty)
        XCTAssertNil(e.record(session)?.customTitle)
    }
}
#endif

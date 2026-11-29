#if os(iOS) && canImport(WoowAssistant)
import AssistantDomain
import AssistantModels
import AssistantPersistence
import Foundation
import XCTest
@testable import WoowAssistant

/// b1 回覆中也能打字 in the App's chat (queue version, owner 11/29; Android ChatViewModel.steer, withdrawSteer and
/// editSteer @ea52da87): words sent while a reply runs wait under it and go as the next message; 收回訊息, 編輯訊息,
/// 停止 and a failed reply. Runs in the App host (the Xcode test target).
@MainActor final class ChatFollowUpTests: XCTestCase {
    /// Each chat request waits until the test answers it.
    private actor Replies {
        private var waiting: [Int: CheckedContinuation<Result<String, Error>, Never>] = [:]
        private var ready: [Int: Result<String, Error>] = [:]
        func reply(_ index: Int) async -> Result<String, Error> {
            if let result = ready.removeValue(forKey: index) { return result }
            return await withCheckedContinuation { waiting[index] = $0 }
        }
        func answer(_ index: Int, _ result: Result<String, Error>) {
            if let continuation = waiting.removeValue(forKey: index) { continuation.resume(returning: result) }
            else { ready[index] = result }
        }
    }

    private final class GatedModel: ChatModelClient, @unchecked Sendable {
        let replies = Replies()
        private let lock = NSLock()
        private var received: [[ModelMessage]] = []
        var requests: [[ModelMessage]] { lock.lock(); defer { lock.unlock() }; return received }
        private func remember(_ messages: [ModelMessage]) -> Int {
            lock.lock(); defer { lock.unlock() }
            received.append(messages)
            return received.count - 1
        }
        func complete(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String) async throws -> String {
            try await replies.reply(remember(messages)).get()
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
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("woow-follow-up-" + UUID().uuidString)
        let suite = "woow.followup.check." + UUID().uuidString
        let defaults: UserDefaults
        let repository: ModelSettingsRepository
        let learning: LearningStore
        let archive: ConversationArchiveStore
        let model = GatedModel()
        let session: ChatSession

        init() throws {
            guard let defaults = UserDefaults(suiteName: suite) else { throw Failure(message: "isolated defaults") }
            self.defaults = defaults
            repository = ModelSettingsRepository(defaults: defaults, credentials: Credentials())
            _ = try repository.save(baseURL: "https://follow-up.example.invalid/v1", model: "main-model", newKey: "synthetic-not-a-key")
            // The user agreed to share content with this provider (App Review 5.1.2(i)).
            try repository.recordConsentForMain()
            learning = LearningStore(vault: EncryptedLearningFile(url: root.appendingPathComponent("learning.vault"), keys: Keys()))
            guard learning.updatePreferences({ $0.useMemory = false }) else { throw Failure(message: "isolated learning") }
            archive = ConversationArchiveStore(vault: EncryptedLearningFile(url: root.appendingPathComponent("archive.vault"), keys: Keys()))
            session = ChatSession(learning: learning, repository: repository, client: model, archive: archive)
        }

        var savedUserTexts: [String] {
            archive.conversations.first { $0.id.uuidString == session.conversationID }?.turns.map(\.userText) ?? []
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

    /// Sends `text` and waits for its request (the `index`th).
    private func start(_ text: String, _ e: Environment, request index: Int = 0) async throws {
        e.session.draft = text
        e.session.attemptSend()
        XCTAssertNil(e.session.chatError)
        try await wait("request \(index)") { e.model.requests.count == index + 1 }
    }

    private func queue(_ text: String, _ e: Environment) {
        e.session.draft = text
        XCTAssertTrue(e.session.canQueueDraft)
        XCTAssertTrue(e.session.queueDraft())
        XCTAssertEqual(e.session.draft, "")
    }

    func testWordsSentWhileAReplyRunsGoTogetherAsTheNextMessage() async throws {
        let e = try Environment(); defer { e.close() }
        try await start("查台北天氣", e)
        XCTAssertTrue(e.session.isWorking)
        e.session.draft = "要明天的"
        XCTAssertFalse(e.session.canAttemptSend, "a reply runs: the send key queues instead")
        queue("要明天的", e)
        queue("再加上高雄", e)
        XCTAssertEqual(e.session.followUps.items.map(\.text), ["要明天的", "再加上高雄"])
        XCTAssertEqual(e.session.followUps.items.map(\.state), [.waiting, .waiting])
        // Words typed meanwhile and not sent stay in the composer.
        e.session.draft = "還在打的字"

        await e.model.replies.answer(0, .success("台北晴"))
        try await wait("the follow-up request") { e.model.requests.count == 2 }
        XCTAssertEqual(e.model.requests[1].last?.content, "要明天的\n\n再加上高雄")
        XCTAssertTrue(e.model.requests[1].contains { $0.content == "台北晴" }, "the ended reply is part of the next request")
        XCTAssertTrue(e.session.followUps.items.isEmpty)
        XCTAssertEqual(e.session.draft, "還在打的字")
        XCTAssertEqual(e.session.entries.last?.content, "要明天的\n\n再加上高雄")

        await e.model.replies.answer(1, .success("明天也晴"))
        try await wait("both turns saved") { !e.session.isWorking && e.savedUserTexts.count == 2 }
        XCTAssertEqual(e.savedUserTexts, ["查台北天氣", "要明天的\n\n再加上高雄"])
    }

    func testWithdrawnOrEditedWordsDoNotGo() async throws {
        let e = try Environment(); defer { e.close() }
        try await start("查天氣", e)
        queue("第一句", e)
        queue("第二句", e)
        let first = try XCTUnwrap(e.session.followUps.items.first), second = try XCTUnwrap(e.session.followUps.items.last)
        XCTAssertTrue(e.session.withdrawFollowUp(first.id))
        XCTAssertFalse(e.session.withdrawFollowUp(first.id))
        // Android canEdit: only while the composer is empty.
        e.session.draft = "x"
        XCTAssertFalse(e.session.canEditFollowUp(second.id))
        XCTAssertFalse(e.session.editFollowUp(second.id))
        e.session.draft = ""
        XCTAssertTrue(e.session.editFollowUp(second.id))
        XCTAssertEqual(e.session.draft, "第二句")
        XCTAssertTrue(e.session.followUps.items.isEmpty)

        await e.model.replies.answer(0, .success("晴"))
        try await wait("the reply saved") { !e.session.isWorking && e.savedUserTexts.count == 1 }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(e.model.requests.count, 1)
        XCTAssertEqual(e.session.draft, "第二句")
    }

    func testStopCancelsWhatWaits() async throws {
        let e = try Environment(); defer { e.close() }
        try await start("查天氣", e)
        queue("改成明天", e)
        e.session.cancel()
        XCTAssertFalse(e.session.isWorking)
        XCTAssertEqual(e.session.followUps.items.map(\.state), [.cancelled])
        XCTAssertFalse(e.session.withdrawFollowUp(try XCTUnwrap(e.session.followUps.items.first).id), "cancelled stays")
        await e.model.replies.answer(0, .success("晴"))
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(e.model.requests.count, 1)
        XCTAssertEqual(e.session.entries.last?.outcome, .cancelled)
        // The next message clears what was cancelled.
        try await start("查高雄", e, request: 1)
        XCTAssertTrue(e.session.followUps.items.isEmpty)
        await e.model.replies.answer(1, .success("高雄晴"))
        try await wait("the reply saved") { !e.session.isWorking && e.savedUserTexts.count == 2 }
    }

    func testAFailedReplyPutsTheWordsBackIntoTheComposer() async throws {
        let e = try Environment(); defer { e.close() }
        try await start("查天氣", e)
        queue("改成明天", e)
        queue("還有後天", e)
        await e.model.replies.answer(0, .failure(URLError(.cannotConnectToHost)))
        try await wait("the failed turn") { !e.session.isWorking && e.session.entries.last?.outcome == .failed }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(e.model.requests.count, 1)
        XCTAssertTrue(e.session.followUps.items.isEmpty)
        XCTAssertEqual(e.session.draft, "改成明天\n\n還有後天")
    }
}
#endif

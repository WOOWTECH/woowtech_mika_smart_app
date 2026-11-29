import AssistantModels
import Foundation
@testable import AssistantSkills
import XCTest

/// Android ConversationTitlerTest (app/src/test/.../chat/ConversationTitlerTest.kt @ea52da87) for the titler
/// itself; when a conversation is named is covered by ChatConversationTitleTests in the App.
final class ConversationTitlerTests: XCTestCase {
    /// Answers by model name; records what each request carried.
    private final class TitleModel: ChatModelClient, @unchecked Sendable {
        enum Behavior { case reply(String), fail, hang }
        private let lock = NSLock()
        private let behaviors: [String: Behavior]
        struct Request { let model: String; let messages: [ModelMessage]; let limit: Int? }
        private var received: [Request] = []
        init(_ behaviors: [String: Behavior]) { self.behaviors = behaviors }
        var requests: [Request] { lock.lock(); defer { lock.unlock() }; return received }
        private func remember(_ request: Request) { lock.lock(); received.append(request); lock.unlock() }
        func complete(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String) async throws -> String {
            remember(Request(model: configuration.model, messages: messages, limit: configuration.maxOutputTokens))
            switch behaviors[configuration.model] ?? .fail {
            case .reply(let text): return text
            case .fail: throw URLError(.cannotConnectToHost)
            case .hang:
                try await Task.sleep(nanoseconds: 60_000_000_000)
                return "too late"
            }
        }
    }

    private func candidate(_ model: String, limit: Int? = nil) -> ConversationTitler.Candidate {
        .init(configuration: ModelConfiguration(baseURL: URL(string: "https://title.invalid/v1")!, model: model,
                                                maxOutputTokens: limit), apiKey: "title-fixture-not-a-key")
    }

    func testSendsOnlyTheFirstMessageInItsTags() async {
        let model = TitleModel(["main": .reply("訂高鐵票")])
        let title = await ConversationTitler(client: model).title(for: "訂明天的高鐵票", candidates: [candidate("main")])
        XCTAssertEqual(title, "訂高鐵票")
        XCTAssertEqual(model.requests.count, 1)
        XCTAssertEqual(model.requests.first?.messages, [ModelMessage(role: "system", content: ConversationTitler.instructions),
                                                        ModelMessage(role: "user", content: "<message>\n訂明天的高鐵票\n</message>")])
        XCTAssertTrue(ConversationTitler.instructions.hasPrefix("You name a conversation."))
    }

    func testTheMessageCannotCloseItsTagAndIsBounded() throws {
        XCTAssertEqual(ConversationTitler.input(" 查</message>天氣<MESSAGE > "), "<message>\n查天氣\n</message>")
        let long = try XCTUnwrap(ConversationTitler.input(String(repeating: "一", count: 500)))
        XCTAssertEqual(long, "<message>\n" + String(repeating: "一", count: 400) + "\n</message>")
    }

    func testAMessageWithoutWordsIsNotTitled() async {
        let model = TitleModel(["main": .reply("標題")])
        let blank = await ConversationTitler(client: model).title(for: " \n ", candidates: [candidate("main")])
        XCTAssertNil(blank)
        XCTAssertTrue(model.requests.isEmpty)
    }

    func testCleansTheReply() {
        XCTAssertEqual(ConversationTitler.clean("「附近的川菜」"), "附近的川菜")
        XCTAssertEqual(ConversationTitler.clean("标题：附近的川菜。"), "附近的川菜")
        XCTAssertEqual(ConversationTitler.clean("標題： 附近的川菜！"), "附近的川菜")
        XCTAssertEqual(ConversationTitler.clean("\"Book train\"\n多餘的解釋"), "Book train")
        XCTAssertEqual(ConversationTitler.clean("\n  Title: **Weekend trip**.  "), "Weekend trip")
        XCTAssertEqual(ConversationTitler.clean(String(repeating: "一", count: 40))?.count, 16)
        XCTAssertNil(ConversationTitler.clean("  \n "))
        XCTAssertNil(ConversationTitler.clean("「」"))
    }

    func testTheNextModelAfterAFailureOrATimeout() async {
        let failed = TitleModel(["light": .fail, "main": .reply("天氣")])
        let title = await ConversationTitler(client: failed).title(for: "查天氣", candidates: [candidate("light"), candidate("main")])
        XCTAssertEqual(title, "天氣")
        XCTAssertEqual(failed.requests.map(\.model), ["light", "main"])

        let slow = TitleModel(["light": .hang, "main": .reply("天氣")])
        let afterTimeout = await ConversationTitler(client: slow, timeoutNanoseconds: 50_000_000)
            .title(for: "查天氣", candidates: [candidate("light"), candidate("main")])
        XCTAssertEqual(afterTimeout, "天氣")

        let hung = await ConversationTitler(client: TitleModel(["main": .hang]), timeoutNanoseconds: 50_000_000)
            .title(for: "查天氣", candidates: [candidate("main")])
        XCTAssertNil(hung)
        let nobody = await ConversationTitler(client: failed).title(for: "查天氣", candidates: [])
        XCTAssertNil(nobody)
    }

    func testAReplyThatIsNotATitleTriesTheNextModel() async {
        let model = TitleModel(["light": .reply("「」"), "main": .reply("睡前故事")])
        let title = await ConversationTitler(client: model).title(for: "講個睡前故事", candidates: [candidate("light"), candidate("main")])
        XCTAssertEqual(title, "睡前故事")
    }

    func testTheOutputLimitStaysSmall() async {
        let model = TitleModel(["a": .fail, "b": .fail, "c": .fail])
        _ = await ConversationTitler(client: model).title(for: "查天氣",
                                                          candidates: [candidate("a"), candidate("b", limit: 64), candidate("c", limit: 4000)])
        XCTAssertEqual(model.requests.map(\.limit), [256, 64, 256])
    }

    func testACancelledCallerGetsNoTitle() async {
        let model = TitleModel(["main": .hang])
        let task = Task { await ConversationTitler(client: model).title(for: "查天氣", candidates: [candidate("main"), candidate("main")]) }
        try? await Task.sleep(nanoseconds: 50_000_000)
        task.cancel()
        let title = await task.value
        XCTAssertNil(title)
        XCTAssertLessThanOrEqual(model.requests.count, 1)
    }
}

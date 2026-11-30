import XCTest
@testable import AssistantModels

/// Android ReasoningSettingsTest (the options) and core ReasoningEffortTest (what is sent).
final class ModelReasoningTests: XCTestCase {
    func testListedLevelsAreFollowedForEveryInterface() {
        for responses in [false, true] {
            let options = ModelReasoningOptions.of(listedLevels: ["low", "high"], listedReasoning: true, responsesFamily: responses)
            XCTAssertEqual(options, ModelReasoningOptions(levels: ["low", "high"], fromProvider: true))
        }
        XCTAssertEqual(ModelReasoningOptions.of(listedLevels: [], listedReasoning: nil, responsesFamily: true)?.levels, [],
                       "a list that says there are none")
    }

    func testManualLevelsOnlyForTheResponsesFamilyAndOnlyWhenTheListSaysNothing() {
        let manual = ModelReasoningOptions.of(listedLevels: nil, listedReasoning: nil, responsesFamily: true)
        XCTAssertEqual(manual, ModelReasoningOptions(levels: ["none", "minimal", "low", "medium", "high", "xhigh", "max"], fromProvider: false))
        XCTAssertNil(ModelReasoningOptions.of(listedLevels: nil, listedReasoning: nil, responsesFamily: false),
                     "chat/completions, Anthropic and Gemini guess nothing")
        XCTAssertNil(ModelReasoningOptions.of(listedLevels: nil, listedReasoning: true, responsesFamily: false))
        let none = ModelReasoningOptions.of(listedLevels: nil, listedReasoning: false, responsesFamily: true)
        XCTAssertEqual(none, ModelReasoningOptions(levels: [], fromProvider: true), "a model that does not reason")
    }

    func testAChoiceIsOfferedWhileThereAreLevelsOrASavedOneToUndo() throws {
        let empty = ModelReasoningOptions(levels: [], fromProvider: true)
        XCTAssertFalse(empty.offersChoice(saved: nil))
        XCTAssertTrue(empty.offersChoice(saved: "high"), "an unavailable saved level can still go back to 預設")
        XCTAssertTrue(empty.accepts(nil))
        XCTAssertFalse(empty.accepts("high"))
        let listed = ModelReasoningOptions(levels: ["low", "high"], fromProvider: true)
        XCTAssertTrue(listed.offersChoice(saved: nil))
        XCTAssertTrue(listed.accepts("high"))
        XCTAssertFalse(listed.accepts("max"))
    }

    // MARK: What is sent

    func testChatCompletionsSendsReasoningEffortOnlyWhenChosen() throws {
        let messages = [ModelMessage(role: "user", content: "Hi")]
        let plain = try OpenAIChatRequest.body(model: "m", messages: messages, stream: true, maxOutputTokens: nil, vision: .unknown)
        let explicitNil = try OpenAIChatRequest.body(model: "m", messages: messages, stream: true, maxOutputTokens: nil, vision: .unknown,
                                                     reasoningEffort: nil)
        let plainObject = try XCTUnwrap(JSONSerialization.jsonObject(with: plain) as? NSDictionary)
        let nilObject = try XCTUnwrap(JSONSerialization.jsonObject(with: explicitNil) as? NSDictionary)
        XCTAssertEqual(plainObject, nilObject, "omitting the level and passing nil send the same JSON fields and values")
        XCTAssertNil(plainObject["reasoning_effort"])
        let high = try OpenAIChatRequest.body(model: "m", messages: messages, stream: true, maxOutputTokens: nil, vision: .unknown,
                                              reasoningEffort: "high")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: high) as? [String: Any])
        XCTAssertEqual(body["reasoning_effort"] as? String, "high")
        XCTAssertNil(body["reasoning"], "the Responses shape is not sent to chat/completions")
    }

    func testResponsesSendsReasoningDotEffortOnlyWhenChosen() throws {
        let messages = [ModelMessage(role: "user", content: "Hi")]
        let plain = try XCTUnwrap(JSONSerialization.jsonObject(with: ResponsesRequest.body(model: "m", messages: messages, vision: .unknown))
            as? [String: Any])
        XCTAssertEqual(Set(plain.keys), ["model", "input", "store", "stream"])
        let none = try XCTUnwrap(JSONSerialization.jsonObject(with: ResponsesRequest.body(model: "m", messages: messages, vision: .unknown,
                                                                                         reasoningEffort: "none")) as? [String: Any])
        XCTAssertEqual(none["reasoning"] as? [String: String], ["effort": "none"])
        XCTAssertNil(none["reasoning_effort"])
    }

    func testTheConfigurationsLevelReachesTheChatCompletionsRequestAndKeepsItsOutputLimit() throws {
        let base = URL(string: "https://fixture.invalid/v1")!
        let configuration = ModelConfiguration(baseURL: base, model: "m", reasoningEffort: "low")
        let request = try HTTPChatModelClient.request(messages: [ModelMessage(role: "user", content: "x")], configuration: configuration,
                                                      apiKey: "k", stream: true)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["reasoning_effort"] as? String, "low")
        let short = configuration.withMaxOutputTokens(64)
        XCTAssertEqual(short.reasoningEffort, "low", "a short side call keeps the role's level")
        let plain = try HTTPChatModelClient.request(messages: [ModelMessage(role: "user", content: "x")],
                                                    configuration: ModelConfiguration(baseURL: base, model: "m"), apiKey: "k", stream: true)
        XCTAssertNil(try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(plain.httpBody)) as? [String: Any])["reasoning_effort"])
    }

    func testTheModelListKeepsWhatItSaysAboutReasoning() async throws {
        let list = #"{"data":[{"id":"gpt-x","supported_reasoning_levels":["low","extra high","high"]},{"id":"plain"}]}"#
        let server = AccountProtocolFixture.register([.json(200, list)])
        let models = try await AccountModelList.fetch(base: server.base.appendingPathComponent("v1"), accessToken: "at",
                                                      http: AccountProtocolFixture.http())
        XCTAssertEqual(models.first?.reasoningEfforts, ["low", "high"], "a level this build cannot store is left out")
        XCTAssertEqual(models.first?.reasoning, true)
        XCTAssertNil(models.last?.reasoningEfforts)
        XCTAssertNil(models.last?.reasoning)
    }

    func testAttachmentRequestsHaveNoMessageCountLimit() throws {
        let text = try ModelAttachment.text(utf8: Data("notes".utf8), label: "a.txt")
        let history = (0..<40).flatMap { [ModelMessage(role: "user", content: "u\($0)"), ModelMessage(role: "assistant", content: "a\($0)")] }
        let messages = history + [ModelMessage(userText: "and this?", attachments: [text])]
        XCTAssertNoThrow(try OpenAIChatRequest.body(model: "m", messages: messages, stream: false, maxOutputTokens: nil, vision: .unknown))
        XCTAssertNoThrow(try ResponsesRequest.body(model: "m", messages: messages, vision: .unknown))
    }

    // MARK: What a model list says (Android ModelCatalog.openAiModel)

    func testAListsLevelsAndWhetherItReasons() throws {
        let list = #"""
        {"data":[
          {"id":"plan","supported_reasoning_levels":[{"effort":"low"},{"effort":"high"}]},
          {"id":"service","capabilities":{"reasoning":{"supported":true,"effort":["low"," medium ","low"]}}},
          {"id":"router","supported_parameters":["tools","include_reasoning"]},
          {"id":"plain-router","supported_parameters":["tools"],"capabilities":{"reasoning":{"supported":true}}},
          {"id":"flag","supports_reasoning":false},
          {"id":"silent"}]}
        """#
        let models = try XCTUnwrap(ChatGPTSignIn.listedModels(Data(list.utf8)))
        XCTAssertEqual(models.map(\.reasoningEfforts), [["low", "high"], ["low", "medium"], nil, nil, nil, nil])
        XCTAssertEqual(models.map(\.reasoning), [true, true, true, false, false, nil],
                       "supported_parameters first, then capabilities, supports_reasoning, then the levels")
    }
}

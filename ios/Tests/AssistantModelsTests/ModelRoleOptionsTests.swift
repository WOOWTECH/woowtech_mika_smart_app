import XCTest
@testable import AssistantModels

/// Android ReasoningSettingsTest on the provider document, and the 上下文與壓縮 settings
/// (ProviderStore.setModelContext, ModelOptions' window).
final class ModelRoleOptionsTests: XCTestCase {
    private let chatGPT = UUID(), router = UUID(), mistral = UUID()

    private func makeDocument() throws -> ModelProvidersDocument {
        let account = ModelProvider(id: chatGPT, name: "ChatGPT", kind: .chatGPTAccount, baseURL: ChatGPTSignIn.apiBase,
                                    credentialAccount: UUID(),
                                    models: [ListedModel(id: "gpt-a", contextTokens: 272_000), ListedModel(id: "gpt-b")])
        let compat = ModelProvider(id: router, name: "OpenRouter", baseURL: URL(string: "https://openrouter.ai/api/v1")!,
                                   credentialAccount: UUID(),
                                   models: [ListedModel(id: "plain"), ListedModel(id: "flat", reasoning: false),
                                            ListedModel(id: "levels", reasoning: true, reasoningEfforts: ["minimal", "high"])])
        let unlisted = ModelProvider(id: mistral, name: "Mistral", baseURL: URL(string: "https://api.mistral.ai/v1")!,
                                     credentialAccount: UUID())
        let document = ModelProvidersDocument(providers: [account, compat, unlisted],
                                              roles: ModelRoles(main: ModelRef(providerID: chatGPT, model: "gpt-a")),
                                              consent: ModelConsentRecord(providerID: chatGPT, origin: "https://api.openai.com",
                                                                          consentedAt: Date(timeIntervalSince1970: 0)))
        try document.validate()
        return document
    }

    private func reloaded(_ document: ModelProvidersDocument) throws -> ModelProvidersDocument {
        try ModelProvidersDocument.decoded(from: document.encoded())
    }

    func testTheSameModelCanHaveAnotherLevelInAnotherRoleAndItIsKept() throws {
        var document = try makeDocument()
        document.roles.light = .model(ModelRef(providerID: chatGPT, model: "gpt-a"))
        try document.setReasoningEffort("high", for: .main)
        try document.setReasoningEffort("none", for: .light)
        let read = try reloaded(document)
        XCTAssertEqual(read.roles.reasoningEffort(.main), "high")
        XCTAssertEqual(read.roles.reasoningEffort(.light), "none")
        XCTAssertEqual(read.reasoningOptions(for: .main), ModelReasoningOptions(levels: ModelReasoningOptions.manualLevels, fromProvider: false),
                       "a ChatGPT sign-in without listed levels gets the manual ones")
    }

    func testFollowingTheMainModelInheritsItsLevelAndAChangedChoiceForgetsOnlyItsOwn() throws {
        var document = try makeDocument()
        try document.setReasoningEffort("low", for: .main)
        XCTAssertTrue(document.followsMain(.light))
        XCTAssertNil(document.explicitModel(for: .light))
        XCTAssertEqual(document.roles.reasoningEffort(.light), "low", "用主模型 follows the main model's level")
        XCTAssertEqual(document.reasoningOptions(for: .light), document.reasoningOptions(for: .main))
        XCTAssertThrowsError(try document.setReasoningEffort("high", for: .light), "用主模型 has no level of its own")
        XCTAssertFalse(document.followsMain(.vision), "不用 is not 用主模型")
        XCTAssertNil(document.reasoningOptions(for: .vision))
        document.roles.vision = .model(ModelRef(providerID: router, model: "levels"))
        try document.setReasoningEffort("high", for: .vision)
        document.roles.vision = .model(ModelRef(providerID: router, model: "plain"))
        XCTAssertNil(document.roles.reasoningEffort(.vision), "another model forgets the level")
        XCTAssertEqual(document.roles.reasoningEffort(.main), "low", "the main model keeps its own")
    }

    func testOnlyOfferedLevelsAreSavedAndChatCompletionsGuessesNone() throws {
        var document = try makeDocument()
        document.roles.light = .model(ModelRef(providerID: router, model: "plain"))
        XCTAssertNil(document.reasoningOptions(for: .light), "an OpenAI-compatible list that says nothing offers nothing")
        XCTAssertThrowsError(try document.setReasoningEffort("high", for: .light))
        XCTAssertNoThrow(try document.setReasoningEffort(nil, for: .light), "預設 is always accepted")
        document.roles.light = .model(ModelRef(providerID: router, model: "levels"))
        XCTAssertEqual(document.reasoningOptions(for: .light)?.levels, ["minimal", "high"])
        XCTAssertNoThrow(try document.setReasoningEffort("minimal", for: .light))
        XCTAssertThrowsError(try document.setReasoningEffort("max", for: .light), "not in the list")
        document.roles.light = .model(ModelRef(providerID: router, model: "flat"))
        XCTAssertEqual(document.reasoningOptions(for: .light), ModelReasoningOptions(levels: [], fromProvider: true))
        XCTAssertThrowsError(try document.setReasoningEffort("low", for: .light), "a model that does not reason")
    }

    func testALevelTheListNoLongerNamesIsKeptAndCanGoBackToTheDefault() throws {
        var document = try makeDocument()
        document.roles.light = .model(ModelRef(providerID: router, model: "levels"))
        try document.setReasoningEffort("high", for: .light)
        let index = try XCTUnwrap(document.providers.firstIndex { $0.id == router })
        document.providers[index].models = [ListedModel(id: "levels", reasoningEfforts: ["low"])]
        XCTAssertEqual(document.roles.reasoningEffort(.light), "high", "still sent, as Android does")
        let options = try XCTUnwrap(document.reasoningOptions(for: .light))
        XCTAssertFalse(options.accepts("high"))
        XCTAssertTrue(options.offersChoice(saved: "high"))
        try document.setReasoningEffort(nil, for: .light)
        XCTAssertNil(try reloaded(document).roles.reasoningEffort(.light))
    }

    func testTheWindowComesFromTheListThePresetOfTheSameKindOrSixtyFourThousand() throws {
        let document = try makeDocument()
        XCTAssertEqual(document.modelWindow(for: ModelRef(providerID: chatGPT, model: "gpt-a")), 272_000)
        XCTAssertEqual(document.modelWindow(for: ModelRef(providerID: chatGPT, model: "gpt-b")), 64_000,
                       "a sign-in is not the API-key preset at the same address")
        XCTAssertEqual(document.modelWindow(for: ModelRef(providerID: router, model: "plain")), 64_000)
        XCTAssertEqual(document.modelWindow(for: ModelRef(providerID: mistral, model: "mistral-large-latest")), 128_000)
        XCTAssertEqual(document.modelWindow(for: ModelRef(providerID: UUID(), model: "x")), 64_000)
        XCTAssertEqual(document.contextLimits(for: ModelRef(providerID: chatGPT, model: "gpt-a")), .of(window: 272_000))
    }

    func testContextSettingsAreSharedByTheModelAndOnlyAcceptedValuesAreSaved() throws {
        var document = try makeDocument()
        let plain = ModelRef(providerID: router, model: "plain")
        try document.setContextSettings(ModelContextSettings(windowTokens: 32_000, triggerTokens: 20_000), for: plain)
        let read = try reloaded(document)
        XCTAssertEqual(read.contextSettings(for: plain), ModelContextSettings(windowTokens: 32_000, triggerTokens: 20_000))
        XCTAssertEqual(read.contextLimits(for: plain).window, 32_000)
        XCTAssertEqual(read.contextLimits(for: plain).trigger, 20_000)
        XCTAssertEqual(read.contextSettings(for: ModelRef(providerID: router, model: "levels")), ModelContextSettings())
        XCTAssertThrowsError(try document.setContextSettings(ModelContextSettings(windowTokens: 32_000, triggerTokens: 1_000), for: plain),
                             "a trigger under half the window")
        XCTAssertThrowsError(try document.setContextSettings(ModelContextSettings(windowTokens: 0), for: plain))
        XCTAssertThrowsError(try document.setContextSettings(ModelContextSettings(windowTokens: 1), for: ModelRef(providerID: UUID(), model: "x")))
        XCTAssertNoThrow(try document.setContextSettings(ModelContextSettings(triggerTokens: 40_000), for: plain),
                         "a trigger alone is checked against the model's own window")
        XCTAssertThrowsError(try document.setContextSettings(ModelContextSettings(triggerTokens: 50_000), for: plain),
                             "over the 64K window's usable 48 000")
        try document.setContextSettings(ModelContextSettings(), for: plain)
        XCTAssertTrue(document.providers.first { $0.id == router }?.contextSettings.isEmpty == true, "all blank takes the entry away")
    }
}

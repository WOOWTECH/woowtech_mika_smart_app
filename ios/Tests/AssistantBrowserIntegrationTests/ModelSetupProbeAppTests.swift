import XCTest
import AssistantModels
@testable import WoowAssistant

/// The App's side of "測試並儲存" (Android ModelSetupViewModel, woow.33): a
/// passing reply is read as a task reads a tool command, and the notes read as
/// Android's, with only the App's words and an HTTP status. The UI-test fixture
/// stands in for the list and the model; nothing reaches a network.
@MainActor final class ModelSetupProbeAppTests: XCTestCase {
    private let zh = AppLocalizer(language: .traditionalChinese)
    private let en = AppLocalizer(language: .english)

    func testAPassingReplyIsReadAsATaskReadsACommand() {
        XCTAssertTrue(ModelSetupTester.accepts(ModelSetupProbe.command))
        XCTAssertTrue(ModelSetupTester.accepts("```json\n" + ModelSetupProbe.command + "\n```"))
        XCTAssertTrue(ModelSetupTester.accepts(" \n" + ModelSetupProbe.command + "\n"))
        XCTAssertFalse(ModelSetupTester.accepts("Sure: " + ModelSetupProbe.command), "a command is the whole reply")
        XCTAssertFalse(ModelSetupTester.accepts(#"{"action":"call_tool","name":"get_time","arguments":{},"why":"x"}"#))
        XCTAssertFalse(ModelSetupTester.accepts(#"{"action":"call_tool","name":"get_time"}"#))
        XCTAssertFalse(ModelSetupTester.accepts(#"{"action":"call_tool","name":"get_weather","arguments":{}}"#))
        XCTAssertFalse(ModelSetupTester.accepts(#"{"action":"read_resource","uri":"get_time"}"#))
        XCTAssertFalse(ModelSetupTester.accepts("It is noon."))
    }

    func testNotesAfterASaveReadAsAndroidSays() {
        let fallback = ModelSetupSave(models: [], main: "b", verified: ["b"], typed: nil,
                                      rejected: [.init(model: "a", outcome: .failed(.notFound))])
        XCTAssertEqual(zh.setupNote(fallback, example: .modelExampleCompat), "先試的 a 沒測試通過：服務商那裡沒有這個模型。主模型用了測試通過的「b」。")
        XCTAssertEqual(en.setupNote(fallback, example: .modelExampleCompat),
                       "a, tried first, didn’t pass the test: the provider has no such model. The main model is “b”, which passed.")
        let two = ModelSetupSave(models: [], main: "c", verified: ["c"], typed: nil, rejected: [
            .init(model: "a", outcome: .failed(.server(503))), .init(model: "b", outcome: .noToolCall),
        ])
        XCTAssertEqual(zh.setupNote(two, example: .modelExampleCompat), "先試的 a、b 沒測試通過：伺服器端出錯（HTTP 503）。主模型用了測試通過的「c」。")
        let none = ModelSetupSave(models: [], main: nil, verified: [], typed: nil, rejected: ["a", "b", "c"].map {
            .init(model: $0, outcome: .noToolCall)
        })
        XCTAssertEqual(zh.setupNote(none, example: .modelExampleCompat),
                       "服務商已連上，但「a」沒測試通過：它不會呼叫工具，渥屋助理做事需要會呼叫工具的模型。從列表裡選一個你開通了的模型。\n試了 a、b、c，都沒測試通過。")
        XCTAssertEqual(en.setupNote(none, example: .modelExampleCompat),
                       "The provider is connected, but “a” didn’t pass the test: it doesn’t call tools, and woowtech agent needs a model that can call tools. Pick a model from the list that your account has activated.\nTried a, b, c; none of them passed the test.")
        let one = ModelSetupSave(models: [], main: nil, verified: [], typed: nil, rejected: [.init(model: "a", outcome: .failed(.refused(400)))])
        XCTAssertEqual(zh.setupNote(one, example: .modelExampleCompat), "服務商已連上，但「a」沒測試通過：服務商拒絕了這個請求（HTTP 400）。從列表裡選一個你開通了的模型。")
        let words = ModelSetupSave(models: [], main: nil, verified: ["mine"], typed: "mine", rejected: [])
        XCTAssertEqual(zh.setupNote(words, example: .modelExampleCompat),
                       "mine 沒有呼叫工具，渥屋助理做事需要會呼叫工具的模型。服務商已儲存，但沒有拿這個模型當主模型。")
        XCTAssertNil(zh.setupNote(ModelSetupSave(models: [], main: "a", verified: ["a"], typed: nil, rejected: []), example: .modelExampleCompat),
                     "the first model passed: nothing to tell")
    }

    func testWhyNothingWasSavedReadsAsAndroidSays() {
        XCTAssertEqual(zh.setupBlock(.list(.auth), example: .modelExampleCompat), "API Key 無效或沒有權限")
        XCTAssertEqual(zh.setupBlock(.list(.server(502)), example: .modelExampleCompat), "服務暫時出錯，請稍後再試（HTTP 502）")
        XCTAssertEqual(zh.setupBlock(.model("a", .authentication, listMissing: false, tried: []), example: .modelExampleCompat),
                       "試著讓 a 呼叫一個工具沒成功：API Key 無效或沒有權限")
        XCTAssertEqual(zh.setupBlock(.model("a", .refused(400), listMissing: false, tried: ["a", "b", "c"]), example: .modelExampleCompat),
                       "試著讓 a 呼叫一個工具沒成功：服務商拒絕了這個請求（HTTP 400）\n試了 a、b、c，都沒測試通過。")
        XCTAssertEqual(en.setupBlock(.model("a", .server(500), listMissing: false, tried: []), example: .modelExampleCompat),
                       "Asking a to call a test tool failed: the server returned an error (HTTP 500)")
        XCTAssertEqual(zh.setupBlock(.model("a", .timeout, listMissing: false, tried: []), example: .modelExampleCompat),
                       "試著讓 a 呼叫一個工具，20 秒沒有回應")
        XCTAssertEqual(en.setupBlock(.model("a", .timeout, listMissing: false, tried: []), example: .modelExampleCompat),
                       "a didn’t answer a test tool call within 20 seconds")
        XCTAssertEqual(zh.setupBlock(.model("mine", .notFound, listMissing: false, tried: []), example: .modelExampleGrok),
                       "模型「mine」不存在。要填服務商的說明文件裡完整的模型 ID（例如 grok-4）。")
        XCTAssertEqual(zh.setupBlock(.model("mine", .notFound, listMissing: true, tried: []), example: .modelExampleCompat),
                       "列不出模型，用「mine」試呼叫也說找不到：網址或介面型別可能填錯了，也可能沒有這個模型（模型名例如 mistral-large-latest）。")
        XCTAssertEqual(zh.text(.modelFailed(reason: zh.probeFailure("a", .network, example: .modelExampleCompat))),
                       "連線失敗：試著讓 a 呼叫一個工具沒成功：網路連線失敗")
        XCTAssertEqual(zh.text(.modelProbeNoToolsPick(model: "mine")), "mine 沒有呼叫工具，渥屋助理做事需要會呼叫工具的模型，換一個當主模型。")
        XCTAssertEqual(ModelNameExample.of(URL(string: "https://api.x.ai/v1")!), .modelExampleGrok)
        XCTAssertEqual(ModelNameExample.of(URL(string: "https://openrouter.ai/api/v1")!), .modelExampleCompat)
    }

    /// Android AddForm: no model name is needed to test until nothing was listed;
    /// a hidden field counts for nothing; every test call goes where a task's would.
    func testTheFormTestsWithoutAModelNameUntilNothingIsListed() throws {
        var form = ModelProviderFormInput()
        form.key = "fixture-key"
        XCTAssertEqual(form.preset, "OpenRouter")
        XCTAssertTrue(form.canProbe)
        XCTAssertFalse(form.canTest, "the single connection test still needs a name")
        XCTAssertFalse(form.showsModel)
        form.model = "left-over"
        XCTAssertEqual(form.typedModel, "", "a hidden field counts for nothing")
        form.manual = true
        XCTAssertEqual(form.typedModel, "left-over")
        XCTAssertEqual(form.familyTokens, [])

        form = ModelProviderFormInput(preset: "Mistral", key: "fixture-key")
        form.noList = true
        XCTAssertTrue(form.showsModel)
        XCTAssertFalse(form.canProbe, "nothing listed: a model name is needed")
        form.model = " mistral-small-latest "
        XCTAssertTrue(form.canProbe)
        XCTAssertEqual(form.familyTokens, ["mistral"])
        let request = try XCTUnwrap(form.setupRequest)
        XCTAssertEqual(request.typed, "mistral-small-latest")
        XCTAssertEqual(request.apiKey, "fixture-key")
        XCTAssertEqual(request.familyTokens, ["mistral"])
        XCTAssertFalse(request.custom)
        let configuration = request.configuration("m")
        XCTAssertEqual(configuration.baseURL.absoluteString, "https://api.mistral.ai/v1")
        XCTAssertEqual(configuration.model, "m")
        XCTAssertNil(configuration.maxOutputTokens)
        XCTAssertTrue(configuration.requiresKey)
        XCTAssertNil(configuration.sessionHeader)

        // OpenCode Go: each test call carries a fresh value of its session header.
        let go = try XCTUnwrap(ModelProviderFormInput(preset: "OpenCode Go", key: "fixture-key").setupRequest)
        let first = go.configuration("a").sessionHeader, second = go.configuration("a").sessionHeader
        XCTAssertEqual(first?.name, "x-opencode-session")
        XCTAssertNotEqual(first?.value, second?.value)

        // 自訂: a preset's address brings its words; a local service may be tested without a key.
        var custom = ModelProviderFormInput(preset: nil)
        custom.baseURL = "https://api.x.ai/v1"
        XCTAssertEqual(custom.familyTokens, ["grok"])
        custom.baseURL = "http://127.0.0.1:8080/v1"
        let local = try XCTUnwrap(custom.setupRequest)
        XCTAssertTrue(local.custom)
        XCTAssertFalse(local.configuration("m").requiresKey)
        // C3: a local-network HTTP address is only for the Bot app; the App Store app says why and offers no test.
        custom.baseURL = "http://192.168.1.20:11434/v1"
        if ModelTransportPolicy.allowsLocalNetworkHTTP {
            XCTAssertNotNil(custom.setupRequest)
            XCTAssertNil(custom.urlProblem)
        } else {
            XCTAssertNil(custom.setupRequest)
            XCTAssertEqual(custom.urlProblem, .modelURLThisDeviceOnly)
        }

        // The save after the probe carries what it found; only a model that passed becomes the main one.
        let save = ModelSetupSave(models: [ListedModel(id: "a")], main: "a", verified: ["a"], typed: nil, rejected: [])
        let draft = try XCTUnwrap(form.draft(probe: save))
        XCTAssertNil(draft.model)
        XCTAssertTrue(draft.tested)
        XCTAssertEqual(draft.probe, save)
        XCTAssertEqual(draft.mainModel, "a")
        XCTAssertEqual(MikaModelSettingsDetailView.SaveKind.probed(save).probe, save)
        XCTAssertNil(MikaModelSettingsDetailView.SaveKind.untested.probe)
    }

    func testProbeUsesAndSavesTheChosenProviderInterface() throws {
        let save = ModelSetupSave(models: [ListedModel(id: "fixture")], main: "fixture", verified: ["fixture"],
                                  typed: nil, rejected: [])
        for (kind, api) in [(ModelProviderKind.anthropic, ModelAPI.anthropicMessages),
                            (.gemini, .geminiGenerateContent), (.openAIResponses, .responses)] {
            var form = ModelProviderFormInput(preset: nil)
            form.baseURL = "https://example.invalid"
            form.key = "fixture-key"
            form.kind = kind
            XCTAssertEqual(try XCTUnwrap(form.setupRequest).configuration("fixture").api, api)
            let draft = try XCTUnwrap(form.draft(probe: save))
            XCTAssertEqual(draft.kind, kind)
            XCTAssertEqual(draft.probe, save)
        }
    }

    #if DEBUG
    /// The fixture the simulator script uses: each typed key gives one of the results.
    func testTheUITestFixtureGivesEachResult() async throws {
        func run(_ key: String, typed: String = "") async throws -> ModelSetupResult {
            let base = URL(string: "https://openrouter.ai/api/v1")!
            let request = ModelSetupRequest(configuration: { ModelConfiguration(baseURL: base, model: $0) }, apiKey: key, typed: typed,
                                            familyTokens: [], custom: false)
            return try await ModelSetupProbe.run(request, client: ModelSetupTester.client(UITestChatModelClient(), uiTest: true),
                                                 lister: ModelSetupTester.lister(base: base, key: key, sessionHeader: nil, uiTest: true),
                                                 accepts: { ModelSetupTester.accepts($0) }, timeoutNanoseconds: 200_000_000)
        }
        let listed = [ListedModel(id: "fixture-old"), ListedModel(id: "fixture-new"), ListedModel(id: "fixture-other")]
        let fallback = try await run("fixture-probe-fallback")
        XCTAssertEqual(fallback, .saved(ModelSetupSave(models: listed, main: "fixture-new", verified: ["fixture-new"], typed: nil,
                                                       rejected: [.init(model: "fixture-old", outcome: .failed(.notFound))])))
        let none = try await run("fixture-probe-none")
        guard case .saved(let save) = none else { return XCTFail("none passes, but the provider is saved") }
        XCTAssertTrue(save.noneUsable)
        XCTAssertEqual(save.rejected.map(\.model), ["fixture-a", "fixture-b", "fixture-c"])
        let blocked = try await run("fixture-probe-blocked")
        XCTAssertEqual(blocked, .blocked(.model("fixture-a", .authentication, listMissing: false, tried: []), expandManual: false))
        let slow = try await run("fixture-probe-slow")
        XCTAssertEqual(slow, .blocked(.model("fixture-a", .timeout, listMissing: false, tried: []), expandManual: false))
        let noList = try await run("fixture-only-not-a-real-key")
        XCTAssertEqual(noList, .noList)
        let typed = try await run("fixture-only-not-a-real-key", typed: "fixture-typed")
        XCTAssertEqual(typed, .saved(ModelSetupSave(models: [], main: "fixture-typed", verified: ["fixture-typed"], typed: "fixture-typed",
                                                    rejected: [])))
    }
    #endif
}

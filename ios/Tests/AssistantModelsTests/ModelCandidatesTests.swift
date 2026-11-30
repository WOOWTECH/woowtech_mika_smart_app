import XCTest
@testable import AssistantModels

/// Which listed models "測試並儲存" tries first and which one is the main model
/// by default, with Android's cases (app/src/test/.../settings/ModelOptionsTest.kt, woow.33).
final class ModelCandidatesTests: XCTestCase {
    private func ids(_ names: [String], _ tokens: [String]) -> [String] {
        ModelCandidates.ranked(names.map { ListedModel(id: $0) }, familyTokens: tokens)
    }

    func testToolCapableFirstAndDefaultMainPrefersConfirmed() {
        let listed = [ListedModel(id: "embed", tools: false), ListedModel(id: "guess"), ListedModel(id: "sure", tools: true)]
        XCTAssertEqual(ModelCandidates.ranked(listed), ["sure", "guess"])
        XCTAssertEqual(ModelCandidates.defaultMain(listed), "sure")
        XCTAssertEqual(ModelCandidates.defaultMain([ListedModel(id: "guess")]), "guess")
        XCTAssertNil(ModelCandidates.defaultMain([ListedModel(id: "embed", tools: false)]))
    }

    /// The provider's own (its family word in the id or display name) first, then the ones
    /// the list says call tools, the rest in the list's order; no tool calls, embeddings,
    /// speech and images are never tried.
    func testCandidatesPreferTheProvidersOwnFamily() {
        let options: [ModelCandidates.Option] = [
            .init(id: "antdigital/Ling-3.1-flash", tools: true),
            .init(id: "text-embedding-v4"),
            .init(id: "gte-rerank-v2"),
            .init(id: "mistral3-tts-flash"),
            .init(id: "wanx-image", chat: false),
            .init(id: "mistral-max"),
            .init(id: "mistral-plus", tools: true),
            .init(id: "Other/Chat", displayName: "Mistral inside"),
            .init(id: "mistral-coder", tools: false),
            .init(id: "llama-v1"),
        ]
        let mistral = ModelCandidates.familyTokens(preset: "Mistral")
        XCTAssertEqual(mistral, ["mistral"])
        XCTAssertEqual(ModelCandidates.ranked(options, familyTokens: mistral),
                       ["mistral-plus", "mistral-max", "Other/Chat", "antdigital/Ling-3.1-flash", "llama-v1"])
        // An unknown provider: the ones that say they call tools first, the rest in the list's order.
        XCTAssertEqual(ModelCandidates.ranked(options, familyTokens: []),
                       ["antdigital/Ling-3.1-flash", "mistral-plus", "mistral-max", "Other/Chat", "llama-v1"])
        XCTAssertEqual(ModelCandidates.familyTokens(at: URL(string: "https://api.mistral.ai/v1/")!), mistral)
        XCTAssertEqual(ModelCandidates.familyTokens(at: URL(string: "https://api.x.ai/v1")!), ["grok"])
        XCTAssertEqual(ModelCandidates.familyTokens(at: URL(string: "https://openrouter.ai/api/v1")!), [])
        XCTAssertEqual(ModelCandidates.familyTokens(preset: "Groq"), [])
    }

    /// The provider's own newest version first, whatever the list's order; one version keeps
    /// the list's order, never rating flash, pro or lite.
    func testOwnModelsNewestVersionFirst() {
        XCTAssertEqual(ids(["x-2.5-flash", "x-3-flash", "x-2.0-flash-001", "x-3.1-pro", "x4", "x-3-pro"], ["x"]),
                       ["x4", "x-3.1-pro", "x-3-flash", "x-3-pro", "x-2.5-flash", "x-2.0-flash-001"])
        // Minor versions after a dash and versions with letters; b and k endings are sizes and contexts.
        XCTAssertEqual(ids(["claude-3-5-haiku-20241022", "claude-opus-4-1-20250805", "claude-haiku-4-5-20251001"], ["claude"]),
                       ["claude-haiku-4-5-20251001", "claude-opus-4-1-20250805", "claude-3-5-haiku-20241022"])
        XCTAssertEqual(ids(["qwen2.5-72b-instruct", "qwen3-max"], ["qwen"]), ["qwen3-max", "qwen2.5-72b-instruct"])
    }

    /// One version: the release first, then the latest alias, then previews and experiments;
    /// within those no date first, then the newest date.
    func testStableBeforePreviewAtTheSameVersion() {
        XCTAssertEqual(
            ids(["x-2.5-flash-exp-0827", "x-2.5-flash-preview-05-20", "x-2.5-flash-latest", "x-2.5-flash-preview-09-2025",
                 "x-2.5-flash-2025-08-07", "x-2.5-flash"], ["x"]),
            ["x-2.5-flash", "x-2.5-flash-2025-08-07", "x-2.5-flash-latest", "x-2.5-flash-preview-09-2025", "x-2.5-flash-exp-0827",
             "x-2.5-flash-preview-05-20"])
        // A newer version goes first even as a preview.
        XCTAssertEqual(ids(["x-2.5-pro", "x-3-pro-preview"], ["x"]), ["x-3-pro-preview", "x-2.5-pro"])
    }

    /// Names with no readable version (aliases) after the readable ones, in the list's order.
    func testUnparsableVersionsAfterParsedOnes() {
        XCTAssertEqual(ids(["x-flash-latest", "x-chat", "x-1.5", "x-pro", "x-2-mini"], ["x"]),
                       ["x-2-mini", "x-1.5", "x-flash-latest", "x-chat", "x-pro"])
    }

    /// The outer order stays: own models, then the ones that say they call tools; versions are
    /// compared only among the provider's own of one tier.
    func testVersionOrderStaysInsideTheOuterOrder() {
        let listed = [ListedModel(id: "other-9"), ListedModel(id: "x-1", tools: true), ListedModel(id: "x-3"),
                      ListedModel(id: "x-2", tools: true), ListedModel(id: "other-1", tools: true), ListedModel(id: "other-5")]
        XCTAssertEqual(ModelCandidates.ranked(listed, familyTokens: ["x"]), ["x-2", "x-1", "x-3", "other-1", "other-9", "other-5"])
        XCTAssertEqual(ModelCandidates.ranked(listed), ["x-1", "x-2", "other-1", "other-9", "x-3", "other-5"])
    }

    /// The list has the old 2.5 first: the newest is tried first; embeddings and another
    /// vendor's gemma never go first.
    func testRealisticGeminiListTriesTheNewestFirst() {
        let options: [ModelCandidates.Option] = [
            .init(id: "gemini-2.5-flash", displayName: "Gemini 2.5 Flash"),
            .init(id: "gemini-2.5-pro", displayName: "Gemini 2.5 Pro"),
            .init(id: "gemini-2.0-flash", displayName: "Gemini 2.0 Flash"),
            .init(id: "gemini-2.0-flash-001", displayName: "Gemini 2.0 Flash 001"),
            .init(id: "gemini-2.0-flash-lite", displayName: "Gemini 2.0 Flash-Lite"),
            .init(id: "gemini-2.5-flash-preview-09-2025", displayName: "Gemini 2.5 Flash Preview Sep 2025"),
            .init(id: "gemini-flash-latest", displayName: "Gemini Flash Latest"),
            .init(id: "gemini-3-pro-preview", displayName: "Gemini 3 Pro Preview"),
            .init(id: "gemma-3-27b-it", displayName: "Gemma 3 27B"),
            .init(id: "gemini-3.1-pro", displayName: "Gemini 3.1 Pro"),
            .init(id: "gemini-3-flash", displayName: "Gemini 3 Flash"),
            .init(id: "gemini-embedding-001", displayName: "Gemini Embedding 001"),
        ]
        XCTAssertEqual(ModelCandidates.ranked(options, familyTokens: ModelCandidates.familyTokens(preset: "Gemini")), [
            "gemini-3.1-pro", "gemini-3-flash", "gemini-3-pro-preview", "gemini-2.5-flash", "gemini-2.5-pro",
            "gemini-2.5-flash-preview-09-2025", "gemini-2.0-flash", "gemini-2.0-flash-lite", "gemini-2.0-flash-001",
            "gemini-flash-latest", "gemma-3-27b-it",
        ])
    }

    func testNonChatModelsAreRecognised() {
        for id in ["text-embedding-3-small", "bge-reranker", "whisper-1", "gpt-4o-mini-tts", "gpt-4o-transcribe", "dall-e-3",
                   "gpt-image-1", "qwen-vl-ocr", "paraformer-realtime-v2", "omni-moderation-latest", "qwen3-asr-flash"] {
            XCTAssertTrue(ModelCandidates.looksNonChat(.init(id: id)), id)
        }
        for id in ["qwen-plus", "deepseek-chat", "gpt-5-mini", "claude-sonnet-4-5", "qwen-vl-max", "step-2-16k"] {
            XCTAssertFalse(ModelCandidates.looksNonChat(.init(id: id)), id)
        }
        XCTAssertFalse(ModelCandidates.looksNonChat(.init(id: "my-embed-chat", chat: true)), "the list's word wins")
        XCTAssertTrue(ModelCandidates.looksNonChat(.init(id: "x", chat: false)))
        // All of them look like another purpose: no candidate; the default is the first that may be the main model.
        let only = [ListedModel(id: "text-embedding-v4")]
        XCTAssertEqual(ModelCandidates.ranked(only), [])
        XCTAssertEqual(ModelCandidates.defaultMain(only), "text-embedding-v4")
        XCTAssertEqual(ModelCandidates.fallback([ListedModel(id: "a", tools: false), ListedModel(id: "embed-b")]), "embed-b")
        XCTAssertEqual(ModelCandidates.fallback([ListedModel(id: "a", tools: false)]), "a")
    }

    func testVersionsReadFromNames() {
        XCTAssertEqual(ModelVersion("claude-3-5-haiku-20241022"), ModelVersion(numbers: [3, 5], stage: 0, date: 20_241_022))
        XCTAssertEqual(ModelVersion("x-2.5-flash-preview-09-2025"), ModelVersion(numbers: [2, 5], stage: 2, date: 20_250_900))
        XCTAssertEqual(ModelVersion("x-2.5-flash-2025-08-07"), ModelVersion(numbers: [2, 5], stage: 0, date: 20_250_807))
        XCTAssertEqual(ModelVersion("x-2.5-flash-exp-0827"), ModelVersion(numbers: [2, 5], stage: 2, date: 827))
        XCTAssertEqual(ModelVersion("seed-1-6-250615"), ModelVersion(numbers: [1, 6], stage: 0, date: 20_250_615))
        XCTAssertEqual(ModelVersion("GPT-4o-mini"), ModelVersion(numbers: [4], stage: 0, date: nil))
        XCTAssertEqual(ModelVersion("qwen2.5-72b-instruct"), ModelVersion(numbers: [2, 5], stage: 0, date: nil))
        XCTAssertEqual(ModelVersion("deepseek-v3.2-exp"), ModelVersion(numbers: [3, 2], stage: 2, date: nil))
        XCTAssertEqual(ModelVersion("llama-70b-8k"), ModelVersion(numbers: [], stage: 0, date: nil))
        XCTAssertFalse(ModelVersion("x-flash-latest").parsed)
        XCTAssertEqual(ModelVersion("x-flash-latest").stage, 1)
        for part in ["100", "05", "2.", ".5", "2.1234", "4ob", "72b", "8k", "1.5m", "abc"] {
            XCTAssertNil(ModelVersion.versionPart(part), part)
        }
        XCTAssertEqual(ModelVersion.versionPart("v3.2.1"), [3, 2, 1])
        XCTAssertEqual(ModelVersion.versionPart("0"), [0])
        XCTAssertEqual(ModelVersion.versionPart("k2"), [2])
    }

    /// The list's display names and chat flags take part.
    func testListedNamesAndChatFlagsAreRead() {
        let listed = [ListedModel(id: "vendor/x-embed-chat", chat: false), ListedModel(id: "other/7", displayName: "Mistral Seven"),
                      ListedModel(id: "plain")]
        XCTAssertEqual(ModelCandidates.ranked(listed, familyTokens: ["mistral"]), ["other/7", "plain"])
    }

    /// F41: a sign-in's or 設為主模型's default main model follows the same candidates, typed names after the list.
    func testTheDefaultMainModelFollowsTheCandidates() {
        let id = UUID()
        func document(_ models: [ListedModel]?, typed: Set<String> = []) -> ModelProvidersDocument {
            ModelProvidersDocument(providers: [ModelProvider(id: id, name: "P", baseURL: URL(string: "https://p.example.invalid/v1")!,
                                                             credentialAccount: UUID(), models: models, typedModels: typed)])
        }
        let listed = [ListedModel(id: "text-embedding-3-small"), ListedModel(id: "old-chat"), ListedModel(id: "gpt-5-mini", tools: true)]
        XCTAssertEqual(document(listed).defaultModel(of: id), "gpt-5-mini", "the one the list says calls tools")
        XCTAssertEqual(document([ListedModel(id: "text-embedding-3-small")], typed: ["mine"]).defaultModel(of: id), "mine")
        XCTAssertEqual(document([ListedModel(id: "a", tools: false)]).defaultModel(of: id), "a", "none may be main: the first")
        XCTAssertNil(document(nil).defaultModel(of: id))
        XCTAssertNil(document(listed).defaultModel(of: UUID()))
    }
}

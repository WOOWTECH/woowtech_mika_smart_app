import XCTest
@testable import AssistantModels

/// A provider's speech models and their trial (b12): Android SpeechOptionsTest
/// and TranscriberTest, against in-process transports and an injected clock.
final class ProviderSpeechCatalogTests: XCTestCase {
    private enum Reply { case status(Int, String), failure, hang }

    /// Answers in order; `hang` never answers, not even to cancellation, as a
    /// connection that stopped talking.
    private final class ScriptedTransport: SpeechProviderTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var replies: [Reply]
        private var sent: [URLRequest] = []
        private var hung: [CheckedContinuation<Void, Never>] = []
        init(_ replies: [Reply]) { self.replies = replies }
        var requests: [URLRequest] { lock.lock(); defer { lock.unlock() }; return sent }
        var hanging: Int { lock.lock(); defer { lock.unlock() }; return hung.count }
        func send(_ request: URLRequest) async throws -> (Data, Int) {
            switch next(request) {
            case .status(let status, let body): return (Data(body.utf8), status)
            case .failure: throw SpeechProviderError.transport
            case .hang:
                await withCheckedContinuation { continuation in
                    lock.lock(); hung.append(continuation); lock.unlock()
                }
                return (Data("{\"text\":\"too late\"}".utf8), 200)
            }
        }
        private func next(_ request: URLRequest) -> Reply {
            lock.lock(); defer { lock.unlock() }
            sent.append(request)
            precondition(!replies.isEmpty, "unexpected request")
            return replies.removeFirst()
        }
        func releaseHung() {
            lock.lock(); let waiting = hung; hung = []; lock.unlock()
            waiting.forEach { $0.resume() }
        }
    }

    /// Sleeps until the test moves time on; a cancelled sleep ends at once.
    private final class FakeClock: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: [UUID: CheckedContinuation<Void, Error>] = [:]
        private var cancelled: Set<UUID> = []
        private var asked: [Duration] = []
        var requested: [Duration] { lock.lock(); defer { lock.unlock() }; return asked }
        var sleeping: Int { lock.lock(); defer { lock.unlock() }; return waiting.count }
        func sleep(_ duration: Duration) async throws {
            let id = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    lock.lock()
                    asked.append(duration)
                    if cancelled.remove(id) != nil { lock.unlock(); continuation.resume(throwing: CancellationError()); return }
                    waiting[id] = continuation
                    lock.unlock()
                }
            } onCancel: {
                lock.lock()
                let continuation = waiting.removeValue(forKey: id)
                if continuation == nil { cancelled.insert(id) }
                lock.unlock()
                continuation?.resume(throwing: CancellationError())
            }
        }
        func advance() {
            lock.lock(); let all = Array(waiting.values); waiting = [:]; lock.unlock()
            all.forEach { $0.resume() }
        }
    }

    private func provider(_ name: String, kind: ModelProviderKind = .openAICompatible, url: String,
                          models: [String]? = nil) -> ModelProvider {
        ModelProvider(name: name, kind: kind, baseURL: URL(string: url)!, credentialAccount: UUID(),
                      models: models.map { $0.map { ListedModel(id: $0) } })
    }

    private func endpoint(_ kind: SpeechProviderKind = .openAICompatible,
                          _ url: String = "https://speech.invalid/v1") throws -> SpeechProviderEndpoint {
        try SpeechProviderEndpoint.reviewNew(providerID: "fixture", kind: kind, rawBaseURL: url)
    }

    private func body(_ request: URLRequest) -> String { String(decoding: request.httpBody ?? Data(), as: UTF8.self) }

    private func audioData(_ request: URLRequest) -> String? {
        guard let data = request.httpBody,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let messages = json["messages"] as? [[String: Any]],
              let content = messages.first?["content"] as? [[String: Any]],
              let audio = content.first?["input_audio"] as? [String: Any] else { return nil }
        return audio["data"] as? String
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<10_000 where !condition() { await Task.yield() }
    }

    // MARK: Names and groups (Android SpeechOptionsTest, Transcriber.looksLikeSpeech)

    func testSpeechLookingNamesAsOnAndroid() {
        for id in ["whisper-1", "qwen3-asr-flash", "gpt-4o-transcribe", "paraformer-v2", "SenseVoiceSmall",
                   "openai/whisper-large-v3", "stt-v1", "speech-02-hd", "fun-asr-realtime", "ASR"] {
            XCTAssertTrue(SpeechModelNames.looksLikeSpeech(id), id)
        }
        // Only the start of a run counts: "first" is not stt, "gasr" is not asr.
        for id in ["qwen3-max", "gpt-4o", "first-model", "gasr-1", "", "語音"] {
            XCTAssertFalse(SpeechModelNames.looksLikeSpeech(id), id)
        }
    }

    func testGroupsOfferProvidersThatTranscribeWithTheirSpeechModels() {
        let openAI = provider("OpenAI", url: "https://api.openai.com/v1", models: ["gpt-4o", "whisper-1", "gpt-4o-mini"])
        let account = ModelProvider(name: "ChatGPT", kind: .chatGPTAccount, baseURL: ModelAccountKind.chatGPT.apiBase,
                                    credentialAccount: UUID(), models: [ListedModel(id: "whisper-1")])
        let noList = provider("中轉站", url: "https://relay.example/v1", models: [])
        let neverListed = provider("Never listed", url: "https://other.example/v1")
        let lan = provider("LAN", url: "http://192.168.1.20:8000/v1", models: ["whisper-1"])
        let document = ModelProvidersDocument(providers: [openAI, account, noList, neverListed, lan])
        let groups = document.speechGroups
        XCTAssertEqual(groups.map(\.provider.name), ["OpenAI", "中轉站", "Never listed"],
                       "an account sign-in has no speech interface; recordings go over HTTPS only")
        XCTAssertEqual(groups[0].models, ["whisper-1"], "only the models that look like speech models")
        XCTAssertEqual(groups[1].models, [], "a provider without a list still gets a group, to type a name")
        XCTAssertEqual(groups[2].models, [])
        XCTAssertNil(SpeechProviderKind(provider: account))
        XCTAssertEqual(SpeechProviderKind(provider: openAI), .openAICompatible)
    }

    func testAnthropicAndSignedInKeysAreNotOfferedWhileResponsesAndGeminiAre() {
        // Android anthropicIsNotOffered, with the other kinds Transcriber.supports names.
        let openAI = provider("OpenAI", url: "https://api.openai.com/v1", models: ["gpt-4o", "whisper-1"])
        let anthropic = provider("Claude", kind: .anthropic, url: "https://api.anthropic.com", models: ["claude-x"])
        let noList = provider("中轉站", url: "https://relay.example/v1", models: [])
        let responses = provider("OpenAI Responses", kind: .openAIResponses, url: "https://api.openai.com/v1",
                                 models: ["gpt-4o-transcribe", "gpt-5"])
        let gemini = provider("Gemini", kind: .gemini, url: "https://generativelanguage.googleapis.com",
                              models: ["gemini-2.5-flash", "chirp-asr"])
        var signedIn = provider("OpenRouter", url: "https://openrouter.ai/api/v1", models: ["openai/whisper-1"])
        signedIn.signIn = .openRouter
        let groups = ModelProvidersDocument(providers: [openAI, anthropic, noList, responses, gemini, signedIn]).speechGroups
        XCTAssertEqual(groups.map(\.provider.id), [openAI.id, noList.id, responses.id, gemini.id])
        XCTAssertEqual(groups[2].models, ["gpt-4o-transcribe"])
        XCTAssertEqual(groups[3].models, ["chirp-asr"])
        XCTAssertNil(SpeechProviderKind(provider: anthropic))
        XCTAssertNil(SpeechProviderKind(provider: signedIn), "a key from a sign-in has no speech group, as on Android")
        XCTAssertEqual(SpeechProviderKind(provider: responses), .openAIResponses)
        XCTAssertEqual(SpeechProviderKind(provider: gemini), .gemini)
        XCTAssertEqual(SpeechMethodDetector.methods(for: .openAIResponses).first, .audioTranscriptions,
                       "a Responses provider transcribes as an OpenAI-compatible one, never through /responses")
        XCTAssertEqual(SpeechMethodDetector.methods(for: .gemini), [.geminiInline])
    }

    func testSavedEndpointIsTheProvidersOwnAddress() throws {
        let saved = provider("OpenAI", url: "https://api.openai.com/v1")
        let endpoint = try SpeechProviderEndpoint.saved(saved)
        XCTAssertEqual(endpoint.baseURL, saved.baseURL)
        XCTAssertEqual(endpoint.providerID, saved.id.uuidString)
        XCTAssertEqual(endpoint.kind, .openAICompatible)
        XCTAssertThrowsError(try SpeechProviderEndpoint.saved(provider("LAN", url: "http://192.168.1.20/v1")))
        let account = ModelProvider(name: "Grok", kind: .xaiAccount, baseURL: ModelAccountKind.xai.apiBase, credentialAccount: UUID())
        XCTAssertThrowsError(try SpeechProviderEndpoint.saved(account))
    }

    // MARK: The trial (Android TranscriberTest.detect*)

    func testTrialTriesTheFormsInAndroidsOrderWithTheAudioOnlyFormLast() async throws {
        let transport = ScriptedTransport([.status(404, "not found"),
                                           .status(400, #"{"error":{"message":"The provided URL does not appear to be valid."}}"#),
                                           .status(400, #"{"error":{"message":"this task does not support this input"}}"#),
                                           .status(200, #"{"choices":[{"message":{"content":"嗯。"}}]}"#)])
        let method = try await SpeechMethodDetector(transport: transport).detect(endpoint: endpoint(), model: "m", apiKey: "k")
        XCTAssertEqual(method, .chatInputAudioOnly)
        let sent = transport.requests
        XCTAssertEqual(sent.count, 4)
        XCTAssertEqual(sent[0].url?.absoluteString, "https://speech.invalid/v1/audio/transcriptions")
        XCTAssertTrue(body(sent[0]).contains("name=\"model\""), "first the transcription interface (multipart)")
        XCTAssertEqual(sent[0].value(forHTTPHeaderField: "Authorization"), "Bearer k")
        XCTAssertTrue(body(sent[1]).contains("\"input_audio\"") && !body(sent[1]).contains("data:audio"),
                      "then chat with raw base64 audio")
        XCTAssertTrue(audioData(sent[2])?.hasPrefix("data:audio/wav;base64,") == true, "then chat with a data URI")
        XCTAssertTrue(body(sent[3]).contains("\"input_audio\"") && !body(sent[3]).contains("\"type\":\"text\""),
                      "last: audio only, no instruction")
        XCTAssertTrue(sent.dropFirst().allSatisfy { $0.url?.absoluteString == "https://speech.invalid/v1/chat/completions" })
    }

    func testTrialFallsBackToChatAudioAndTakesAnEmptyTranscript() async throws {
        let transport = ScriptedTransport([.status(404, "not found"), .status(200, #"{"choices":[{"message":{"content":""}}]}"#)])
        let method = try await SpeechMethodDetector(transport: transport).detect(endpoint: endpoint(), model: "m", apiKey: "k")
        XCTAssertEqual(method, .chatInputAudio, "silence transcribes to nothing, which still counts")
        XCTAssertEqual(transport.requests.count, 2)
    }

    func testTrialTriesTheDataURIWhenRawBase64IsRejected() async throws {
        let transport = ScriptedTransport([.status(404, "not found"),
                                           .status(400, #"{"error":{"message":"format is empty","code":"UNSUPPORTED_FORMAT"}}"#),
                                           .status(200, #"{"choices":[{"message":{"content":""}}]}"#)])
        let method = try await SpeechMethodDetector(transport: transport).detect(endpoint: endpoint(), model: "m", apiKey: "k")
        XCTAssertEqual(method, .chatInputAudioURI)
        XCTAssertEqual(transport.requests.count, 3)
        XCTAssertTrue(audioData(transport.requests[2])?.hasPrefix("data:audio/wav;base64,") == true)
    }

    func testTrialMovesOnFromAReplyInAnotherFormat() async throws {
        let transport = ScriptedTransport([.status(200, "not json"), .status(200, #"{"choices":[{"message":{"content":"x"}}]}"#)])
        let method = try await SpeechMethodDetector(transport: transport).detect(endpoint: endpoint(), model: "m", apiKey: nil)
        XCTAssertEqual(method, .chatInputAudio)
        XCTAssertNil(transport.requests[0].value(forHTTPHeaderField: "Authorization"), "a provider without a key sends none")
    }

    func testTrialStopsAtOnceOnAKeyQuotaServerOrNetworkProblem() async throws {
        let cases: [(Reply, SpeechProviderError)] = [(.status(401, "{}"), .unauthorized), (.status(403, "{}"), .unauthorized),
                                                     (.status(429, "{}"), .rateLimited), (.status(402, "{}"), .provider(status: 402)),
                                                     (.status(500, "{}"), .provider(status: 500)), (.failure, .transport)]
        for (reply, expected) in cases {
            let transport = ScriptedTransport([reply, .status(200, #"{"text":"x"}"#)])
            do {
                _ = try await SpeechMethodDetector(transport: transport).detect(endpoint: endpoint(), model: "m", apiKey: "k")
                XCTFail("\(expected) was not reported")
            } catch let error as SpeechProviderError {
                XCTAssertEqual(error, expected)
            }
            XCTAssertEqual(transport.requests.count, 1, "trying another form cannot fix \(expected)")
        }
    }

    func testTrialThatNoFormAnswersReportsTheLastProblem() async throws {
        let transport = ScriptedTransport(Array(repeating: .status(404, "not found"), count: 4))
        do {
            _ = try await SpeechMethodDetector(transport: transport).detect(endpoint: endpoint(), model: "m", apiKey: "k")
            XCTFail("no form answered")
        } catch let error as SpeechProviderError {
            XCTAssertEqual(error, .unsupported)
        }
        XCTAssertEqual(transport.requests.count, 4)
    }

    func testGeminiTriesOnlyGenerateContentWithItsKeyHeader() async throws {
        let transport = ScriptedTransport([.status(200, #"{"candidates":[{"content":{"parts":[{"text":"hello"}]}}]}"#)])
        let gemini = try endpoint(.gemini, "https://generativelanguage.googleapis.com")
        let method = try await SpeechMethodDetector(transport: transport).detect(endpoint: gemini, model: "gemini-x", apiKey: "k")
        XCTAssertEqual(method, .geminiInline)
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.url?.absoluteString,
                       "https://generativelanguage.googleapis.com/v1beta/models/gemini-x:generateContent")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "k")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertTrue(body(request).contains("inline_data"))
        let missing = ScriptedTransport([.status(404, "{}")])
        do {
            _ = try await SpeechMethodDetector(transport: missing).detect(endpoint: gemini, model: "gemini-x", apiKey: "k")
            XCTFail("a missing Gemini model passed")
        } catch let error as SpeechProviderError { XCTAssertEqual(error, .unsupported) }
        XCTAssertEqual(missing.requests.count, 1, "Gemini has one form")
    }

    func testTrialClipIsOneSecondOfSilence() async throws {
        let transport = ScriptedTransport([.status(200, #"{"text":""}"#)])
        _ = try await SpeechMethodDetector(transport: transport).detect(endpoint: endpoint(), model: "whisper-1", apiKey: "k")
        let sent = try XCTUnwrap(transport.requests.first?.httpBody)
        let riff = try XCTUnwrap(sent.range(of: Data("RIFF".utf8)))
        let samples = sent[sent.index(riff.lowerBound, offsetBy: 44)..<sent.index(riff.lowerBound, offsetBy: 44 + 32_000)]
        XCTAssertTrue(samples.allSatisfy { $0 == 0 }, "16 000 silent 16-bit samples")
    }

    // MARK: The 20 seconds (pickSpeechModel's withTimeout)

    func testTwentySecondsCoverAllFormsTogether() async throws {
        let clock = FakeClock()
        let transport = ScriptedTransport([.status(404, "not found"), .hang])
        let detector = SpeechMethodDetector(transport: transport, sleep: { try await clock.sleep($0) })
        let speech = try endpoint()
        let trial = Task { try await detector.detect(endpoint: speech, model: "m", apiKey: "k") }
        await waitUntil { transport.hanging == 1 && clock.sleeping == 1 }
        XCTAssertEqual(clock.requested, [.seconds(20)], "one deadline for the whole trial")
        clock.advance()
        do {
            _ = try await trial.value
            XCTFail("a silent provider passed")
        } catch let error as SpeechProviderError {
            XCTAssertEqual(error, .timedOut, "the answer comes at the deadline even though the connection never ends")
        }
        transport.releaseHung()
        for _ in 0..<1_000 { await Task.yield() }
        XCTAssertEqual(transport.requests.count, 2, "no form is tried after the deadline")
    }

    func testAnAnswerStopsTheDeadline() async throws {
        let clock = FakeClock()
        let transport = ScriptedTransport([.status(200, #"{"text":""}"#)])
        let method = try await SpeechMethodDetector(transport: transport, sleep: { try await clock.sleep($0) })
            .detect(endpoint: endpoint(), model: "m", apiKey: "k")
        XCTAssertEqual(method, .audioTranscriptions)
        await waitUntil { clock.sleeping == 0 }
        XCTAssertEqual(clock.sleeping, 0, "the timer is cancelled")
    }

    func testCancellingTheTrialEndsItAtOnce() async throws {
        let transport = ScriptedTransport([.hang])
        let detector = SpeechMethodDetector(transport: transport, sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        let speech = try endpoint()
        let trial = Task { try await detector.detect(endpoint: speech, model: "m", apiKey: "k") }
        await waitUntil { transport.hanging == 1 }
        trial.cancel()
        do {
            _ = try await trial.value
            XCTFail("a cancelled trial passed")
        } catch is CancellationError {}
        transport.releaseHung()
    }
}

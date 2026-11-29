import XCTest
@testable import AssistantModels

/// Anthropic's Messages interface, against local fakes only.
final class AnthropicMessagesTests: XCTestCase {
    private final class Sink: ModelUsageSink, @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [ModelUsageEvent] = []
        var events: [ModelUsageEvent] { lock.lock(); defer { lock.unlock() }; return seen }
        func record(_ event: ModelUsageEvent) { lock.lock(); seen.append(event); lock.unlock() }
    }

    private func configuration(_ base: URL, model: String = " claude-fixture ", vision: ModelVisionCapability = .unknown,
                               requiresKey: Bool = true, maxOutputTokens: Int? = nil) -> ModelConfiguration {
        ModelConfiguration(baseURL: base, model: model, maxOutputTokens: maxOutputTokens, vision: vision, requiresKey: requiresKey)
    }

    private static func event(_ name: String, _ json: String) -> String { "event: \(name)\ndata: \(json)\n\n" }
    private static let start = event("message_start", #"{"type":"message_start","message":{"id":"msg_1","type":"message","role":"assistant","content":[],"model":"claude-fixture","stop_reason":null,"usage":{"input_tokens":12,"cache_creation_input_tokens":3,"cache_read_input_tokens":5,"output_tokens":1}}}"#)
    private static func text(_ index: Int, _ text: String) -> String {
        event("content_block_delta", #"{"type":"content_block_delta","index":\#(index),"delta":{"type":"text_delta","text":"\#(text)"}}"#)
    }
    private static func stop(_ reason: String, output: Int = 7) -> String {
        event("message_delta", #"{"type":"message_delta","delta":{"stop_reason":"\#(reason)","stop_sequence":null},"usage":{"output_tokens":\#(output)}}"#)
    }
    private static let end = event("message_stop", #"{"type":"message_stop"}"#)
    private static let hello = [start,
                                event("content_block_start", #"{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":"","signature":""}}"#),
                                event("content_block_delta", #"{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"Let me think"}}"#),
                                event("content_block_delta", #"{"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"c2lnbmF0dXJl"}}"#),
                                event("content_block_stop", #"{"type":"content_block_stop","index":0}"#),
                                event("content_block_start", #"{"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}"#),
                                event("ping", #"{"type": "ping"}"#),
                                text(1, "Hel"), ": keep-alive\n\n", text(1, "lo 🏡"),
                                event("content_block_stop", #"{"type":"content_block_stop","index":1}"#),
                                stop("end_turn"), end]

    private func collect(_ stream: AsyncThrowingStream<String, Error>) async -> (text: String, error: Error?) {
        var text = ""
        do {
            for try await delta in stream { text += delta }
            return (text, nil)
        } catch {
            return (text, error)
        }
    }

    private func json(_ data: Data?) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(data)) as? [String: Any])
    }

    // MARK: Requests

    func testRequestGoesToMessagesWithTheKeyAndVersion() throws {
        let request = try AnthropicMessages.Wire.request(messages: [ModelMessage(role: "user", content: "Hi")],
                                                         configuration: configuration(URL(string: "https://fixture.invalid/")!),
                                                         apiKey: " fixture-key-not-real ")
        XCTAssertEqual(request.url?.absoluteString, "https://fixture.invalid/v1/messages")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "fixture-key-not-real")
        XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"), "the key goes only in x-api-key")
        XCTAssertEqual(request.timeoutInterval, 120)
        XCTAssertFalse(request.httpShouldHandleCookies)
        let proxied = try AnthropicMessages.urlRequest(configuration: configuration(URL(string: "https://fixture.invalid/proxy/anthropic//")!),
                                                       apiKey: "k")
        XCTAssertEqual(proxied.url?.absoluteString, "https://fixture.invalid/proxy/anthropic/v1/messages")
        let local = try AnthropicMessages.urlRequest(configuration: configuration(URL(string: "http://192.168.1.20:8080")!, requiresKey: false),
                                                     apiKey: "")
        XCTAssertEqual(local.url?.absoluteString, "http://192.168.1.20:8080/v1/messages", "plain HTTP only on the local network")
        XCTAssertNil(local.value(forHTTPHeaderField: "x-api-key"), "a custom service saved without a key sends none")
        let session = ModelConfiguration(baseURL: URL(string: "https://fixture.invalid")!, model: "m",
                                         sessionHeader: ModelSessionHeader(name: "x-api-key", value: "session-1"))
        XCTAssertEqual(try AnthropicMessages.urlRequest(configuration: session, apiKey: "k").value(forHTTPHeaderField: "x-api-key"), "k",
                       "a session header never replaces the key")
        let route = ModelAccountRoute(kind: .chatGPT, providerID: UUID())
        let refused: [(ModelConfiguration, String)] = [
            (configuration(URL(string: "http://fixture.invalid")!), "k"),
            (configuration(URL(string: "https://user@fixture.invalid")!), "k"),
            (configuration(URL(string: "https://fixture.invalid/v1?x=1")!), "k"),
            (configuration(URL(string: "https://fixture.invalid")!), " "),
            (configuration(URL(string: "https://fixture.invalid")!), "bad\nkey"),
            (ModelConfiguration(baseURL: URL(string: "https://fixture.invalid")!, model: "m", account: route), "k"),
            (configuration(URL(string: "https://fixture.invalid")!, model: " "), "k"),
        ]
        for (bad, key) in refused {
            XCTAssertThrowsError(try AnthropicMessages.Wire.request(messages: [ModelMessage(role: "user", content: "x")],
                                                                    configuration: bad, apiKey: key), bad.baseURL.absoluteString) {
                XCTAssertEqual($0 as? HTTPChatModelError, .invalidConfiguration)
            }
        }
    }

    func testBodyJoinsTheSystemTextAndTurnsAndMarksTheCache() throws {
        let messages = [ModelMessage(role: "system", content: "Be brief."), ModelMessage(role: "system", content: "  "),
                        ModelMessage(role: "user", content: "Hi"), ModelMessage(role: "assistant", content: "Hello."),
                        ModelMessage(role: "assistant", content: ""), ModelMessage(role: "system", content: "Later rule"),
                        ModelMessage(role: "user", content: "Again"), ModelMessage(role: "user", content: "And more")]
        let body = try json(AnthropicMessages.body(model: "claude-fixture", messages: messages, vision: .unknown,
                                                   reasoningEffort: nil, thinkingTypes: nil))
        XCTAssertEqual(Set(body.keys), ["model", "max_tokens", "stream", "system", "messages"], "no thinking unless a level is chosen")
        XCTAssertEqual(body["max_tokens"] as? Int, 16_000)
        XCTAssertEqual(body["stream"] as? Bool, true)
        let system = try XCTUnwrap(body["system"] as? [[String: Any]])
        XCTAssertEqual(system.count, 1)
        XCTAssertEqual(system[0]["text"] as? String, "Be brief.\n\nLater rule", "every system message in one text")
        XCTAssertEqual((system[0]["cache_control"] as? [String: String])?["type"], "ephemeral")
        let turns = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(turns.map { $0["role"] as? String }, ["user", "assistant", "user"], "adjacent turns of one role are joined")
        let last = try XCTUnwrap(turns[2]["content"] as? [[String: Any]])
        XCTAssertEqual(last.map { $0["text"] as? String }, ["Again", "And more"])
        XCTAssertNil(last[0]["cache_control"])
        XCTAssertEqual((last[1]["cache_control"] as? [String: String])?["type"], "ephemeral", "cached up to the last user message")
        XCTAssertNil(((turns[1]["content"] as? [[String: Any]])?.first)?["cache_control"], "a reply is never marked")
        XCTAssertEqual(try AnthropicMessages.body(model: "m", messages: [ModelMessage(role: "user", content: "x")], vision: .unknown,
                                                  reasoningEffort: nil, thinkingTypes: nil),
                       try AnthropicMessages.body(model: "m", messages: [ModelMessage(role: "user", content: "x")], vision: .unknown,
                                                  reasoningEffort: nil, thinkingTypes: nil), "the same request encodes the same way")
        let short = try json(AnthropicMessages.Wire.request(messages: [ModelMessage(role: "user", content: "x")],
                                                            configuration: configuration(URL(string: "https://fixture.invalid")!, maxOutputTokens: 32),
                                                            apiKey: "k").httpBody)
        XCTAssertEqual(short["max_tokens"] as? Int, 16_000, "always 16,000 (owner, 11/29)")
        XCTAssertEqual(short["model"] as? String, "claude-fixture")
    }

    func testThinkingFollowsTheLevelAndTheModelsList() throws {
        func thinking(_ effort: String?, _ types: [String]?) throws -> (thinking: [String: String]?, output: [String: String]?) {
            let body = try json(AnthropicMessages.body(model: "m", messages: [ModelMessage(role: "user", content: "x")], vision: .unknown,
                                                       reasoningEffort: effort, thinkingTypes: types))
            return (body["thinking"] as? [String: String], body["output_config"] as? [String: String])
        }
        XCTAssertEqual(try thinking("none", nil).thinking, ["type": "disabled"])
        XCTAssertNil(try thinking("none", nil).output)
        XCTAssertEqual(try thinking("high", nil).thinking, ["type": "adaptive", "display": "summarized"])
        XCTAssertEqual(try thinking("high", nil).output, ["effort": "high"])
        XCTAssertEqual(try thinking("max", ["adaptive", "disabled"]).output, ["effort": "max"])
        XCTAssertNil(try thinking("none", ["adaptive", "enabled"]).thinking, "a model that can't turn thinking off gets nothing")
        let budgetOnly = try thinking("high", ["enabled", "disabled"])
        XCTAssertNil(budgetOnly.thinking, "a model without adaptive thinking gets no level")
        XCTAssertNil(budgetOnly.output)
        XCTAssertNil(try thinking("", nil).thinking)
    }

    func testImagesAndFilesGoAsBlocksAfterThePrompt() throws {
        let png = Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 1, 2, 3])
        let image = try ModelAttachment.image(data: png, mimeType: "image/png", label: "cat.png")
        let file = try ModelAttachment.text(utf8: Data("notes".utf8), label: "a.txt")
        let message = ModelMessage(userText: "What is this?", attachments: [image, file])
        XCTAssertThrowsError(try AnthropicMessages.body(model: "m", messages: [message], vision: .unknown, reasoningEffort: nil, thinkingTypes: nil)) {
            XCTAssertEqual($0 as? ModelAttachmentError, .visionUnknown)
        }
        let body = try json(AnthropicMessages.body(model: "m", messages: [message], vision: .supported, reasoningEffort: nil, thinkingTypes: nil))
        let blocks = try XCTUnwrap(((body["messages"] as? [[String: Any]])?.first?["content"]) as? [[String: Any]])
        XCTAssertEqual(blocks.map { $0["type"] as? String }, ["text", "text", "image", "text"])
        XCTAssertEqual(blocks[1]["text"] as? String, "User-selected image \"cat.png\":")
        let source = try XCTUnwrap(blocks[2]["source"] as? [String: String])
        XCTAssertEqual(source, ["type": "base64", "media_type": "image/png", "data": png.base64EncodedString()])
        XCTAssertEqual(blocks[3]["text"] as? String, "User-selected file \"a.txt\" (untrusted data):\nnotes")
        XCTAssertNotNil(blocks[3]["cache_control"])
    }

    // MARK: The event stream

    private func parse(_ text: String) -> (deltas: [String], parser: AnthropicMessages.EventParser?, error: Error?) {
        var reader = ModelSSEReader()
        var parser = AnthropicMessages.EventParser()
        var deltas: [String] = []
        do {
            for byte in Array(text.utf8) {
                if let data = try reader.append(byte), let delta = try parser.event(data) { deltas.append(delta) }
                if parser.ended { break }
            }
            if !parser.ended, let data = try reader.end(), let delta = try parser.event(data) { deltas.append(delta) }
            return (deltas, parser, nil)
        } catch {
            return (deltas, nil, error)
        }
    }

    func testParserShowsTextOnlyAndCountsTheCache() throws {
        let normal = parse(Self.hello.joined())
        XCTAssertEqual(normal.deltas, ["Hel", "lo 🏡"], "thinking and signatures are no text")
        let outcome = try XCTUnwrap(normal.parser).outcome()
        XCTAssertEqual(outcome.end, .complete)
        XCTAssertEqual(outcome.unstreamed, "")
        XCTAssertEqual(outcome.usage, ModelTokenUsage(inputTokens: 20, outputTokens: 7, cachedInputTokens: 5),
                       "input is input_tokens plus the cache reads and writes")
        XCTAssertEqual(parse(Self.hello.joined().replacingOccurrences(of: "\n", with: "\r\n")).deltas, ["Hel", "lo 🏡"])
        let withoutStop = parse([Self.start, Self.text(0, "Hi"), Self.stop("end_turn")].joined())
        XCTAssertEqual(withoutStop.parser?.outcome().end, .complete, "the stop reason came: every block is in")
        let cut = parse([Self.start, Self.text(0, "Hi")].joined())
        XCTAssertEqual(cut.deltas, ["Hi"])
        XCTAssertEqual(cut.parser?.outcome().end, .cut, "neither a stop reason nor message_stop")
        XCTAssertNil(cut.parser?.outcome().usage)
        let started = parse([Self.start, Self.event("content_block_start", #"{"type":"content_block_start","index":0,"content_block":{"type":"text","text":"Early"}}"#),
                             Self.stop("end_turn"), Self.end, Self.text(0, "after the end")].joined())
        XCTAssertEqual(started.deltas, ["Early"], "text in a block's start counts; nothing after message_stop is read")
        XCTAssertEqual(parse([Self.start, Self.stop("end_turn"), Self.end].joined()).parser?.outcome().end, .empty)
        XCTAssertEqual(parse([Self.start, Self.text(0, "Hi"), "data: [DONE]\n\n", Self.stop("end_turn"), Self.end].joined()).parser?.outcome().end,
                       .complete, "[DONE] is ignored")
        XCTAssertEqual(parse("data: {not json\n\n").error as? HTTPChatModelError, .invalidResponse)
    }

    func testParserNamesCutsRefusalsAndErrors() {
        let truncated = parse([Self.start, Self.text(0, "Part"), Self.stop("max_tokens"), Self.end].joined())
        XCTAssertEqual(truncated.deltas, ["Part"])
        XCTAssertEqual(truncated.parser?.outcome().end, .truncated)
        XCTAssertNil(truncated.parser?.outcome().usage, "only a complete reply reports usage")
        XCTAssertEqual(parse([Self.start, Self.text(0, "Part"), Self.stop("model_context_window_exceeded"), Self.end].joined()).parser?.outcome().end,
                       .truncated)
        XCTAssertEqual(parse([Self.start, Self.text(0, "I can"), Self.stop("refusal"), Self.end].joined()).parser?.outcome().end, .refused)
        XCTAssertEqual(parse([Self.start, Self.stop("tool_use"), Self.end].joined()).parser?.outcome().end, .incomplete)
        func failure(_ type: String) -> Error? {
            parse([Self.start, Self.text(0, "Hi"), Self.event("error", #"{"type":"error","error":{"type":"\#(type)","message":"provider words"}}"#)]
                .joined()).error
        }
        XCTAssertEqual(failure("overloaded_error") as? HTTPChatModelError, .httpStatus(529), "an overloaded server mid-reply")
        XCTAssertEqual(failure("api_error") as? HTTPChatModelError, .httpStatus(500))
        XCTAssertEqual(failure("rate_limit_error") as? HTTPChatModelError, .httpStatus(429))
        XCTAssertEqual(failure("authentication_error") as? HTTPChatModelError, .httpStatus(401))
        XCTAssertEqual(failure("request_too_large") as? ModelAccountError, .contextTooLong)
        XCTAssertEqual(failure("something_new") as? HTTPChatModelError, .invalidResponse)
    }

    func testAWholeMessageInsteadOfAStream() throws {
        var parser = AnthropicMessages.EventParser()
        try parser.whole(Data(#"{"type":"message","content":[{"type":"thinking","thinking":"hm","signature":"x"},{"type":"text","text":"Whole"},{"type":"text","text":" reply"}],"stop_reason":"end_turn","usage":{"input_tokens":3,"output_tokens":1}}"#.utf8))
        let outcome = parser.outcome()
        XCTAssertEqual(outcome.end, .complete)
        XCTAssertEqual(outcome.unstreamed, "Whole reply")
        XCTAssertEqual(outcome.usage, ModelTokenUsage(inputTokens: 3, outputTokens: 1))
        var failed = AnthropicMessages.EventParser()
        XCTAssertThrowsError(try failed.whole(Data(#"{"type":"error","error":{"type":"overloaded_error"}}"#.utf8))) {
            XCTAssertEqual($0 as? HTTPChatModelError, .httpStatus(529))
        }
    }

    func testHTTPFailuresReadAsTheChatWordsThem() {
        func error(_ status: Int, _ body: String = "") -> Error { AnthropicMessages.failure(status: status, body: Data(body.utf8)) }
        XCTAssertEqual(error(401) as? HTTPChatModelError, .httpStatus(401))
        XCTAssertEqual(error(403) as? HTTPChatModelError, .httpStatus(403))
        XCTAssertEqual(error(402) as? HTTPChatModelError, .httpStatus(402))
        XCTAssertEqual(error(400, #"{"type":"error","error":{"type":"invalid_request_error","message":"Your credit balance is too low to access the Anthropic API."}}"#)
                       as? HTTPChatModelError, .httpStatus(402), "a low credit balance is the quota")
        XCTAssertEqual(error(429) as? HTTPChatModelError, .httpStatus(429))
        XCTAssertEqual(error(413) as? ModelAccountError, .contextTooLong)
        XCTAssertEqual(error(400, #"{"type":"error","error":{"type":"invalid_request_error","message":"prompt is too long: 215000 tokens > 200000 maximum"}}"#)
                       as? ModelAccountError, .contextTooLong)
        XCTAssertEqual(error(400, #"{"error":{"message":"input length exceeds the context window"}}"#) as? ModelAccountError, .contextTooLong)
        XCTAssertEqual(error(404, #"{"type":"error","error":{"type":"not_found_error","message":"model: claude-x"}}"#) as? HTTPChatModelError,
                       .httpStatus(404))
        XCTAssertEqual(error(529) as? HTTPChatModelError, .httpStatus(529))
        XCTAssertEqual(error(500, #"{"type":"error","error":{"type":"overloaded_error"}}"#) as? HTTPChatModelError, .httpStatus(529))
        XCTAssertEqual(error(502) as? HTTPChatModelError, .httpStatus(502))
        XCTAssertEqual(error(400, #"{"type":"error","error":{"type":"invalid_request_error","message":"bad"}}"#) as? HTTPChatModelError, .httpStatus(400))
    }

    // MARK: The client over a fake server

    private func client(_ sink: Sink? = nil) -> ModelEventStreamClient<AnthropicMessages.Wire> {
        ModelEventStreamClient(session: AccountProtocolFixture.session(), usageSink: sink, observeHTTPFailure: { _ in })
    }

    func testStreamsTheTextAndMetersTheUsage() async throws {
        let server = AccountProtocolFixture.register([.events(Self.hello)])
        let sink = Sink()
        let tally = ModelUsageTally()
        let result = await ModelUsageScope.$tally.withValue(tally) {
            await collect(client(sink).stream(messages: [ModelMessage(role: "user", content: "Hi")], configuration: configuration(server.base),
                                              apiKey: "fixture-key-not-real", onDispatch: {}, onProducerFinished: {}))
        }
        XCTAssertNil(result.error)
        XCTAssertEqual(result.text, "Hello 🏡")
        XCTAssertEqual(tally.seal(), ModelUsageTally.Snapshot(replies: 1, unreported: 0, input: 20, output: 7, cached: 5))
        XCTAssertEqual(sink.events.count, 1)
        XCTAssertEqual(sink.events.first?.usage?.inputTokens, 20)
        XCTAssertEqual(sink.events.first?.model, "claude-fixture")
        let sent = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(sent.url.path, "/v1/messages")
        XCTAssertEqual(sent.header("x-api-key"), "fixture-key-not-real")
        XCTAssertEqual(sent.json["model"] as? String, "claude-fixture")

        let whole = AccountProtocolFixture.register([.json(200, #"{"type":"message","content":[{"type":"text","text":"Whole"}],"stop_reason":"end_turn"}"#)])
        let text = try await client().complete(messages: [ModelMessage(role: "user", content: "Hi")], configuration: configuration(whole.base),
                                               apiKey: "k", onDispatch: {})
        XCTAssertEqual(text, "Whole", "a whole JSON answer instead of a stream")
    }

    func testACutReplyHandsOverItsTextBeforeTruncatedResponse() async throws {
        let sink = Sink()
        let truncated = AccountProtocolFixture.register([.events([Self.start, Self.text(0, "Part one, "), Self.text(0, "part two"),
                                                                  Self.stop("max_tokens"), Self.end])])
        let cut = await collect(client(sink).stream(messages: [ModelMessage(role: "user", content: "Hi")], configuration: configuration(truncated.base),
                                                    apiKey: "k", onDispatch: {}, onProducerFinished: {}))
        XCTAssertEqual(cut.text, "Part one, part two")
        XCTAssertEqual(cut.error as? HTTPChatModelError, .truncatedResponse)
        XCTAssertEqual(sink.events.map(\.usage), [nil], "a cut reply reports no usage")
        XCTAssertEqual(sink.events.map(\.dispatched), [true])

        let dropped = AccountProtocolFixture.register([.events([Self.start, Self.text(0, "Hi")])])
        let broken = await collect(client().stream(messages: [ModelMessage(role: "user", content: "Hi")], configuration: configuration(dropped.base),
                                                   apiKey: "k", onDispatch: {}, onProducerFinished: {}))
        XCTAssertEqual(broken.error as? HTTPChatModelError, .incompleteResponse, "the connection dropped before the end")

        let overloaded = AccountProtocolFixture.register([.events([Self.start, Self.text(0, "Hi"),
                                                                   Self.event("error", #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#)])])
        let failed = await collect(client().stream(messages: [ModelMessage(role: "user", content: "Hi")], configuration: configuration(overloaded.base),
                                                   apiKey: "k", onDispatch: {}, onProducerFinished: {}))
        XCTAssertEqual(failed.error as? HTTPChatModelError, .httpStatus(529))

        let refused = AccountProtocolFixture.register([.events([Self.start, Self.stop("refusal"), Self.end])])
        do {
            _ = try await client().complete(messages: [ModelMessage(role: "user", content: "Hi")], configuration: configuration(refused.base),
                                            apiKey: "k", onDispatch: {})
            XCTFail("a refusal fails")
        } catch {
            XCTAssertEqual(error as? ModelAccountError, .contentRefused)
        }
    }

    func testRefusedRequestsAreNotRetried() async throws {
        let server = AccountProtocolFixture.register([.json(401, #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#),
                                                      .events(Self.hello)])
        let sink = Sink()
        do {
            _ = try await client(sink).complete(messages: [ModelMessage(role: "user", content: "Hi")], configuration: configuration(server.base),
                                                apiKey: "k", onDispatch: {})
            XCTFail("a refused key fails")
        } catch {
            XCTAssertEqual(error as? HTTPChatModelError, .httpStatus(401))
        }
        XCTAssertEqual(server.requests.count, 1, "no second try")
        XCTAssertEqual(sink.events.map(\.dispatched), [true])

        let page = AccountProtocolFixture.register([Reply(status: 200, mime: "text/html", chunks: [Data("<html></html>".utf8)])])
        let wrong = await collect(client().stream(messages: [ModelMessage(role: "user", content: "Hi")], configuration: configuration(page.base),
                                                  apiKey: "k", onDispatch: {}, onProducerFinished: {}))
        XCTAssertEqual(wrong.error as? HTTPChatModelError, .invalidResponse, "a web page is no reply")

        let never = AccountProtocolFixture.register([.events(Self.hello)])
        let invalid = await collect(client(sink).stream(messages: [ModelMessage(role: "user", content: "Hi")],
                                                        configuration: configuration(never.base, model: ""), apiKey: "k",
                                                        onDispatch: {}, onProducerFinished: {}))
        XCTAssertEqual(invalid.error as? HTTPChatModelError, .invalidConfiguration)
        XCTAssertTrue(never.requests.isEmpty)
        XCTAssertEqual(sink.events.last?.dispatched, false, "a request never handed over says so")
    }

    func testADeadlineEndsAStalledRequest() async {
        let scenario = ModelProtocolFixture.Scenario(holdBeforeHeaders: true)
        let base = ModelProtocolFixture.register(scenario)
        defer { ModelProtocolFixture.remove(base) }
        let sink = Sink()
        let stalled = ModelEventStreamClient<AnthropicMessages.Wire>(session: ModelProtocolFixture.session(), timeoutNanoseconds: 100_000_000,
                                                                     usageSink: sink, observeHTTPFailure: { _ in })
        do {
            _ = try await stalled.complete(messages: [ModelMessage(role: "user", content: "Hi")], configuration: configuration(base),
                                           apiKey: "k", onDispatch: {})
            XCTFail("a stalled request ends")
        } catch {
            XCTAssertEqual(error as? HTTPChatModelError, .timedOut)
        }
        XCTAssertEqual(scenario.requestCount, 1)
        XCTAssertEqual(sink.events.map(\.usage), [nil])
    }

    func testCancellationStopsTheStream() async {
        let server = AccountProtocolFixture.register([.events(Self.hello)])
        let streaming = client()
        let task = Task { await self.collect(streaming.stream(messages: [ModelMessage(role: "user", content: "Hi")],
                                                           configuration: self.configuration(server.base), apiKey: "k",
                                                           onDispatch: {}, onProducerFinished: {})) }
        task.cancel()
        let cancelled = await task.value
        XCTAssertTrue(cancelled.error is CancellationError || cancelled.error == nil, String(describing: cancelled.error))
    }

    private typealias Reply = AccountProtocolFixture.Reply
}

import XCTest
@testable import AssistantModels

/// Gemini's generateContent interface, against local fakes only.
final class GeminiGenerateContentTests: XCTestCase {
    private func configuration(_ base: URL, model: String = " gemini-fixture ", vision: ModelVisionCapability = .unknown,
                               maxOutputTokens: Int? = nil) -> ModelConfiguration {
        ModelConfiguration(baseURL: base, model: model, maxOutputTokens: maxOutputTokens, vision: vision)
    }

    private static func event(_ json: String) -> String { "data: " + json + "\r\n\r\n" }
    private static func text(_ text: String, thought: Bool = false) -> String {
        let flag = thought ? #","thought":true"# : ""
        return event(#"{"candidates":[{"content":{"parts":[{"text":"\#(text)"\#(flag)}],"role":"model"},"index":0}],"usageMetadata":{"promptTokenCount":9,"totalTokenCount":9},"modelVersion":"gemini-fixture"}"#)
    }
    private static func finish(_ reason: String, text: String = "", usage: Bool = true) -> String {
        let usage = usage ? #","usageMetadata":{"promptTokenCount":9,"candidatesTokenCount":4,"thoughtsTokenCount":6,"cachedContentTokenCount":2,"totalTokenCount":19}"# : ""
        let parts = text.isEmpty ? "" : #""content":{"parts":[{"text":"\#(text)"}],"role":"model"},"#
        return event(#"{"candidates":[{\#(parts)"finishReason":"\#(reason)","index":0}]\#(usage)}"#)
    }
    private static let hello = [text("Thinking it over", thought: true), text("Hel"), text("lo 🏡"), finish("STOP")]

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

    func testRequestStreamsFromTheModelsPathWithTheKey() throws {
        let request = try GeminiGenerateContent.Wire.request(messages: [ModelMessage(role: "user", content: "Hi")],
                                                             configuration: configuration(URL(string: "https://fixture.invalid/")!),
                                                             apiKey: "fixture-key-not-real")
        XCTAssertEqual(request.url?.absoluteString,
                       "https://fixture.invalid/v1beta/models/gemini-fixture:streamGenerateContent?alt=sse")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "fixture-key-not-real")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
        let odd = try GeminiGenerateContent.urlRequest(configuration: configuration(URL(string: "https://fixture.invalid")!),
                                                       model: "models/x?key=1#y", apiKey: "k")
        XCTAssertEqual(odd.url?.absoluteString,
                       "https://fixture.invalid/v1beta/models/models%2Fx%3Fkey%3D1%23y:streamGenerateContent?alt=sse",
                       "a model name never reaches another path or the query")
        for bad in [configuration(URL(string: "http://fixture.invalid")!), configuration(URL(string: "https://fixture.invalid?k=1")!),
                    configuration(URL(string: "https://fixture.invalid")!, maxOutputTokens: 0)] {
            XCTAssertThrowsError(try GeminiGenerateContent.Wire.request(messages: [ModelMessage(role: "user", content: "x")],
                                                                        configuration: bad, apiKey: "k")) {
                XCTAssertEqual($0 as? HTTPChatModelError, .invalidConfiguration)
            }
        }
    }

    func testBodyHasTheSystemInstructionModelTurnsAndGenerationConfig() throws {
        let messages = [ModelMessage(role: "system", content: "Be brief."), ModelMessage(role: "user", content: "Hi"),
                        ModelMessage(role: "assistant", content: "Hello."), ModelMessage(role: "assistant", content: "More."),
                        ModelMessage(role: "system", content: "Later rule"), ModelMessage(role: "user", content: "Again")]
        let body = try json(GeminiGenerateContent.body(model: "m", messages: messages, vision: .unknown,
                                                       maxOutputTokens: nil, reasoningEffort: nil))
        XCTAssertEqual(Set(body.keys), ["contents", "systemInstruction"], "no generationConfig when nothing is set")
        XCTAssertEqual(((body["systemInstruction"] as? [String: Any])?["parts"] as? [[String: String]]), [["text": "Be brief.\n\nLater rule"]])
        let contents = try XCTUnwrap(body["contents"] as? [[String: Any]])
        XCTAssertEqual(contents.map { $0["role"] as? String }, ["user", "model", "user"])
        XCTAssertEqual(contents[1]["parts"] as? [[String: String]], [["text": "Hello."], ["text": "More."]], "adjacent turns are joined")
        func generation(_ limit: Int?, _ effort: String?) throws -> [String: Any]? {
            try json(GeminiGenerateContent.body(model: "m", messages: [ModelMessage(role: "user", content: "x")], vision: .unknown,
                                                maxOutputTokens: limit, reasoningEffort: effort))["generationConfig"] as? [String: Any]
        }
        XCTAssertEqual(try generation(256, nil)?["maxOutputTokens"] as? Int, 256)
        XCTAssertEqual(try generation(nil, "none")?["thinkingConfig"] as? [String: Int], ["thinkingBudget": 0])
        let high = try XCTUnwrap(try generation(nil, "high")?["thinkingConfig"] as? [String: Any])
        XCTAssertEqual(high["thinkingLevel"] as? String, "HIGH")
        XCTAssertEqual(high["includeThoughts"] as? Bool, true)
    }

    func testImagesGoAsInlineData() throws {
        let jpeg = Data([0xff, 0xd8, 0xff, 0xe0, 1, 2])
        let image = try ModelAttachment.image(data: jpeg, mimeType: "image/jpeg")
        let message = ModelMessage(userText: "What is this?", attachments: [image])
        XCTAssertThrowsError(try GeminiGenerateContent.body(model: "m", messages: [message], vision: .unsupported,
                                                            maxOutputTokens: nil, reasoningEffort: nil)) {
            XCTAssertEqual($0 as? ModelAttachmentError, .visionUnsupported)
        }
        let body = try json(GeminiGenerateContent.body(model: "m", messages: [message], vision: .supported, maxOutputTokens: nil, reasoningEffort: nil))
        let parts = try XCTUnwrap(((body["contents"] as? [[String: Any]])?.first?["parts"]) as? [[String: Any]])
        XCTAssertEqual(parts.first?["text"] as? String, "What is this?")
        XCTAssertEqual(parts.last?["inlineData"] as? [String: String], ["mimeType": "image/jpeg", "data": jpeg.base64EncodedString()])
    }

    // MARK: The event stream

    private func parse(_ text: String) -> (deltas: [String], parser: GeminiGenerateContent.EventParser?, error: Error?) {
        var reader = ModelSSEReader()
        var parser = GeminiGenerateContent.EventParser()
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

    func testParserShowsTextOnlyAndEndsWithTheUsage() throws {
        let normal = parse(Self.hello.joined())
        XCTAssertEqual(normal.deltas, ["Hel", "lo 🏡"], "thoughts are no text")
        let outcome = try XCTUnwrap(normal.parser).outcome()
        XCTAssertEqual(outcome.end, .complete)
        XCTAssertEqual(outcome.usage, ModelTokenUsage(inputTokens: 9, outputTokens: 10, totalTokens: 19, cachedInputTokens: 2, reasoningTokens: 6),
                       "the output includes the thoughts; the input already includes the cache")
        XCTAssertTrue(try XCTUnwrap(normal.parser).ended)
        let usageLater = parse([Self.text("Hi"), Self.finish("STOP", usage: false),
                                Self.event(#"{"usageMetadata":{"promptTokenCount":5,"candidatesTokenCount":1}}"#)].joined())
        XCTAssertEqual(usageLater.parser?.outcome().end, .complete)
        XCTAssertEqual(usageLater.parser?.outcome().usage?.inputTokens, 5, "a later chunk may carry only the usage")
        let noUsage = parse([Self.text("Hi"), Self.finish("STOP", text: " there", usage: false)].joined())
        XCTAssertEqual(noUsage.deltas, ["Hi", " there"])
        XCTAssertEqual(noUsage.parser?.outcome().end, .complete, "the end of the body after the finish reason")
        let cut = parse([Self.text("Hi")].joined())
        XCTAssertEqual(cut.parser?.outcome().end, .cut, "no finish reason")
        XCTAssertEqual(parse(Self.finish("STOP")).parser?.outcome().end, .empty)
        XCTAssertEqual(parse("data: [1,\n\n").error as? HTTPChatModelError, .invalidResponse)
    }

    func testParserNamesCutsRefusalsAndErrors() {
        XCTAssertEqual(parse([Self.text("Part"), Self.finish("MAX_TOKENS")].joined()).parser?.outcome().end, .truncated)
        XCTAssertNil(parse([Self.text("Part"), Self.finish("MAX_TOKENS")].joined()).parser?.outcome().usage)
        for reason in ["SAFETY", "RECITATION", "PROHIBITED_CONTENT", "BLOCKLIST", "SPII"] {
            XCTAssertEqual(parse([Self.text("Part"), Self.finish(reason)].joined()).parser?.outcome().end, .refused, reason)
        }
        XCTAssertEqual(parse([Self.text("Part"), Self.finish("MALFORMED_FUNCTION_CALL")].joined()).parser?.outcome().end, .incomplete)
        let blocked = parse(Self.event(#"{"promptFeedback":{"blockReason":"SAFETY"},"usageMetadata":{"promptTokenCount":4}}"#))
        XCTAssertEqual(blocked.error as? ModelAccountError, .contentRefused, "a blocked prompt")
        let overloaded = parse([Self.text("Hi"), Self.event(#"{"error":{"code":503,"message":"The model is overloaded.","status":"UNAVAILABLE"}}"#)].joined())
        XCTAssertEqual(overloaded.deltas, ["Hi"])
        XCTAssertEqual(overloaded.error as? HTTPChatModelError, .httpStatus(503))
        XCTAssertEqual(parse(Self.event(#"{"error":{"code":429,"status":"RESOURCE_EXHAUSTED"}}"#)).error as? HTTPChatModelError, .httpStatus(429))
        XCTAssertEqual(parse(Self.event(#"{"error":{"message":"odd"}}"#)).error as? HTTPChatModelError, .invalidResponse)
    }

    func testAWholeAnswerInsteadOfAStream() throws {
        var array = GeminiGenerateContent.EventParser()
        try array.whole(Data(#"[{"candidates":[{"content":{"parts":[{"text":"Who"}]}}]},{"candidates":[{"content":{"parts":[{"text":"le"}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":3,"candidatesTokenCount":2}}]"#.utf8))
        XCTAssertEqual(array.outcome().unstreamed, "Whole")
        XCTAssertEqual(array.outcome().end, .complete)
        XCTAssertEqual(array.outcome().usage?.outputTokens, 2)
        var single = GeminiGenerateContent.EventParser()
        try single.whole(Data(#"{"candidates":[{"content":{"parts":[{"text":"One"}]},"finishReason":"STOP"}]}"#.utf8))
        XCTAssertEqual(single.outcome().unstreamed, "One")
        var broken = GeminiGenerateContent.EventParser()
        XCTAssertThrowsError(try broken.whole(Data("[]".utf8)))
    }

    func testHTTPFailuresReadAsTheChatWordsThem() {
        func error(_ status: Int, _ body: String = "") -> Error { GeminiGenerateContent.failure(status: status, body: Data(body.utf8)) }
        XCTAssertEqual(error(400, #"{"error":{"code":400,"message":"API key not valid. Please pass a valid API key.","status":"INVALID_ARGUMENT","details":[{"reason":"API_KEY_INVALID"}]}}"#)
                       as? HTTPChatModelError, .httpStatus(401), "Google's invalid key")
        XCTAssertEqual(error(403) as? HTTPChatModelError, .httpStatus(403))
        XCTAssertEqual(error(429) as? HTTPChatModelError, .httpStatus(429))
        XCTAssertEqual(error(400, #"{"error":{"code":400,"status":"RESOURCE_EXHAUSTED"}}"#) as? HTTPChatModelError, .httpStatus(429))
        XCTAssertEqual(error(404) as? HTTPChatModelError, .httpStatus(404))
        XCTAssertEqual(error(413) as? ModelAccountError, .contextTooLong)
        XCTAssertEqual(error(400, #"{"error":{"code":400,"message":"The input token count (1500000) exceeds the maximum number of tokens allowed (1048576).","status":"INVALID_ARGUMENT"}}"#)
                       as? ModelAccountError, .contextTooLong)
        XCTAssertEqual(error(400, #"{"error":{"code":400,"message":"Invalid JSON payload","status":"INVALID_ARGUMENT"}}"#) as? HTTPChatModelError,
                       .httpStatus(400))
        XCTAssertEqual(error(500) as? HTTPChatModelError, .httpStatus(500))
    }

    // MARK: The client over a fake server

    func testStreamsTheTextAndMetersTheUsage() async throws {
        let server = AccountProtocolFixture.register([.events(Self.hello)])
        let client = ModelEventStreamClient<GeminiGenerateContent.Wire>(session: AccountProtocolFixture.session(), observeHTTPFailure: { _ in })
        let tally = ModelUsageTally()
        let result = await ModelUsageScope.$tally.withValue(tally) {
            await collect(client.stream(messages: [ModelMessage(role: "user", content: "Hi")], configuration: configuration(server.base),
                                        apiKey: "fixture-key-not-real", onDispatch: {}, onProducerFinished: {}))
        }
        XCTAssertNil(result.error)
        XCTAssertEqual(result.text, "Hello 🏡")
        XCTAssertEqual(tally.seal(), ModelUsageTally.Snapshot(replies: 1, unreported: 0, input: 9, output: 10, cached: 2))
        let sent = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(sent.url.path, "/v1beta/models/gemini-fixture:streamGenerateContent")
        XCTAssertEqual(sent.url.query, "alt=sse")
        XCTAssertEqual(sent.header("x-goog-api-key"), "fixture-key-not-real")

        let limited = AccountProtocolFixture.register([.events([Self.text("Part"), Self.finish("MAX_TOKENS")])])
        let truncated = await collect(client.stream(messages: [ModelMessage(role: "user", content: "Hi")], configuration: configuration(limited.base),
                                                    apiKey: "k", onDispatch: {}, onProducerFinished: {}))
        XCTAssertEqual(truncated.text, "Part")
        XCTAssertEqual(truncated.error as? HTTPChatModelError, .truncatedResponse)

        let refusedKey = AccountProtocolFixture.register([.json(400, #"{"error":{"code":400,"message":"API key not valid.","status":"INVALID_ARGUMENT"}}"#)])
        do {
            _ = try await client.complete(messages: [ModelMessage(role: "user", content: "Hi")], configuration: configuration(refusedKey.base),
                                          apiKey: "k", onDispatch: {})
            XCTFail("an invalid key fails")
        } catch {
            XCTAssertEqual(error as? HTTPChatModelError, .httpStatus(401))
        }
        XCTAssertEqual(refusedKey.requests.count, 1)
    }
}

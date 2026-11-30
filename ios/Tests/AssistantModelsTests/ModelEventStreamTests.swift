import XCTest
@testable import AssistantModels

/// The event reader and request rules the Anthropic and Gemini clients share.
final class ModelEventStreamTests: XCTestCase {
    private func events(_ text: String, reader: ModelSSEReader = ModelSSEReader()) throws -> [String] {
        var reader = reader
        var events: [String] = []
        for byte in Array(text.utf8) {
            if let event = try reader.append(byte) { events.append(event) }
        }
        if let last = try reader.end() { events.append(last) }
        return events
    }

    func testReaderSplitsEventsByEveryLineEnding() throws {
        XCTAssertEqual(try events("data: {\"a\":1}\n\ndata: {\"b\":2}\n\n"), [#"{"a":1}"#, #"{"b":2}"#])
        XCTAssertEqual(try events("data: {\"a\":1}\r\n\r\ndata: {\"b\":2}\r\r"), [#"{"a":1}"#, #"{"b":2}"#], "CRLF and CR")
        XCTAssertEqual(try events("\u{FEFF}data: {}\n\n"), ["{}"], "a leading BOM is dropped")
        XCTAssertEqual(try events("data: one\ndata: two\n\n"), ["one\ntwo"], "data lines are joined")
        XCTAssertEqual(try events("event: message_start\nid: 7\nretry: 10\ndata:{}\n\n"), ["{}"],
                       "event names and other fields are ignored; the space after the colon is optional")
        XCTAssertEqual(try events(": keep-alive\n\nevent: ping\n\n"), [], "comments and events without data are not events")
    }

    func testReaderEndsWithAWholeLastEventOnly() throws {
        XCTAssertEqual(try events("data: {\"a\":1}\n\ndata: {\"b\":2}"), [#"{"a":1}"#, #"{"b":2}"#],
                       "a last event without its blank line still counts")
        XCTAssertEqual(try events("data: {\"a\":1}\n\ndata: {\"b\""), [#"{"a":1}"#], "a half-sent one is a cut")
    }

    func testReaderRejectsBrokenTextAndOversizedEvents() {
        var bytes = Array("data: ".utf8) + [0xff, 0xfe] + Array("\n\n".utf8)
        var reader = ModelSSEReader()
        XCTAssertThrowsError(try bytes.forEach { _ = try reader.append($0) }) {
            XCTAssertEqual($0 as? HTTPChatModelError, .invalidResponse)
        }
        bytes = Array(("data: " + String(repeating: "x", count: 64) + "\n\n").utf8)
        reader = ModelSSEReader(maximumResponseBytes: 1024, maximumEventBytes: 32)
        XCTAssertThrowsError(try bytes.forEach { _ = try reader.append($0) }) {
            XCTAssertEqual($0 as? HTTPChatModelError, .responseTooLarge)
        }
        reader = ModelSSEReader(maximumResponseBytes: 48, maximumEventBytes: 32)
        let many = Array(String(repeating: "data: {}\n\n", count: 6).utf8)
        XCTAssertThrowsError(try many.forEach { _ = try reader.append($0) }, "the whole body is bounded too") {
            XCTAssertEqual($0 as? HTTPChatModelError, .responseTooLarge)
        }
    }

    func testAttachmentRulesMatchTheOtherRequests() throws {
        let png = Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 1, 2, 3])
        let image = try ModelAttachment.image(data: png, mimeType: "image/png", label: "cat.png")
        let file = try ModelAttachment.text(utf8: Data("notes".utf8), label: "a.txt")
        XCTAssertFalse(try ModelRequestAttachments.check(model: "m", messages: [ModelMessage(role: "user", content: "Hi")], vision: .unknown))
        XCTAssertTrue(try ModelRequestAttachments.check(model: "m", messages: [ModelMessage(userText: "a", attachment: file)], vision: .unknown),
                      "a text file needs no vision")
        let longHistory = (0..<20).flatMap { _ in
            [ModelMessage(role: "user", content: "question"), ModelMessage(role: "assistant", content: "answer")]
        }
        XCTAssertTrue(try ModelRequestAttachments.check(model: "m", messages: longHistory + [ModelMessage(userText: "a", attachment: file)], vision: .unknown),
                      "an attachment can follow a model-budgeted conversation longer than 32 messages")
        for (vision, expected) in [(ModelVisionCapability.unknown, ModelAttachmentError.visionUnknown), (.unsupported, .visionUnsupported)] {
            XCTAssertThrowsError(try ModelRequestAttachments.check(model: "m", messages: [ModelMessage(userText: "a", attachment: image)],
                                                                   vision: vision)) {
                XCTAssertEqual($0 as? ModelAttachmentError, expected)
            }
        }
        XCTAssertThrowsError(try ModelRequestAttachments.check(model: "m", messages: [ModelMessage(userText: "a", attachment: file),
                                                                                      ModelMessage(userText: "b", attachment: file)],
                                                               vision: .supported)) {
            XCTAssertEqual($0 as? ModelAttachmentError, .multipleAttachments)
        }
        XCTAssertThrowsError(try ModelRequestAttachments.check(model: "m", messages: [ModelMessage(userText: "a",
                                                                                                   attachments: Array(repeating: file, count: 10))],
                                                               vision: .supported)) {
            XCTAssertEqual($0 as? ModelAttachmentError, .multipleAttachments)
        }
        XCTAssertThrowsError(try ModelRequestAttachments.checkSize(Data(count: ModelRequestAttachments.maximumRequestBytes + 1), attached: true)) {
            XCTAssertEqual($0 as? ModelAttachmentError, .requestTooLarge)
        }
        XCTAssertNoThrow(try ModelRequestAttachments.checkSize(Data(count: ModelRequestAttachments.maximumRequestBytes + 1), attached: false),
                         "plain text has no new limits")
        XCTAssertEqual(ModelRequestAttachments.systemText([ModelMessage(role: "system", content: "One"), ModelMessage(role: "user", content: "x"),
                                                           ModelMessage(role: "system", content: " \n"), ModelMessage(role: "system", content: "Two")]),
                       "One\n\nTwo", "every system message, blank ones left out")
    }

    func testContextOverflowReadsTheProvidersWords() {
        for said in ["This model's maximum context length is 128000 tokens.", "Input exceeds the context window of the model",
                     #"{"error":{"code":"context_length_exceeded"}}"#, "The prompt is longer than the model's context length",
                     "request (9000 tokens) exceeds the available context size", "model loaded with context length of only 4096"] {
            XCTAssertTrue(ModelContextOverflow.says(said), said)
        }
        for said in ["Invalid API key", "The context window is 200k tokens; your request: hello", "max_tokens must be at least 1"] {
            XCTAssertFalse(ModelContextOverflow.says(said), said)
        }
    }
}

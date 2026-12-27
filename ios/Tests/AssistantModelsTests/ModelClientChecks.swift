import Foundation
@testable import AssistantModels

/// Shared by XCTest and a standalone Swift harness on hosts without XCTest.
enum ModelClientChecks {
    final class DispatchEvents: @unchecked Sendable {
        private let lock = NSLock()
        private var values = (started: 0, finished: 0)
        func started() { lock.lock(); defer { lock.unlock() }; values.started += 1 }
        func finished() { lock.lock(); defer { lock.unlock() }; values.finished += 1 }
        var snapshot: (started: Int, finished: Int) { lock.lock(); defer { lock.unlock() }; return values }
    }
    struct CheckFailure: Error { let name: String }
    struct Checks {
        var count = 0
        mutating func expect(_ condition: @autoclosure () -> Bool, _ name: String) throws {
            count += 1
            if !condition() { throw CheckFailure(name: name) }
        }
        mutating func error(_ expected: HTTPChatModelError, _ operation: () throws -> Void) throws {
            do { try operation(); throw CheckFailure(name: "Expected sanitized error") }
            catch let error as HTTPChatModelError { try expect(error == expected, "Wrong sanitized error") }
        }
    }
    static let fakeKey = "unit-test-key-not-a-real-credential"
    static let messages = [ModelMessage(role: "user", content: "你好 🏡")]
    static let completion = Data(#"{"choices":[{"message":{"role":"assistant","content":"你好 🏡"},"finish_reason":"stop"}]}"#.utf8)
    static let textEvent = "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"你好 🏡\"},\"finish_reason\":null}]}\n\n"
    static let stopEvent = "data: {\"choices\":[{\"index\":0,\"delta\":{},\"finish_reason\":\"stop\"}]}\n\n"
    static let doneEvent = "data: [DONE]\n\n"

    /// A finish chunk sent again after the end with the usage, as OpenRouter does;
    /// nil leaves the field out.
    static func repeatedFinish(content: String?, reason: String?) -> String {
        let delta = content.map { "{\"content\":\"\($0)\"}" } ?? "{}"
        let finish = reason.map { "\"\($0)\"" } ?? "null"
        return "data: {\"choices\":[{\"index\":0,\"delta\":\(delta),\"finish_reason\":\(finish)}],"
            + "\"usage\":{\"prompt_tokens\":40,\"completion_tokens\":24,\"total_tokens\":64}}\n\n"
    }

    static func requestContract() throws -> Int {
        var checks = Checks()
        let paths = [("", "/v1/chat/completions"), ("/", "/v1/chat/completions"),
                     ("/v1", "/v1/chat/completions"), ("/v1///", "/v1/chat/completions"),
                     ("/v1/chat/completions/", "/v1/chat/completions"),
                     ("/gateway/v1", "/gateway/v1/chat/completions")]
        for (path, expected) in paths {
            let configuration = ModelConfiguration(baseURL: URL(string: "https://fixture.invalid\(path)")!, model: " test-model ")
            for stream in [false, true] {
                let request = try HTTPChatModelClient.request(messages: messages, configuration: configuration, apiKey: fakeKey, stream: stream)
                try checks.expect(request.url?.path == expected, "Exactly one completion suffix")
                try checks.expect(request.httpMethod == "POST", "POST")
                try checks.expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(fakeKey)", "Authorization")
                try checks.expect(request.value(forHTTPHeaderField: "User-Agent") == "WoowAssistant/0.1", "Descriptive user agent")
                try checks.expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json", "JSON content type")
                try checks.expect(request.value(forHTTPHeaderField: "Accept") == (stream ? "text/event-stream" : "application/json"), "Accept")
                try checks.expect(request.timeoutInterval == 120, "120 second idle timeout, like Play's read timeout")
                try checks.expect(!request.httpShouldHandleCookies, "No cookies")
                let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
                try checks.expect(body["model"] as? String == "test-model", "Model field")
                try checks.expect(body["stream"] as? Bool == stream, "Stream field")
                try checks.expect(body["max_tokens"] == nil, "No output limit unless one is set, like Play")
                try checks.expect((body["messages"] as? [[String: String]]) == [["role": "user", "content": "你好 🏡"]], "Messages")
                try checks.expect(body.count == 3, "Only agreed fields")
            }
        }
        for tokens in [1, 64, 8192] {
            for stream in [false, true] {
                let configuration = ModelConfiguration(baseURL: URL(string: "https://fixture.invalid/v1")!, model: "test", maxOutputTokens: tokens)
                let request = try HTTPChatModelClient.request(messages: messages, configuration: configuration, apiKey: fakeKey, stream: stream)
                let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
                try checks.expect(body["max_tokens"] as? Int == tokens, "Explicit output limit")
            }
        }
        for endpoint in ["http://fixture.invalid/v1", "https://user@fixture.invalid/v1", "https://user:pass@fixture.invalid/v1",
                         "https://fixture.invalid/v1?", "https://fixture.invalid/v1?key=x", "https://fixture.invalid/v1#", "file:///v1", "/v1"] {
            try checks.error(.invalidConfiguration) {
                _ = try HTTPChatModelClient.request(messages: messages, configuration: .init(baseURL: URL(string: endpoint)!, model: "test"), apiKey: fakeKey, stream: false)
            }
        }
        for (model, key, tokens) in [(" ", fakeKey, 64), ("test", " ", 64), ("test", "bad\nkey", 64),
                                     ("test", fakeKey, 0), ("test", fakeKey, -1), ("test", fakeKey, 8193)] {
            try checks.error(.invalidConfiguration) {
                _ = try HTTPChatModelClient.request(messages: messages, configuration: .init(baseURL: URL(string: "https://fixture.invalid")!, model: model, maxOutputTokens: tokens), apiKey: key, stream: false)
            }
        }
        return checks.count
    }

    /// Only a custom provider saved without a key may omit it, and a
    /// provider's session header (OpenCode Go) reaches every request, with
    /// Android ModelSession's value: stable per conversation, never the id.
    static func providerHeadersContract() throws -> Int {
        var checks = Checks()
        let url = URL(string: "https://fixture.invalid/v1")!
        let header = ModelSessionHeader.conversation("conversation-1", name: "x-opencode-session")
        // Java UUID.nameUUIDFromBytes("mika-conversation:conversation-1"), as Android sends it.
        try checks.expect(header?.value == "660158ec-f423-30d0-b080-4642634c1842", "Android's session value")
        try checks.expect(ModelSessionHeader.conversation("conversation-1", name: "x-opencode-session") == header, "stable per conversation")
        try checks.expect(ModelSessionHeader.conversation("conversation-2", name: "x-opencode-session")?.value != header?.value,
                          "another conversation, another value")
        try checks.expect(header.map { !$0.value.contains("conversation-1") } == true, "the conversation id is not sent")
        let fresh = ModelSessionHeader.fresh(name: "x-opencode-session")
        try checks.expect(fresh != nil && fresh != ModelSessionHeader.fresh(name: "x-opencode-session"), "outside a conversation: fresh values")
        for name in ["Authorization", "authorization", "Content-Type", "Host", "User-Agent", "Cookie", "Content-Length",
                     "", "bad header", "x\r\ninjected", String(repeating: "x", count: 65)] {
            try checks.expect(ModelSessionHeader(name: name, value: "v") == nil, "refused header name")
        }
        try checks.expect(ModelSessionHeader(name: "x-s", value: "a\r\nb") == nil && ModelSessionHeader(name: "x-s", value: "") == nil
                          && ModelSessionHeader(name: "x-s", value: "a b") == nil, "refused header value")
        for stream in [false, true] {
            let keyless = ModelConfiguration(baseURL: url, model: "m", requiresKey: false)
            for key in ["", "  "] {
                let request = try HTTPChatModelClient.request(messages: messages, configuration: keyless, apiKey: key, stream: stream)
                try checks.expect(request.value(forHTTPHeaderField: "Authorization") == nil, "no key: no Authorization header")
            }
            let keyed = try HTTPChatModelClient.request(messages: messages, configuration: keyless, apiKey: fakeKey, stream: stream)
            try checks.expect(keyed.value(forHTTPHeaderField: "Authorization") == "Bearer \(fakeKey)", "a typed key is still sent")
            try checks.error(.invalidConfiguration) {
                _ = try HTTPChatModelClient.request(messages: messages, configuration: .init(baseURL: url, model: "m"), apiKey: "", stream: stream)
            }
            try checks.error(.invalidConfiguration) {
                _ = try HTTPChatModelClient.request(messages: messages, configuration: keyless, apiKey: "bad\nkey", stream: stream)
            }
            try checks.error(.invalidConfiguration) {
                _ = try HTTPChatModelClient.request(messages: messages, configuration: .init(baseURL: URL(string: "http://fixture.invalid/v1")!,
                    model: "m", requiresKey: false), apiKey: "", stream: stream)
            }
            let session = try HTTPChatModelClient.request(messages: messages, configuration: .init(baseURL: url, model: "m", sessionHeader: header),
                                                          apiKey: fakeKey, stream: stream)
            try checks.expect(session.value(forHTTPHeaderField: "x-opencode-session") == header?.value, "session header sent")
            try checks.expect(session.value(forHTTPHeaderField: "Authorization") == "Bearer \(fakeKey)", "next to the key")
            let plain = try HTTPChatModelClient.request(messages: messages, configuration: .init(baseURL: url, model: "m"), apiKey: fakeKey, stream: stream)
            try checks.expect(plain.value(forHTTPHeaderField: "x-opencode-session") == nil, "no session header unless the provider has one")
        }
        let limited = ModelConfiguration(baseURL: url, model: "m", vision: .supported, requiresKey: false, sessionHeader: header)
            .withMaxOutputTokens(32)
        try checks.expect(limited.maxOutputTokens == 32 && !limited.requiresKey && limited.sessionHeader == header
                          && limited.vision == .supported && limited.model == "m", "a shorter limit keeps the key rule and header")
        return checks.count
    }

    static func parserContract() throws -> Int {
        var checks = Checks()
        let roleEvent = "data: {\"choices\":[{\"index\":0,\"delta\":{\"role\":\"assistant\"}}]}\n\n"
        let usageEvent = "data: {\"choices\":[],\"usage\":{\"total_tokens\":64}}\n\n"
        let multiline = "data: {\"choices\":\n" + "data: [{\"index\":0,\"delta\":{\"content\":\"你好 🏡\"}}]}\n\n"
        for newline in ["\n", "\r\n", "\r"] {
            for event in [textEvent, multiline] {
                var parser = ChatSSEParser()
                var text = ""
                let bytes = Data(("\u{FEFF}: heartbeat\n\n" + roleEvent + event + stopEvent + usageEvent + doneEvent).replacingOccurrences(of: "\n", with: newline).utf8)
                for byte in bytes { if let delta = try parser.append(byte) { text += delta } }
                try parser.finish()
                try checks.expect(parser.done, "DONE reached")
                try checks.expect(text == "你好 🏡", "Unicode and newline fidelity")
            }
        }
        let invalid: [(Data, HTTPChatModelError)] = [
            (Data(textEvent.utf8), .incompleteResponse),
            (Data((textEvent + stopEvent + "data: [DONE]").utf8), .incompleteResponse),
            (Data((textEvent + doneEvent).utf8), .incompleteResponse),
            (Data(doneEvent.utf8), .incompleteResponse),
            (Data("data: {not-json}\n\n".utf8), .invalidResponse),
            (Data([100, 97, 116, 97, 58, 32, 0xFF, 10, 10]), .invalidResponse),
            (Data("event: error\ndata: {}\n\n".utf8), .invalidResponse),
            (Data("data: {\"choices\":[]}\n\n".utf8), .invalidResponse),
            (Data((textEvent + stopEvent.replacingOccurrences(of: "stop", with: "length")).utf8), .truncatedResponse),
            (Data((textEvent + stopEvent.replacingOccurrences(of: "stop", with: "length") + doneEvent).utf8), .truncatedResponse),
            (Data((textEvent + stopEvent.replacingOccurrences(of: "stop", with: "length") + textEvent + doneEvent).utf8), .invalidResponse),
            (Data((textEvent + stopEvent + textEvent + doneEvent).utf8), .invalidResponse),
            // A repeated finish chunk may not bring text, or another reason, after the end.
            (Data((textEvent + stopEvent + repeatedFinish(content: "多", reason: "stop") + doneEvent).utf8), .invalidResponse),
            (Data((textEvent + stopEvent + repeatedFinish(content: "", reason: "length") + doneEvent).utf8), .invalidResponse),
            (Data(textEvent.replacingOccurrences(of: "\"index\":0", with: "\"index\":1").utf8), .invalidResponse),
            (Data(repeating: 65, count: ChatSSEParser.maximumEventBytes + 1), .responseTooLarge)
        ]
        for (bytes, expected) in invalid {
            try checks.error(expected) {
                var parser = ChatSSEParser()
                for byte in bytes { _ = try parser.append(byte) }
                try parser.finish()
            }
        }
        for repeated in [repeatedFinish(content: "", reason: "stop"), repeatedFinish(content: nil, reason: nil)] {
            // OpenRouter (2026-11-23) sends the stop chunk again with the usage, before [DONE].
            var parser = ChatSSEParser()
            var text = ""
            for byte in Data((textEvent + stopEvent + repeated + doneEvent).utf8) {
                if let delta = try parser.append(byte) { text += delta }
            }
            try parser.finish()
            try checks.expect(parser.done && text == "你好 🏡", "A repeated finish chunk after stop is accepted")
            try checks.expect(parser.usage?.totalTokens == 64, "The repeated finish chunk's usage is kept")
        }
        do {
            // The same after the output limit: the text so far comes out, then the stream throws.
            var parser = ChatSSEParser()
            var text = ""
            try checks.error(.truncatedResponse) {
                let length = stopEvent.replacingOccurrences(of: "stop", with: "length")
                for byte in Data((textEvent + length + repeatedFinish(content: "", reason: "length") + doneEvent).utf8) {
                    if let delta = try parser.append(byte) { text += delta }
                }
                try parser.finish()
            }
            try checks.expect(text == "你好 🏡", "Text before the cut is kept with a repeated finish chunk")
        }
        do {
            // The output limit cut the reply: its text so far comes out, then the stream throws.
            var parser = ChatSSEParser()
            var text = ""
            try checks.error(.truncatedResponse) {
                for byte in Data((textEvent + stopEvent.replacingOccurrences(of: "stop", with: "length") + doneEvent).utf8) {
                    if let delta = try parser.append(byte) { text += delta }
                }
                try parser.finish()
            }
            try checks.expect(text == "你好 🏡", "Text before the cut is kept")
        }
        try checks.error(.responseTooLarge) {
            var parser = ChatSSEParser()
            // Small heartbeat events must still count against the aggregate budget.
            let heartbeat = Array((":" + String(repeating: "x", count: 1021) + "\n\n").utf8)
            for _ in 0...4096 { for byte in heartbeat { _ = try parser.append(byte) } }
        }
        return checks.count
    }

    static func completionTransport() async throws -> Int {
        var checks = Checks()
        let fixture = ModelProtocolFixture.Scenario(chunks: [completion])
        let base = ModelProtocolFixture.register(fixture)
        let session = ModelProtocolFixture.session()
        defer { session.invalidateAndCancel(); ModelProtocolFixture.remove(base) }
        let result = try await HTTPChatModelClient(session: session).complete(messages: messages, configuration: .init(baseURL: base, model: "test", maxOutputTokens: 64), apiKey: fakeKey)
        try checks.expect(result == "你好 🏡", "Complete Unicode content")
        try checks.expect(fixture.requestCount == 1, "Exactly one request")
        try checks.expect(fixture.lastRequest?.value(forHTTPHeaderField: "User-Agent") == "WoowAssistant/0.1", "Transport user agent")
        for (status, mime, body, expected) in [
            (401, "application/json", completion, HTTPChatModelError.httpStatus(401)),
            (403, "application/json", completion, .httpStatus(403)),
            (429, "application/json", completion, .httpStatus(429)),
            (500, "application/json", completion, .httpStatus(500)),
            // Play HttpSupport.requireProxyAccepted: a 407 is the proxy's, whatever came with it.
            (407, "application/json", completion, .proxy(.authFailed)),
            (302, "text/html", Data(), .redirectRejected),
            (200, "text/html", completion, .invalidResponse),
            (200, "application/json", Data("RAW_BODY_\(fakeKey)".utf8), .invalidResponse),
            (200, "application/json", Data(#"{"choices":[]}"#.utf8), .incompleteResponse),
            (200, "application/json", Data(#"{"choices":[{"message":{"role":"assistant","content":"partial"},"finish_reason":"length"}]}"#.utf8), .truncatedResponse),
            (200, "application/json", Data(#"{"choices":[{"message":{"role":"assistant","content":""},"finish_reason":"stop"}]}"#.utf8), .invalidResponse),
            (200, "application/json", Data(repeating: 65, count: ChatSSEParser.maximumResponseBytes + 1), .responseTooLarge)
        ] {
            let failed = ModelProtocolFixture.Scenario(status: status, mime: mime, chunks: [body])
            let url = ModelProtocolFixture.register(failed)
            defer { ModelProtocolFixture.remove(url) }
            do {
                _ = try await HTTPChatModelClient(session: session).complete(messages: messages, configuration: .init(baseURL: url, model: "test"), apiKey: fakeKey)
                throw CheckFailure(name: "Expected completion failure")
            } catch let error as HTTPChatModelError {
                try checks.expect(error == expected, "Completion failure category")
                try checks.expect(!error.localizedDescription.contains(fakeKey), "Error excludes key")
                try checks.expect(!error.localizedDescription.contains("RAW_BODY_"), "Error excludes raw body")
                try checks.expect(!error.localizedDescription.contains(url.absoluteString), "Error excludes URL")
            }
            try checks.expect(failed.requestCount == 1, "Failures never retry")
        }
        let unsafe = URLError(.cannotConnectToHost, userInfo: [NSLocalizedDescriptionKey: "RAW_BODY_\(fakeKey)", NSURLErrorFailingURLErrorKey: base])
        let failed = ModelProtocolFixture.Scenario(failure: unsafe)
        let url = ModelProtocolFixture.register(failed)
        defer { ModelProtocolFixture.remove(url) }
        do {
            _ = try await HTTPChatModelClient(session: session).complete(messages: messages, configuration: .init(baseURL: url, model: "test"), apiKey: fakeKey)
            throw CheckFailure(name: "Expected transport failure")
        } catch let error as HTTPChatModelError {
            try checks.expect(error == .transportFailure, "Transport failure is sanitized")
            try checks.expect(!error.localizedDescription.contains(fakeKey), "Transport error excludes raw text")
        }
        return checks.count
    }

    static func streamingTransport() async throws -> Int {
        var checks = Checks()
        let session = ModelProtocolFixture.session()
        defer { session.invalidateAndCancel() }
        let streamBytes = Data((textEvent + stopEvent + doneEvent).utf8)
        for chunkSize in [1, 2, 7, streamBytes.count] {
            let chunks = stride(from: 0, to: streamBytes.count, by: chunkSize).map { Data(streamBytes[$0..<min($0 + chunkSize, streamBytes.count)]) }
            let fixture = ModelProtocolFixture.Scenario(mime: "text/event-stream; charset=utf-8", chunks: chunks)
            let base = ModelProtocolFixture.register(fixture)
            defer { ModelProtocolFixture.remove(base) }
            var result = ""
            for try await text in HTTPChatModelClient(session: session).stream(messages: messages, configuration: .init(baseURL: base, model: "test", maxOutputTokens: 64), apiKey: fakeKey) {
                result += text
            }
            try checks.expect(result == "你好 🏡", "Streaming survives transport boundaries")
            try checks.expect(fixture.requestCount == 1, "One streaming request")
            try checks.expect(fixture.lastRequest?.value(forHTTPHeaderField: "Accept") == "text/event-stream", "Streaming accept")
        }
        for (body, expected) in [(textEvent, HTTPChatModelError.incompleteResponse), ("data: bad-json\n\n", .invalidResponse), (textEvent + doneEvent, .incompleteResponse)] {
            let fixture = ModelProtocolFixture.Scenario(mime: "text/event-stream", chunks: [Data(body.utf8)])
            let base = ModelProtocolFixture.register(fixture)
            defer { ModelProtocolFixture.remove(base) }
            do {
                for try await _ in HTTPChatModelClient(session: session).stream(messages: messages, configuration: .init(baseURL: base, model: "test"), apiKey: fakeKey) {}
                throw CheckFailure(name: "Truncated/malformed stream must fail")
            } catch let error as HTTPChatModelError { try checks.expect(error == expected, "Stream failure category") }
            try checks.expect(fixture.requestCount == 1, "No streaming retries")
        }
        return checks.count
    }

    static func boundedStreamLifecycle() async throws -> Int {
        var checks = Checks()
        let session = ModelProtocolFixture.session(); defer { session.invalidateAndCancel() }
        let events = DispatchEvents()
        let fixture = ModelProtocolFixture.Scenario(mime:"text/event-stream",chunks:[Data((textEvent + stopEvent + doneEvent).utf8)])
        let base = ModelProtocolFixture.register(fixture); defer { ModelProtocolFixture.remove(base) }
        var result = ""
        for try await text in HTTPChatModelClient(session:session).stream(messages:messages,
            configuration:.init(baseURL:base,model:"test"),apiKey:fakeKey,
            onDispatch:{ events.started() },onProducerFinished:{ events.finished() }) { result += text }
        try checks.expect(result == "你好 🏡" && fixture.requestCount == 1, "bounded streaming sends one intercepted request")
        try checks.expect(events.snapshot.started >= 1 && events.snapshot.finished == 1, "bounded stream reports dispatch and actual finish")

        let invalid = DispatchEvents()
        do {
            for try await _ in HTTPChatModelClient(session:session).stream(messages:messages,
                configuration:.init(baseURL:base,model:""),apiKey:fakeKey,
                onDispatch:{ invalid.started() },onProducerFinished:{ invalid.finished() }) {}
            throw CheckFailure(name:"invalid configuration must fail")
        } catch let error as HTTPChatModelError { try checks.expect(error == .invalidConfiguration,"invalid stream is rejected") }
        try checks.expect(invalid.snapshot.started == 0 && invalid.snapshot.finished == 1, "failure before dispatch still finishes producer")

        let cancelled = DispatchEvents(), held = ModelProtocolFixture.Scenario(mime:"text/event-stream",holdBeforeHeaders:true)
        let heldBase = ModelProtocolFixture.register(held); defer { ModelProtocolFixture.remove(heldBase) }
        let work = Task {
            for try await _ in HTTPChatModelClient(session:session).stream(messages:messages,
                configuration:.init(baseURL:heldBase,model:"test"),apiKey:fakeKey,
                onDispatch:{ cancelled.started() },onProducerFinished:{ cancelled.finished() }) {}
        }
        try await wait { held.requestCount == 1 }
        work.cancel(); _ = try? await work.value
        try await wait { held.stopCount > 0 && cancelled.snapshot.finished == 1 }
        try checks.expect(held.requestCount == 1 && held.stopCount > 0, "cancellation stops the intercepted producer")
        try checks.expect(cancelled.snapshot.finished == 1, "cancelled producer reports finish exactly once")
        return checks.count
    }

    static func deadlinesAndCancellation() async throws -> Int {
        var checks = Checks()
        let session = ModelProtocolFixture.session()
        defer { session.invalidateAndCancel() }
        for beforeHeaders in [true, false] {
            for streaming in [false, true] {
                let fixture = ModelProtocolFixture.Scenario(mime: streaming ? "text/event-stream" : "application/json", holdBeforeHeaders: beforeHeaders, holdAfterBody: true)
                let base = ModelProtocolFixture.register(fixture)
                defer { ModelProtocolFixture.remove(base) }
                let client = HTTPChatModelClient(session: session, timeoutNanoseconds: 50_000_000)
                let start = Date()
                do {
                    if streaming {
                        for try await _ in client.stream(messages: messages, configuration: .init(baseURL: base, model: "test"), apiKey: fakeKey) {}
                    } else {
                        _ = try await client.complete(messages: messages, configuration: .init(baseURL: base, model: "test"), apiKey: fakeKey)
                    }
                    throw CheckFailure(name: "Deadline must fail")
                } catch let error as HTTPChatModelError { try checks.expect(error == .timedOut, "Whole request deadline") }
                try checks.expect(Date().timeIntervalSince(start) < 2, "Bounded deadline")
                try await wait { fixture.stopCount > 0 }
                try checks.expect(fixture.stopCount > 0, "Timeout cancels underlying request")
                try checks.expect(fixture.requestCount == 1, "Timeout never retries")
            }
        }
        for beforeHeaders in [true, false] {
            for streaming in [false, true] {
                let fixture = ModelProtocolFixture.Scenario(mime: streaming ? "text/event-stream" : "application/json", holdBeforeHeaders: beforeHeaders, holdAfterBody: true)
                let base = ModelProtocolFixture.register(fixture)
                defer { ModelProtocolFixture.remove(base) }
                let client = HTTPChatModelClient(session: session)
                let work = Task {
                    if streaming {
                        for try await _ in client.stream(messages: messages, configuration: .init(baseURL: base, model: "test"), apiKey: fakeKey) {}
                    } else {
                        _ = try await client.complete(messages: messages, configuration: .init(baseURL: base, model: "test"), apiKey: fakeKey)
                    }
                    try Task.checkCancellation()
                }
                try await wait { beforeHeaders ? fixture.requestCount > 0 : fixture.bodyDelivered }
                work.cancel()
                do { try await work.value; throw CheckFailure(name: "Cancellation must not succeed") }
                catch is CancellationError { try checks.expect(true, "Cancellation exposed safely") }
                try await wait { fixture.stopCount > 0 }
                try checks.expect(fixture.stopCount > 0, "Cancellation stops underlying request")
                try checks.expect(fixture.requestCount == 1, "Cancellation never retries")
            }
        }
        return checks.count
    }

    static func slowConsumerAndRedirectPolicy() async throws -> Int {
        var checks = Checks()
        let session = ModelProtocolFixture.session()
        defer { session.invalidateAndCancel() }
        let fixture = ModelProtocolFixture.Scenario(mime: "text/event-stream", chunks: [Data((String(repeating: textEvent, count: 300) + stopEvent + doneEvent).utf8)], holdAfterBody: true)
        let base = ModelProtocolFixture.register(fixture)
        defer { ModelProtocolFixture.remove(base) }
        let stream = HTTPChatModelClient(session: session).stream(messages: messages, configuration: .init(baseURL: base, model: "test"), apiKey: fakeKey)
        // The producer reads to [DONE] and ends the held-open request while nobody
        // reads yet. Wait for that observable event instead of assuming a parsing speed.
        try await wait { fixture.stopCount > 0 }
        var count = 0, text = ""
        for try await delta in stream { count += 1; text += delta }
        try checks.expect(text == String(repeating: "你好 🏡", count: 300), "A reader that fell behind still gets every character, in order")
        try checks.expect(count <= ModelStreamHandoff.queuedDeltas + 1, "Text that waited arrives joined, not as a long backlog")
        do {
            // A cut reply read late: all of its text first, then truncatedResponse.
            let cut = ModelProtocolFixture.Scenario(mime: "text/event-stream", chunks: [Data((String(repeating: textEvent, count: 300) + stopEvent.replacingOccurrences(of: "stop", with: "length") + doneEvent).utf8)], holdAfterBody: true)
            let cutBase = ModelProtocolFixture.register(cut)
            defer { ModelProtocolFixture.remove(cutBase) }
            let cutStream = HTTPChatModelClient(session: session).stream(messages: messages, configuration: .init(baseURL: cutBase, model: "test"), apiKey: fakeKey)
            try await wait { cut.stopCount > 0 }
            var cutText = ""
            do {
                for try await delta in cutStream { cutText += delta }
                throw CheckFailure(name: "A cut reply must end with truncatedResponse")
            } catch let error as HTTPChatModelError { try checks.expect(error == .truncatedResponse, "A cut reply read late still ends as cut") }
            try checks.expect(cutText == String(repeating: "你好 🏡", count: 300), "A slow reader of a cut reply gets all its text first")
        }
        let request = URLRequest(url: base)
        let task = session.dataTask(with: request) // Never resumed.
        var denied = false
        RejectModelRedirects().urlSession(session, task: task, willPerformHTTPRedirection: HTTPURLResponse(url: base, statusCode: 307, httpVersion: nil, headerFields: nil)!, newRequest: URLRequest(url: URL(string: "https://other.invalid/")!)) {
            denied = $0 == nil
        }
        task.cancel()
        try checks.expect(denied, "Redirect callback rejects destination")
        return checks.count
    }

    static func heldResponseReleaseSynchronization() throws -> Int {
        var checks = Checks()
        let queue = DispatchQueue(label: "model.fixture.release", attributes: .concurrent)
        for _ in 0..<128 {
            let fixture = ModelProtocolFixture.Scenario(holdAfterBody: true)
            let start = DispatchSemaphore(value: 0)
            let producerDone = DispatchSemaphore(value: 0)
            let observerDone = DispatchSemaphore(value: 0)
            let completion = DispatchSemaphore(value: 0)
            try checks.expect(!fixture.bodyDelivered, "held response is not ready before callback registration")
            queue.async {
                start.wait()
                fixture.didDeliver(heldFinish: { completion.signal() })
                producerDone.signal()
            }
            queue.async {
                start.wait()
                let deadline = DispatchTime.now() + .seconds(2)
                while !fixture.bodyDelivered {
                    if DispatchTime.now() >= deadline { observerDone.signal(); return }
                    Thread.sleep(forTimeInterval: 0)
                }
                fixture.releaseHeldResponses()
                observerDone.signal()
            }
            start.signal(); start.signal()
            try checks.expect(producerDone.wait(timeout: .now() + .seconds(2)) == .success,
                              "held callback producer completed")
            try checks.expect(observerDone.wait(timeout: .now() + .seconds(2)) == .success,
                              "body-delivery observer completed")
            try checks.expect(completion.wait(timeout: .now() + .seconds(2)) == .success,
                              "observing bodyDelivered guarantees release invokes the registered callback")
            try checks.expect(completion.wait(timeout: .now()) == .timedOut,
                              "a concurrent release invokes the held callback only once")
        }
        return checks.count
    }

    static func wait(_ predicate: () -> Bool) async throws {
        for _ in 0..<200 {
            if predicate() { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        throw CheckFailure(name: "Fixture did not reach expected state")
    }
}

#if MODEL_CLIENT_HARNESS
@main enum ModelClientHarness {
    static func main() async {
        do {
            var total = 0
            let request = try ModelClientChecks.requestContract()
            total += request; print("request: \(request)")
            let headers = try ModelClientChecks.providerHeadersContract()
            total += headers; print("provider key and session header: \(headers)")
            let parser = try ModelClientChecks.parserContract()
            total += parser; print("parser: \(parser)")
            let completion = try await ModelClientChecks.completionTransport()
            total += completion; print("completion: \(completion)")
            let streaming = try await ModelClientChecks.streamingTransport()
            total += streaming; print("streaming: \(streaming)")
            let bounded = try await ModelClientChecks.boundedStreamLifecycle()
            total += bounded; print("bounded streaming lifecycle: \(bounded)")
            let cancellation = try await ModelClientChecks.deadlinesAndCancellation()
            total += cancellation; print("deadline/cancellation: \(cancellation)")
            let bounds = try await ModelClientChecks.slowConsumerAndRedirectPolicy()
            total += bounds; print("backpressure/redirect: \(bounds)")
            let release = try ModelClientChecks.heldResponseReleaseSynchronization()
            total += release; print("held-response release synchronization: \(release)")
            print("PASS \(total) assertions; all requests intercepted; no live calls")
        } catch let error as ModelClientChecks.CheckFailure {
            print("FAIL: \(error.name)"); exit(1)
        } catch {
            print("FAIL: unexpected safe-error category \(type(of: error))"); exit(1)
        }
    }
}
#endif

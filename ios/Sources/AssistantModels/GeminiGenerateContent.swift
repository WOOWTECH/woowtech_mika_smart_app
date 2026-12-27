import Foundation

/// Gemini's own generateContent interface, as the Play build's GeminiModel calls it (core/model/GeminiModel.kt):
/// `POST {base}/v1beta/models/{model}:streamGenerateContent?alt=sse` with `x-goog-api-key`, always streamed.
/// All the system messages go in one `systemInstruction`; the roles are user and model, adjacent messages
/// of one role joined; images go as `inlineData`. `generationConfig` carries a configuration's output
/// limit and the role's 思考強度 (`thinkingConfig`), and is left out when neither is set.
///
/// No chat path sends tools, so there are no function calls, and thoughts (`thought: true` parts) are
/// read past, never shown or kept.
enum GeminiGenerateContent {
    enum Wire: ModelEventStreamWire {
        typealias Parser = EventParser

        static func request(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String) throws -> URLRequest {
            let model = configuration.model.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !model.isEmpty, configuration.maxOutputTokens.map({ $0 > 0 }) ?? true else {
                throw HTTPChatModelError.invalidConfiguration
            }
            var request = try GeminiGenerateContent.urlRequest(configuration: configuration, model: model, apiKey: apiKey)
            request.httpBody = try GeminiGenerateContent.body(model: model, messages: messages, vision: configuration.vision,
                                                              maxOutputTokens: configuration.maxOutputTokens,
                                                              reasoningEffort: configuration.reasoningEffort)
            return request
        }

        static func failure(status: Int, body: Data) -> Error { GeminiGenerateContent.failure(status: status, body: body) }
    }

    /// A model name goes in the path with everything but the unreserved characters percent-encoded, so
    /// no name can reach another path or the query.
    private static let nameCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    /// `POST {base}/v1beta/models/{model}:streamGenerateContent?alt=sse`, with AnthropicMessages.urlRequest's
    /// address and key rules.
    static func urlRequest(configuration: ModelConfiguration, model: String, apiKey: String) throws -> URLRequest {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard configuration.account == nil, !key.isEmpty || !configuration.requiresKey,
              !apiKey.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              configuration.sessionHeader.map({ ModelSessionHeader.isAllowed(name: $0.name, value: $0.value) }) ?? true,
              let name = model.addingPercentEncoding(withAllowedCharacters: nameCharacters),
              var parts = URLComponents(url: configuration.baseURL, resolvingAgainstBaseURL: false),
              ModelTransportPolicy.allowsScheme(of: configuration.baseURL), let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else {
            throw HTTPChatModelError.invalidConfiguration
        }
        var path = parts.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        parts.percentEncodedPath = path + "/v1beta/models/" + name + ":streamGenerateContent"
        parts.percentEncodedQuery = "alt=sse"
        guard let endpoint = parts.url else { throw HTTPChatModelError.invalidConfiguration }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        if let header = configuration.sessionHeader { request.setValue(header.value, forHTTPHeaderField: header.name) }
        if !key.isEmpty { request.setValue(key, forHTTPHeaderField: "x-goog-api-key") }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("WoowAssistant/0.1", forHTTPHeaderField: "User-Agent")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        return request
    }

    /// The request body (Play GeminiModel.request). `reasoningEffort` `none` sets no thinking budget;
    /// another level asks for thoughts at that level, upper-cased; nil sends neither.
    static func body(model: String, messages: [ModelMessage], vision: ModelVisionCapability,
                     maxOutputTokens: Int?, reasoningEffort: String?) throws -> Data {
        let attached = try ModelRequestAttachments.check(model: model, messages: messages, vision: vision)
        var turns: [(role: String, parts: [[String: Any]])] = []
        for message in messages where message.role != "system" {
            let role = message.role == "assistant" ? "model" : "user"
            let parts: [[String: Any]] = role == "user" ? userParts(message)
                : ModelRequestAttachments.hasText(message.content) ? [["text": message.content]] : []
            guard !parts.isEmpty else { continue }
            if turns.last?.role == role { turns[turns.count - 1].parts += parts } else { turns.append((role, parts)) }
        }
        var body: [String: Any] = ["contents": turns.map { ["role": $0.role, "parts": $0.parts] as [String: Any] }]
        let system = ModelRequestAttachments.systemText(messages)
        if !system.isEmpty { body["systemInstruction"] = ["parts": [["text": system]]] }
        var generation: [String: Any] = [:]
        if let maxOutputTokens { generation["maxOutputTokens"] = maxOutputTokens }
        if let effort = reasoningEffort.flatMap({ $0.isEmpty ? nil : $0 }) {
            let thinking: [String: Any] = effort == "none" ? ["thinkingBudget": 0]
                : ["includeThoughts": true, "thinkingLevel": effort.uppercased()]
            generation["thinkingConfig"] = thinking
        }
        if !generation.isEmpty { body["generationConfig"] = generation }
        let data = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])
        try ModelRequestAttachments.checkSize(data, attached: attached)
        return data
    }

    /// The prompt's text first, then each attachment in the order shown; an image after its name.
    private static func userParts(_ message: ModelMessage) -> [[String: Any]] {
        var parts: [[String: Any]] = []
        if ModelRequestAttachments.hasText(message.content) { parts.append(["text": message.content]) }
        for attachment in message.attachments {
            switch attachment.payload {
            case .text(let text):
                parts.append(["text": ModelRequestAttachments.heading(attachment.label) + text])
            case .image(let data, let mime):
                if let label = attachment.label { parts.append(["text": ModelRequestAttachments.imageLabel(label)]) }
                parts.append(["inlineData": ["mimeType": mime, "data": data.base64EncodedString()]])
            }
        }
        return parts
    }

    /// Reads the generateContent event stream (Play GeminiStream). Each event is a response chunk: its text
    /// parts are the text as it comes (`thought` parts are no text), `finishReason` how the reply ended,
    /// `usageMetadata` the usage so far. There is no end marker: once the finish reason has come, the chunk
    /// that carries the usage ends the reply (it may come later, with the usage only), else the end of the
    /// body does; a body that ends before any finish reason was cut off. A blocked prompt
    /// (`promptFeedback.blockReason`) is a refusal and an `error` object a failure.
    struct EventParser: ModelEventParser {
        private var reason: String?
        private var usage: ModelTokenUsage?
        private var receivedText = false
        private var wholeText = ""
        private(set) var ended = false

        init() {}

        mutating func event(_ data: String) throws -> String? {
            guard !ended, data != "[DONE]" else { return nil }
            guard let root = ModelEventStream.object(Data(data.utf8)) else { throw HTTPChatModelError.invalidResponse }
            let text = try chunk(root)
            guard !text.isEmpty else { return nil }
            receivedText = true
            return text
        }

        /// The whole answer instead of a stream: one response, or the array of chunks
        /// streamGenerateContent gives without `alt=sse`.
        mutating func whole(_ data: Data) throws {
            let parsed = try? JSONSerialization.jsonObject(with: data)
            let chunks = (parsed as? [Any]) ?? parsed.map { [$0] } ?? []
            guard !chunks.isEmpty else { throw HTTPChatModelError.invalidResponse }
            for chunk in chunks {
                guard let root = chunk as? [String: Any] else { throw HTTPChatModelError.invalidResponse }
                wholeText += try self.chunk(root)
            }
        }

        /// One chunk's text; its finish reason and usage are kept.
        private mutating func chunk(_ root: [String: Any]) throws -> String {
            if let error = root["error"] as? [String: Any] { throw GeminiGenerateContent.streamFailure(error) }
            if (root["promptFeedback"] as? [String: Any])?["blockReason"] is String { throw ModelAccountError.contentRefused }
            let reported = GeminiGenerateContent.usage(root["usageMetadata"])
            if let reported { usage = reported }
            var text = ""
            if let candidate = (root["candidates"] as? [Any])?.first as? [String: Any] {
                if let next = candidate["finishReason"] as? String, !next.isEmpty { reason = next }
                for case let part as [String: Any] in ((candidate["content"] as? [String: Any])?["parts"] as? [Any]) ?? [] {
                    guard (part["thought"] as? Bool) != true, let piece = part["text"] as? String else { continue }
                    text += piece
                }
            }
            if reason != nil && reported != nil { ended = true }
            return text
        }

        func outcome() -> ModelStreamOutcome {
            guard let reason else { return ModelStreamOutcome(unstreamed: "", end: .cut, usage: nil) }
            let hasText = receivedText || !wholeText.isEmpty
            let end: ModelStreamEnd
            switch reason {
            case "STOP": end = hasText ? .complete : .empty
            case "MAX_TOKENS": end = .truncated
            // Stopped for what it said (Android's refusals).
            case "SAFETY", "RECITATION", "PROHIBITED_CONTENT", "BLOCKLIST", "SPII": end = .refused
            default: end = .incomplete
            }
            return ModelStreamOutcome(unstreamed: receivedText ? "" : wholeText, end: end, usage: end == .complete ? usage : nil)
        }
    }

    /// Play GeminiModel.parseUsage: `promptTokenCount` already includes the cache hits
    /// (`cachedContentTokenCount`), and the output is the candidates' tokens plus the thoughts'.
    static func usage(_ raw: Any?) -> ModelTokenUsage? {
        guard let report = raw as? [String: Any], let input = ModelEventStream.count(report["promptTokenCount"]) else { return nil }
        let candidates = ModelEventStream.count(report["candidatesTokenCount"])
        let thoughts = ModelEventStream.count(report["thoughtsTokenCount"])
        let output: Int? = candidates == nil && thoughts == nil ? nil : (candidates ?? 0) + (thoughts ?? 0)
        let cached = ModelEventStream.count(report["cachedContentTokenCount"])
        return ModelTokenUsage(inputTokens: input, outputTokens: output, totalTokens: ModelEventStream.count(report["totalTokenCount"]),
                               cachedInputTokens: cached.flatMap { $0 <= input ? $0 : nil }, reasoningTokens: thoughts)
    }

    /// A refused request (Play ModelHttp.geminiError) by its status, the error's `status` and a few words;
    /// the body never leaves this function. A key Google calls invalid (HTTP 400, API_KEY_INVALID) reads
    /// as a refused key, as the Play build's model list reads it.
    static func failure(status: Int, body: Data) -> Error {
        failure(status: status, error: ModelEventStream.object(body)?["error"] as? [String: Any],
                text: String(decoding: body, as: UTF8.self))
    }

    /// An `error` object inside the stream; its code is the HTTP status the same error has.
    static func streamFailure(_ error: [String: Any]) -> Error {
        guard let code = ModelEventStream.count(error["code"]), (400...599).contains(code) else { return HTTPChatModelError.invalidResponse }
        let text = (try? JSONSerialization.data(withJSONObject: error)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return failure(status: code, error: error, text: text)
    }

    private static func failure(status: Int, error: [String: Any]?, text: String) -> Error {
        let state = (error?["status"] as? String) ?? ""
        let words = ((error?["message"] as? String) ?? text).lowercased()
        switch status {
        case 401, 403: return HTTPChatModelError.httpStatus(status)
        case 400 where text.contains("API_KEY_INVALID") || text.contains("API key not valid"): return HTTPChatModelError.httpStatus(401)
        case _ where status == 429 || state == "RESOURCE_EXHAUSTED": return HTTPChatModelError.httpStatus(429)
        case 404: return HTTPChatModelError.httpStatus(404)
        case _ where status == 413 || (status == 400 && words.contains("token")
                                       && (words.contains("exceed") || words.contains("too long") || words.contains("maximum"))):
            return ModelAccountError.contextTooLong
        default: return HTTPChatModelError.httpStatus(status)
        }
    }
}

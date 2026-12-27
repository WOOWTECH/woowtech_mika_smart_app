import Foundation

/// Anthropic's Messages interface, as the Play build's AnthropicModel calls it (core/model/AnthropicModel.kt):
/// `POST {base}/v1/messages` with `x-api-key` and `anthropic-version: 2023-06-01`, always streamed. All the
/// system messages go in one `system` text; adjacent messages of one role are joined, since Messages wants
/// user and assistant turns in turn; images go as base64 blocks. The system text and the conversation up to
/// the last user message are marked for the prompt cache, so the next request that starts the same way reads
/// them from it. `max_tokens` is required: always 16,000 (owner, 11/29), which also leaves adaptive thinking
/// room to answer; a configuration's shorter limit is not sent, as on Responses.
///
/// No chat path sends tools, so there are no `tool_use` blocks, and thinking is never replayed: its blocks
/// and signatures are read past, never shown or kept.
enum AnthropicMessages {
    static let version = "2023-06-01"
    static let maximumOutputTokens = 16_000

    enum Wire: ModelEventStreamWire {
        typealias Parser = EventParser

        static func request(messages: [ModelMessage], configuration: ModelConfiguration, apiKey: String) throws -> URLRequest {
            let model = configuration.model.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !model.isEmpty else { throw HTTPChatModelError.invalidConfiguration }
            var request = try AnthropicMessages.urlRequest(configuration: configuration, apiKey: apiKey)
            request.httpBody = try AnthropicMessages.body(model: model, messages: messages, vision: configuration.vision,
                                                          reasoningEffort: configuration.reasoningEffort,
                                                          thinkingTypes: configuration.thinkingTypes)
            return request
        }

        static func failure(status: Int, body: Data) -> Error { AnthropicMessages.failure(status: status, body: body) }
    }

    /// `POST {base}/v1/messages`. Like HTTPChatModelClient: HTTPS, or HTTP to this device or the local
    /// network, with nothing a key could leak through; only a custom service saved without a key sends none.
    /// The provider's session header goes first, so it can never replace the key's.
    static func urlRequest(configuration: ModelConfiguration, apiKey: String) throws -> URLRequest {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard configuration.account == nil, !key.isEmpty || !configuration.requiresKey,
              !apiKey.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              configuration.sessionHeader.map({ ModelSessionHeader.isAllowed(name: $0.name, value: $0.value) }) ?? true,
              var parts = URLComponents(url: configuration.baseURL, resolvingAgainstBaseURL: false),
              ModelTransportPolicy.allowsScheme(of: configuration.baseURL), let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else {
            throw HTTPChatModelError.invalidConfiguration
        }
        var path = parts.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        parts.percentEncodedPath = path + "/v1/messages"
        guard let endpoint = parts.url else { throw HTTPChatModelError.invalidConfiguration }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        if let header = configuration.sessionHeader { request.setValue(header.value, forHTTPHeaderField: header.name) }
        if !key.isEmpty { request.setValue(key, forHTTPHeaderField: "x-api-key") }
        request.setValue(version, forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("WoowAssistant/0.1", forHTTPHeaderField: "User-Agent")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        return request
    }

    /// The request body (Play AnthropicModel.request). `reasoningEffort` is the role's 思考強度: `none`
    /// turns thinking off, another level turns on adaptive thinking at that effort; nil sends neither,
    /// and the server's default applies. A thinking type the model's list says it does not accept
    /// (`thinkingTypes`) is not sent either.
    static func body(model: String, messages: [ModelMessage], vision: ModelVisionCapability,
                     reasoningEffort: String?, thinkingTypes: [String]?) throws -> Data {
        let attached = try ModelRequestAttachments.check(model: model, messages: messages, vision: vision)
        var turns: [(role: String, blocks: [[String: Any]])] = []
        for message in messages where message.role != "system" {
            let role = message.role == "assistant" ? "assistant" : "user"
            let blocks: [[String: Any]] = role == "user" ? userBlocks(message)
                : ModelRequestAttachments.hasText(message.content) ? [["type": "text", "text": message.content]] : []
            guard !blocks.isEmpty else { continue }
            if turns.last?.role == role { turns[turns.count - 1].blocks += blocks } else { turns.append((role, blocks)) }
        }
        // Cached up to the last user message; a reply is never marked.
        if let last = turns.lastIndex(where: { $0.role == "user" }), var block = turns[last].blocks.last {
            block["cache_control"] = ["type": "ephemeral"]
            turns[last].blocks[turns[last].blocks.count - 1] = block
        }
        var body: [String: Any] = ["model": model, "max_tokens": maximumOutputTokens, "stream": true,
                                   "messages": turns.map { ["role": $0.role, "content": $0.blocks] as [String: Any] }]
        let system = ModelRequestAttachments.systemText(messages)
        if !system.isEmpty { body["system"] = [["type": "text", "text": system, "cache_control": ["type": "ephemeral"]] as [String: Any]] }
        if let effort = reasoningEffort.flatMap({ $0.isEmpty ? nil : $0 }) {
            let type = effort == "none" ? "disabled" : "adaptive"
            if thinkingTypes?.contains(type) ?? true {
                if type == "disabled" {
                    body["thinking"] = ["type": "disabled"]
                } else {
                    body["thinking"] = ["type": "adaptive", "display": "summarized"]
                    body["output_config"] = ["effort": effort]
                }
            }
        }
        let data = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])
        try ModelRequestAttachments.checkSize(data, attached: attached)
        return data
    }

    /// The prompt's text first, then each attachment in the order shown; an image after its name.
    private static func userBlocks(_ message: ModelMessage) -> [[String: Any]] {
        var blocks: [[String: Any]] = []
        if ModelRequestAttachments.hasText(message.content) { blocks.append(["type": "text", "text": message.content]) }
        for attachment in message.attachments {
            switch attachment.payload {
            case .text(let text):
                blocks.append(["type": "text", "text": ModelRequestAttachments.heading(attachment.label) + text])
            case .image(let data, let mime):
                if let label = attachment.label { blocks.append(["type": "text", "text": ModelRequestAttachments.imageLabel(label)]) }
                blocks.append(["type": "image", "source": ["type": "base64", "media_type": mime, "data": data.base64EncodedString()]])
            }
        }
        return blocks
    }

    /// Reads the Messages event stream (Play AnthropicStream): `message_start` carries the input usage,
    /// `content_block_delta` the text as it comes (`text_delta`; thinking and signature deltas are no
    /// text), `message_delta` the stop reason and the usage so far, `message_stop` the end, and `error` a
    /// failure. A stream that stops after `message_delta` gave the stop reason still counts, since every
    /// block is in by then; without either it was cut off.
    struct EventParser: ModelEventParser {
        private var counters: [String: Int] = [:]
        private var reason: String?
        private var stopped = false
        private var receivedText = false
        private var wholeText = ""
        private(set) var ended = false

        init() {}

        mutating func event(_ data: String) throws -> String? {
            guard !ended, data != "[DONE]" else { return nil }
            guard let root = ModelEventStream.object(Data(data.utf8)) else { throw HTTPChatModelError.invalidResponse }
            switch root["type"] as? String {
            case "message_start":
                merge((root["message"] as? [String: Any])?["usage"])
            case "content_block_start":
                let block = root["content_block"] as? [String: Any]
                guard block?["type"] as? String == "text", let text = block?["text"] as? String, !text.isEmpty else { return nil }
                receivedText = true
                return text
            case "content_block_delta":
                let delta = root["delta"] as? [String: Any]
                guard delta?["type"] as? String == "text_delta", let text = delta?["text"] as? String, !text.isEmpty else { return nil }
                receivedText = true
                return text
            case "message_delta":
                if let next = (root["delta"] as? [String: Any])?["stop_reason"] as? String { reason = next }
                // Running totals: a counter given here replaces message_start's; the others stay.
                merge(root["usage"])
            case "message_stop":
                stopped = true
                ended = true
            case "error":
                throw AnthropicMessages.streamFailure(root["error"] as? [String: Any])
            default:
                break
            }
            return nil
        }

        /// A whole message object instead of a stream.
        mutating func whole(_ data: Data) throws {
            guard let root = ModelEventStream.object(data) else { throw HTTPChatModelError.invalidResponse }
            if root["type"] as? String == "error" { throw AnthropicMessages.streamFailure(root["error"] as? [String: Any]) }
            guard let content = root["content"] as? [Any] else { throw HTTPChatModelError.invalidResponse }
            for case let block as [String: Any] in content where block["type"] as? String == "text" {
                wholeText += (block["text"] as? String) ?? ""
            }
            reason = root["stop_reason"] as? String
            merge(root["usage"])
            stopped = true
            ended = true
        }

        func outcome() -> ModelStreamOutcome {
            guard stopped || reason != nil else { return ModelStreamOutcome(unstreamed: "", end: .cut, usage: nil) }
            let hasText = receivedText || !wholeText.isEmpty
            let end: ModelStreamEnd
            switch reason {
            case nil, "end_turn", "stop_sequence": end = hasText ? .complete : .empty
            // The output limit, or a full context window, cut the reply.
            case "max_tokens", "model_context_window_exceeded": end = .truncated
            case "refusal": end = .refused
            // tool_use and pause_turn come with tools, which this app never sends.
            default: end = .incomplete
            }
            return ModelStreamOutcome(unstreamed: receivedText ? "" : wholeText, end: end,
                                      usage: end == .complete ? AnthropicMessages.usage(counters) : nil)
        }

        private mutating func merge(_ raw: Any?) {
            guard let usage = raw as? [String: Any] else { return }
            for key in ["input_tokens", "output_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"] {
                if let value = ModelEventStream.count(usage[key]) { counters[key] = value }
            }
        }
    }

    /// Play AnthropicModel.parseUsage: `input_tokens` leaves the cache out, so the input is it plus the
    /// cache reads and writes, and the reads are its cached part. Output includes thinking, which is not
    /// reported apart. Nothing without an input count.
    static func usage(_ counters: [String: Int]) -> ModelTokenUsage? {
        guard let input = counters["input_tokens"] else { return nil }
        let read = counters["cache_read_input_tokens"]
        return ModelTokenUsage(inputTokens: input + (read ?? 0) + (counters["cache_creation_input_tokens"] ?? 0),
                               outputTokens: counters["output_tokens"], cachedInputTokens: read)
    }

    /// A refused request (Play AnthropicModel.mapError) by its status and the few words Android looks for;
    /// the body never leaves this function. A context that is too long and a low credit balance read the
    /// way the chat already words them.
    static func failure(status: Int, body: Data) -> Error {
        let text = String(decoding: body, as: UTF8.self)
        switch status {
        case 401, 403: return HTTPChatModelError.httpStatus(status)
        case _ where status == 402 || text.contains("credit balance is too low"): return HTTPChatModelError.httpStatus(402)
        case 429: return HTTPChatModelError.httpStatus(429)
        case _ where status == 413 || text.contains("prompt is too long") || (status == 400 && ModelContextOverflow.says(text)):
            return ModelAccountError.contextTooLong
        case 404: return HTTPChatModelError.httpStatus(404)
        case _ where status == 529 || text.contains("overloaded_error"): return HTTPChatModelError.httpStatus(529)
        default: return HTTPChatModelError.httpStatus(status)
        }
    }

    /// An `error` event, by its type, read as the HTTP status Anthropic gives the same error, so an
    /// overloaded server mid-reply reads like one that refused the request (Android says only that the
    /// reply could not be read). An unknown type is an unreadable reply.
    static func streamFailure(_ error: [String: Any]?) -> Error {
        switch error?["type"] as? String {
        case "overloaded_error": return HTTPChatModelError.httpStatus(529)
        case "api_error": return HTTPChatModelError.httpStatus(500)
        case "rate_limit_error": return HTTPChatModelError.httpStatus(429)
        case "authentication_error": return HTTPChatModelError.httpStatus(401)
        case "permission_error": return HTTPChatModelError.httpStatus(403)
        case "not_found_error": return HTTPChatModelError.httpStatus(404)
        case "billing_error": return HTTPChatModelError.httpStatus(402)
        case "request_too_large": return ModelAccountError.contextTooLong
        default: return HTTPChatModelError.invalidResponse
        }
    }
}

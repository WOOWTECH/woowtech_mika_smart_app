import Foundation

/// The model lists of the API-key interfaces besides chat/completions (Play ModelCatalog): Anthropic's
/// `GET {base}/v1/models` and Gemini's `GET {base}/v1beta/models`, both a page at a time and at most ten
/// pages; an OpenAI Responses provider's `GET {base}/models` with its key as a Bearer token, read the way
/// Android reads any OpenAI-compatible list. The failures are AccountModelList's, so the settings word
/// them the same way.
public enum ModelCatalog {
    /// One model as its list described it; nil (and an empty name) when the list did not say.
    struct Entry: Equatable {
        var id: String
        var displayName = ""
        var contextTokens: Int?
        var vision: Bool?
        var tools: Bool?
        var reasoning: Bool?
        var reasoningEfforts: [String]?
        var thinkingTypes: [String]?
        var chat: Bool?

        init(id: String) { self.id = id }

        var listed: ListedModel {
            ListedModel(id: id, contextTokens: contextTokens, vision: vision, tools: tools,
                        displayName: displayName.isEmpty ? nil : displayName, chat: chat, reasoning: reasoning,
                        reasoningEfforts: reasoningEfforts, thinkingTypes: thinkingTypes)
        }
    }

    /// No server may keep sending a next page.
    static let maximumPages = 10
    /// Anthropic writes its efforts in name order; they are offered from light to deep, unknown ones last.
    static let effortOrder = ["low", "medium", "high", "xhigh", "max"]
    /// A list's `type`: a chat model, or one for something else (vectors, ranking, pictures, speech, moderation).
    static let chatTypes: Set<String> = ["chat", "llm", "language", "text", "vlm", "code"]
    static let otherTypes: Set<String> = ["embedding", "embeddings", "rerank", "reranker", "image", "images", "video", "audio",
                                          "tts", "stt", "asr", "speech", "transcription", "moderation"]

    /// The list of a provider's interface (Play ProviderStore.listAvailable): Messages and generateContent
    /// list their own way, Responses at `{base}/models` with the key; chat/completions keeps AccountModelList's
    /// reading. `headers`: the provider's session header.
    public static func fetch(api: ModelAPI, base: URL, apiKey: String, headers: [String: String] = [:],
                             http: any AccountHTTP = URLSessionAccountHTTP.shared) async throws -> [ListedModel] {
        switch api {
        case .anthropicMessages: return try await anthropic(base: base, apiKey: apiKey, headers: headers, http: http)
        case .geminiGenerateContent: return try await gemini(base: base, apiKey: apiKey, headers: headers, http: http)
        case .responses: return try await openAI(base: base, apiKey: apiKey, headers: headers, http: http)
        case .chatCompletions: return try await AccountModelList.fetch(base: base, accessToken: apiKey, headers: headers, http: http)
        }
    }

    public static func anthropic(base: URL, apiKey: String, headers: [String: String] = [:],
                                 http: any AccountHTTP = URLSessionAccountHTTP.shared) async throws -> [ListedModel] {
        listed(try await anthropicEntries(base: base, apiKey: apiKey, headers: headers, http: http))
    }

    public static func gemini(base: URL, apiKey: String, headers: [String: String] = [:],
                              http: any AccountHTTP = URLSessionAccountHTTP.shared) async throws -> [ListedModel] {
        listed(try await geminiEntries(base: base, apiKey: apiKey, headers: headers, http: http))
    }

    /// An empty key sends no Authorization: a custom service saved without one.
    public static func openAI(base: URL, apiKey: String, headers: [String: String] = [:],
                              http: any AccountHTTP = URLSessionAccountHTTP.shared) async throws -> [ListedModel] {
        listed(try await openAIEntries(base: base, apiKey: apiKey, headers: headers, http: http))
    }

    // MARK: Pages

    /// Pages by `after_id` while `has_more` (Play ModelCatalog.anthropic).
    static func anthropicEntries(base: URL, apiKey: String, headers: [String: String],
                                 http: any AccountHTTP) async throws -> [Entry] {
        var entries: [Entry] = []
        var after: String?
        for _ in 0..<maximumPages {
            var query = [("limit", "1000")]
            if let after { query.append(("after_id", after)) }
            var request = try listRequest(base: base, path: "/v1/models", query: query, headers: headers)
            if !apiKey.isEmpty { request.setValue(apiKey, forHTTPHeaderField: "x-api-key") }
            request.setValue(AnthropicMessages.version, forHTTPHeaderField: "anthropic-version")
            let root = try await page(request, http: http)
            guard let data = root["data"] as? [Any] else { throw AccountModelList.Failure.unreadable }
            entries += data.compactMap { ($0 as? [String: Any]).flatMap(anthropicEntry) }
            guard flag(root["has_more"]) == true, let next = root["last_id"] as? String, !next.isEmpty else { break }
            after = next
        }
        return entries
    }

    /// Pages by `pageToken` while there is a `nextPageToken` (Play ModelCatalog.gemini). A page without
    /// `models` lists none.
    static func geminiEntries(base: URL, apiKey: String, headers: [String: String],
                              http: any AccountHTTP) async throws -> [Entry] {
        var entries: [Entry] = []
        var token: String?
        for _ in 0..<maximumPages {
            var query = [("pageSize", "1000")]
            if let token { query.append(("pageToken", token)) }
            var request = try listRequest(base: base, path: "/v1beta/models", query: query, headers: headers)
            if !apiKey.isEmpty { request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key") }
            let root = try await page(request, http: http)
            entries += ((root["models"] as? [Any]) ?? []).compactMap { ($0 as? [String: Any]).flatMap(geminiEntry) }
            guard let next = root["nextPageToken"] as? String, !next.isEmpty else { break }
            token = next
        }
        return entries
    }

    /// One page (Play ModelCatalog.openAiCompat), with `data` or a plan's `models` table.
    static func openAIEntries(base: URL, apiKey: String, headers: [String: String],
                              http: any AccountHTTP) async throws -> [Entry] {
        let root = try await page(AccountModelList.request(base: base, accessToken: apiKey, headers: headers), http: http)
        guard let data = (root["data"] ?? root["models"]) as? [Any] else { throw AccountModelList.Failure.unreadable }
        return data.compactMap { ($0 as? [String: Any]).flatMap(openAIEntry) }
    }

    /// `GET {base}{path}?{query}` with the provider's session header; the key's header is the caller's.
    /// Query values are encoded down to the unreserved characters: a page token's `+` must not read as a space.
    private static func listRequest(base: URL, path: String, query: [(String, String)],
                                    headers: [String: String]) throws -> URLRequest {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard var parts = URLComponents(url: base, resolvingAgainstBaseURL: false), parts.host?.isEmpty == false else {
            throw AccountModelList.Failure.network
        }
        var prefix = parts.percentEncodedPath
        while prefix.hasSuffix("/") { prefix.removeLast() }
        parts.percentEncodedPath = prefix + path
        parts.percentEncodedQuery = query.map { item in
            item.0 + "=" + (item.1.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "")
        }.joined(separator: "&")
        guard let url = parts.url else { throw AccountModelList.Failure.network }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = "GET"
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("WoowAssistant/0.1", forHTTPHeaderField: "User-Agent")
        return request
    }

    /// A 2xx answer's JSON object; a refusal as AccountModelList reads it (401 and 403, Gemini's invalid
    /// key, quota, 429, no list at this address, other statuses).
    private static func page(_ request: URLRequest, http: any AccountHTTP) async throws -> [String: Any] {
        // The key never goes where the chat would not send it (C3): a provider saved while local-network HTTP was
        // allowed lists nothing in the App Store app, with no request sent.
        guard let url = request.url, ModelTransportPolicy.allowsScheme(of: url) else { throw AccountModelList.Failure.network }
        let answer: (status: Int, body: Data)
        do { answer = try await http.send(request) }
        catch {
            try Task.checkCancellation()
            throw AccountModelList.Failure.unanswered(error, url: url)
        }
        guard (200..<300).contains(answer.status) else { throw AccountModelList.failure(status: answer.status, body: answer.body) }
        guard let root = ModelEventStream.object(answer.body) else { throw AccountModelList.Failure.unreadable }
        return root
    }

    /// The models in the server's order, each once and within the document's bounds (AccountModelList.fetch).
    static func listed(_ entries: [Entry]) -> [ListedModel] {
        var seen = Set<String>()
        let kept = entries.filter { ModelProviderAddress.isModelName($0.id) && seen.insert($0.id).inserted }
        return kept.prefix(ModelProvidersDocument.maximumListedModels).map(\.listed)
    }

    // MARK: Entries

    /// Play anthropicModel: `max_input_tokens` is the context; `capabilities.image_input` and
    /// `capabilities.thinking` say whether it sees images and thinks; `capabilities.thinking.types` the
    /// ways it accepts to think, and with `capabilities.effort` its levels. Nothing about tools.
    static func anthropicEntry(_ object: [String: Any]) -> Entry? {
        guard let id = object["id"] as? String, !id.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let capabilities = object["capabilities"] as? [String: Any]
        let thinking = capabilities?["thinking"] as? [String: Any]
        let types = (thinking?["types"] as? [String: Any]).map(supportedKeys)
        var entry = Entry(id: id)
        entry.displayName = (object["display_name"] as? String) ?? ""
        entry.vision = flag((capabilities?["image_input"] as? [String: Any])?["supported"])
        entry.contextTokens = positive(object["max_input_tokens"])
        entry.reasoning = flag(thinking?["supported"])
        entry.thinkingTypes = types
        entry.reasoningEfforts = types.map { anthropicEfforts(capabilities?["effort"] as? [String: Any], types: $0) }
        return entry
    }

    /// Play anthropicEfforts: levels only for a model that takes adaptive thinking (the level goes in
    /// `output_config.effort`), the ones `capabilities.effort` marks supported, light to deep, after
    /// `none` when it can also turn thinking off. One that thinks only on a token budget has none.
    static func anthropicEfforts(_ effort: [String: Any]?, types: [String]) -> [String] {
        guard let effort, flag(effort["supported"]) == true, types.contains("adaptive") else { return [] }
        func rank(_ level: String) -> Int { effortOrder.firstIndex(of: level) ?? effortOrder.count }
        let levels = supportedKeys(effort).sorted { rank($0) == rank($1) ? $0 < $1 : rank($0) < rank($1) }
        guard !levels.isEmpty else { return [] }
        return (types.contains("disabled") ? ["none"] : []) + levels
    }

    /// The keys of `{"a":{"supported":true},"b":{"supported":false},"supported":true}` marked supported
    /// (`[a]`), in name order: a parsed JSON object keeps no order.
    static func supportedKeys(_ object: [String: Any]) -> [String] {
        object.keys.filter { flag((object[$0] as? [String: Any])?["supported"]) == true }.sorted()
    }

    /// Play geminiModel: `models/` is not part of the name; only models that can `generateContent`;
    /// `inputTokenLimit` is the context and `thinking` whether it thinks. Nothing about tools, images or levels.
    static func geminiEntry(_ object: [String: Any]) -> Entry? {
        guard var id = object["name"] as? String else { return nil }
        if id.hasPrefix("models/") { id.removeFirst("models/".count) }
        guard !id.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        if let methods = strings(object["supportedGenerationMethods"]), !methods.contains("generateContent") { return nil }
        var entry = Entry(id: id)
        entry.displayName = (object["displayName"] as? String) ?? ""
        entry.contextTokens = positive(object["inputTokenLimit"])
        entry.reasoning = flag(object["thinking"])
        return entry
    }

    /// Play openAiModel: a plan's table keeps only `visibility: list` and names models in `slug`; the
    /// inputs, outputs, tool calls, context, reasoning and its levels in any of the places the services
    /// put them; `type` (or outputs without text) says it is not a chat model.
    static func openAIEntry(_ object: [String: Any]) -> Entry? {
        if let visibility = object["visibility"] as? String, visibility != "list" { return nil }
        guard let id = (object["id"] as? String) ?? (object["slug"] as? String),
              !id.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let architecture = object["architecture"] as? [String: Any]
        let modalities = object["modalities"] as? [String: Any]
        let capabilities = object["capabilities"] as? [String: Any]
        let reasoningCapability = capabilities?["reasoning"] as? [String: Any]
        let modality = architecture?["modality"] as? String
        let parameters = strings(object["supported_parameters"])
        let levels = (object["supported_reasoning_levels"] ?? reasoningCapability?["effort"]) as? [Any]
        let outputs = strings(architecture?["output_modalities"] ?? modalities?["output"])
            ?? modality.flatMap { text in text.range(of: "->").map { text[$0.upperBound...].components(separatedBy: "+") } }
        var entry = Entry(id: id)
        entry.displayName = (object["name"] as? String) ?? (object["display_name"] as? String) ?? ""
        let inputs = strings(architecture?["input_modalities"])
        let listedInputs = strings(modalities?["input"] ?? object["input_modalities"])
        entry.tools = said(parameters.map { $0.contains("tools") }, flag((capabilities?["tools"] as? [String: Any])?["supported"]),
                           flag(capabilities?["function_calling"]), flag(capabilities?["tool_calls"]))
        entry.vision = said(inputs.map { $0.contains("image") },
                            listedInputs.map { list in list.contains { $0 == "image" || $0.hasPrefix("image/") } },
                            modality.map { ($0.components(separatedBy: "->").first ?? $0).contains("image") },
                            flag(object["supports_image_in"]), flag(capabilities?["vision"]))
        entry.contextTokens = said(positive(object["context_length"]), positive(object["context_window"]),
                                   positive(object["max_context_length"]), positive((object["limit"] as? [String: Any])?["context"]))
        entry.reasoning = said(parameters.map { $0.contains("reasoning") || $0.contains("include_reasoning") },
                               flag(reasoningCapability?["supported"]), flag(object["supports_reasoning"]), levels.map { !$0.isEmpty })
        entry.reasoningEfforts = levels.map { list in
            var names: [String] = []
            for level in list {
                let raw = ((level as? [String: Any])?["effort"] ?? level) as? String
                if let name = raw?.trimmingCharacters(in: .whitespaces), !name.isEmpty, !names.contains(name) { names.append(name) }
            }
            return names
        }
        switch (object["type"] as? String)?.lowercased() {
        case .some(let type) where chatTypes.contains(type): entry.chat = true
        case .some(let type) where otherTypes.contains(type): entry.chat = false
        // A model that only makes pictures or sound is no chat model; one that writes text says nothing more.
        default: entry.chat = outputs.flatMap { $0.contains("text") ? nil : false }
        }
        return entry
    }

    // MARK: JSON values

    /// The first place that says it, in Android's order of places.
    private static func said<T>(_ values: T?...) -> T? { values.lazy.compactMap { $0 }.first }

    /// A JSON true or false; not a number.
    private static func flag(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    /// A positive JSON integer that fits 32 bits (kotlinx `intOrNull`, then above zero).
    private static func positive(_ value: Any?) -> Int? {
        guard let number = ChatGPTSignIn.int64(value), number > 0, number <= Int64(Int32.max) else { return nil }
        return Int(number)
    }

    private static func strings(_ value: Any?) -> [String]? {
        (value as? [Any]).map { $0.compactMap { $0 as? String } }
    }
}

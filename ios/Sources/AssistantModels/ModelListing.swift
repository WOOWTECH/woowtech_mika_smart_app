import Foundation

/// An API-key provider's model list, by the interface its kind speaks (Android
/// ProviderStore.listAvailable): OpenAI-compatible and Responses providers answer
/// `GET {base}/models` with the key (AccountModelList). Anthropic and Gemini list
/// their own way (Android ModelCatalog.anthropic and .gemini), which iOS cannot ask
/// yet: canList says no, so nothing is sent and no empty list is remembered.
public enum ModelListing {
    /// Whether iOS can list this kind's models with a key; never an account's.
    public static func canList(_ kind: ModelProviderKind) -> Bool {
        guard kind.account == nil else { return false }
        switch kind.api {
        case .chatCompletions, .responses: return true
        case .anthropicMessages, .geminiGenerateContent: return false
        }
    }

    /// The listed models, in the server's order. `headers`: the provider's session
    /// header; an empty key sends no Authorization (a custom service saved without one).
    public static func fetch(kind: ModelProviderKind, base: URL, key: String, headers: [String: String] = [:],
                             http: any AccountHTTP = URLSessionAccountHTTP.shared) async throws -> [ListedModel] {
        guard canList(kind) else { throw AccountModelList.Failure.notSupported }
        return try await AccountModelList.fetch(base: base, accessToken: key, headers: headers, http: http)
    }
}

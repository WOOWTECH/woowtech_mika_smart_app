import Foundation

/// How iOS talks to a provider (Android ProviderConfig.Kind). API-key
/// providers speak OpenAI-compatible chat/completions, Anthropic Messages,
/// Gemini generateContent or OpenAI Responses; the two account sign-ins speak
/// their own Responses interface (Android Kind.ChatGpt and Kind.Xai). A
/// document saved before a kind existed never holds it and reads unchanged.
public enum ModelProviderKind: String, Codable, Sendable {
    case openAICompatible
    /// An Anthropic Messages API key (Android Kind.Anthropic).
    case anthropic
    /// A Gemini generateContent API key (Android Kind.Gemini).
    case gemini
    /// An OpenAI Responses API key (Android Kind.OpenAiResponses): the OpenAI preset.
    case openAIResponses
    /// Signed in with a ChatGPT account: the credential is the whole sign-in
    /// (ChatGPTSession) in the provider's Keychain item, never an API key.
    case chatGPTAccount
    /// Signed in with an xAI / Grok subscription (XAISession), likewise.
    case xaiAccount

    /// The sign-in behind this provider; nil for an API-key provider.
    public var account: ModelAccountKind? {
        switch self {
        case .openAICompatible, .anthropic, .gemini, .openAIResponses: return nil
        case .chatGPTAccount: return .chatGPT
        case .xaiAccount: return .xai
        }
    }

    /// The interfaces 自訂 offers under 「介面」, in Android's order (Kind.withApiKey).
    public static let withAPIKey: [ModelProviderKind] = [.openAICompatible, .anthropic, .gemini, .openAIResponses]

    /// The interface its requests speak (Android Kind.protocol): both account
    /// sign-ins speak Responses.
    public var api: ModelAPI {
        switch self {
        case .openAICompatible: return .chatCompletions
        case .anthropic: return .anthropicMessages
        case .gemini: return .geminiGenerateContent
        case .openAIResponses, .chatGPTAccount, .xaiAccount: return .responses
        }
    }
}

/// One entry of a provider's model list, keeping only the parsed fields
/// (OpenRouter lists hundreds). Nil means the list did not say, and is not
/// written, so a list saved before a field existed reads and writes unchanged.
public struct ListedModel: Codable, Equatable, Sendable {
    public let id: String
    public let contextTokens: Int?
    public let vision: Bool?
    public let tools: Bool?
    /// The list's own name for it (Android ListedModel.displayName).
    public let displayName: String?
    /// Whether the list says it is a chat model (Android ListedModel.chat):
    /// false for embedding, speech, image and other models.
    public let chat: Bool?
    /// Whether the list says it reasons (Android ListedModel.reasoning).
    public let reasoning: Bool?
    /// The 思考強度 levels the list gives, in its order (Android
    /// ListedModel.reasoningEfforts); empty means it has none to choose.
    public let reasoningEfforts: [String]?
    /// The thinking types the list says it accepts (Android
    /// ListedModel.thinkingTypes: Anthropic's adaptive, enabled, disabled).
    public let thinkingTypes: [String]?

    public init(id: String, contextTokens: Int? = nil, vision: Bool? = nil, tools: Bool? = nil,
                displayName: String? = nil, chat: Bool? = nil, reasoning: Bool? = nil,
                reasoningEfforts: [String]? = nil, thinkingTypes: [String]? = nil) {
        self.id = id; self.contextTokens = contextTokens; self.vision = vision; self.tools = tools
        self.displayName = displayName; self.chat = chat; self.reasoning = reasoning
        self.reasoningEfforts = reasoningEfforts; self.thinkingTypes = thinkingTypes
    }
}

/// A model's 上下文與壓縮 settings (Android ModelContextSettings): nil is the
/// automatic value.
public struct ModelContextSettings: Codable, Equatable, Sendable {
    /// The context window, in tokens.
    public var windowTokens: Int?
    /// Where compression starts, in tokens.
    public var triggerTokens: Int?

    public init(windowTokens: Int? = nil, triggerTokens: Int? = nil) {
        self.windowTokens = windowTokens; self.triggerTokens = triggerTokens
    }
}

/// Where an API-key provider's key came from when the user did not type it
/// (Android Provider.signIn): OpenRouter's sign-in hands over a key of the
/// user's own. Nil is a typed key.
public enum ModelKeySource: String, Codable, Sendable {
    case openRouter
}

/// One connected provider, as on Android (settings/ProviderStore.kt Provider).
/// Its key lives in the Keychain under `credentialAccount`, never here.
public struct ModelProvider: Codable, Equatable, Identifiable, Sendable {
    /// Stable. The provider imported from the single v1 setting takes that
    /// setting's Keychain account UUID, so its saved conversations still match.
    public let id: UUID
    public var name: String
    public let kind: ModelProviderKind
    /// Fixed once created: the key is only ever sent to this address.
    public let baseURL: URL
    /// The Keychain account holding the key; a replaced key gets a new one.
    /// Nil: no key, which only a custom OpenAI-compatible service may have.
    public var credentialAccount: UUID?
    /// The last model list: nil before listing, empty when the provider has none.
    public var models: [ListedModel]?
    /// A header this provider requires on every request (OpenCode Go:
    /// x-opencode-session); nil sends none.
    public var sessionHeader: String?
    /// Models a test call answered.
    public var verifiedModels: Set<String>
    /// Model names the user typed rather than picked from a list.
    public var typedModels: Set<String>
    /// Saved without listing models or a test call.
    public var savedUntested: Bool
    /// The user's "能看圖" answer per model name; it outranks the list.
    public var visionOverrides: [String: Bool]
    /// The user's 上下文與壓縮 settings per model name (Android
    /// Provider.contextSettings); a model without an entry is automatic.
    public var contextSettings: [String: ModelContextSettings]
    /// Where the key came from when the user did not type it (Android
    /// Provider.signIn); nil for a typed key.
    public var signIn: ModelKeySource?

    public init(id: UUID = UUID(), name: String, kind: ModelProviderKind = .openAICompatible, baseURL: URL,
                credentialAccount: UUID?, models: [ListedModel]? = nil, sessionHeader: String? = nil,
                verifiedModels: Set<String> = [], typedModels: Set<String> = [], savedUntested: Bool = false,
                visionOverrides: [String: Bool] = [:], contextSettings: [String: ModelContextSettings] = [:],
                signIn: ModelKeySource? = nil) {
        self.id = id; self.name = name; self.kind = kind; self.baseURL = baseURL
        self.credentialAccount = credentialAccount; self.models = models; self.sessionHeader = sessionHeader
        self.verifiedModels = verifiedModels; self.typedModels = typedModels
        self.savedUntested = savedUntested; self.visionOverrides = visionOverrides
        self.contextSettings = contextSettings; self.signIn = signIn
    }

    /// scheme://host[:port]: where content and the key go.
    public var origin: String { ModelProviderAddress.origin(of: baseURL) }

    /// The account route a request to one of this provider's models carries;
    /// nil for an API-key provider.
    public var accountRoute: ModelAccountRoute? {
        kind.account.map { ModelAccountRoute(kind: $0, providerID: id) }
    }

    func validate() throws {
        let named = verifiedModels.union(typedModels).union(visionOverrides.keys).union(contextSettings.keys)
        // An account's tokens only ever go to its own interface, and its sign-in has an item.
        if let account = kind.account {
            guard ModelProviderAddress.normalized(baseURL) == ModelProviderAddress.normalized(account.apiBase),
                  credentialAccount != nil, sessionHeader == nil else { throw ModelProvidersError.invalidDocument }
        }
        guard ModelProviderAddress.isValid(baseURL),
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name.count <= 256, name.utf8.count <= 1024,
              !name.unicodeScalars.contains(where: { [set = CharacterSet.controlCharacters.union(.newlines)] scalar in set.contains(scalar) }),
              sessionHeader.map({ ModelSessionHeader.isAllowed(name: $0, value: "-") }) ?? true,
              (models?.count ?? 0) <= ModelProvidersDocument.maximumListedModels,
              models?.allSatisfy({ ModelProviderAddress.isModelName($0.id) && ($0.contextTokens ?? 1) > 0 }) ?? true,
              [verifiedModels.count, typedModels.count, visionOverrides.count, contextSettings.count]
                  .allSatisfy({ $0 <= ModelProvidersDocument.maximumNamedModels }),
              named.allSatisfy(ModelProviderAddress.isModelName),
              contextSettings.values.allSatisfy({ ($0.windowTokens ?? 1) > 0 && ($0.triggerTokens ?? 1) > 0 })
        else { throw ModelProvidersError.invalidDocument }
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, kind, baseURL, credentialAccount, models, sessionHeader
        case verifiedModels, typedModels, savedUntested, visionOverrides, contextSettings, signIn
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(UUID.self, forKey: .id), name: try c.decode(String.self, forKey: .name),
                  kind: try c.decode(ModelProviderKind.self, forKey: .kind),
                  baseURL: try c.decode(URL.self, forKey: .baseURL),
                  credentialAccount: try c.decodeIfPresent(UUID.self, forKey: .credentialAccount),
                  models: try c.decodeIfPresent([ListedModel].self, forKey: .models),
                  sessionHeader: try c.decodeIfPresent(String.self, forKey: .sessionHeader),
                  verifiedModels: Set(try c.decodeIfPresent([String].self, forKey: .verifiedModels) ?? []),
                  typedModels: Set(try c.decodeIfPresent([String].self, forKey: .typedModels) ?? []),
                  savedUntested: try c.decodeIfPresent(Bool.self, forKey: .savedUntested) ?? false,
                  visionOverrides: try c.decodeIfPresent([String: Bool].self, forKey: .visionOverrides) ?? [:],
                  contextSettings: try c.decodeIfPresent([String: ModelContextSettings].self, forKey: .contextSettings) ?? [:],
                  signIn: try c.decodeIfPresent(ModelKeySource.self, forKey: .signIn))
    }

    /// Sets are written sorted and empty fields left out, so the same
    /// provider always encodes to the same bytes.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id); try c.encode(name, forKey: .name)
        try c.encode(kind, forKey: .kind); try c.encode(baseURL, forKey: .baseURL)
        try c.encodeIfPresent(credentialAccount, forKey: .credentialAccount)
        try c.encodeIfPresent(models, forKey: .models)
        try c.encodeIfPresent(sessionHeader, forKey: .sessionHeader)
        if !verifiedModels.isEmpty { try c.encode(verifiedModels.sorted(), forKey: .verifiedModels) }
        if !typedModels.isEmpty { try c.encode(typedModels.sorted(), forKey: .typedModels) }
        if savedUntested { try c.encode(true, forKey: .savedUntested) }
        if !visionOverrides.isEmpty { try c.encode(visionOverrides, forKey: .visionOverrides) }
        if !contextSettings.isEmpty { try c.encode(contextSettings, forKey: .contextSettings) }
        try c.encodeIfPresent(signIn, forKey: .signIn)
    }
}

/// A model at one provider: what a role, and a conversation, points at.
public struct ModelRef: Codable, Hashable, Sendable {
    public let providerID: UUID
    public let model: String

    public init(providerID: UUID, model: String) {
        self.providerID = providerID; self.model = model
    }
}

/// What a role other than the main one uses (Android RoleChoice).
public enum ModelRoleChoice: Codable, Equatable, Sendable {
    case model(ModelRef)
    case sameAsMain
    case off

    private enum CodingKeys: String, CodingKey { case use, providerID, model }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .use) {
        case "model":
            self = .model(ModelRef(providerID: try c.decode(UUID.self, forKey: .providerID),
                                   model: try c.decode(String.self, forKey: .model)))
        case "sameAsMain": self = .sameAsMain
        case "off": self = .off
        default: throw ModelProvidersError.invalidDocument
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .model(let ref):
            try c.encode("model", forKey: .use)
            try c.encode(ref.providerID, forKey: .providerID); try c.encode(ref.model, forKey: .model)
        case .sameAsMain: try c.encode("sameAsMain", forKey: .use)
        case .off: try c.encode("off", forKey: .use)
        }
    }
}

/// The three roles (Android ModelRole); vision and light are also ModelSideRole.
public enum ModelRole: String, Codable, CaseIterable, Sendable {
    case main, vision, light

    public init(_ role: ModelSideRole) {
        switch role {
        case .vision: self = .vision
        case .light: self = .light
        }
    }
}

/// Which model each role uses (Android RoleChoices): the main model is a
/// concrete model or not chosen yet; vision is off until chosen; the light
/// model follows the main one and can never be off.
public struct ModelRoles: Codable, Equatable, Sendable {
    // Android RoleChoices.with: another choice for a role forgets that role's 思考強度.
    public var main: ModelRef? { didSet { if main != oldValue { reasoningEfforts[.main] = nil } } }
    public var vision: ModelRoleChoice { didSet { if vision != oldValue { reasoningEfforts[.vision] = nil } } }
    public var light: ModelRoleChoice { didSet { if light != oldValue { reasoningEfforts[.light] = nil } } }
    /// Each role's 思考強度 (Android RoleChoices.reasoningEfforts): one model
    /// can have another level in another role. Read it with reasoningEffort(_:).
    public var reasoningEfforts: [ModelRole: String]

    public init(main: ModelRef? = nil, vision: ModelRoleChoice = .off, light: ModelRoleChoice = .sameAsMain,
                reasoningEfforts: [ModelRole: String] = [:]) {
        self.main = main; self.vision = vision; self.light = light; self.reasoningEfforts = reasoningEfforts
    }

    /// Android RoleChoices.reasoningEffort: a chosen model's own level, the
    /// main model's for 用主模型, and none for 不用 or while no main model is chosen.
    public func reasoningEffort(_ role: ModelRole) -> String? {
        let choice: ModelRoleChoice?
        switch role {
        case .main: choice = main.map(ModelRoleChoice.model)
        case .vision: choice = vision
        case .light: choice = light
        }
        switch choice {
        case .model(_)?: return reasoningEfforts[role]
        case .sameAsMain?: return main == nil ? nil : reasoningEfforts[.main]
        case .off?, nil: return nil
        }
    }

    /// A level as the model lists write them (none, low, xhigh…): 1–32 ASCII
    /// letters, digits, "-" or "_".
    static func isEffort(_ level: String) -> Bool {
        (1...32).contains(level.utf8.count) && level.utf8.allSatisfy { byte in
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 45 || byte == 95
        }
    }

    private enum CodingKeys: String, CodingKey { case main, vision, light, reasoningEfforts }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Keyed by the role's name; a role or a level this build cannot read is left out.
        var levels: [ModelRole: String] = [:]
        for (name, level) in try c.decodeIfPresent([String: String].self, forKey: .reasoningEfforts) ?? [:] {
            if let role = ModelRole(rawValue: name), Self.isEffort(level) { levels[role] = level }
        }
        self.init(main: try c.decodeIfPresent(ModelRef.self, forKey: .main),
                  vision: try c.decodeIfPresent(ModelRoleChoice.self, forKey: .vision) ?? .off,
                  light: try c.decodeIfPresent(ModelRoleChoice.self, forKey: .light) ?? .sameAsMain,
                  reasoningEfforts: levels)
    }

    /// No levels, nothing written: a document without them reads and writes unchanged.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(main, forKey: .main)
        try c.encode(vision, forKey: .vision); try c.encode(light, forKey: .light)
        if !reasoningEfforts.isEmpty {
            try c.encode(Dictionary(uniqueKeysWithValues: reasoningEfforts.map { ($0.key.rawValue, $0.value) }),
                         forKey: .reasoningEfforts)
        }
    }
}

/// The last AI-sharing consent (App Review 5.1.2(i)): which provider the
/// user agreed to send their content to, and when.
public struct ModelConsentRecord: Codable, Equatable, Sendable {
    public let providerID: UUID
    /// scheme://host[:port] of that provider, kept after it is removed.
    public let origin: String
    public let consentedAt: Date

    public init(providerID: UUID, origin: String, consentedAt: Date) {
        self.providerID = providerID; self.origin = origin; self.consentedAt = consentedAt
    }
}

/// Whether saving or switching to a provider needs the consent first.
public enum ModelConsentRequirement: Equatable, Sendable {
    /// Nothing was ever agreed to: the first model-settings save.
    case firstTime
    /// Agreed to before, but for another provider.
    case differentProvider
    /// This provider is the one last agreed to.
    case alreadyGiven
}

/// What became of the single v1 setting.
public enum ModelLegacySettings: String, Codable, Sendable {
    /// It became the first provider.
    case imported
    /// It could not be read. Nothing was imported; Settings › 模型 says so
    /// and asks for a provider.
    case unreadable
}

/// The single v1 setting, as the App read it for the one-time import.
public enum ModelLegacyRecord: Equatable, Sendable {
    case valid(baseURL: URL, model: String, credentialAccount: UUID, seesImages: Bool?)
    case unreadable
}

public enum ModelProvidersError: Error, Equatable, Sendable {
    case invalidDocument, unsupportedVersion, tooLarge, unknownProvider
    /// Already as many providers as a document holds.
    case tooManyProviders
    /// Another provider would receive the user's content before they agreed
    /// to it (App Review 5.1.2(i)); nothing was changed.
    case consentRequired
    /// A blank key, and no saved key to keep.
    case missingKey
    /// A blank key for another host or port: a key never follows its address.
    case changedOrigin
}

/// The single form's save (phase 1a): it edits the main role's provider and
/// model. Settings › 模型 adds providers instead (addingProvider); this stays
/// for the App harnesses, the UI test fixtures and the live-model bootstrap.
public struct ModelMainChange: Equatable, Sendable {
    public let document: ModelProvidersDocument
    public let provider: ModelProvider
    /// Write the new key under this account before publishing `document`.
    public let newAccount: UUID?
    /// The key was left blank: this account must still hold one.
    public let keptAccount: UUID?
    /// Delete these accounts only after `document` is published.
    public let retiredAccounts: [UUID]
}

/// Providers, their models and the roles that use them: Android's
/// providers.json, minus the parts iOS phase 1 does not have yet.
public struct ModelProvidersDocument: Codable, Equatable, Sendable {
    public static let version = 2
    public static let maximumProviders = 32
    public static let maximumListedModels = 5000
    public static let maximumNamedModels = 500
    public static let maximumEncodedBytes = 4 * 1024 * 1024

    public var providers: [ModelProvider]
    public var roles: ModelRoles
    public var consent: ModelConsentRecord?
    public var legacySettings: ModelLegacySettings?
    /// Providers other than the main one that a vision or light model was
    /// agreed to send content to (App Review 5.1.2(i)), one record each.
    public var roleConsents: [ModelConsentRecord]

    public init(providers: [ModelProvider] = [], roles: ModelRoles = ModelRoles(),
                consent: ModelConsentRecord? = nil, legacySettings: ModelLegacySettings? = nil,
                roleConsents: [ModelConsentRecord] = []) {
        self.providers = providers; self.roles = roles; self.consent = consent; self.legacySettings = legacySettings
        self.roleConsents = roleConsents
    }

    public func provider(id: UUID) -> ModelProvider? { providers.first { $0.id == id } }

    public var mainProvider: ModelProvider? { roles.main.flatMap { provider(id: $0.providerID) } }

    /// One provider per id and per Keychain account, and every role pointing
    /// at a model of a provider that exists.
    public func validate() throws {
        let accounts = providers.compactMap(\.credentialAccount)
        guard providers.count <= Self.maximumProviders,
              Set(providers.map(\.id)).count == providers.count,
              Set(accounts).count == accounts.count else { throw ModelProvidersError.invalidDocument }
        for provider in providers { try provider.validate() }
        func exists(_ ref: ModelRef) -> Bool {
            provider(id: ref.providerID) != nil && ModelProviderAddress.isModelName(ref.model)
        }
        var choices = [roles.vision, roles.light]
        if let main = roles.main { choices.append(.model(main)) }
        guard roles.light != .off,
              roles.reasoningEfforts.values.allSatisfy(ModelRoles.isEffort),
              choices.allSatisfy({ choice in
                  if case .model(let ref) = choice { return exists(ref) }
                  return true
              }),
              consent.map({ !$0.origin.isEmpty && $0.origin.utf8.count <= 4096 }) ?? true,
              roleConsents.count <= Self.maximumProviders,
              Set(roleConsents.map(\.providerID)).count == roleConsents.count,
              roleConsents.allSatisfy({ !$0.origin.isEmpty && $0.origin.utf8.count <= 4096 })
        else { throw ModelProvidersError.invalidDocument }
    }

    public func encoded() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(self)
        guard data.count <= Self.maximumEncodedBytes else { throw ModelProvidersError.tooLarge }
        return data
    }

    public static func decoded(from data: Data) throws -> ModelProvidersDocument {
        guard data.count <= maximumEncodedBytes else { throw ModelProvidersError.tooLarge }
        do { return try JSONDecoder().decode(ModelProvidersDocument.self, from: data) }
        catch let error as ModelProvidersError { throw error }
        catch { throw ModelProvidersError.invalidDocument }
    }

    private enum CodingKeys: String, CodingKey { case version, providers, roles, consent, legacySettings, roleConsents }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard try c.decode(Int.self, forKey: .version) == Self.version else { throw ModelProvidersError.unsupportedVersion }
        self.init(providers: try c.decode([ModelProvider].self, forKey: .providers),
                  roles: try c.decodeIfPresent(ModelRoles.self, forKey: .roles) ?? ModelRoles(),
                  consent: try c.decodeIfPresent(ModelConsentRecord.self, forKey: .consent),
                  legacySettings: try c.decodeIfPresent(ModelLegacySettings.self, forKey: .legacySettings),
                  roleConsents: try c.decodeIfPresent([ModelConsentRecord].self, forKey: .roleConsents) ?? [])
        try validate()
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.version, forKey: .version)
        try c.encode(providers, forKey: .providers)
        try c.encode(roles, forKey: .roles)
        try c.encodeIfPresent(consent, forKey: .consent)
        try c.encodeIfPresent(legacySettings, forKey: .legacySettings)
        // Left out until a role is agreed to, so a document without one reads the same.
        if !roleConsents.isEmpty { try c.encode(roleConsents, forKey: .roleConsents) }
    }
}

extension ModelProvidersDocument {
    /// The one-time import of the single v1 setting. Its Keychain account
    /// UUID becomes the provider id, so conversations saved under it still
    /// match, and stays the provider's account: nothing is read from the
    /// Keychain, so a locked device imports too.
    public static func importing(_ legacy: ModelLegacyRecord) -> ModelProvidersDocument {
        guard case .valid(let baseURL, let model, let account, let seesImages) = legacy else {
            return ModelProvidersDocument(legacySettings: .unreadable)
        }
        let provider = ModelProvider(id: account, name: ModelProviderPresets.displayName(for: baseURL),
                                     baseURL: baseURL, credentialAccount: account,
                                     sessionHeader: ModelProviderPresets.preset(at: baseURL)?.sessionHeader,
                                     typedModels: [model], savedUntested: true,
                                     visionOverrides: seesImages.map { [model: $0] } ?? [:])
        let document = ModelProvidersDocument(providers: [provider],
                                              roles: ModelRoles(main: ModelRef(providerID: account, model: model)),
                                              legacySettings: .imported)
        // A setting the v1 build accepted but a provider cannot hold counts as unreadable.
        guard (try? document.validate()) != nil else { return ModelProvidersDocument(legacySettings: .unreadable) }
        return document
    }

    /// Saving the single form (phase 1a). The same address edits the main
    /// provider; another address is another provider, which takes the previous
    /// main provider's place as the single setting did. A blank key keeps the
    /// saved one only at the same scheme, host and port.
    public func replacingMain(baseURL: URL, model: String, keyReplaced: Bool,
                              newProviderID: UUID = UUID(), newAccount: UUID = UUID()) throws -> ModelMainChange {
        let previous = mainProvider
        var next = self
        var provider: ModelProvider
        if let previous, previous.baseURL == baseURL {
            provider = previous
        } else {
            provider = ModelProvider(id: newProviderID, name: ModelProviderPresets.displayName(for: baseURL),
                                     baseURL: baseURL, credentialAccount: nil,
                                     sessionHeader: ModelProviderPresets.preset(at: baseURL)?.sessionHeader,
                                     savedUntested: true)
            if let previous { next.providers.removeAll { $0.id == previous.id } }
        }
        var kept: UUID?
        var retired: [UUID] = []
        if keyReplaced {
            if let old = previous?.credentialAccount { retired.append(old) }
            provider.credentialAccount = newAccount
        } else {
            guard let previous, let account = previous.credentialAccount else { throw ModelProvidersError.missingKey }
            guard ModelProviderAddress.sameOrigin(previous.baseURL, baseURL) else { throw ModelProvidersError.changedOrigin }
            provider.credentialAccount = account
            kept = account
        }
        // The form keeps one typed model per provider; answers about other models go with them.
        provider.typedModels = [model]
        provider.visionOverrides = provider.visionOverrides.filter { $0.key == model }
        if let index = next.providers.firstIndex(where: { $0.id == provider.id }) { next.providers[index] = provider }
        else { next.providers.append(provider) }
        next.roles.main = ModelRef(providerID: provider.id, model: model)
        next.pruneRoles()
        try next.validate()
        return ModelMainChange(document: next, provider: provider, newAccount: keyReplaced ? newAccount : nil,
                               keptAccount: kept, retiredAccounts: retired)
    }

    /// The user's "能看圖" answer for the main model; nil forgets it.
    public mutating func setMainVision(_ sees: Bool?) throws {
        guard let main = roles.main, let index = providers.firstIndex(where: { $0.id == main.providerID }) else {
            throw ModelProvidersError.unknownProvider
        }
        providers[index].visionOverrides[main.model] = sees
    }

    /// The provider a sign-in of this kind saves to: there is only one per kind
    /// (Android chatGptProvider and xaiProvider).
    public func accountProvider(_ kind: ModelAccountKind) -> ModelProvider? {
        providers.first { $0.kind == kind.providerKind }
    }

    /// Android connectChatGpt and connectAccount: a sign-in saves or updates
    /// the one provider of its kind, with its own name and address and the
    /// models just listed (nil keeps the previous list). A new provider's
    /// sign-in goes in under `newAccount`; an existing one keeps its item,
    /// which the caller replaces in place, so work already running goes on.
    /// Choosing a main model is left to the caller, after the consent.
    public func connectingAccount(_ kind: ModelAccountKind, models: [ListedModel]?,
                                  newProviderID: UUID = UUID(), newAccount: UUID = UUID()) throws -> ModelAccountConnection {
        var next = self
        if var provider = accountProvider(kind), let account = provider.credentialAccount {
            if let models { provider.models = Array(models.prefix(Self.maximumListedModels)) }
            provider.name = kind.providerName
            provider.savedUntested = false
            guard let index = next.providers.firstIndex(where: { $0.id == provider.id }) else { throw ModelProvidersError.unknownProvider }
            next.providers[index] = provider
            try next.validate()
            return ModelAccountConnection(document: next, provider: provider, account: account, isNew: false)
        }
        guard providers.count < Self.maximumProviders else { throw ModelProvidersError.tooManyProviders }
        let provider = ModelProvider(id: newProviderID, name: kind.providerName, kind: kind.providerKind, baseURL: kind.apiBase,
                                     credentialAccount: newAccount,
                                     models: models.map { Array($0.prefix(Self.maximumListedModels)) })
        next.providers.append(provider)
        try next.validate()
        return ModelAccountConnection(document: next, provider: provider, account: newAccount, isNew: true)
    }

    /// The model a sign-in or 設為主模型 makes the main one (Android
    /// ModelOptions.defaultMain or the first option): the likeliest of the
    /// listed models, then the typed ones (ModelCandidates), else the first.
    public func defaultModel(of providerID: UUID) -> String? {
        guard let provider = provider(id: providerID) else { return nil }
        let listed = provider.models ?? []
        let typed = provider.typedModels.union(provider.verifiedModels).subtracting(listed.map(\.id)).sorted()
        return ModelCandidates.defaultMain(listed + typed.map { ListedModel(id: $0) }) ?? knownModels(of: providerID).first
    }

    /// Removes one provider and returns its Keychain account, to delete only
    /// after the document without it is published.
    public mutating func removeProvider(id: UUID) throws -> UUID? {
        guard let index = providers.firstIndex(where: { $0.id == id }) else { throw ModelProvidersError.unknownProvider }
        let removed = providers.remove(at: index)
        pruneRoles()
        return removed.credentialAccount
    }

    /// Roles pointing at a provider that is gone fall back as on Android
    /// (RoleChoices.keepOnly): main not chosen, vision off, light same as main.
    mutating func pruneRoles() {
        let ids = Set(providers.map(\.id))
        if let main = roles.main, !ids.contains(main.providerID) { roles.main = nil }
        if case .model(let ref) = roles.vision, !ids.contains(ref.providerID) { roles.vision = .off }
        if case .model(let ref) = roles.light, !ids.contains(ref.providerID) { roles.light = .sameAsMain }
        roleConsents.removeAll { !ids.contains($0.providerID) }
    }

    /// Keychain accounts of this service that no provider uses: an interrupted
    /// save, a removed provider whose key could not be deleted, or the v1
    /// setting that could not be read.
    public func orphanedAccounts(among accounts: Set<String>) -> Set<String> {
        let used = Set(providers.compactMap(\.credentialAccount))
        return accounts.filter { account in UUID(uuidString: account).map { !used.contains($0) } ?? true }
    }

    /// The provider the form would save to at this address: the main one when
    /// the address is unchanged; nil means a new provider.
    public func mainProviderID(at baseURL: URL) -> UUID? {
        mainProvider.flatMap { $0.baseURL == baseURL ? $0.id : nil }
    }

    /// Asked on the first save ever and again for any provider other than the
    /// last one agreed to; nil stands for a provider not created yet.
    public func consentRequirement(forProvider id: UUID?) -> ModelConsentRequirement {
        guard let consent else { return .firstTime }
        return id == consent.providerID ? .alreadyGiven : .differentProvider
    }

    public mutating func recordConsent(forProvider id: UUID, at date: Date) throws {
        guard let provider = provider(id: id) else { throw ModelProvidersError.unknownProvider }
        // The provider agreed to before keeps that agreement for a vision or
        // light model still on it, so switching the main model does not stop it.
        if let previous = consent, previous.providerID != id, sideRolesUse(previous.providerID),
           !roleConsents.contains(where: { $0.providerID == previous.providerID }) {
            roleConsents.append(previous)
        }
        roleConsents.removeAll { $0.providerID == id }
        consent = ModelConsentRecord(providerID: id, origin: provider.origin, consentedAt: date)
    }
}

/// A sign-in's save as planned: the document, the provider and the Keychain
/// account its sign-in goes in. `isNew`: write the item before publishing.
public struct ModelAccountConnection: Equatable, Sendable {
    public let document: ModelProvidersDocument
    public let provider: ModelProvider
    public let account: UUID
    public let isNew: Bool
}

/// Who a model request goes to and with which stored key, compared in place
/// of the key itself. A new key for the same provider keeps `target`, so its
/// conversations continue; the new account still stops work already running.
public struct ModelAccessIdentity: Hashable, Sendable {
    public let target: ModelRef
    public let credentialAccount: UUID?

    public init(target: ModelRef, credentialAccount: UUID?) {
        self.target = target; self.credentialAccount = credentialAccount
    }
}

/// One provider chip (Android settings/ProviderPresets.kt at 964d7bec).
public struct ModelProviderPreset: Equatable, Sendable {
    public let name: String
    public let baseURL: URL
    /// The interface it speaks (Android ProviderPreset.kind).
    public let kind: ModelProviderKind
    public let sessionHeader: String?
    /// Android ProviderPresets caps(vision): what a model of this provider is
    /// taken to do when neither its list nor the person says.
    public let seesImages: Bool
    /// Android ProviderPresets caps(context): the context window a model of
    /// this provider is taken to have when its list does not say.
    public let contextTokens: Int?
    /// Android ProviderPreset.selfHosted: a service on the user's own machine.
    /// Its address is only the default local port, which the form lets the
    /// user change to that machine's, and it needs no key.
    public let selfHosted: Bool
    /// Android ProviderPreset.familyTokens: words (lowercase) in this
    /// provider's own model names, so its own models are tried first; none
    /// for services that host many providers' models or run on the user's machine.
    public let familyTokens: [String]
}

public enum ModelProviderPresets {
    /// Android's chips in its order (settings/ProviderPresets.kt, woow.33);
    /// 自訂 is the form's own last chip.
    public static let all: [ModelProviderPreset] = [
        preset("OpenRouter", "https://openrouter.ai/api/v1"),
        preset("Requesty", "https://router.requesty.ai/v1"),
        // Rejects a request without its conversation's session (HTTP 400).
        preset("OpenCode Go", "https://opencode.ai/zen/go/v1", sessionHeader: "x-opencode-session"),
        preset("Anthropic", "https://api.anthropic.com", kind: .anthropic, seesImages: true, contextTokens: 200_000,
               familyTokens: ["claude"]),
        preset("Gemini", "https://generativelanguage.googleapis.com", kind: .gemini, seesImages: true, contextTokens: 128_000,
               familyTokens: ["gemini"]),
        // The official API calls tools through Responses only; it lists models with GET /models too.
        preset("OpenAI", "https://api.openai.com/v1", kind: .openAIResponses, seesImages: true, contextTokens: 400_000,
               familyTokens: ["gpt"]),
        preset("xAI", "https://api.x.ai/v1", seesImages: true, contextTokens: 256_000, familyTokens: ["grok"]),
        // Its model list says which models call tools, see images and how much context they take.
        preset("Mistral", "https://api.mistral.ai/v1", seesImages: true, contextTokens: 128_000, familyTokens: ["mistral"]),
        preset("Groq", "https://api.groq.com/openai/v1", contextTokens: 128_000),
        // On the user's own machine: the local default port, to change to the computer's address; no key.
        preset("Ollama", "http://127.0.0.1:11434/v1", selfHosted: true),
        preset("LM Studio", "http://127.0.0.1:1234/v1", selfHosted: true),
    ]

    /// The OpenAI-compatible addresses of the Anthropic and Gemini services,
    /// which a custom provider may use: they name the same providers.
    private static let otherNames: [(name: String, baseURL: String)] = [
        ("Anthropic", "https://api.anthropic.com/v1"),
        ("Gemini", "https://generativelanguage.googleapis.com/v1beta/openai"),
    ]

    /// Android caps(): 64K of context unless the preset says more.
    private static func preset(_ name: String, _ address: String, kind: ModelProviderKind = .openAICompatible,
                               sessionHeader: String? = nil, seesImages: Bool = false,
                               contextTokens: Int = 64_000, selfHosted: Bool = false,
                               familyTokens: [String] = []) -> ModelProviderPreset {
        ModelProviderPreset(name: name, baseURL: URL(string: address)!, kind: kind, sessionHeader: sessionHeader,
                            seesImages: seesImages, contextTokens: contextTokens, selfHosted: selfHosted,
                            familyTokens: familyTokens)
    }

    /// Android ModelOptions.seesImages: what the person said about this model,
    /// else what the provider's model list says, else the preset's default.
    /// Nil when nothing says (a custom service), which never sends images.
    public static func seesImages(provider: ModelProvider, model: String) -> Bool? {
        if let said = provider.visionOverrides[model] { return said }
        if let listed = provider.models?.first(where: { $0.id == model })?.vision { return listed }
        return preset(at: provider.baseURL)?.seesImages == true ? true : nil
    }

    public static func preset(at url: URL) -> ModelProviderPreset? {
        guard let address = ModelProviderAddress.normalized(url) else { return nil }
        return all.first { ModelProviderAddress.normalized($0.baseURL) == address }
    }

    /// Android ProviderPresets.forHost: the preset on the same host, which the
    /// custom form suggests using instead ("改用「…」預設"); a service on the
    /// user's own machine is never one.
    public static func preset(forHost url: URL) -> ModelProviderPreset? {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        return all.first { !$0.selfHosted && $0.baseURL.host?.lowercased() == host }
    }

    /// Android ProviderConnection.nameForUrl: the preset at this address,
    /// otherwise the host.
    public static func displayName(for url: URL) -> String {
        let host = URLComponents(url: url, resolvingAgainstBaseURL: false)?.host
        guard let address = ModelProviderAddress.normalized(url) else { return host ?? url.absoluteString }
        return preset(at: url)?.name
            ?? otherNames.first { URL(string: $0.baseURL).flatMap(ModelProviderAddress.normalized) == address }?.name
            ?? host ?? url.absoluteString
    }
}

/// Address, header and model-name rules shared by providers and their keys.
public enum ModelProviderAddress {
    /// HTTPS with a host and nothing a key could leak through: no user,
    /// password, query or fragment. The same bounds as a saved conversation's
    /// destination, so every provider can own conversations.
    public static func isValid(_ url: URL) -> Bool {
        let raw = url.absoluteString
        guard raw.utf8.count <= 4096,
              !raw.unicodeScalars.contains(where: { [set = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)] scalar in set.contains(scalar) }),
              let parts = URLComponents(string: raw), let scheme = parts.scheme?.lowercased(),
              // HTTPS anywhere; plain HTTP only to this device or the local network (Q3).
              scheme == "https" || (scheme == "http" && LocalNetworkAddress.candidate(raw) != nil),
              let host = parts.host, !host.isEmpty, parts.url != nil,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.port.map({ (1...65535).contains($0) }) ?? true else { return false }
        return true
    }

    /// `isValid`, and allowed by ModelTransportPolicy: the address a provider may be added with. A saved document is
    /// checked only with `isValid`, so a provider saved while local-network HTTP was allowed still opens (and can be
    /// removed); its requests are refused by the model clients.
    public static func isAllowed(_ url: URL) -> Bool {
        isValid(url) && ModelTransportPolicy.allowsScheme(of: url)
    }

    /// A key typed for one scheme, host and port is never sent to another.
    public static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.scheme?.lowercased() == rhs.scheme?.lowercased()
            && lhs.host?.lowercased() == rhs.host?.lowercased()
            && (lhs.port ?? defaultPort(lhs)) == (rhs.port ?? defaultPort(rhs))
    }

    private static func defaultPort(_ url: URL) -> Int { url.scheme?.lowercased() == "http" ? 80 : 443 }

    public static func origin(of url: URL) -> String {
        let scheme = url.scheme?.lowercased() ?? "", host = url.host?.lowercased() ?? ""
        let port = url.port.map { (scheme == "https" && $0 == 443) || (scheme == "http" && $0 == 80) ? "" : ":\($0)" } ?? ""
        return scheme + "://" + (host.contains(":") ? "[" + host + "]" : host) + port
    }

    /// Android compares addresses without trailing slashes; host letter case
    /// and an explicit default port do not make a different address either.
    static func normalized(_ url: URL) -> String? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme?.lowercased(), let host = parts.host?.lowercased() else { return nil }
        var path = parts.path
        while path.hasSuffix("/") { path.removeLast() }
        let port = parts.port.map { (scheme == "https" && $0 == 443) || (scheme == "http" && $0 == 80) ? "" : ":\($0)" } ?? ""
        return scheme + "://" + host + port + path
    }

    /// As the form saves it: trimmed, one line, bounded like a conversation's model.
    static func isModelName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 1024 && name.trimmingCharacters(in: .whitespacesAndNewlines) == name
            && !name.unicodeScalars.contains(where: { [set = CharacterSet.controlCharacters.union(.newlines)] scalar in set.contains(scalar) })
    }
}

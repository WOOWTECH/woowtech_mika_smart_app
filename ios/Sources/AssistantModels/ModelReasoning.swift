import Foundation

/// The thinking levels a model offers, as Android's ReasoningOptions
/// (settings/ReasoningOptions.kt). A model list that names its levels is
/// followed for every interface. Without one, only the Responses family (an
/// OpenAI key, a ChatGPT or xAI sign-in) gets the manual levels, with a note
/// that the provider did not say; chat/completions, Anthropic and Gemini guess
/// nothing, since a wrong guess is refused on every request.
public struct ModelReasoningOptions: Equatable, Sendable {
    /// Not counting 「預設」, which sends no level.
    public let levels: [String]
    /// False: the manual levels; the dialog says the provider did not list any.
    public let fromProvider: Bool

    /// Offered when a list does not say; not a claim that every model takes them.
    public static let manualLevels = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]

    public init(levels: [String], fromProvider: Bool) {
        self.levels = levels; self.fromProvider = fromProvider
    }

    /// `listedLevels`: what the model list says (nil: nothing; empty: none to
    /// choose). `listedReasoning`: whether the list says the model reasons.
    /// Nil: no choice for this model. Empty levels still let a saved level be
    /// put back to 「預設」.
    public static func of(listedLevels: [String]?, listedReasoning: Bool?, responsesFamily: Bool) -> ModelReasoningOptions? {
        if let listedLevels { return ModelReasoningOptions(levels: listedLevels, fromProvider: true) }
        if listedReasoning == false { return ModelReasoningOptions(levels: [], fromProvider: true) }
        return responsesFamily ? ModelReasoningOptions(levels: manualLevels, fromProvider: false) : nil
    }

    /// Android hasReasoningAction: something to choose, or a saved level to undo.
    public func offersChoice(saved: String?) -> Bool { !levels.isEmpty || saved != nil }

    /// A level is saved only from what is offered (nil, 「預設」, always is).
    public func accepts(_ level: String?) -> Bool { level.map { levels.contains($0) } ?? true }
}

extension ModelReasoningOptions {
    /// Android ReasoningOptions.of(config, listed): a provider's model, by what its list
    /// says and the interface its kind speaks.
    public static func of(provider: ModelProvider, model: String) -> ModelReasoningOptions? {
        let listed = provider.models?.first { $0.id == model }
        return of(listedLevels: listed?.reasoningEfforts, listedReasoning: listed?.reasoning,
                  responsesFamily: provider.kind.api == .responses)
    }
}

extension ModelProvidersDocument {
    /// The model a role chose itself: the main model, or a vision or light model of a
    /// provider that is still here. Nil for 用主模型 and 不用.
    public func explicitModel(for role: ModelRole) -> ModelRef? {
        let ref: ModelRef?
        switch role {
        case .main: ref = roles.main
        case .vision, .light:
            if case .model(let chosen)? = sideChoice(role) { ref = chosen } else { ref = nil }
        }
        return ref.flatMap { provider(id: $0.providerID) == nil ? nil : $0 }
    }

    /// 用主模型 for the vision or light role while a main model is chosen: its 思考強度
    /// is the main model's (Android RoleChoices.reasoningEffort).
    public func followsMain(_ role: ModelRole) -> Bool {
        role != .main && roles.main != nil && sideChoice(role) == .sameAsMain
    }

    /// What the role's 思考強度 offers: its own model's levels, the main model's for 用主模型.
    /// Nil: nothing to choose (Android ReasoningControl shows nothing).
    public func reasoningOptions(for role: ModelRole) -> ModelReasoningOptions? {
        guard let ref = followsMain(role) ? roles.main : explicitModel(for: role),
              let provider = provider(id: ref.providerID) else { return nil }
        return .of(provider: provider, model: ref.model)
    }

    /// Android ProviderStore.setReasoningEffort: only for a role with a model of its own, and
    /// only a level its options offer; nil (「預設」) always.
    public mutating func setReasoningEffort(_ level: String?, for role: ModelRole) throws {
        guard let ref = explicitModel(for: role), let provider = provider(id: ref.providerID) else {
            throw ModelProvidersError.unknownProvider
        }
        if let level {
            guard ModelRoles.isEffort(level), ModelReasoningOptions.of(provider: provider, model: ref.model)?.accepts(level) == true else {
                throw ModelProvidersError.invalidDocument
            }
        }
        roles.reasoningEfforts[role] = level
    }

    private func sideChoice(_ role: ModelRole) -> ModelRoleChoice? {
        switch role {
        case .main: return nil
        case .vision: return roles.vision
        case .light: return roles.light
        }
    }
}

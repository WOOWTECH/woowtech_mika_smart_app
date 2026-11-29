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
    public func accepts(_ level: String?) -> Bool { level.map(levels.contains) ?? true }
}

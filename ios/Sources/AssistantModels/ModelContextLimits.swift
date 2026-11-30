import Foundation

/// The lines on one model's context window, as Android's core ContextLimits
/// (core/agent/ContextLimits.kt): all count the whole request (system prompt,
/// offers and messages), the same measure the provider reports as input. The
/// trigger is worked out here only.
///
/// - `usable`: the window less what is kept for the reply (at most 20 000,
///   a quarter of a small window).
/// - `margin`: how far the trigger stays under `usable` (at most 13 000, a
///   quarter of `usable` for a small window); also how much the request must
///   grow after a compression before the next one.
/// - `trigger`: a request above it is compressed once. Never under half the
///   window, never above `usable`.
/// - `target`: a compression brings the request under it (half of `usable`,
///   and at least `margin` under the trigger).
public struct ModelContextLimits: Equatable, Sendable {
    public let window: Int
    public let usable: Int
    public let trigger: Int
    public let margin: Int
    public let target: Int
    /// The lowest trigger a model may be given (half the window).
    public let minTrigger: Int

    /// Kept for the model's reply, at most.
    public static let maximumOutputReserve = 20_000
    /// The trigger's distance under `usable`, at most.
    public static let marginTokens = 13_000
    /// A compression brings the request under this share of `usable`.
    public static let afterCompaction = 0.5
    /// The trigger never goes under this share of the window.
    public static let minimumTriggerShare = 0.5
    /// Android ProviderPresets caps(): the window of a model nothing says
    /// anything about.
    public static let defaultWindow = 64_000

    /// `triggerOverride`: the trigger set for this model (the whole request's
    /// tokens), kept between half the window and `usable`.
    public static func of(window: Int, triggerOverride: Int? = nil) -> ModelContextLimits {
        let window = max(window, 0)
        let usable = window - min(maximumOutputReserve, window / 4)
        let margin = min(marginTokens, usable / 4)
        let floor = min(Int(Double(window) * minimumTriggerShare), usable)
        let trigger = min(max(triggerOverride ?? (usable - margin), floor), usable)
        let target = max(min(Int(Double(usable) * afterCompaction), trigger - margin), 0)
        return ModelContextLimits(window: window, usable: usable, trigger: trigger, margin: margin,
                                  target: target, minTrigger: floor)
    }

    /// Android ModelContextSettings.limits: a blank window keeps the model's
    /// own, a blank trigger is worked out from the window.
    public static func of(modelWindow: Int, windowTokens: Int?, triggerTokens: Int?) -> ModelContextLimits {
        of(window: windowTokens ?? modelWindow, triggerOverride: triggerTokens)
    }

    /// Android ModelContextSettings.validFor: positive numbers, and a trigger
    /// inside the range the window allows (one outside it would be moved, so
    /// it is not saved).
    public static func accepts(modelWindow: Int, windowTokens: Int?, triggerTokens: Int?) -> Bool {
        if let windowTokens, windowTokens <= 0 { return false }
        guard let triggerTokens else { return true }
        return triggerTokens > 0
            && triggerTokens == of(modelWindow: modelWindow, windowTokens: windowTokens, triggerTokens: triggerTokens).trigger
    }
}

extension ModelContextSettings {
    /// Android ModelContextSettings.limits.
    public func limits(modelWindow: Int) -> ModelContextLimits {
        .of(modelWindow: modelWindow, windowTokens: windowTokens, triggerTokens: triggerTokens)
    }

    /// Android ModelContextSettings.validFor.
    public func isValid(modelWindow: Int) -> Bool {
        ModelContextLimits.accepts(modelWindow: modelWindow, windowTokens: windowTokens, triggerTokens: triggerTokens)
    }
}

extension ModelProvidersDocument {
    /// The window a model is taken to have without 上下文與壓縮 (Android ModelOptions.merge):
    /// the model list's, else the preset's at the provider's address (of the same kind: an
    /// account sign-in is not its API-key preset), else 64 000.
    public func modelWindow(for ref: ModelRef) -> Int {
        guard let provider = provider(id: ref.providerID) else { return ModelContextLimits.defaultWindow }
        if let listed = provider.models?.first(where: { $0.id == ref.model })?.contextTokens { return listed }
        return ModelProviderPresets.preset(at: provider.baseURL).flatMap { $0.kind == provider.kind ? $0.contextTokens : nil }
            ?? ModelContextLimits.defaultWindow
    }

    /// The model's 上下文與壓縮 (Android Provider.contextSettings): shared by every role using it.
    public func contextSettings(for ref: ModelRef) -> ModelContextSettings {
        provider(id: ref.providerID)?.contextSettings[ref.model] ?? ModelContextSettings()
    }

    /// The lines a model's requests are measured against (Android ProviderStore.modelFor).
    public func contextLimits(for ref: ModelRef) -> ModelContextLimits {
        contextSettings(for: ref).limits(modelWindow: modelWindow(for: ref))
    }

    /// Android ProviderStore.setModelContext: only settings the dialog would accept; all blank
    /// takes the entry away.
    public mutating func setContextSettings(_ settings: ModelContextSettings, for ref: ModelRef) throws {
        guard let index = providers.firstIndex(where: { $0.id == ref.providerID }) else { throw ModelProvidersError.unknownProvider }
        guard ModelProviderAddress.isModelName(ref.model), settings.isValid(modelWindow: modelWindow(for: ref)) else {
            throw ModelProvidersError.invalidDocument
        }
        if settings == ModelContextSettings() {
            providers[index].contextSettings[ref.model] = nil
        } else {
            guard providers[index].contextSettings[ref.model] != nil
                    || providers[index].contextSettings.count < Self.maximumNamedModels else { throw ModelProvidersError.invalidDocument }
            providers[index].contextSettings[ref.model] = settings
        }
    }
}

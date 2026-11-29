import AssistantModels
import Foundation

/// Android ProviderConnection.displayName for iOS's one saved service: the
/// name of a provider preset at the same address, otherwise the host. The
/// table lives with the presets (ModelProviderPresets), which name a new
/// provider the same way.
enum ModelProviderName {
    static func name(for baseURL: URL) -> String {
        ModelProviderPresets.displayName(for: baseURL)
    }
}

extension ModelProvider {
    /// Android ModelsCopy.providerName: a provider an OpenRouter sign-in saved
    /// says so, apart from an OpenRouter provider with a typed key.
    func shownName(_ localizer: AppLocalizer) -> String {
        signIn == .openRouter ? localizer.text(.signinOpenRouterName(name: name)) : name
    }

    /// Signed in rather than given a typed key: an account (ChatGPT, xAI) or
    /// OpenRouter's sign-in, which this device can be signed out of while the
    /// provider stays (ModelAccountSignIn.status says whether it is).
    var usesSignIn: Bool { kind.account != nil || signIn != nil }
}

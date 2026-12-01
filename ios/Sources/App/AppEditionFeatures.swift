import Foundation

/// Readiness switches within the single 渥屋助理 app, shared by local assistant and bot services.
/// Consolidating the app identity does not bypass privacy, relay or native workspace prerequisites.
enum AppEditionFeatures {
    /// 語音轉文字 with a provider's speech model (b12); off in the App Store app until the privacy
    /// policy says so.
    static let providerSpeech = feature("WoowFeatureProviderSpeech", testArgument: "-UITestProviderSpeech")
    /// The browser's 「問這一頁」 (b6); off in the App Store app until the privacy policy says so.
    static let askThisPage = feature("WoowFeatureAskThisPage", testArgument: "-UITestEnableAskThisPage")
    /// 🔔 and the other push entry points; off in the App Store app until its push relay is live.
    static let botPush = flag("WoowFeatureBotPush")
    /// Whether the general browser denies page media. Bot service pages independently enforce Q2.
    static let denyPageMedia = flag("WoowFeatureDenyPageMedia")

    private static func feature(_ key: String, testArgument: String) -> Bool {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-UITestMode") && arguments.contains(testArgument) { return true }
        #endif
        return flag(key)
    }

    /// A Bool, or the YES/NO text a build setting can leave there; missing is on.
    static func flag(_ key: String, in bundle: Bundle = .main) -> Bool {
        let value = bundle.object(forInfoDictionaryKey: key)
        if let on = value as? Bool { return on }
        if let text = value as? String {
            return !["NO", "FALSE", "0"].contains(text.trimmingCharacters(in: .whitespaces).uppercased())
        }
        return true
    }
}

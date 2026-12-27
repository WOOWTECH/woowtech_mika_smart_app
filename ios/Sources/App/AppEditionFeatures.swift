import Foundation

/// Readiness switches within the single 渥屋助理 app, shared by local assistant and bot services.
/// Consolidating the app identity does not bypass privacy, relay or native workspace prerequisites.
enum AppEditionFeatures {
    /// 語音轉文字 with a provider's speech model (b12). On in the App Store app too since 12/27 (C6): Play has it, and
    /// the iOS privacy page now names the recordings it sends.
    static let providerSpeech = feature("WoowFeatureProviderSpeech", testArgument: "-UITestProviderSpeech")
    /// The browser's 「問這一頁」 (b6). On in the App Store app too since 12/27 (F2): Play has it, and the iOS privacy
    /// page now names the page it sends. It takes the place of 「研究此網站」 and 「操作」 under a page (Q12); UI tests
    /// that still drive those pass -UITestDisableAskThisPage.
    static let askThisPage = feature("WoowFeatureAskThisPage", testArgument: "-UITestEnableAskThisPage",
                                     offArgument: "-UITestDisableAskThisPage")
    /// 🔔 and the other push entry points; off in the App Store app until its push relay is live.
    static let botPush = flag("WoowFeatureBotPush")
    /// Whether the general browser denies page media. Bot service pages independently enforce Q2. On in the App Store
    /// app too since owner 12/27 (F4): like Play's browser tab, a page never gets the camera or the microphone.
    static let denyPageMedia = flag("WoowFeatureDenyPageMedia")
    /// 「在瀏覽器開啟服務網站」 and the sign-in note on a woowtechbot service (G10). Play shows them only in its App Store
    /// edition (BotServiceActivity.kt:290-297, PLAY_EDITION), so the App Store app has them and the Bot app does not.
    static let serviceBrowserOption = flag("WoowFeatureServiceBrowserOption")

    // iOS-only features Play 0.1.37-play.10 does not have; off in the App Store app so that it matches Play (owner
    // 12/27, docs/play-parity-20261227/platform-diff.md section 10). The Bot app keeps them.
    /// AI-made Word, Excel, PowerPoint, ZIP and WAV files with file_create (D9); off, the file tool is Play's
    /// create_document instead: PDF, HTML and CSV from a title and literal sections (D8).
    static let officeFiles = feature("WoowFeatureOfficeFiles", testArgument: "-UITestOfficeFiles")
    /// 產生文件 in the message menu (D5).
    static let replyExport = feature("WoowFeatureReplyExport", testArgument: "-UITestReplyExport")
    /// 中文朗讀 under voice settings (C7) and 本機音訊混音 in the attach panel (D3).
    static let localAudio = feature("WoowFeatureLocalAudio", testArgument: "-UITestLocalAudio")
    /// Choosing or adding a browser search engine (F3); off, the browser always searches with Google.
    static let searchEngineChoice = feature("WoowFeatureSearchEngineChoice", testArgument: "-UITestSearchEngineChoice")
    /// Model services and MCP servers over plain HTTP on the local network (C3); off, HTTPS or this device only.
    static let lanModelHTTP = feature("WoowFeatureLANModelHTTP", testArgument: "-UITestLANModelHTTP")

    /// `testArgument` turns a feature on in a Debug UI test launch; `offArgument` turns it off in any Debug launch
    /// (turning a feature off needs no fixture, so the live-model tests can pass it too).
    private static func feature(_ key: String, testArgument: String, offArgument: String? = nil) -> Bool {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-UITestMode") && arguments.contains(testArgument) { return true }
        if let offArgument, arguments.contains(offArgument) { return false }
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

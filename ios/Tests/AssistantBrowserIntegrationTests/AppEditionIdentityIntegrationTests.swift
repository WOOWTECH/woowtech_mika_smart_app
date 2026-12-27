import XCTest
import AssistantModels
@testable import WoowAssistant

/// Each app's identity and edition switches, read from the packaged app the tests run in (owner 11/29): the Bot app turns
/// every switch on; the App Store app keeps them off until its privacy policy and push relay are ready, uses its own
/// push-preview keychain group and has no Firebase iOS app yet. Owner 12/27 (Play parity): the App Store app denies page
/// media like Play, and turns off the five iOS-only features Play does not have. G10: 「在瀏覽器開啟服務網站」 is Play's App
/// Store edition only, so it is on in the App Store app and off in the Bot app. C6 and F2 (12/27): a provider's speech
/// model and 問這一頁 are on in the App Store app too, as on Play, now that the iOS privacy page names what they send.
final class AppEditionIdentityIntegrationTests: XCTestCase {
    private let keys = ["WoowFeatureProviderSpeech", "WoowFeatureAskThisPage", "WoowFeatureBotPush", "WoowFeatureDenyPageMedia",
                        "WoowFeatureOfficeFiles", "WoowFeatureReplyExport", "WoowFeatureLocalAudio",
                        "WoowFeatureSearchEngineChoice", "WoowFeatureLANModelHTTP", "WoowFeatureServiceBrowserOption"]

    func testThePackagedAppCarriesItsEditionSwitches() throws {
        // A missing key reads as on (AppEditionFeatures.flag), so every switch must be written out.
        for key in keys {
            XCTAssertTrue(Bundle.main.object(forInfoDictionaryKey: key) is Bool, "\(key) is an explicit Bool")
        }
        let switches = [AppEditionFeatures.providerSpeech, AppEditionFeatures.askThisPage,
                        AppEditionFeatures.botPush, AppEditionFeatures.denyPageMedia,
                        AppEditionFeatures.officeFiles, AppEditionFeatures.replyExport, AppEditionFeatures.localAudio,
                        AppEditionFeatures.searchEngineChoice, AppEditionFeatures.lanModelHTTP,
                        AppEditionFeatures.serviceBrowserOption]
        switch try XCTUnwrap(Bundle.main.bundleIdentifier) {
        case "io.woowtech.assistant":
            XCTAssertEqual(switches, [true, true, false, true, false, false, false, false, false, true])
        case "io.woowtech.assistant.bot":
            XCTAssertEqual(switches, Array(repeating: true, count: keys.count - 1) + [false])
        case let other: XCTFail("Unknown app \(other)")
        }
        // The packages never read the bundle: the App hands them its switch at launch (C3).
        XCTAssertEqual(ModelTransportPolicy.allowsLocalNetworkHTTP, AppEditionFeatures.lanModelHTTP)
    }

    func testEachAppNamesItsOwnPushPreviewGroupAndFirebaseApp() throws {
        let group = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "WoowBotPreviewAccessGroup") as? String)
        let firebase = Bundle.main.object(forInfoDictionaryKey: "WoowFirebaseAppID") as? String
        switch try XCTUnwrap(Bundle.main.bundleIdentifier) {
        case "io.woowtech.assistant":
            // Never the Bot app's group: another app of the team could read it.
            XCTAssertTrue(group.hasSuffix("io.woowtech.assistant.push-preview"), group)
            XCTAssertEqual(firebase, "", "No Firebase iOS app is registered for the App Store app yet")
        case "io.woowtech.assistant.bot":
            XCTAssertTrue(group.hasSuffix("io.woowtech.assistant.bot.push-preview"), group)
            XCTAssertEqual(firebase, "1:795023111689:ios:289442214db27c7f442ad8")
        case let other: XCTFail("Unknown app \(other)")
        }
        let extensionPlist = Bundle.main.builtInPlugInsURL?.appendingPathComponent("BotNotificationService.appex/Info.plist")
        let notificationService = try XCTUnwrap(extensionPlist.flatMap { NSDictionary(contentsOf: $0) })
        XCTAssertEqual(notificationService["WoowBotPreviewAccessGroup"] as? String, group, "The extension reads the app's own group")
        XCTAssertEqual(notificationService["CFBundleIdentifier"] as? String, (Bundle.main.bundleIdentifier ?? "") + ".NotificationService")
        for key in ["CFBundleShortVersionString", "CFBundleVersion"] {
            XCTAssertEqual(notificationService[key] as? String, Bundle.main.object(forInfoDictionaryKey: key) as? String,
                           "The extension carries the app's \(key)")
        }
    }
}

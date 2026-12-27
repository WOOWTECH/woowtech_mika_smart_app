import XCTest
@testable import WoowAssistant

/// Inspect the actual hosted app bundle. A source table or readable emergency
/// fallback cannot make this packaging acceptance pass.
@MainActor final class AppLanguageIntegrationTests: XCTestCase {
    func testPackagedLanguageTablesAndNativePluralResolution() throws {
        // A Simplified Chinese system has no table of its own (2026-11-13): it reads
        // the Traditional Chinese one.
        let simplifiedSystem = AppLanguage.system.resolve(preferredLanguages: ["zh-Hans-CN"])
        XCTAssertEqual(simplifiedSystem, .traditionalChinese)
        let expected: [(AppDisplayLanguage, String, String, String)] = [
            (.traditionalChinese, "語言與外觀", "1 輪", "2 輪"),
            (simplifiedSystem, "語言與外觀", "1 輪", "2 輪"),
            (.english, "Language and appearance", "1 exchange", "2 exchanges")
        ]
        for (language, title, singular, plural) in expected {
            let directory = try XCTUnwrap(Bundle.main.url(forResource: language.rawValue, withExtension: "lproj"))
            XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("App.strings").path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("App.stringsdict").path))
            let localizer = AppLocalizer(language: language)
            for (message, text) in [(AppText.languageAppearanceTitle, title),
                                    (.drawerRecentTurns(count: 1), singular),
                                    (.drawerRecentTurns(count: 2), plural)] {
                let resolved = localizer.resolve(message)
                XCTAssertEqual(resolved.text, text)
                XCTAssertEqual(resolved.language, language)
                XCTAssertFalse(resolved.usedFallback)
            }
            let original = "%n %#@count@ 原文 🧋"
            XCTAssertTrue(localizer.text(.chatQuotingYou(text: original)).contains(original))
            let search: [AppText] = [.localPDFSearchOpen, .localPDFSearchTitle, .localPDFSearchNotice,
                .localPDFSearchPlaceholder, .localPDFSearchButton, .localPDFSearchInvalid, .localPDFSearchFailed,
                .localPDFSearchEmpty, .localPDFSearchCount(count: 2), .localPDFSearchTruncated(count: 20),
                .localPDFSearchHit(page: 3, index: 1), .localPDFSearchSourceFailed]
            for message in search {
                let resolved = localizer.resolve(message)
                XCTAssertEqual(resolved.language, language)
                XCTAssertFalse(resolved.usedFallback)
                XCTAssertFalse(resolved.text.isEmpty)
            }
        }
        let simplifiedTables = Bundle.main.bundleURL.appendingPathComponent("zh-Hans.lproj")
        for table in ["App.strings", "App.stringsdict"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: simplifiedTables.appendingPathComponent(table).path), table)
        }
    }

    /// iOS picks zh-Hans.lproj for a Simplified Chinese system's permission prompts;
    /// the packaged app carries the Traditional Chinese prompts there and nothing else.
    func testSimplifiedChineseSystemGetsTraditionalPermissionPrompts() throws {
        let simplified = Bundle.main.bundleURL.appendingPathComponent("zh-Hans.lproj")
        let names = try FileManager.default.contentsOfDirectory(atPath: simplified.path).filter { !$0.hasPrefix(".") }
        XCTAssertEqual(names, ["InfoPlist.strings"])
        let prompts = try XCTUnwrap(NSDictionary(contentsOf: simplified.appendingPathComponent("InfoPlist.strings")))
        let traditional = try XCTUnwrap(NSDictionary(contentsOf: Bundle.main.bundleURL
            .appendingPathComponent("zh-Hant.lproj/InfoPlist.strings")))
        XCTAssertEqual(prompts, traditional)
        // Each app packages its own prompts: the App Store app's give an example of their use (2538958b, App
        // Review 5.1.1(ii)); the Bot app's (Configuration/BotResources) leave out websites, which it never gives
        // the microphone (97da960a, Q2). Since owner 12/27 (F4) the App Store app also denies browsed pages, so its
        // prompts name only the selected woowtechbot service's website, which still asks in the app first.
        let microphone = prompts["NSMicrophoneUsageDescription"] as? String
        switch try XCTUnwrap(Bundle.main.bundleIdentifier) {
        case "io.woowtech.assistant":
            XCTAssertEqual(microphone, "渥屋助理會在你用說的輸入訊息（例如用說的列出要買的東西），或在你所選 woowtechbot 服務的網站經你同意使用時使用麥克風。")
            // G5: only the selected woowtechbot service's website gets a location, an approximate one, after the
            // in-app prompt (Play bot_web_location.xml); browsed pages and web tasks are always denied (F5).
            XCTAssertEqual(prompts["NSLocationWhenInUseUsageDescription"] as? String,
                           "渥屋助理只在你所選 woowtechbot 服務的網站要求使用位置、並經你在 App 裡同意時，才把你的大略位置交給該網站（例如查詢附近地點）；不會提供精確位置。")
            let english = try XCTUnwrap(NSDictionary(contentsOf: Bundle.main.bundleURL
                .appendingPathComponent("en.lproj/InfoPlist.strings")))
            XCTAssertEqual(english["NSLocationWhenInUseUsageDescription"] as? String,
                           "woowtech agent gives your approximate location only to your selected woowtechbot service's website, when it asks and you allow it in the app (for example, to find nearby places). It never gives your precise location.")
        case "io.woowtech.assistant.bot": XCTAssertEqual(microphone, "渥屋助理會在你用說的輸入訊息時使用麥克風。")
        case let other: XCTFail("Unknown app \(other)")
        }
    }
}

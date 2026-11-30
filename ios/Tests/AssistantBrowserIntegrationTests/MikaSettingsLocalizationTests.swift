import XCTest
@testable import WoowAssistant

@MainActor final class MikaSettingsLocalizationTests: XCTestCase {
    func testSettingsMemoryAndMCPEntriesHaveCompleteTranslations() {
        // The memory row reads Android's settings_memory_sub with saved routes (4f5cec58, which 5dffdc12 carried
        // into AppText.json).
        let traditional = ["我的資料", "記憶與資料", "記憶、技能、操作路線與網站登入", "網路與連接", "MCP 伺服器", "通知"]
        let samples: [(AppDisplayLanguage, [String])] = [
            (.traditionalChinese, traditional),
            // A Simplified Chinese system shows the Traditional Chinese words.
            (AppLanguage.system.resolve(preferredLanguages: ["zh-Hans-CN"]), traditional),
            (.english, ["My data", "Memory & data", "Memories, skills, saved routes & website sign-ins",
                        "Network & connections", "MCP servers", "Notifications"])
        ]
        let keys: [AppText] = [.settingsHomeMyData, .shellMemoryTitle, .settingsHomeMemoryDetail,
                               .settingsHomeConnections, .shellMCPServers, .settingsNotificationsTitle]
        for (language, expected) in samples {
            let localizer = AppLocalizer(language: language)
            for (key, text) in zip(keys, expected) {
                let resolved = localizer.resolve(key)
                XCTAssertEqual(resolved.text, text)
                XCTAssertEqual(resolved.language, language)
                XCTAssertFalse(resolved.usedFallback)
            }
        }
    }

    func testPackagedSettingsCopyAndExistingStatusMessagesUseChosenLanguage() throws {
        let samples: [(AppDisplayLanguage, String, String, String, String)] = [
            (.traditionalChinese, "設定", "常用", "主模型", "沒有填"),
            // A Simplified Chinese system shows the Traditional Chinese words.
            (AppLanguage.system.resolve(preferredLanguages: ["zh-Hans-CN"]), "設定", "常用", "主模型", "沒有填"),
            (.english, "Settings", "Common", "Main model", "Not entered")
        ]
        for (language, title, group, role, missingKey) in samples {
            let localizer = AppLocalizer(language: language)
            for (key, expected) in [(AppText.settingsHomeTitle, title),
                                    (.settingsHomeBasic, group),
                                    (.settingsModelMain, role),
                                    (.modelsKeyNone, missingKey)] {
                let resolved = localizer.resolve(key)
                XCTAssertEqual(resolved.text, expected)
                XCTAssertEqual(resolved.language, language)
                XCTAssertFalse(resolved.usedFallback)
            }
            for (raw, expected) in [
                ("設定已儲存，尚未驗證連線。", AppText.settingsModelSaved),
                ("新設定已儲存，尚未驗證連線。舊金鑰清理失敗，可用移除功能清除此 App 的模型金鑰。", .settingsModelSavedCleanup),
                ("已移除此 App 的模型設定與金鑰；訊息草稿保留。", .settingsModelRemoved)
            ] {
                XCTAssertEqual(localizer.modelSettingsDisplayMessage(raw), localizer.text(expected))
            }
            for error in [ModelSettingsError.invalidURL, .missingModel, .missingKey,
                          .changedOrigin, .invalidKey, .unavailableKeychain, .tooManyProviders, .consentRequired] {
                let raw = try XCTUnwrap(error.errorDescription)
                XCTAssertEqual(localizer.modelSettingsDisplayMessage(raw),
                               localizer.text(AppLocalizer.modelSettingsError(error)))
            }
            XCTAssertEqual(localizer.modelSettingsDisplayMessage("Keychain 存取失敗（系統代碼 -25300），設定未變更。"),
                           localizer.text(.modelSettingsKeychainStatus(code: "-25300")))
            XCTAssertEqual(localizer.modelSettingsDisplayMessage("來自服務的原始訊息"), "來自服務的原始訊息")
        }
    }
}

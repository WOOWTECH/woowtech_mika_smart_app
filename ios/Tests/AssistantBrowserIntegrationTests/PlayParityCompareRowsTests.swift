import XCTest
import AssistantSkills
@testable import WoowAssistant

/// The App Store app against Play 0.1.37-play.10, item by item, for the rows the
/// comparison table had left as "same, not compared" (docs/play-parity-20261227/
/// platform-diff.md A10, E1, F1): the inbox search, the memory and skills page,
/// and the built-in browser's words.
@MainActor final class PlayParityCompareRowsTests: XCTestCase {
    // MARK: A10 收件匣搜尋

    /// Android botUiFilterHistory searches ConversationSummary.title, which is the renamed title, and every
    /// text of the conversation, ignoring case; a blank search shows everything.
    func testInboxSearchMatchesTheShownTitleAndEveryText() {
        let texts = ["Book a table", "Done: table for two"]
        XCTAssertTrue(BotConversationIndex.matches(query: "", titles: ["Book a table"], texts: texts))
        XCTAssertTrue(BotConversationIndex.matches(query: "dinner", titles: ["Book a table", "Friday dinner"], texts: texts),
                      "A chat renamed in 名稱與圖示 is found by the name the row shows")
        XCTAssertTrue(BotConversationIndex.matches(query: "TWO", titles: ["Book a table"], texts: texts))
        XCTAssertFalse(BotConversationIndex.matches(query: "flight", titles: ["Book a table", "Friday dinner"], texts: texts))
    }

    // MARK: E1 記憶與技能

    /// Android SkillsUi.row: recent = outcomes.takeLast(3) through outcomeLabel, so a run that was never
    /// judged (unreviewed) still takes its place and reads 沒辦成.
    func testSkillRecentResultsFollowPlay() {
        XCTAssertEqual(MemoryDataView.recentOutcomes([.verified, .unreviewed, .failed, .verifierRejected]),
                       [.outcomeFailed, .outcomeFailed, .outcomeReturned])
        XCTAssertEqual(MemoryDataView.recentOutcomes([.unverified, .verified]), [.outcomeUnverified, .outcomeVerified])
        XCTAssertEqual(MemoryDataView.recentOutcomes([]), [])
        let copy = MemoryDataCopy(language: .traditionalChinese)
        XCTAssertEqual(MemoryDataView.recentOutcomes([.unreviewed]).map { copy.text($0) }, ["沒辦成"])
    }

    func testMemoryPageWordsFollowPlay() {
        let hant = MemoryDataCopy(language: .traditionalChinese)
        let english = MemoryDataCopy(language: .english)
        // woowtech strings_woowtech_wording.xml skills_get.
        XCTAssertEqual(hant.text(.getSkills), "取得技能")
        XCTAssertEqual(english.text(.getSkills), "Get skills")
        // routes_count, quantity one and other.
        XCTAssertEqual(english.text(.routeCountDetailOne, Int64(1)), "1 route · repeats what worked before, faster")
        XCTAssertEqual(english.text(.routeCountDetail, Int64(2)), "2 routes · repeats what worked before, faster")
        XCTAssertEqual(hant.text(.routeCountDetailOne, Int64(1)), "1 條 · 做過的事下次照著做，更快")
    }

    /// Android MemoryViewModel SKILL_PROBLEMS and restorePreviousSkill, in both languages.
    func testSkillProblemsAndRestoreFailureFollowPlay() {
        let english = AppLocalizer(language: .english)
        let cases: [(Error, String, String)] = [
            (SkillsError.invalidName, "技能名只能用小寫字母、數字和連字元", "Skill names may only use lowercase letters, digits and hyphens"),
            (SkillsError.missingDescription, "要寫一句描述（description）", "Needs a one-line description"),
            (SkillRestoreFailure(), "恢復舊技能失敗，請稍後重試。", "Couldn’t restore the old skill. Try again later."),
        ]
        for (error, hant, en) in cases {
            let message = LearningStore.message(error)
            XCTAssertEqual(message, hant)
            XCTAssertEqual(english.stored(message), en)
        }
        XCTAssertEqual(LearningStore.message(SkillsError.invalidFrontMatter), "這份技能的格式不對，沒有收下",
                       "Anything else is still skill_bad_format")
    }

    // MARK: F1 瀏覽器

    func testBrowserWordsFollowPlay() {
        let hant = AppLocalizer(language: .traditionalChinese)
        let english = AppLocalizer(language: .english)
        let expected: [(AppText, String, String)] = [
            (.browserChromeClosePage, "關閉網頁", "Close page"),
            (.browserChromeBack, "返回", "Back"),
            (.browserChromeForward, "前進", "Forward"),
            (.browserChromeShare, "分享", "Share"),
            (.browserChromeReload, "重新整理", "Refresh"),
            (.browserChromeOpenOutside, "在其他瀏覽器裡開啟", "Open in another browser"),
            (.browserChromeSwitchDesktop, "換成電腦版", "Switch to desktop version"),
            (.browserChromeSwitchMobile, "換回手機版", "Switch to mobile version"),
            (.browserKeepDesktop, "這個網站下次也用電腦版", "This site will use the desktop version next time too"),
            (.browserKeepMobile, "這個網站下次也用手機版", "This site will use the mobile version next time too"),
            (.browserSwitchedDesktop, "已換成電腦版，這個網站下次也用電腦版", "Switched to desktop; this site will use it next time too"),
            (.browserSwitchedMobile, "已換回手機版，這個網站下次也用手機版", "Switched to mobile; this site will use it next time too"),
            (.browserFavorited, "已加入常用網站", "Added to favorites"),
            (.browserUnfavorited, "已從常用網站移除", "Removed from favorites"),
            (.browserLinkCopied, "連結已複製", "Link copied"),
        ]
        for (text, zh, en) in expected {
            XCTAssertEqual(hant.text(text), zh, text.key)
            XCTAssertEqual(english.text(text), en, text.key)
        }
    }
}

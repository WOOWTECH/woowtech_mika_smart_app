import XCTest
import AssistantMemory
import AssistantPersistence
import AssistantSkills
@testable import WoowAssistant

/// A key store for one test: refuse = a Keychain that will not answer now (locked, busy).
private final class ParityLearningKeys: LearningKeyStore {
    var values: [String: Data] = [:]
    var refuse = false
    func read(id: String) throws -> Data? {
        if refuse { throw LearningFileError.unavailable }
        return values[id]
    }
    func insert(_ key: Data, id: String) throws { values[id] = key }
    func remove(id: String) throws { values.removeValue(forKey: id) }
    func removeAll(except id: String) throws { values = values.filter { $0.key == id } }
}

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

    /// Play memory_learn / memory_learn_sub (the switch is skills and App knowledge), memory_clear_body
    /// (Play's list, without the profile), memory_unreadable, and web_data_note with 裝置 for 手機.
    func testSwitchClearAndSignInWordsFollowPlay() {
        let hant = MemoryDataCopy(language: .traditionalChinese)
        let english = MemoryDataCopy(language: .english)
        XCTAssertEqual(hant.text(.learnSkills), "從做過的事裡學（技能和 App 知識）")
        XCTAssertEqual(hant.text(.learnSkillsSub), "學到的技能和 App 知識要你收下才會用")
        XCTAssertEqual(english.text(.learnSkills), "Learn from past tasks (skills and app notes)")
        XCTAssertEqual(english.text(.learnSkillsSub), "What woowtech agent learns is used only after you accept it")
        XCTAssertEqual(hant.text(.clearBody), "所有記憶、學到的技能和草稿都會刪掉。")
        XCTAssertEqual(english.text(.clearBody), "All memory, learned skills and drafts will be deleted.")
        XCTAssertEqual(hant.text(.setAside), "之前的記憶讀不出來，已另存，現在從空開始。")
        XCTAssertEqual(english.text(.setAside), "Earlier memory couldn’t be read; it was set aside and woowtech agent starts fresh.")
        XCTAssertEqual(hant.text(.signInsNote), "網站的登入資料只存在這臺裝置上渥屋助理的私有目錄裡，沒有另行加密，和系統瀏覽器的保護程度相同。")
        XCTAssertEqual(english.text(.signInsNote),
                       "Website sign-in data is stored only in woowtech agent’s private folder on this device, without extra encryption — the same protection as the system browser.")
        // Play memory_unavailable: a change while the file cannot be read.
        XCTAssertEqual(LearningStore.message(LearningFileError.notLoaded), "記憶暫時讀不出來，稍後再試")
        XCTAssertEqual(AppLocalizer(language: .english).stored(LearningStore.message(LearningFileError.notLoaded)),
                       "Memory can’t be read right now; try again later")
    }

    /// Play SkillsSection AppKnowledgeItem: the state line, 收下試用 on a draft, 歸檔 unless proven or stood in for.
    /// Play's App knowledge headings, which stay hidden here because there is none.
    func testAppKnowledgeRowsFollowPlay() {
        let hant = MemoryDataCopy(language: .traditionalChinese)
        func row(_ stage: AppKnowledgeRow.Stage, revision: Bool = false, replaced: Bool = false) -> AppKnowledgeRow {
            AppKnowledgeRow(id: "a", name: "App", markdown: "", stage: stage, revision: revision, replaced: replaced)
        }
        XCTAssertEqual(hant.text(row(.draft).stageKey), "補充，還沒用上")
        XCTAssertEqual(hant.text(row(.draft, revision: true).stageKey), "修訂，還沒用上")
        XCTAssertEqual(hant.text(row(.trial).stageKey), "試用中，還沒用它辦成過事")
        XCTAssertEqual(hant.text(row(.verified).stageKey), "用它辦成過事")
        XCTAssertEqual(hant.text(row(.archived).stageKey), "已歸檔")
        XCTAssertEqual(hant.text(row(.verified, replaced: true).stageKey), "暫時由試用中的修訂頂替")
        XCTAssertTrue(row(.draft).canArchive && row(.trial).canArchive)
        XCTAssertFalse(row(.verified).canArchive || row(.trial, replaced: true).canArchive)
        XCTAssertEqual(hant.text(.appKnowledgeDrafts), "App 知識的補充與修訂")
        XCTAssertEqual(hant.text(.appKnowledge), "App 知識")
        XCTAssertEqual(hant.text(.appKnowledgeArchive), "歸檔")
    }

    /// Play EncryptedMemoryFile and MemoryStore: a damaged file is set aside under <name>.broken-<time>,
    /// never overwritten, and memory starts from empty with a notice; a Keychain that will not answer now
    /// is not damage, the file stays, a change says 記憶暫時讀不出來，稍後再試 and the store is read again
    /// later; 全部清除 deletes the set-aside copies.
    func testDamagedMemoryFileIsSetAsideLikePlay() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("woow-parity-e1-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("learning.vault"), keys = ParityLearningKeys()
        func open() -> LearningStore { LearningStore(vault: EncryptedLearningFile(url: file, keys: keys)) }
        let store = open()
        XCTAssertTrue(store.mutateMemory { try $0.add(kind: .fact, content: "Likes oolong") })
        let saved = try Data(contentsOf: file)

        keys.refuse = true
        let locked = open()
        XCTAssertFalse(locked.available)
        XCTAssertNil(locked.setAsideNotice)
        XCTAssertNil(locked.error, "Like Play, a file that cannot be read yet says nothing until a change")
        XCTAssertEqual(try Data(contentsOf: file), saved)
        XCTAssertFalse(locked.mutateMemory { try $0.add(kind: .fact, content: "Not now") })
        XCTAssertEqual(locked.error, "記憶暫時讀不出來，稍後再試")
        XCTAssertFalse(locked.reloadIfNeeded())
        XCTAssertEqual(try Data(contentsOf: file), saved)
        keys.refuse = false
        XCTAssertTrue(locked.reloadIfNeeded())
        XCTAssertEqual(locked.memory.memories.map(\.content), ["Likes oolong"])
        keys.refuse = true
        let atTask = open()
        keys.refuse = false
        _ = atTask.contextMessages(for: "anything")
        XCTAssertTrue(atTask.available, "A task start reads the store again, like Play's reloadIfNeeded")

        try Data("not a vault".utf8).write(to: file, options: .atomic)
        let damaged = open()
        XCTAssertTrue(damaged.available)
        XCTAssertTrue(damaged.memory.memories.isEmpty)
        let name = try XCTUnwrap(damaged.setAsideNotice)
        XCTAssertTrue(name.hasPrefix("learning.vault.broken-"))
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(name)), Data("not a vault".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "Nothing is written before the next change")
        XCTAssertTrue(damaged.mutateMemory { try $0.add(kind: .fact, content: "Fresh start") })
        XCTAssertEqual(open().memory.memories.map(\.content), ["Fresh start"])
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(name)), Data("not a vault".utf8))

        // The vault's key is gone: damage too (Play: 密钥失效), set aside beside the first copy.
        keys.values.removeAll()
        let keyless = open()
        XCTAssertTrue(keyless.available && keyless.memory.memories.isEmpty)
        XCTAssertNotEqual(try XCTUnwrap(keyless.setAsideNotice), name)
        XCTAssertTrue(keyless.clearAll())
        XCTAssertNil(keyless.setAsideNotice)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.contains(".broken-") }, [])
        XCTAssertTrue(open().available)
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

    // MARK: G1 新增服務

    /// Play e1606772 res/values and values-b+zh+Hant (bot_web_entry.xml, bot_services.xml, bot_pairing_screen.xml), word for
    /// word; only bot_services_qr_failed names camera access instead of Google Play services, and the native notice
    /// says 這台裝置 / this device where Play says 手機 / phone (owner 12/28: iOS always says 裝置).
    func testAddServiceWordsFollowPlay() {
        let hant = AppLocalizer(language: .traditionalChinese)
        let english = AppLocalizer(language: .english)
        let expected: [(AppText, String, String)] = [
            (.botWebEntryTitle, "開啟服務網站", "Open service website"),
            (.botWebEntryNotice, "網站有獨立的登入狀態。尚未登入時，必須在網站登入或配對才能使用工作區。",
             "The website has its own sign-in. If you are not signed in there, you must sign in or pair on the website to use the workspace."),
            (.botWebEntryNativeNotice(origin: "https://bot.example.com"),
             "既有原生連線：https://bot.example.com。原生資料會保留在這台裝置上；網站使用獨立登入狀態。請選擇下方既有網站設定檔，或建立獨立設定檔。",
             "Existing native connection: https://bot.example.com. Its data stays on this device; the website uses a separate session. Choose an existing website profile below or create a separate one."),
            (.botWebEntryAddress, "服務網址（https://bot.example.com）", "Service origin (https://bot.example.com)"),
            (.botWebEntryEmailTitle, "電子信箱登入", "Email sign-in"),
            (.botWebEntryEmailOpen, "開啟網站登入", "Open website for sign-in"),
            (.botWebEntryEmailNewProfile, "建立新設定檔並開啟網站", "Create new profile and open website"),
            (.botWebEntryExistingProfiles, "或開啟此網址的既有網站設定檔：", "Or open an existing website profile for this address:"),
            (.botWebEntryPairTitle, "配對碼", "Pairing code"),
            (.botWebEntryLinkPlaceholder, "貼上配對連結", "Paste a pairing link"),
            (.botWebEntryLinkContinue, "使用連結繼續", "Continue with link"),
            (.botWebEntryScanQr, "掃描配對 QR", "Scan pairing QR"),
            (.botWebEntryCode, "配對碼", "Pairing code"),
            (.botWebEntryPairContinue, "繼續至網站", "Continue to website"),
            (.botWebEntryInvalidHttps, "請輸入名稱與 HTTPS 服務來源網址，不含路徑、登入碼、帳密或查詢參數。",
             "Enter a name and an HTTPS origin only: no path, sign-in code, credentials, or query."),
            (.botWebEntryQrInvalid, "此 QR 不是目前服務的有效配對連結。", "This QR is not a valid pairing link for this service."),
            (.botWebEntryQrFailed, "無法掃描，請確認相機權限後重試。", "Unable to scan. Check camera access and try again."),
            (.botWebEntryCancel, "取消", "Cancel"),
            (.botWebEntryPairConfirmTitle, "連線至此服務？", "Connect to this service?"),
            (.botWebEntryPairConfirm(origin: "https://bot.example.com"),
             "要開啟 https://bot.example.com 的配對頁面嗎？配對碼會交由此網站處理一次，結果以網站顯示為準。",
             "Open the pairing page on https://bot.example.com? The code will be sent to this website once; its result is shown by the website."),
            (.botWebEntryPairExisting, "或在既有網站設定檔配對：", "Or pair in an existing website profile:"),
            (.botWebEntryPairSeparate, "建立新的網站設定檔", "Create new website profile"),
        ]
        for (text, zh, en) in expected {
            XCTAssertEqual(hant.text(text), zh, text.key)
            XCTAssertEqual(english.text(text), en, text.key)
        }
    }
}

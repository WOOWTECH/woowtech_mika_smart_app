import Foundation

/// Use the same query for filtering and choosing the empty-state message.
func normalizedMemorySearch(_ query: String) -> String {
    query.trimmingCharacters(in: .whitespacesAndNewlines)
}

func emptyMemoryMessage(for query: String, pending: Bool) -> MemoryDataKey {
    if normalizedMemorySearch(query).isEmpty { return pending ? .emptyPending : .emptyMemory }
    return pending ? .pendingNotFound : .memoryNotFound
}

/// Play AppKnowledgeRow (MemoryViewModel.kt): one App knowledge note. [revision] is a draft that
/// revises the note in use; [replaced] is a note a revision on trial stands in for, only shown.
struct AppKnowledgeRow: Identifiable, Equatable {
    enum Stage: Equatable { case draft, trial, verified, archived }
    let id: String
    let name: String
    let markdown: String
    var stage: Stage
    var revision = false
    var changedLines: [String] = []
    var replaced = false

    /// Play AppKnowledgeItem's state line.
    var stageKey: MemoryDataKey {
        if replaced { return .appKnowledgeReplaced }
        switch stage {
        case .draft: return revision ? .appKnowledgeRevision : .appKnowledgeAddition
        case .trial: return .skillTrial
        case .verified: return .appKnowledgeVerified
        case .archived: return .appKnowledgeArchived
        }
    }

    /// Play: 歸檔 for a note not yet proven in a task and not stood in for.
    var canArchive: Bool { stage != .verified && !replaced }
}

// Closed, memory-specific display keys. Keep this table separate from the
// generated shared AppText catalog so independent UI work does not reorder it.
enum MemoryDataKey: String, CaseIterable {
    case title, tabMemory, tabSkills, tabPending, tabPendingCount
    case selected, unselected, search, setAside, dismissNotice
    case routeTitle, routeCount, webLogins, storedData
    case signInsManage, signInsSignOutSite, signInsSignedOut
    case signInsSignedInByYou, signInsLastVisit, signInsYouSignedIn
    case signInsOpenLogin, signInsCount, signInsCountOne
    case signInsAllTitle, signInsAllQuestion, signInsAllBody, signInsAll, signInsAllDone, signInsNote, signInsSaveFailed
    case routesSaved, routesClearAll, routesClearTitle, routesClearBody, clear
    case clearAll, clearSubtitle
    case emptyMemory, memoryNotFound, addMemory, emptyPending, pendingNotFound
    case pendingProcedure, pendingSkills
    case manualSource, originalContent
    case accept, reject, edit, unpin, pin, delete
    case kindAbout, kindPreferences, kindProcedures
    case emptySkills, skillsScope, mineSkills, importSkill, importHint
    case getSkills
    case changedLines
    case acceptTrial, editDraft, fullText, skillSuspended, skillTrial
    case enableReference, share, restorePrevious
    case skillUserCreated
    case useMemory, useMemorySub, autoRemember, autoRememberSub
    case learnSkills, learnSkillsSub, switches
    case preferenceSaveFailed, preferenceStillOn, preferenceStillOff
    case memoryEditorKind, memoryEditorContent, memoryEditorKeywords
    case memoryEditorAddTitle, memoryEditorEditTitle, cancel, save, doneTyping
    case skillEditorImportHelp, skillEditorEditHelp, skillEditorImportTitle, skillEditorEditTitle
    case importAction, done
    case continueClear
    case saidSource, sourceDayFormat, kindFact, skillImported, routeCountDetail
    case pinnedPrefix, hideFullText, skillRecent, outcomeVerified, outcomeUnverified, outcomeReturned, outcomeFailed
    case clearQuestion, clearSure, clearBody, clearFinal, gotIt, skillImportedNotice, routeCountOne, routeCountDetailOne
    case appKnowledgeDrafts, appKnowledge, appKnowledgeAddition, appKnowledgeRevision, appKnowledgeReplaced
    case appKnowledgeVerified, appKnowledgeArchived, appKnowledgeArchive

    var key: String { "memoryData." + rawValue }

    var translations: (hant: String, en: String) {
        switch self {
        case .title: return ("記憶與資料", "Memory & data")
        case .tabMemory: return ("記憶", "Memory")
        case .tabSkills: return ("技能", "Skills")
        case .tabPending: return ("待確認", "To review")
        case .tabPendingCount: return ("待確認 %lld", "To review %lld")
        case .selected: return ("已選取", "Selected")
        case .unselected: return ("未選取", "Not selected")
        case .search: return ("搜尋", "Search")
        // Play memory_unreadable: a damaged memory file was set aside and memory starts from empty.
        case .setAside: return ("之前的記憶讀不出來，已另存，現在從空開始。", "Earlier memory couldn’t be read; it was set aside and woowtech agent starts fresh.")
        case .dismissNotice: return ("關閉提示", "Dismiss")
        case .routeTitle: return ("記住的操作路線", "Saved routes")
        case .routeCount: return ("%lld 條", "%lld routes")
        case .webLogins: return ("網站登入", "Website sign-ins")
        case .storedData: return ("儲存的資料", "Saved data")
        // Play's WebSitesSection (web_*) and RoutesScreen (routes_*), with the app name.
        // The b13 texts (empty list, a check or block, web task visits) are in AppText.
        case .signInsManage: return ("管理", "Manage")
        case .signInsSignedInByYou: return ("在渥屋助理裡登入過", "Signed in within woowtech agent")
        case .signInsLastVisit: return ("最近造訪 %@", "Last visited %@")
        case .signInsYouSignedIn: return ("你在渥屋助理裡登入過這個網站。", "You signed in to this site within woowtech agent.")
        case .signInsOpenLogin: return ("開啟登入", "Open sign-in")
        case .signInsCount: return ("%lld 個", "%lld sites")
        case .signInsCountOne: return ("%lld 個", "%lld site")
        case .signInsSignOutSite: return ("登出這個網站", "Sign out of this site")
        case .signInsSignedOut: return ("已登出 %@。個別網站的登入可能仍在，如需徹底清除請用「全部登出」。",
                                        "Signed out of %@. Some sign-ins may remain; use “Sign out of all” to clear everything.")
        case .signInsAllTitle: return ("全部登出並清除網頁資料", "Sign out of all and clear web data")
        case .signInsAllQuestion: return ("全部登出並清除網頁資料？", "Sign out of all and clear web data?")
        case .signInsAllBody: return ("會登出內建瀏覽器裡的所有網站，並清除它們存在渥屋助理裡的網頁資料。之後渥屋助理用網頁辦事時要重新登入。",
                                      "Signs out of every site in the built-in browser and clears their web data stored in woowtech agent. woowtech agent will need to sign in again when it uses those sites.")
        case .signInsAll: return ("全部登出", "Sign out of all")
        case .signInsAllDone: return ("已全部登出並清除網頁資料。", "Signed out of all and cleared web data.")
        case .signInsSaveFailed: return ("網站資料可能已清除，但登入清單無法儲存。請解鎖裝置後重試。", "Website data may have been cleared, but the sign-in list could not be saved. Unlock the device and try again.")
        // Play web_data_note word for word, except 裝置 for Play's 手機 (an iPad is not a phone).
        case .signInsNote: return ("網站的登入資料只存在這臺裝置上渥屋助理的私有目錄裡，沒有另行加密，和系統瀏覽器的保護程度相同。",
                                   "Website sign-in data is stored only in woowtech agent’s private folder on this device, without extra encryption — the same protection as the system browser.")
        case .routesSaved: return ("已記住的操作路線", "Saved routes")
        case .routesClearAll: return ("全部清除", "Clear all")
        case .routesClearTitle: return ("清除全部已記住的操作路線？", "Clear all saved routes?")
        case .routesClearBody: return ("清除後，做過的事下次會重新一步步來做，不影響別的設定。",
                                       "After clearing, woowtech agent works things out step by step again next time. Other settings aren’t affected.")
        case .clear: return ("清除", "Clear")
        case .clearAll: return ("全部清除", "Clear all")
        case .clearSubtitle: return ("刪掉所有記憶和學到的技能", "Delete all memory and learned skills")
        case .emptyMemory: return ("還沒有記住的事", "Nothing remembered yet")
        case .memoryNotFound: return ("沒有找到", "Nothing found")
        case .addMemory: return ("手寫一條", "Write one yourself")
        case .emptyPending: return ("沒有等你確認的東西", "Nothing to review")
        case .pendingNotFound: return ("沒有找到", "Nothing found")
        case .pendingProcedure: return ("等你批准的記憶", "Memory waiting for your OK")
        case .pendingSkills: return ("新技能草稿，收下後先試用", "New skill drafts — tried out after you accept")
        // Play memory_manual and memory_said (date_pattern_md): the user's own words.
        case .manualSource: return ("你手寫的", "Written by you")
        case .originalContent: return ("原來：%@", "Was: %@")
        case .accept: return ("好", "OK")
        case .reject: return ("不要", "No thanks")
        case .edit: return ("改一改", "Edit")
        case .unpin: return ("取消置頂", "Unpin")
        case .pin: return ("置頂", "Pin")
        case .delete: return ("刪除", "Delete")
        case .kindAbout: return ("關於你", "About you")
        case .kindPreferences: return ("偏好", "Preferences")
        case .kindProcedures: return ("做法", "How-tos")
        case .emptySkills: return ("還沒有學到的技能", "No learned skills yet")
        case .skillsScope: return ("收下並啟用的技能只是對話時參考的文字，不會執行程式、控制其他 App 或授予工具權限。", "Accepted, enabled skills are only text the model refers to in chat. They can’t run code, control other apps, or grant tools.")
        case .mineSkills: return ("我的技能", "My skills")
        case .importSkill: return ("匯入技能", "Import a skill")
        case .importHint: return ("貼上別人分享的技能全文", "Paste a skill someone shared with you")
        // Play woowtech strings_woowtech_wording.xml skills_get.
        case .getSkills: return ("取得技能", "Get skills")
        case .changedLines: return ("改了這幾行：", "Changed lines:")
        case .acceptTrial: return ("收下試用", "Accept and try")
        case .editDraft: return ("改一改", "Edit")
        case .fullText: return ("看全文", "View full text")
        // Play skills_suspended and skills_trial; a skill in use has no state line.
        case .skillSuspended: return ("已停用", "Paused")
        case .skillTrial: return ("試用中，還沒用它辦成過事", "On trial, no task done with it yet")
        case .enableReference: return ("啟用文字參考", "Enable text reference")
        case .share: return ("分享技能", "Share skill")
        case .restorePrevious: return ("恢復上一版", "Restore previous version")
        case .skillUserCreated: return ("按你的要求寫下", "Written at your request")
        case .useMemory: return ("使用記憶", "Use memory")
        case .useMemorySub: return ("關掉後不讀也不記", "When off, woowtech agent neither reads nor saves memory")
        case .preferenceSaveFailed: return ("設定未儲存", "Setting not saved")
        case .preferenceStillOn: return ("「%@」畫面仍顯示開啟。請稍後重試；若資料已在其他位置變更，請重新讀取後再試。", "“%@” still shows as on. Try again later; if data changed elsewhere, reload it first.")
        case .preferenceStillOff: return ("「%@」畫面仍顯示關閉。請稍後重試；若資料已在其他位置變更，請重新讀取後再試。", "“%@” still shows as off. Try again later; if data changed elsewhere, reload it first.")
        case .autoRemember: return ("自動記住我說過的事", "Remember what I say")
        case .autoRememberSub: return ("任務結束後從你的原話裡整理", "Organized from your own words after each task")
        // Play memory_learn / memory_learn_sub. Like Play, saved routes do not follow this switch.
        case .learnSkills: return ("從做過的事裡學（技能和 App 知識）", "Learn from past tasks (skills and app notes)")
        case .learnSkillsSub: return ("學到的技能和 App 知識要你收下才會用", "What woowtech agent learns is used only after you accept it")
        case .switches: return ("開關", "Switches")
        case .memoryEditorKind: return ("種類", "Type")
        // Play's EditDialog: memory_add or edit_it, memory_content and memory_keywords.
        case .memoryEditorContent: return ("內容", "Content")
        case .memoryEditorKeywords: return ("檢索詞（空格分開）", "Keywords (separated by spaces)")
        case .memoryEditorAddTitle: return ("手寫一條", "Write one yourself")
        case .memoryEditorEditTitle: return ("改一改", "Edit")
        case .cancel: return ("取消", "Cancel")
        case .save: return ("儲存", "Save")
        case .doneTyping: return ("完成輸入", "Done typing")
        // Play skills_import with skills_import_hint, and skills_edit_title.
        case .skillEditorImportHelp: return ("會先放進「待確認」，你看過、收下後才會用。", "It goes to “To review” first and isn’t used until you read it and accept it.")
        case .skillEditorEditHelp: return ("看過全文再收下試用；不會執行程式或授予工具權限。", "Read the full text, then accept it for a trial. It can’t run code or grant tool access.")
        case .skillEditorImportTitle: return ("匯入技能", "Import a skill")
        case .skillEditorEditTitle: return ("改一改再試用", "Edit, then try")
        case .importAction: return ("匯入", "Import")
        case .done: return ("完成", "Done")
        case .continueClear: return ("繼續", "Continue")
        case .saidSource: return ("你在 %@說：『%@』", "You said on %@: “%@”")
        // A date format, not text: Play's date_pattern_md.
        case .sourceDayFormat: return ("M 月 d 日", "MMM d")
        // The add dialog's kinds are 事實／偏好／做法; the list headers say 關於你.
        case .kindFact: return ("事實", "Facts")
        case .skillImported: return ("匯入的", "Imported")
        // Play routes_count on the routes page; the memory page row shows routeCount.
        case .routeCountDetail: return ("%lld 條 · 做過的事下次照著做，更快", "%lld routes · repeats what worked before, faster")
        // Play memory_pinned_prefix, skills_hide_full, skills_recent and the run results it lists.
        case .pinnedPrefix: return ("已置頂 · ", "Pinned · ")
        case .hideFullText: return ("收起全文", "Hide full text")
        case .skillRecent: return ("最近：%@", "Recent: %@")
        case .outcomeVerified: return ("核查通過", "Check passed")
        case .outcomeUnverified: return ("沒能核實", "Couldn’t verify")
        case .outcomeReturned: return ("核查退回", "Sent back by the check")
        case .outcomeFailed: return ("沒辦成", "Didn’t work out")
        // Play memory_clear_q / memory_clear_sure / memory_clear_body / memory_clear_final, as Play lists it.
        // What goes is Play's wipeAll too: the profile goes with the memory, as Play's memory folder does.
        case .clearQuestion: return ("全部清除？", "Clear everything?")
        case .clearSure: return ("真的要清除嗎？", "Really clear?")
        case .clearBody: return ("所有記憶、學到的技能和草稿都會刪掉。", "All memory, learned skills and drafts will be deleted.")
        case .clearFinal: return ("清除後不能恢復。", "This can’t be undone.")
        case .gotIt: return ("知道了", "Got it")
        case .skillImportedNotice: return ("已匯入，到「待確認」裡看看再收下。", "Imported. Review it under “To review”.")
        case .routeCountOne: return ("%lld 條", "%lld route")
        // Play routes_count, quantity one.
        case .routeCountDetailOne: return ("%lld 條 · 做過的事下次照著做，更快", "%lld route · repeats what worked before, faster")
        // Play skills_app_*, skills_verified, skills_archived and skills_archive (SkillsSection AppKnowledgeItem).
        case .appKnowledgeDrafts: return ("App 知識的補充與修訂", "App knowledge updates")
        case .appKnowledge: return ("App 知識", "App knowledge")
        case .appKnowledgeAddition: return ("補充，還沒用上", "New notes, not in use yet")
        case .appKnowledgeRevision: return ("修訂，還沒用上", "Revision, not in use yet")
        case .appKnowledgeReplaced: return ("暫時由試用中的修訂頂替", "Temporarily replaced by the revision on trial")
        case .appKnowledgeVerified: return ("用它辦成過事", "Worked in a task")
        case .appKnowledgeArchived: return ("已歸檔", "Archived")
        case .appKnowledgeArchive: return ("歸檔", "Archive")
        }
    }
}

struct MemoryDataCopy {
    let language: AppDisplayLanguage

    func text(_ key: MemoryDataKey, _ arguments: CVarArg...) -> String {
        let translations = key.translations
        let format: String
        switch language {
        case .traditionalChinese: format = translations.hant
        case .english: format = translations.en
        }
        guard !arguments.isEmpty else { return format }
        return String(format: format, locale: Locale(identifier: language.rawValue), arguments: arguments)
    }
}

import AssistantMemory
import AssistantBrowser
import AssistantModels
import AssistantPersistence
import AssistantSkills
import Combine
import Foundation

private struct LearningSnapshot: Codable {
    let version: Int
    let memory: MemoryState
    let skills: SkillsState
    let websites: WebsiteKnowledgeState?
    let routes: WebRouteState?
    let profile: UserProfileState?
    init(memory: MemoryState = .init(), skills: SkillsState = .init(),
         websites: WebsiteKnowledgeState = .init(), routes: WebRouteState = .init(),
         profile: UserProfileState = .init()) {
        version = 2; self.memory = memory; self.skills = skills
        self.websites = websites; self.routes = routes; self.profile = profile
    }
}

/// Play AppKnowledgeRow (MemoryViewModel.kt): one App knowledge note. `revision` is a draft that
/// revises the note in use; `replaced` is a note a revision on trial stands in for, only shown.
/// The memory page's state line is `stageKey` (MemoryDataView.swift).
struct AppKnowledgeRow: Identifiable, Equatable {
    enum Stage: Equatable { case draft, trial, verified, archived }
    let id: String
    let name: String
    let markdown: String
    var stage: Stage
    var revision = false
    var changedLines: [String] = []
    var replaced = false

    /// Play: 歸檔 for a note not yet proven in a task and not stood in for.
    var canArchive: Bool { stage != .verified && !replaced }
}

/// 恢復上一版 could not put the previous version back (Android restorePreviousSkill's skill_restore_failed).
struct SkillRestoreFailure: Error, Equatable {}

/// A line under the chat after Play's RunLearning (RunLearning.kt:85-157,
/// strings_task.xml skill_learned / skill_verified / skill_suspended).
struct ChatSkillNote: Equatable, Identifiable {
    enum Kind: Equatable {
        /// A new draft waits under 待確認; 看看 opens it.
        case learned(draftID: UUID, description: String)
        /// A skill used in a run judged done (also when it was already in use, like Play).
        case verified(name: String)
        /// A skill that kept not working was paused.
        case suspended
    }
    let id = UUID()
    let kind: Kind
}

@MainActor
final class LearningStore: ObservableObject, SkillAuthoringStoring {
    @Published private(set) var memory = MemoryState()
    @Published private(set) var skills = SkillsState()
    @Published private(set) var websites = WebsiteKnowledgeState()
    @Published private(set) var routes = WebRouteState()
    @Published private(set) var profile = UserProfileState()
    @Published private(set) var notes: [MemoryNote] = []
    /// Play's skill notes under a reply: learned, now in regular use, paused.
    @Published private(set) var skillNotes: [ChatSkillNote] = []
    /// Set by 看看 under a learned-skill note; the memory page opens 待確認.
    @Published private(set) var pendingSkillsRequest: UUID?
    @Published private(set) var error: String?
    @Published private(set) var notice: String?
    @Published private(set) var isLearning = false
    @Published private(set) var available = false
    /// Play MemoryUi.brokenNotice: the name a damaged vault was set aside under this session;
    /// the memory page says 之前的記憶讀不出來，已另存，現在從空開始。 until 全部清除.
    @Published private(set) var setAsideNotice: String?
    /// Play's App knowledge (AppKnowledgeDraftStore): notes about other apps, learned while operating
    /// them. This app never operates other apps, so nothing adds to it and it stays empty, which
    /// hides both App knowledge sections on the memory page, as in Play's store build.
    @Published private(set) var appKnowledge: [AppKnowledgeRow] = []
    private var vault: EncryptedLearningFile?
    private var loadedRevision: Data?
    private var hasLoadedRevision = false
    private var extraction: Task<Void, Never>?
    private var extractionID: UUID?
    private(set) var generation = UUID()
    var onUserChange: (() -> Void)?
    var referenceSnapshots: [WeakLearningRunSnapshot] = []
    var referenceEditInProgress = false

    /// The snapshot and the persistent ciphertext must still match while the
    /// caller owns this lease. No blocking wait is allowed on the main actor.
    func acquireCurrentReferenceLease() throws -> EncryptedLearningFile.ExclusiveLease {
        guard available, hasLoadedRevision, let vault else { throw LearningFileError.notLoaded }
        let lease = try vault.acquireExclusiveAccess(nonBlocking: true)
        do {
            guard try vault.diskRevision() == loadedRevision else { throw LearningFileError.conflict }
            return lease
        } catch {
            lease.release()
            throw error
        }
    }

    init() {
        do {
            let location = try Self.location()
            let file = EncryptedLearningFile(url: location.url,
                keys: LearningKeychainStore(service: location.service))
            vault = file
            if location.reset {
                _ = try file.withExclusiveAccess(nonBlocking: true) { try file.save(LearningSnapshot(), rotateKey: true) }
            }
            reload()
        } catch {
            // Like Play's MemoryStore, a store that cannot be read says nothing until a write
            // (記憶暫時讀不出來，稍後再試).
            available = false
        }
    }

    /// Allows isolated tests to exercise the real encrypted store without the
    /// personal Keychain service or production Application Support location.
    init(vault: EncryptedLearningFile) {
        self.vault = vault
        reload()
    }

    func reload() {
        revokeRunReferences()
        onUserChange?()
        cancelLearning()
        if let failure = load() {
            // Play shows nothing for a file it cannot read yet; only another writer holding it is said.
            error = (failure as? LearningFileError) == .busy ? Self.message(failure) : nil
        }
    }

    /// Play MemoryStore.reloadIfNeeded: a store that could not be read is read again at the start
    /// of a chat task, when the memory page opens and before its 全部清除 asks to confirm. A store
    /// that is already read is left as it is. Says nothing when the file still cannot be read.
    /// Unlike Play, a change itself does not reread first: after a failed save the store must be
    /// read again before it writes (EncryptedLearningFile), and the change says
    /// 記憶暫時讀不出來，稍後再試 until then.
    @discardableResult
    func reloadIfNeeded() -> Bool {
        if available { return true }
        guard load() == nil else { return false }
        revokeRunReferences()
        cancelLearning()
        return true
    }

    /// A snapshot that opened but is not a version this app reads.
    private struct DamagedSnapshot: Error {}

    /// Reads the vault and publishes it. A damaged vault is set aside and the store starts from
    /// empty, like Play's EncryptedMemoryFile (之前的記憶讀不出來，已另存，現在從空開始。); a file
    /// that cannot be read now (locked device, Keychain, another writer) keeps the store closed for
    /// writes and keeps what is shown. Returns the failure, nil when the store is read.
    private func load() -> Error? {
        hasLoadedRevision = false
        do {
            guard let vault else { throw LearningFileError.unavailable }
            var setAside: String?
            let snapshot = try vault.withExclusiveAccess(nonBlocking: true) { () throws -> LearningSnapshot in
                var reachedLoad = false
                do {
                    // Retain even an unreadable snapshot's opaque revision so an
                    // explicit clear-all can detect a change since confirmation.
                    loadedRevision = try vault.diskRevision()
                    hasLoadedRevision = true
                    reachedLoad = true
                    let value = try vault.load(LearningSnapshot.self) ?? LearningSnapshot()
                    guard vault.loadedRevision == loadedRevision else { throw LearningFileError.conflict }
                    guard value.version == 1 || value.version == 2 else { throw DamagedSnapshot() }
                    return value
                } catch {
                    let file = error as? LearningFileError
                    let damaged = error is DamagedSnapshot || (reachedLoad && vault.lastLoadWasDamaged)
                        || file == .invalidData || file == .tooLarge || file == .missingKey
                    guard damaged else { throw error }
                    setAside = try vault.setAside(now: Date())
                    loadedRevision = nil
                    hasLoadedRevision = true
                    return LearningSnapshot()
                }
            }
            memory = snapshot.memory; skills = snapshot.skills
            websites = snapshot.websites ?? .init(); routes = snapshot.routes ?? .init()
            profile = snapshot.profile ?? .init()
            available = true; error = nil; notes = []
            if let setAside { setAsideNotice = setAside }
            return nil
        } catch {
            available = false
            return error
        }
    }

    @discardableResult
    func updatePreferences(_ change: (inout MemoryPreferences) -> Void) -> Bool {
        mutateMemory { state in
            var preferences = state.preferences
            change(&preferences)
            state.setPreferences(preferences)
        }
    }

    @discardableResult
    func mutateMemory(_ change: (inout MemoryState) throws -> Void) -> Bool {
        notifyReferenceEdit()
        cancelLearning()
        do {
            var next = memory
            try change(&next)
            try persist(memory: next, skills: skills)
            checkMemoryReferenceRemoval(next)
            memory = next
            notes = notes.filter { note in
                if note.kind == .forgot, let token = note.undoToken {
                    return memory.canUndo(token: token)
                }
                return memory.memories.contains { $0.id == note.memoryID }
            }
            error = nil; notice = nil
            return true
        } catch { self.error = Self.message(error); return false }
    }

    /// Add/delete profile data without inferring replacement ancestry. Manual
    /// replacements must use replaceProfileReference so a later deletion can
    /// revoke the old frozen version without changing its text during this run.
    @discardableResult
    func mutateProfile(revokingRemovedEntries: Bool = false, _ change: (inout UserProfileState) throws -> Void) -> Bool {
        notice = nil
        do {
            guard available else { throw LearningFileError.notLoaded }
            var next = profile
            try change(&next)
            try persist(memory: memory, skills: skills, profile: next)
            if revokingRemovedEntries {
                revokeDeletedProfileReferences(in: next)
            }
            profile = next; error = nil
            notice = "個人檔案已儲存，下一次對話任務開始時生效。"
            return true
        } catch { self.error = Self.message(error); return false }
    }

    /// Reviewed tool transaction. Recheck the master switch and both revisions
    /// synchronously, persist a disposable value, then publish its receipt.
    func commitProfileTool(_ review: UserProfileToolReview,
                           expectedGeneration: UUID) throws -> UserProfileToolReceipt {
        guard available else { throw LearningFileError.notLoaded }
        guard memory.preferences.useMemory else { throw MemoryError.disabled }
        guard generation == expectedGeneration else { throw UserProfileToolError.staleRevision }
        var next = profile
        let receipt = try review.apply(to: &next, now: Date())
        let replacedID = review.op == .replace ? try replacedProfileID(in: next) : nil
        if replacedID != nil, receipt.id == nil { throw UserProfileError.invalidState }
        do { try persist(memory: memory, skills: skills, profile: next) }
        catch { self.error = Self.message(error); throw error }
        if let previous = replacedID, let replacement = receipt.id {
            recordProfileReplacement(from: previous, to: replacement)
        }
        if review.op == .delete {
            revokeDeletedProfileReferences(in: next)
        }
        profile = next
        error = nil
        notice = "個人檔案已儲存，下一次對話任務開始時生效。"
        return receipt
    }

    /// Explicit manual replacement preserves frozen text while tracking which
    /// current row's later deletion must revoke it. Publish lineage only after
    /// the encrypted write succeeds, before publishing the changed profile.
    @discardableResult
    func replaceProfileReference(segment: String, replacement: String, expectedRevision: UUID? = nil) -> Bool {
        notice = nil
        do {
            guard available else { throw LearningFileError.notLoaded }
            if let expectedRevision, profile.revision != expectedRevision { throw MemoryError.stalePlan }
            var next = profile
            let entry = try next.replace(segment: segment, replacement: replacement)
            let previous = try replacedProfileID(in: next)
            try persist(memory: memory, skills: skills, profile: next)
            recordProfileReplacement(from: previous, to: entry.id)
            profile = next; error = nil
            notice = "個人檔案已儲存，下一次對話任務開始時生效。"
            return true
        } catch { self.error = Self.message(error); return false }
    }

    /// Called only after one explicit state.replace or reviewed replace, never
    /// to infer lineage from an arbitrary add/delete mutation closure.
    private func replacedProfileID(in next: UserProfileState) throws -> UUID {
        let removed = Set(profile.snapshot().entries.map(\.id))
            .subtracting(next.snapshot().entries.map(\.id))
        guard removed.count == 1, let previous = removed.first else { throw UserProfileError.invalidState }
        return previous
    }

    func commitMemoryTool(_ review: MemoryToolReview, expectedGeneration: UUID,
                          conversationID: String) throws -> MemoryToolReceipt {
        guard available else { throw LearningFileError.notLoaded }
        guard generation == expectedGeneration else { throw MemoryToolError.staleRevision }
        var next = memory
        let receipt = try review.apply(to: &next, conversationID: conversationID, now: Date())
        do { try persist(memory: next, skills: skills) }
        catch { self.error = Self.message(error); throw error }
        checkMemoryReferenceRemoval(next)
        memory = next
        notes = [receipt.note]
        error = nil; notice = nil
        return receipt
    }

    /// Play's skill_save from an ordinary chat: the model's own tool commit, so
    /// like commitMemoryTool it neither cancels learning nor counts as a user
    /// edit. Nothing is published before the encrypted file is written.
    func commitChatSkillSave(_ markdown: String, version: String?, expectedGeneration: UUID,
                             availableToolNames: Set<String>,
                             builtinNames: Set<String>) throws -> SkillChatSaveReceipt {
        guard available else { throw LearningFileError.notLoaded }
        // Like commitMemoryTool: a reply that started before 全部清除 must not
        // write a skill into the cleared store.
        guard generation == expectedGeneration else { throw SkillChatSaveError.storageChanged }
        var next = skills
        let receipt = try next.saveRequestedInChat(markdown, version: version, availableToolNames: availableToolNames,
                                                   builtinNames: builtinNames)
        do { try persist(memory: memory, skills: next) }
        catch { self.error = Self.message(error); throw error }
        checkSkillReferenceRemoval(next)
        skills = next
        error = nil; notice = nil
        return receipt
    }

    func canReviewMemory(_ note: MemoryNote) -> Bool {
        available && memory.memories.contains { $0.id == note.pendingID && $0.status == .pending }
    }

    func approvePendingMemory(_ note: MemoryNote) {
        guard canReviewMemory(note) else { return }
        if mutateMemory({ try $0.approve(id: note.memoryID) }) {
            notes.removeAll { $0.memoryID == note.memoryID }
            notice = "已批准這條操作偏好，後續任務可以參考。"
        }
    }

    func rejectPendingMemory(_ note: MemoryNote) {
        guard canReviewMemory(note) else { return }
        if mutateMemory({ state in
            if let token = note.undoToken, try state.undo(token: token) { return }
            _ = try state.delete(id: note.memoryID)
        }) {
            notes.removeAll { $0.memoryID == note.memoryID }
            notice = "已拒絕這條操作偏好；有可用撤銷紀錄時恢復修改前內容。"
        }
    }

    @discardableResult
    func mutateSkills(_ change: (inout SkillsState) throws -> Void) -> Bool {
        notifyReferenceEdit()
        cancelLearning()
        do {
            var next = skills
            try change(&next)
            try persist(memory: memory, skills: next)
            checkSkillReferenceRemoval(next)
            skills = next; error = nil; notice = nil
            return true
        } catch { self.error = Self.message(error); return false }
    }

    func skillAuthoringSnapshot() -> SkillAuthoringSnapshot {
        SkillAuthoringSnapshot(state: skills, generation: generation,
            availableToolNames: Self.skillToolNames, available: available)
    }

    /// Synchronous MainActor transaction. Check the reviewed generation before
    /// cancellation advances it; never publish a draft or success before disk.
    func commitSkillAuthoring(expectedGeneration: UUID,
                              _ change: (inout SkillsState) throws -> Void) throws {
        guard available else { throw SkillAuthoringError.unavailable }
        guard generation == expectedGeneration else { throw SkillAuthoringError.storageChanged }
        notifyReferenceEdit()
        // A host callback may invalidate the reviewed snapshot synchronously.
        guard generation == expectedGeneration else { throw SkillAuthoringError.storageChanged }
        cancelLearning()
        do {
            var next = skills
            try change(&next)
            try persist(memory: memory, skills: next)
            checkSkillReferenceRemoval(next)
            skills = next; error = nil; notice = nil
        } catch {
            self.error = Self.message(error)
            throw error
        }
    }

    /// Call only after the view has obtained BOTH clear-all confirmations.
    @discardableResult
    func clearAll() -> Bool {
        revokeRunReferences()
        onUserChange?()
        cancelLearning()
        do {
            // Android MemoryRuntime.wipeAll: the memory and its set-aside copies, the profile (Play's
            // memory/profile.bin goes with the memory folder), skills and their drafts, under a new key.
            // The page lists Play's words (記憶、學到的技能和草稿). Saved routes and what was learned
            // about websites stay (routes have their own Clear all), re-saved under the new key.
            let nextMemory = MemoryState(preferences: memory.preferences)
            let nextSkills = SkillsState()
            let nextProfile = UserProfileState()
            let retiredKeysRemoved = try saveSnapshot(LearningSnapshot(memory: nextMemory, skills: nextSkills, websites: websites,
                                                                       routes: routes, profile: nextProfile), rotateKey: true)
            vault?.removeSetAside()
            memory = nextMemory; skills = nextSkills; notes = []; skillNotes = []; available = true; error = nil
            profile = nextProfile; setAsideNotice = nil; appKnowledge = []
            notice = retiredKeysRemoved ? nil : "資料已清除並更新加密金鑰，但舊金鑰清理未完成；請解鎖後再次執行清除。"
            return true
        } catch { self.error = Self.message(error); return false }
    }

    func undo(_ note: MemoryNote) {
        guard let token = note.undoToken else { return }
        let success = mutateMemory { state in
            guard try state.undo(token: token) else { throw MemoryError.stalePlan }
        }
        if success { notes.removeAll { $0.undoToken == token } }
    }

    /// The note under the reply, worded like Play's ChatViewModel.noteText: the
    /// memory as it is now, or 一條已刪除的記憶 once it is gone.
    func noteText(_ note: MemoryNote, localizer: AppLocalizer) -> String {
        let item = memory.memories.first(where: { $0.id == note.memoryID })
        let content = item?.content ?? localizer.text(.learningDeleted)
        switch note.kind {
        case .added: return localizer.text(.learningRemembered(value: content))
        case .updated:
            if let was = item?.replaces { return localizer.text(.learningUpdatedWas(value: content, was: was)) }
            return localizer.text(.learningUpdated(value: content))
        case .forgot:
            return item == nil ? localizer.text(.learningForgot) : localizer.text(.learningForgotItem(value: content))
        case .pending: return localizer.text(.learningPendingProcedure(value: content))
        }
    }

    func dismissNotice() { error = nil; notice = nil }

    /// Play approveAppDraft: a draft is accepted for a trial.
    func approveAppKnowledge(id: String) {
        appKnowledge = appKnowledge.map { row in
            guard row.id == id, row.stage == .draft else { return row }
            var next = row
            next.stage = .trial
            return next
        }
    }

    /// Play rejectAppDraft: archived notes leave the list.
    func archiveAppKnowledge(id: String) { appKnowledge.removeAll { $0.id == id } }

    func contextMessages(for prompt: String) -> [ModelMessage] {
        // Play reads a store it could not read again at the start of every task.
        guard reloadIfNeeded() else { return [] }
        do {
            guard let vault, hasLoadedRevision else { throw LearningFileError.notLoaded }
            try vault.withExclusiveAccess(nonBlocking: true) {
                guard try vault.diskRevision() == loadedRevision else { throw LearningFileError.conflict }
            }
        } catch {
            available = false
            self.error = [(LearningFileError.conflict), .busy].contains(error as? LearningFileError ?? .unavailable) ? Self.message(error)
                : "記憶資料暫時無法讀取，原檔保留且不會被覆寫。請解鎖後重試。"
            return []
        }
        let context = memory.context(goal: prompt)
        // Capture at run start, before the current user request. Profile writes
        // during a run cannot alter the already captured message array.
        let profileMessage = memory.preferences.useMemory ? profile.snapshot().message : nil
        var messages = [profileMessage, context.message].compactMap { $0 }
        // Only text guidance is available in this release. MCP catalog discovery
        // does not grant model-controlled tool execution to imported skills.
        // Mika TaskRun builds the personal-skill catalog independently of useMemory;
        // the master memory switch does NOT disable already approved skills.
        let references = skills.instructionContext(query: prompt, availableToolNames: [])
        if !references.text.isEmpty { messages.append(ModelMessage(role: "user", content: references.text)) }
        if !context.usedIDs.isEmpty {
            do {
                var next = memory
                try next.markUsed(context.usedIDs)
                try persist(memory: next, skills: skills)
                memory = next
            } catch {
                if [(LearningFileError.conflict), .busy].contains(error as? LearningFileError ?? .unavailable) {
                    available = false; self.error = Self.message(error); return []
                }
                self.error = "已讀取記憶，但使用次數未能儲存；原記憶保留。"
            }
        }
        return messages
    }

    func rememberAfterReply(utterance: String, conversationID: String,
                            expectedGeneration: UUID, client: any ChatModelClient,
                            configuration: ModelConfiguration, apiKey: String,
                            preservingToolNotes: [MemoryNote] = [], toolForgot: Bool = false, profileChanged: Bool = false,
                            reply: String = "") {
        // A user may clear/edit data while the MAIN reply is still in flight,
        // before extraction even exists. Its old utterance cannot repopulate data.
        guard generation == expectedGeneration else { return }
        cancelLearning()
        // Like Android's RunLearning: when the reply's own tool already forgot a
        // memory, the same words are not organized again. On the iPhone they
        // then forgot the similar memory the person had just kept.
        guard !toolForgot else { return }
        guard available, memory.preferences.useMemory else { return }
        // What the reply's own tools kept, in the memories or the profile, is not kept again,
        // and what the answer declined to keep (a PIN, live run of 287) is not kept against it.
        // The reply only decides that: it never becomes part of a memory.
        let keptByTool = !preservingToolNotes.isEmpty || profileChanged || MemoryExtractor.answerDeclines(reply)
        guard memory.preferences.autoRemember else {
            // An explicit 請記住 is not automatic: words no tool kept are kept, as the answer
            // often says they are (已記錄 without any command, small models).
            if !keptByTool, let review = MemoryToolRun(state: memory, utterances: [utterance]).explicitSave() {
                _ = try? commitMemoryTool(review, expectedGeneration: generation, conversationID: conversationID)
            }
            return
        }
        let snapshot = memory
        // Extraction sends related saved memories along with the utterance.
        // Bind its separate producer to the generation created above as well.
        let extractionClient: any ChatModelClient
        do { extractionClient = try fencedChatClient(client, fence: ChatContextFence(store: self, generation: generation)) }
        catch { notice = "回覆已完成；目前模型連線無法確認記憶整理請求的生命週期，本次未整理。"; return }
        let input = MemoryExtractionInput(utterances: [utterance], conversationID: conversationID)
        let id = UUID()
        extractionID = id; isLearning = true; notice = nil
        extraction = Task { [weak self] in
            do {
                var plan = try await MemoryExtractor(client: extractionClient).extract(input: input, state: snapshot,
                    configuration: configuration, apiKey: apiKey)
                try Task.checkCancellation()
                guard let self, self.extractionID == id else { return }
                // An explicit 請記住 that neither the reply's tool nor the extraction kept.
                if plan.operationCount == 0, !keptByTool,
                   let explicit = MemoryExtractor.explicitRequestPlan(input: input, state: snapshot) {
                    plan = explicit
                }
                if plan.operationCount > 0 {
                    var next = self.memory
                    let notes = try next.apply(plan: plan)
                    try self.persist(memory: next, skills: self.skills)
                    self.checkMemoryReferenceRemoval(next)
                    self.memory = next
                    // A later extraction cannot discard the reviewed tool's
                    // undo card; newer changes to the same ID supersede it.
                    self.notes = preservingToolNotes.filter { previous in
                        !notes.contains { $0.memoryID == previous.memoryID }
                    } + notes
                    self.error = nil
                }
                self.extractionID = nil; self.extraction = nil; self.isLearning = false
            } catch {
                guard let self, self.extractionID == id else { return }
                self.extractionID = nil; self.extraction = nil; self.isLearning = false
                if !(error is CancellationError) {
                    if (error as? LearningFileError) == .conflict {
                        self.notice = "回覆已完成；學習資料已在其他位置變更，這次記憶整理未儲存。請重新讀取並確認。"
                    } else if (error as? LearningFileError) == .busy {
                        self.notice = "回覆已完成；學習資料正在其他位置儲存，這次記憶整理未儲存。請稍後確認。"
                    } else if !keptByTool, let explicit = MemoryExtractor.explicitRequestPlan(input: input, state: snapshot),
                              self.applyExplicitRemember(explicit) {
                        // The organizing failed, but the words the user asked to keep are kept.
                    } else {
                        self.notice = "回覆已完成；這次記憶整理未完成，既有資料不變。你也可以到記憶與資料手寫一條。"
                    }
                }
            }
        }
    }

    /// Keeps an explicit 請記住 when the organizing itself failed; false when it cannot.
    private func applyExplicitRemember(_ plan: MemoryExtractionPlan) -> Bool {
        do {
            var next = memory
            let added = try next.apply(plan: plan)
            try persist(memory: next, skills: skills)
            memory = next
            notes = added
            error = nil
            return true
        } catch { return false }
    }

    /// Returns when the memory organizing of the latest reply is over, if one runs.
    func memoryOrganizingFinished() async { await extraction?.value }

    func cancelLearning() {
        generation = UUID()
        extractionID = nil
        extraction?.cancel(); extraction = nil; isLearning = false
    }

    func resetConversationPresentation() {
        onUserChange?()
        cancelLearning()
        notes = []; skillNotes = []; notice = nil
    }

    /// Tool names a personal skill may mention when it is imported, edited or
    /// restored: every tool Play knows (a skill shared from Play), the tools of
    /// this app's chat and web tasks, and website research's. Like Play, a
    /// mention is not a capability: tools this device lacks are noted on read.
    static let skillToolNames: Set<String> = PlaySkillToolNames.known
        .union(BrowserSession.toolNames).union(ChatWebCommand.toolNames).union(ChatSkillCommand.toolNames)
        .union(["memory_search", "memory_save", "memory_edit", "profile_edit", "file_create", "create_document"])

    /// A new request replaces the previous reply's skill notes.
    func clearSkillNotes() { skillNotes = [] }

    func requestPendingSkills() { pendingSkillsRequest = UUID() }
    func pendingSkillsShown() { pendingSkillsRequest = nil }

    /// Play's RunLearning after a chat web task (RunLearning.kt:85-117,134-157):
    /// the outcomes of skills it used and, for a judged-done run of five or more
    /// actions, a draft under 待確認. Nothing is published before the file is written.
    @discardableResult
    func applyChatLearning(_ assessment: SkillLearningAssessment, availableToolNames: Set<String>,
                           builtinNames: Set<String>, expectedGeneration: UUID) -> Bool {
        guard available, generation == expectedGeneration else { return false }
        do {
            var next = skills
            let draft = try next.apply(assessment, availableToolNames: availableToolNames, builtinNames: builtinNames)
            let used = assessment.usedSkills.map(\.name)
            let verified = SkillLearningGate.result(for: assessment.evidence) == .verified ? Set(used) : []
            var added = Self.outcomeNotes(before: skills, after: next, used: used, verified: verified)
            if let draft {
                let description = draft.document.description.isEmpty ? draft.name : draft.document.description
                added.append(ChatSkillNote(kind: .learned(draftID: draft.id, description: description)))
            }
            if next != skills {
                try persist(memory: memory, skills: next)
                checkSkillReferenceRemoval(next)
                skills = next; error = nil
            }
            skillNotes += added
            return true
        } catch is SkillsError {
            // Like Play's RunLearning, a draft or outcome that no longer fits (the
            // skills changed meanwhile, a draft of that name waits) is dropped quietly.
            return false
        } catch { self.error = [(LearningFileError.conflict), .busy].contains(error as? LearningFileError ?? .unavailable) ? Self.message(error) : "學習資料未儲存；原有技能與路線保留。"; return false }
    }

    /// Play's recordOutcomes for skills a chat skill step read (RunLearning.kt:120-132).
    @discardableResult
    func recordChatSkillOutcomes(_ references: [SkillUsedReference], evidence: SkillRunEvidence,
                                 expectedGeneration: UUID) -> Bool {
        guard available, generation == expectedGeneration, !references.isEmpty else { return false }
        do {
            var next = skills
            var verified = Set<String>()
            for reference in references {
                // A skill turned off or changed since it was read keeps its record.
                if (try? next.recordOutcome(reference: reference, evidence: evidence)) == .verified {
                    verified.insert(reference.name)
                }
            }
            // A verified run of a skill already in use changes nothing when its
            // last five results were verified too; Play still says so.
            let added = Self.outcomeNotes(before: skills, after: next, used: references.map(\.name), verified: verified)
            if next != skills {
                try persist(memory: memory, skills: next)
                checkSkillReferenceRemoval(next)
                skills = next; error = nil
            }
            skillNotes += added
            return true
        } catch { self.error = Self.message(error); return false }
    }

    /// Like Play: a skill that became paused says so; one recorded as verified
    /// says it is in regular use (Play shows this for every such run).
    static func outcomeNotes(before: SkillsState, after: SkillsState, used: [String], verified: Set<String>) -> [ChatSkillNote] {
        var notes: [ChatSkillNote] = []
        var seen = Set<String>()
        for name in used where seen.insert(name).inserted {
            guard let now = after.installed.first(where: { $0.name == name })?.status else { continue }
            let was = before.installed.first(where: { $0.name == name })?.status
            if now == .suspended && was != .suspended { notes.append(ChatSkillNote(kind: .suspended)) }
            else if now == .active && verified.contains(name) { notes.append(ChatSkillNote(kind: .verified(name: name))) }
        }
        return notes
    }

    @discardableResult
    func mutateWeb(cancelResearch: Bool = true, _ change: (inout WebsiteKnowledgeState, inout WebRouteState) throws -> Void) -> Bool {
        if cancelResearch { notifyReferenceEdit() }
        cancelLearning()
        do {
            guard available else { throw LearningFileError.notLoaded }
            var nextWebsites = websites, nextRoutes = routes
            try change(&nextWebsites, &nextRoutes)
            try saveSnapshot(LearningSnapshot(memory: memory, skills: skills, websites: nextWebsites, routes: nextRoutes, profile: profile))
            revokeRunReferences(kind: .website, keeping: Set(nextWebsites.lessons.filter { $0.status == .approved }.map { $0.id.uuidString }))
            websites = nextWebsites; routes = nextRoutes; error = nil
            return true
        } catch { self.error = [(LearningFileError.conflict), .busy].contains(error as? LearningFileError ?? .unavailable) ? Self.message(error) : "網站資料未儲存；請檢查內容、來源與版本，既有資料保留。"; return false }
    }

    func websiteContext(for url: URL) -> String {
        guard available, let lessons = try? websites.context(for: url),
              let data = try? JSONEncoder().encode(lessons.map(\.text)) else { return "" }
        return "Website reference data (user reviewed, exact origin only):\n" + String(decoding: data, as: UTF8.self)
    }

    @discardableResult
    func applyResearch(_ assessment: SkillLearningAssessment, goal: String, actions: [WebResearchAction],
                       expectedGeneration: UUID) -> Bool {
        guard available, generation == expectedGeneration else { return false }
        do {
            var nextSkills = skills, nextRoutes = routes
            let nextWebsites = websites
            _ = try nextSkills.apply(assessment, availableToolNames: BrowserSession.toolNames)
            // Like Play, saved routes do not follow 從做過的事裡學 (that switch is skills and app knowledge).
            if assessment.judgment.outcome == .done {
                let task = try WebTaskEvidence(outcome: .succeeded, confirmed: true, summary: "已由獨立成果判定核對網站研究回答。")
                // Like the Play build, no website notes are proposed; only routes are kept.
                // A one-page answer is not a reusable multi-step route.
                if actions.filter({ $0.tool == "browser_open_link" }).count >= 2 {
                    // A step can be refused, for example a page address with a query string;
                    // then only the route is dropped and the skill result above is still saved.
                    if let steps = try? actions.filter({ $0.tool != "browser_find" }).map({ action -> WebRouteStep in
                        let page = action.observation
                        return try WebRouteStep(kind: action.tool == "browser_open_link" ? .navigate : .observe,
                            snapshot: PageSnapshot(url: page.url, title: page.title, visibleText: page.text, capturedAt: page.capturedAt),
                            evidenceQuote: String(page.text.prefix(160)))
                    }) {
                        _ = try? nextRoutes.record(intent: goal, steps: steps, task: task)
                    }
                }
            }
            try saveSnapshot(LearningSnapshot(memory: memory, skills: nextSkills, websites: nextWebsites, routes: nextRoutes, profile: profile))
            checkSkillReferenceRemoval(nextSkills)
            skills = nextSkills; websites = nextWebsites; routes = nextRoutes; error = nil
            return true
        } catch { self.error = [(LearningFileError.conflict), .busy].contains(error as? LearningFileError ?? .unavailable) ? Self.message(error) : "學習資料未儲存；原有技能與路線保留。"; return false }
    }

    func recordResearchFailure(usedSkills: [SkillUsedReference], kind: SkillFailureKind, expectedGeneration: UUID) {
        guard available, generation == expectedGeneration, !usedSkills.isEmpty else { return }
        do {
            var next = skills
            let evidence = SkillRunEvidence(end: .failed, failureKind: kind, wasRead: true)
            for reference in usedSkills { _ = try next.recordOutcome(reference: reference, evidence: evidence) }
            try persist(memory: memory, skills: next)
            checkSkillReferenceRemoval(next)
            skills = next
        } catch { self.error = [(LearningFileError.conflict), .busy].contains(error as? LearningFileError ?? .unavailable) ? Self.message(error) : "任務已停止；技能結果紀錄未能儲存，既有資料保留。" }
    }

    private func persist(memory: MemoryState, skills: SkillsState, profile: UserProfileState? = nil) throws {
        guard available else { throw LearningFileError.notLoaded }
        try saveSnapshot(LearningSnapshot(memory: memory, skills: skills, websites: websites, routes: routes, profile: profile ?? self.profile))
    }

    /// Every LearningStore writer participates in the same cross-instance
    /// lock, and publishes nothing when the reviewed ciphertext changed.
    @discardableResult private func saveSnapshot(_ snapshot: LearningSnapshot, rotateKey: Bool = false) throws -> Bool {
        guard let vault, hasLoadedRevision else { throw LearningFileError.notLoaded }
        return try vault.withExclusiveAccess(nonBlocking: true) {
            guard try vault.diskRevision() == loadedRevision else { throw LearningFileError.conflict }
            let result: Bool
            do { result = try vault.save(snapshot, rotateKey: rotateKey) }
            catch {
                // The vault now requires an explicit successful reload. Expose
                // that recovery action, keep the published snapshot untouched,
                // and invalidate old save/clear-all approvals and run references.
                available = false; hasLoadedRevision = false; loadedRevision = nil
                revokeRunReferences()
                throw error
            }
            loadedRevision = vault.loadedRevision
            return result
        }
    }

    /// Play memory_unavailable.
    static let unreadableMessage = "記憶暫時讀不出來，稍後再試"

    static func message(_ error: Error) -> String {
        if (error as? LearningFileError) == .busy {
            return "學習資料正在其他位置儲存；本次未儲存，原有資料保留。請稍後再試。"
        }
        if (error as? LearningFileError) == .conflict {
            return "學習資料已在其他位置變更；本次未儲存，原有資料保留。請重新讀取並再次確認。"
        }
        // Play memory_unavailable: the store could not be read, so nothing was written.
        if (error as? LearningFileError) == .notLoaded { return Self.unreadableMessage }
        if let profile = error as? UserProfileError {
            switch profile {
            case .invalidSentence: return "請輸入單句、1–160 字元的個人檔案；不可包含換行、密碼、驗證碼或金鑰等敏感資料。"
            case .duplicate: return "這條個人檔案已經存在。"
            case .profileFull: return "個人檔案已達 20 條上限，請先整理。"
            case .matchNotUnique: return "指定片段必須只出現在一條現用檔案中，而且只出現一次；請重新選擇。"
            case .invalidState: return "個人檔案狀態無效；原資料保留，變更未套用。"
            }
        }
        if error is SkillRestoreFailure { return "恢復舊技能失敗，請稍後重試。" }
        if let authoring = error as? SkillAuthoringError { return authoring.errorDescription ?? "技能未儲存。" }
        if let catalog = error as? SkillCatalogError { return catalog.errorDescription ?? "內建技能未匯入。" }
        if let memory = error as? MemoryError {
            switch memory {
            case .sensitiveContent: return "這類資訊我不會記"
            case .invalidContent: return "一條記憶要寫 1 到 200 個字"
            case .capacityExceeded: return "記憶滿了，先刪掉幾條"
            case .duplicate: return "這條記憶已經存在。"
            case .stalePlan: return "資料已有新變更，舊的整理結果未套用。"
            default: return "沒改成"
            }
        }
        if let skill = error as? SkillsError {
            switch skill {
            case .unknownTool: return "裡面提到了渥屋助理沒有的工具"
            case .sensitiveContent: return "這類資訊我不會記"
            // Android SKILL_PROBLEMS invalid_name and missing_description.
            case .invalidName: return "技能名只能用小寫字母、數字和連字元"
            case .missingDescription: return "要寫一句描述（description）"
            case .changedSinceRead: return "原技能已變化，這份更新草稿沒有覆蓋它。請重新檢視後再起草。"
            case .draftPending: return "已經有一份同名草稿在等你確認，先處理那份。"
            case .builtinName: return "和內建技能重名了，改個名字再試。"
            case .missingSection: return "要有入口、步驟、容易出錯的地方、怎樣算辦成、什麼時候停下交給使用者五個小節"
            case .tooLong: return "技能太長了，最多 4000 字"
            case .capacityReached: return "技能或版本紀錄已達儲存上限；現有資料保留，這次變更未儲存。"
            default: return "這份技能的格式不對，沒有收下"
            }
        }
        return "無法確認儲存結果。請重新讀取並檢視資料，再決定是否重試。"
    }

    private static func location() throws -> (url: URL, service: String, reset: Bool) {
        var scope = "personal"
        var reset = false
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-UITestMode") || arguments.contains("-LiveModelUITest") {
            let flag = arguments.contains("-LiveModelUITest") ? "-LiveModelUITestNamespace" : "-UITestNamespace"
            guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1),
                  let id = UUID(uuidString: arguments[index + 1]) else { throw LearningFileError.invalidData }
            scope = "test-" + id.uuidString
            reset = arguments.contains("-UITestResetStorage") || arguments.contains("-LiveModelUITestCleanup")
        }
        #endif
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true)
        let url = root.appendingPathComponent("Learning/" + scope, isDirectory: true).appendingPathComponent("learning.vault")
        return (url, "io.woowtech.assistant.learning.v1." + scope, reset)
    }
}

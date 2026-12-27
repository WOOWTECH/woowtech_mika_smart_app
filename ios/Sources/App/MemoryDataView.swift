import AssistantMemory
import AssistantSkills
import Combine
import SwiftUI

#if DEBUG && WOOWTECHBOT && targetEnvironment(simulator)
/// Synthetic UI-test only: counts the save path without logging field values.
@MainActor private enum MemorySaveDiagnostics {
    private static let enabled: Bool = {
        let args = ProcessInfo.processInfo.arguments
        let required = ["-UITestMemorySaveDiagnostics", "-UITestMode", "-UITestNamespace", "-UITestResetStorage"]
        guard required.allSatisfy({ flag in args.filter { $0 == flag }.count == 1 }),
              !args.contains(where: { $0.hasPrefix("-Live") }),
              let index = args.firstIndex(of: "-UITestNamespace"), args.indices.contains(index + 1),
              let id = UUID(uuidString: args[index + 1]) else { return false }
        return id.uuidString.lowercased() == args[index + 1].lowercased()
    }()
    private static var actions = 0
    private static var closes = 0
    private static var hidden = 0

    static func opened() {
        guard enabled else { return }
        actions = 0; closes = 0; hidden = 0; emit("open")
    }
    static func action() { guard enabled else { return }; actions += 1; emit("action") }
    static func closeRequested() {
        guard enabled, actions > 0 else { return }
        closes += 1; emit("close")
    }
    static func presentationHidden() {
        guard enabled, actions > 0, closes > 0 else { return }
        hidden += 1; emit("hidden")
    }
    private static func emit(_ phase: String) {
        NSLog("MEMORY_SAVE_DIAGNOSTIC phase=%@ actions=%d closes=%d hidden=%d", phase, actions, closes, hidden)
    }
}
#endif

@MainActor
struct MemoryDataView: View {
    @ObservedObject var store: LearningStore
    /// The browser's website sign-in list, counted on the 網站登入 row.
    @ObservedObject var workspace: BrowserWorkspace
    let modelAccess: () throws -> ModelAccess
    let modelChanges: AnyPublisher<Void, Never>
    /// 開啟登入 on the 網站登入 page: the browser opens the site.
    let onOpenBrowser: () -> Void
    @State private var segment: LearningSegment = .memories
    @State private var query = ""
    @State private var sheet: LearningSheet?
    /// Runs once the open sheet has gone, so a sheet never opens over a closing one.
    @State private var afterSheet: (() -> Void)?
    /// The drafts and skills showing their full text (Android SkillBody, toggled in place).
    @State private var expanded: Set<String> = []
    @State private var preferenceFailure: WritableKeyPath<MemoryPreferences, Bool>?
    @State private var preferenceRefreshID = UUID()
    #if WOOWTECHBOT
    @State private var dialog: MemoryDialog?
    #endif
    #if DEBUG
    @ObservedObject private var mcpLeaseFixture = UITestMCPLeaseControl.shared
    #endif
    @FocusState private var searchFocused: Bool
    /// Like Android's MemoryScreen, the search field opens from the header.
    @State private var searching = false
    @Environment(\.colorScheme) private var colorScheme
    #if os(iOS)
    @Environment(\.appLocalizer) private var appLocalizer
    private var copy: MemoryDataCopy { MemoryDataCopy(language: appLocalizer.language) }
    #else
    private var copy: MemoryDataCopy { MemoryDataCopy(language: .traditionalChinese) }
    #endif

    private var palette: MemoryPalette { MemoryPalette(dark: colorScheme == .dark) }

    // Approval stores guidance; it does not start a task or grant capabilities.
    // Like Play's import, any tool Play or this app knows may be mentioned.
    private let toolNames = LearningStore.skillToolNames

    /// Android MemoryUi.pendingCount: the pending memories the search shows, the skill drafts and the
    /// App knowledge drafts.
    private var pendingCount: Int {
        matchingMemories(status: .pending).count + store.skills.pending.count + appKnowledgeDrafts.count
    }

    /// Play's App knowledge (SkillsUi.appKnowledge) is learned while operating other apps. This app
    /// never operates other apps, so there is none and, like Play's store build, both App knowledge
    /// sections stay hidden.
    private var appKnowledge: [AppKnowledgeRow] { store.appKnowledge }
    private var appKnowledgeDrafts: [AppKnowledgeRow] { appKnowledge.filter { $0.stage == .draft } }

    private func showRequestedPendingSkills() {
        guard store.pendingSkillsRequest != nil else { return }
        segment = .pending
        store.pendingSkillsShown()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                #if DEBUG
                if UITestMCPLeaseControl.enabled(arguments: ProcessInfo.processInfo.arguments), mcpLeaseFixture.isHolding {
                    Text("Synthetic MCP executor is waiting")
                        .accessibilityIdentifier("fixture.mcp.lease.holding")
                }
                #endif
                notices
                header
                // Like Play, the page shows what it has even while the file cannot be read; a change
                // then says 記憶暫時讀不出來，稍後再試.
                switch segment {
                case .memories: memorySections
                case .skills: skillsSections
                case .pending: pendingSections
                }
                preferencesSection
                savedDataSection
                clearSection
            }
            .padding(.horizontal, 16).padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .mikaReadableColumn()
        .mikaPageCanvas(palette.background)
        // The root tab and the chat drawer both supply a NavigationStack.
        // Keep its title and the centered principal item on the same resolved language.
        .navigationTitle(copy.text(.title))
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(copy.text(.title))
                    .font(.headline)
                    .accessibilityIdentifier("memory.status")
            }
            if segment != .skills {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        searching.toggle()
                        // Closing search drops the filter, as Android's search("") does.
                        if !searching { query = ""; searchFocused = false }
                    } label: {
                        Image(systemName: "magnifyingglass").foregroundStyle(palette.ink)
                    }
                    .accessibilityLabel(copy.text(.search))
                    .accessibilityValue(copy.text(searching ? .selected : .unselected))
                    .accessibilityIdentifier("memory.search.toggle")
                }
            }
        }
        .memoryNavigationBackground(palette.background)
        .tint(palette.accent)
        // 看看 under a learned-skill note in chat opens 待確認, like Play. A store that could not be
        // read is read again first (Play MemoryStore.reloadIfNeeded).
        .onAppear { store.reloadIfNeeded(); showRequestedPendingSkills() }
        .onChange(of: store.pendingSkillsRequest) { _, _ in showRequestedPendingSkills() }
        .sheet(item: $sheet, onDismiss: {
            let next = afterSheet
            afterSheet = nil
            next?()
        }) { destination in
            switch destination {
            case .memoryActions(let item):
                MemoryActionSheet(title: item.content, palette: palette, actions: memoryActions(item)) { sheet = nil }
            case .skillActions(let skill):
                MemoryActionSheet(title: skillTitle(skill.document), palette: palette, actions: skillActions(skill)) { sheet = nil }
            case .share(let subject, let text):
                MemoryShareSheet(subject: subject, text: text)
            #if !WOOWTECHBOT
            case .memory(let item):
                NavigationStack { MemoryEditor(store: store, item: item) }
            case .importSkill:
                NavigationStack { SkillEditor(store: store, draft: nil, toolNames: toolNames) { segment = .pending } }
            case .editSkill(let draft):
                NavigationStack { SkillEditor(store: store, draft: draft, toolNames: toolNames) { segment = .skills } }
            case .clear:
                NavigationStack { LearningClearView(store: store) }
            #endif
            }
        }
        #if WOOWTECHBOT
        .botDialog(isPresented: dialog != nil, dismiss: { dialog = nil; store.dismissNotice() }) {
            if let dialog { dialogView(dialog) }
        }
        #if DEBUG && targetEnvironment(simulator)
        .onChange(of: dialog != nil) { _, shown in
            if !shown { MemorySaveDiagnostics.presentationHidden() }
        }
        #endif
        // Android's MikaNoticeDialog: what a change could not do, or what it did, once the editor has gone.
        // The import dialog keeps its problem under its own box.
        .onChange(of: store.error) { _, error in showNotice(error) }
        .onChange(of: store.notice) { _, notice in showNotice(notice) }
        #endif
        .alert(copy.text(.preferenceSaveFailed), isPresented: Binding(
            get: { preferenceFailure != nil }, set: { if !$0 { preferenceFailure = nil } }
        )) {
            Button(copy.text(.done)) { preferenceFailure = nil }
        } message: {
            if let keyPath = preferenceFailure {
                Text(copy.text(store.memory.preferences[keyPath: keyPath] ? .preferenceStillOn : .preferenceStillOff,
                               copy.text(preferenceName(keyPath))))
            }
        }
    }

    // MARK: Notices

    /// Play MemoryScreen's brokenNotice card: a damaged memory file was set aside and memory starts
    /// from empty. Other one-off messages are Android's notice dialog (知道了) in the bot build, a card
    /// here in the store build.
    @ViewBuilder private var notices: some View {
        if store.setAsideNotice != nil {
            MikaSettingsCard {
                Text(copy.text(.setAside)).scaledFont(size: 13).foregroundStyle(palette.warn)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .accessibilityIdentifier("memory.setAside")
            }
            .padding(.top, 8)
        }
        #if !WOOWTECHBOT
        if let error = store.error {
            noticeCard(AppLocalizer(language: copy.language).stored(error), color: palette.bad, id: "memory.error")
        }
        if let notice = store.notice {
            noticeCard(AppLocalizer(language: copy.language).stored(notice), color: palette.ink, id: "memory.notice")
        }
        #endif
    }

    #if !WOOWTECHBOT
    private func noticeCard(_ text: String, color: Color, id: String) -> some View {
        MikaSettingsCard {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: text).scaledFont(size: 13).foregroundStyle(color).accessibilityIdentifier(id)
                Button(copy.text(.dismissNotice)) { store.dismissNotice() }.scaledFont(size: 14, weight: .medium)
            }
            .padding(16)
        }
        .padding(.top, 8)
    }
    #endif

    // MARK: Header

    /// Android SegmentedControl (32 high, 13.5 medium, 10 / 8 corners, 2 inside) and the search field, scrolling
    /// with the page.
    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 0) {
                ForEach(LearningSegment.allCases) { item in
                    Button {
                        segment = item
                    } label: {
                        Text(item == .pending && pendingCount > 0
                             ? copy.text(.tabPendingCount, Int64(pendingCount)) : copy.text(item.textKey))
                            .scaledFont(size: 13.5, weight: .medium)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .foregroundStyle(segment == item ? palette.ink : palette.ink2)
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .background {
                                if segment == item {
                                    RoundedRectangle(cornerRadius: 8).fill(palette.surface)
                                        .shadow(color: .black.opacity(colorScheme == .dark ? 0 : 0.08), radius: 1, y: 0.5)
                                }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(copy.text(segment == item ? .selected : .unselected))
                    .accessibilityAddTraits(segment == item ? .isSelected : [])
                    .accessibilityIdentifier("memory.segment.\(item.rawValue)")
                }
            }
            .padding(2)
            .background(palette.fill, in: RoundedRectangle(cornerRadius: 10))
            if segment != .skills && (searching || !query.isEmpty) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(palette.ink3)
                        .accessibilityHidden(true)
                    TextField(copy.text(.search), text: $query)
                        .autocorrectionDisabled()
                        .focused($searchFocused)
                        .submitLabel(.search)
                        .onSubmit { searchFocused = false }
                        .accessibilityIdentifier("memory.search")
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 40)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .padding(.top, 8)
    }

    // MARK: Memories

    @ViewBuilder private var memorySections: some View {
        let items = matchingMemories(status: .active)
        if items.isEmpty {
            emptyNote(copy.text(emptyMemoryMessage(for: query, pending: false)), id: "memory.empty")
        }
        ForEach(memoryKinds, id: \.rawValue) { kind in
            let rows = items.filter { $0.kind == kind }
            if !rows.isEmpty {
                MikaSettingsGroupLabel(title: copy.text(memoryKindKey(kind))).padding(.top, 8)
                // Android: one card per kind; tapping a memory opens its actions.
                MikaSettingsCard {
                    VStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, item in
                            if index > 0 { hairline }
                            Button { sheet = .memoryActions(item) } label: { memoryRow(item) }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("memory.row.\(item.id.uuidString)")
                        }
                    }
                }
            }
        }
        MikaSettingsCard {
            Button { addMemory() } label: {
                iconRow(icon: .plus, title: copy.text(.addMemory), tint: palette.accent)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("memory.add")
        }
        .padding(.top, 24)
    }

    /// Android MemoryRow: the memory, then its source (已置頂 · first when pinned) and 原來：… when edited.
    private func memoryRow(_ item: MemoryItem) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: item.content)
                .scaledFont(size: 15.5).foregroundStyle(palette.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("memory.item.\(item.id.uuidString)")
            Text(verbatim: memorySubtitle(item))
                .scaledFont(size: 13).foregroundStyle(palette.ink3)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(minHeight: 56)
        .contentShape(Rectangle())
    }

    private func memorySubtitle(_ item: MemoryItem) -> String {
        var lines = [(item.pinned ? copy.text(.pinnedPrefix) : "") + sourceLine(item.source)]
        if let previous = item.replaces { lines.append(copy.text(.originalContent, previous)) }
        return lines.joined(separator: "\n")
    }

    /// Play's MemoryViewModel.sourceLine: 你手寫的, or the day and the words the memory came from
    /// (你在 11 月 14 日說：『…』).
    private func sourceLine(_ source: MemorySource) -> String {
        if source.type == "manual" { return copy.text(.manualSource) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: copy.language.rawValue)
        formatter.dateFormat = copy.text(.sourceDayFormat)
        let quote = source.quote?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return copy.text(.saidSource, formatter.string(from: source.at), quote)
    }

    private func memoryActions(_ item: MemoryItem) -> [MemorySheetAction] {
        [MemorySheetAction(id: "memory.action.edit", title: copy.text(.edit)) { editMemory(item) },
         MemorySheetAction(id: "memory.action.pin", title: copy.text(item.pinned ? .unpin : .pin)) {
             store.mutateMemory { try $0.setPinned(id: item.id, pinned: !item.pinned) }
         },
         MemorySheetAction(id: "memory.action.delete", title: copy.text(.delete), destructive: true) {
             store.mutateMemory { _ = try $0.delete(id: item.id) }
         }]
    }

    private func addMemory() {
        store.dismissNotice()
        #if WOOWTECHBOT
        dialog = .memory(nil)
        #else
        sheet = .memory(nil)
        #endif
    }

    /// Chosen in the action sheet: the editor opens once the sheet has gone.
    private func editMemory(_ item: MemoryItem) {
        store.dismissNotice()
        #if WOOWTECHBOT
        afterSheet = { dialog = .memory(item) }
        #else
        afterSheet = { sheet = .memory(item) }
        #endif
    }

    // MARK: To review

    @ViewBuilder private var pendingSections: some View {
        let items = matchingMemories(status: .pending)
        // Play: ui.pendingCount == 0, which counts the App knowledge drafts too.
        if items.isEmpty && store.skills.pending.isEmpty && appKnowledgeDrafts.isEmpty {
            emptyNote(copy.text(.emptyPending), id: "memory.pending.empty")
        }
        if !items.isEmpty {
            MikaSettingsGroupLabel(title: copy.text(.pendingProcedure)).padding(.top, 8)
            MikaSettingsCard {
                VStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { hairline }
                        VStack(alignment: .leading, spacing: 0) {
                            memoryRow(item)
                            rowActions {
                                smallButton(copy.text(.accept), primary: true, id: "memory.approve.\(item.id.uuidString)") {
                                    store.mutateMemory { try $0.approve(id: item.id) }
                                }
                                smallButton(copy.text(.reject), id: "memory.reject.\(item.id.uuidString)") {
                                    store.mutateMemory { _ = try $0.delete(id: item.id) }
                                }
                            }
                        }
                    }
                }
            }
        }
        if !store.skills.pending.isEmpty {
            MikaSettingsGroupLabel(title: copy.text(.pendingSkills)).padding(.top, 8)
            MikaSettingsCard {
                VStack(spacing: 0) {
                    ForEach(Array(store.skills.pending.enumerated()), id: \.element.id) { index, draft in
                        if index > 0 { hairline }
                        draftRow(draft)
                    }
                }
            }
        }
        appKnowledgeSection(.appKnowledgeDrafts, rows: appKnowledgeDrafts)
    }

    /// Play SkillsSection: App knowledge drafts under 待確認 (App 知識的補充與修訂), the ones in use
    /// under 技能 (App 知識). Hidden when there are none.
    @ViewBuilder private func appKnowledgeSection(_ title: MemoryDataKey, rows: [AppKnowledgeRow]) -> some View {
        if !rows.isEmpty {
            MikaSettingsGroupLabel(title: copy.text(title)).padding(.top, 8)
            MikaSettingsCard {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 { hairline }
                        appKnowledgeItem(row)
                    }
                }
            }
        }
    }

    /// Play AppKnowledgeItem: tapping opens the full text; a draft can be accepted for a trial; one not
    /// yet proven can be archived; one replaced by a revision on trial is only shown.
    private func appKnowledgeItem(_ row: AppKnowledgeRow) -> some View {
        let key = "app-" + row.id
        let open = expanded.contains(key)
        return VStack(alignment: .leading, spacing: 0) {
            Button { toggle(key) } label: {
                listText(title: row.name, subtitle: copy.text(row.stageKey), detail: nil)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("skills.app.\(row.id)")
            changesAndText(row.changedLines, markdown: row.markdown, expanded: open, id: "skills.appDocument.\(row.id)")
            rowActions {
                smallButton(copy.text(open ? .hideFullText : .fullText), id: "skills.appFullText.\(row.id)") { toggle(key) }
                if row.stage == .draft {
                    smallButton(copy.text(.acceptTrial), primary: true, id: "skills.appApprove.\(row.id)") {
                        store.approveAppKnowledge(id: row.id)
                    }
                }
                if row.canArchive {
                    smallButton(copy.text(.appKnowledgeArchive), id: "skills.appArchive.\(row.id)") {
                        store.archiveAppKnowledge(id: row.id)
                    }
                }
            }
        }
    }

    /// Android's draft row: name, description and 匯入的 for an imported one; tapping toggles the full text;
    /// an update lists every changed line; then 收下試用、改一改、看全文、不要.
    private func draftRow(_ draft: SkillDraft) -> some View {
        let key = "draft-" + draft.id.uuidString
        let open = expanded.contains(key)
        let changed = store.skills.installed.first(where: { $0.name == draft.replacesName })
            .map { changedLines(from: $0.markdown, to: draft.markdown) } ?? []
        return VStack(alignment: .leading, spacing: 0) {
            Button { toggle(key) } label: {
                listText(title: skillTitle(draft.document), subtitle: draft.document.description,
                         detail: draft.source == .imported ? copy.text(.skillImported) : nil)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("skills.draft.\(draft.name)")
            changesAndText(changed, markdown: draft.markdown, expanded: open, id: "skills.draftDocument.\(draft.name)")
            rowActions {
                smallButton(copy.text(.acceptTrial), primary: true, id: "skills.approve.\(draft.name)") {
                    store.mutateSkills { _ = try $0.approveDraft(id: draft.id, availableToolNames: toolNames) }
                }
                smallButton(copy.text(.editDraft), id: "skills.edit.\(draft.name)") { editDraft(draft) }
                smallButton(copy.text(open ? .hideFullText : .fullText), id: "skills.draftFullText.\(draft.name)") { toggle(key) }
                smallButton(copy.text(.reject), id: "skills.reject.\(draft.name)") {
                    store.mutateSkills { try $0.rejectDraft(id: draft.id) }
                }
            }
        }
    }

    private func editDraft(_ draft: SkillDraft) {
        store.dismissNotice()
        #if WOOWTECHBOT
        dialog = .editSkill(draft)
        #else
        sheet = .editSkill(draft)
        #endif
    }

    // MARK: Skills

    @ViewBuilder private var skillsSections: some View {
        MikaSettingsGroupLabel(title: copy.text(.mineSkills)).padding(.top, 8)
        MikaSettingsCard {
            VStack(spacing: 0) {
                if store.skills.installed.isEmpty {
                    Text(copy.text(.emptySkills))
                        .scaledFont(size: 13.5).foregroundStyle(palette.ink3)
                        .frame(maxWidth: .infinity, minHeight: 60)
                        .accessibilityIdentifier("skills.empty")
                }
                // Android: in the order they were saved, the paused ones last.
                let ordered = store.skills.installed.filter(\.isEnabled) + store.skills.installed.filter { !$0.isEnabled }
                ForEach(Array(ordered.enumerated()), id: \.element.id) { index, skill in
                    if index > 0 { hairline }
                    installedSkillRow(skill)
                }
            }
        }
        // Kept for App Review: what a skill is and is not (Q7).
        footnote(copy.text(.skillsScope), id: "skills.scope")
        MikaSettingsGroupLabel(title: copy.text(.getSkills)).padding(.top, 8)
        MikaSettingsCard {
            Button { importSkill() } label: {
                HStack(spacing: 12) {
                    listText(title: copy.text(.importSkill), subtitle: copy.text(.importHint), detail: nil, padded: false)
                    Image(systemName: "chevron.right").scaledFont(size: 13, weight: .semibold)
                        .foregroundStyle(palette.ink3).accessibilityHidden(true)
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("skills.import")
        }
        appKnowledgeSection(.appKnowledge, rows: appKnowledge.filter { $0.stage != .draft })
    }

    private func importSkill() {
        store.dismissNotice()
        #if WOOWTECHBOT
        dialog = .importSkill
        #else
        sheet = .importSkill
        #endif
    }

    /// Android's skill row: name, description, and 按你的要求寫下 · 匯入的 · state · 最近：…; the switch turns it
    /// on and off; tapping the row opens its actions; the full text opens under it.
    private func installedSkillRow(_ skill: PersonalSkill) -> some View {
        let key = "skill-" + skill.name
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                Button { sheet = .skillActions(skill) } label: {
                    listText(title: skillTitle(skill.document), subtitle: skill.document.description,
                             detail: skillDetail(skill), padded: false)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("skills.item.\(skill.name)")
                Toggle(copy.text(.enableReference), isOn: Binding(get: { skill.isEnabled }, set: { enabled in
                    #if DEBUG
                    let diagnose = ProcessInfo.processInfo.arguments.contains("-UITestSkillSwitchDiagnostics")
                    if diagnose {
                        let before = store.skills.installed.first(where: { $0.id == skill.id }).map { $0.isEnabled ? 1 : 0 } ?? -1
                        NSLog("SKILL_SWITCH setter requested=%d before=%d", enabled ? 1 : 0,
                              before)
                    }
                    #endif
                    let saved = store.mutateSkills {
                        if enabled { try $0.resume(name: skill.name) }
                        else { try $0.suspend(name: skill.name) }
                    }
                    #if DEBUG
                    if diagnose {
                        let after = store.skills.installed.first(where: { $0.id == skill.id }).map { $0.isEnabled ? 1 : 0 } ?? -1
                        NSLog("SKILL_SWITCH result saved=%d after=%d error=%d", saved ? 1 : 0,
                              after, store.error == nil ? 0 : 1)
                    }
                    #else
                    _ = saved
                    #endif
                }))
                .labelsHidden()
                .accessibilityLabel(copy.text(.enableReference))
                .accessibilityIdentifier("skills.enabled.\(skill.name)")
                .tint(palette.accent)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            changesAndText([], markdown: skill.markdown, expanded: expanded.contains(key), id: "skills.document.\(skill.name)")
        }
    }

    private func skillDetail(_ skill: PersonalSkill) -> String? {
        let state: String? = skill.status == .suspended ? copy.text(.skillSuspended)
            : skill.status == .trial ? copy.text(.skillTrial) : nil
        let recent = Self.recentOutcomes(skill.outcomes).map { copy.text($0) }
        let parts = [skill.source == .user ? copy.text(.skillUserCreated) : nil,
                     skill.source == .imported ? copy.text(.skillImported) : nil, state,
                     recent.isEmpty ? nil : copy.text(.skillRecent, recent.joined(separator: " · "))].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Android SkillsUi.row recent: the last three results as they were recorded (outcomes.takeLast(3)),
    /// each through outcomeLabel, where anything not verified, unverified or sent back reads 沒辦成.
    static func recentOutcomes(_ outcomes: [SkillResult]) -> [MemoryDataKey] {
        outcomes.suffix(3).map { outcome -> MemoryDataKey in
            switch outcome {
            case .verified: return .outcomeVerified
            case .unverified: return .outcomeUnverified
            case .verifierRejected: return .outcomeReturned
            default: return .outcomeFailed
            }
        }
    }

    /// Android's skill ActionSheet: 看全文 / 收起全文, 分享技能, 恢復上一版 when there is one, and 刪除 at once.
    private func skillActions(_ skill: PersonalSkill) -> [MemorySheetAction] {
        let key = "skill-" + skill.name
        var actions = [MemorySheetAction(id: "skills.action.fullText", title: copy.text(expanded.contains(key) ? .hideFullText : .fullText)) {
            toggle(key)
        }]
        if let shared = try? store.skills.exportMarkdown(name: skill.name) {
            let subject = skillTitle(skill.document)
            actions.append(MemorySheetAction(id: "skills.action.share", title: copy.text(.share)) {
                afterSheet = { sheet = .share(subject, shared) }
            })
        }
        if let previous = store.skills.revisions.reversed().first(where: { $0.name == skill.name && $0.canRestore }) {
            actions.append(MemorySheetAction(id: "skills.action.restore", title: copy.text(.restorePrevious)) {
                store.mutateSkills {
                    // Android restorePreviousSkill: any failure reads skill_restore_failed.
                    do { _ = try $0.restoreRevision(id: previous.id, expectedCurrentHash: skill.fingerprint, availableToolNames: toolNames) }
                    catch { throw SkillRestoreFailure() }
                }
            })
        }
        actions.append(MemorySheetAction(id: "skills.action.delete", title: copy.text(.delete), destructive: true) {
            store.dismissNotice()
            store.mutateSkills { skills in try SkillDeletionReview(skill: skill).apply(to: &skills) }
        })
        return actions
    }

    private func toggle(_ key: String) {
        if expanded.contains(key) { expanded.remove(key) } else { expanded.insert(key) }
    }

    /// Android ChangesAndText: an update's changed lines (+ green, - red), then the full text when open.
    @ViewBuilder private func changesAndText(_ changed: [String], markdown: String, expanded: Bool, id: String) -> some View {
        if !changed.isEmpty || expanded {
            VStack(alignment: .leading, spacing: 2) {
                if !changed.isEmpty {
                    Text(copy.text(.changedLines)).scaledFont(size: 12).foregroundStyle(palette.ink3)
                    ForEach(Array(changed.enumerated()), id: \.offset) { entry in
                        Text(verbatim: entry.element).scaledFont(size: 12)
                            .foregroundStyle(entry.element.hasPrefix("+") ? palette.ok : palette.bad)
                    }
                }
                if expanded {
                    Text(verbatim: markdown).scaledFont(size: 12).foregroundStyle(palette.ink2)
                        .textSelection(.enabled)
                        .padding(.top, 6)
                        .accessibilityIdentifier(id)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.bottom, 12)
        }
    }

    // MARK: Switches, saved data, clear

    private var preferencesSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            MikaSettingsGroupLabel(title: copy.text(.switches)).padding(.top, 8)
            MikaSettingsCard {
                VStack(spacing: 0) {
                    switchRow(copy.text(.useMemory), copy.text(.useMemorySub), \.useMemory, id: "memory.toggle.useMemory")
                    hairline
                    switchRow(copy.text(.autoRemember), copy.text(.autoRememberSub), \.autoRemember, id: "memory.toggle.autoRemember")
                    hairline
                    switchRow(copy.text(.learnSkills), copy.text(.learnSkillsSub), \.learnSkills, id: "memory.toggle.learnSkills")
                }
                .id(preferenceRefreshID)
            }
            #if DEBUG
            if UITestMCPLeaseControl.enabled(arguments: ProcessInfo.processInfo.arguments), mcpLeaseFixture.isHolding {
                Button("Release synthetic MCP fixture") { mcpLeaseFixture.release() }
                    .accessibilityIdentifier("fixture.mcp.lease.release")
            }
            #endif
        }
    }

    private func switchRow(_ title: String, _ subtitle: String, _ keyPath: WritableKeyPath<MemoryPreferences, Bool>, id: String) -> some View {
        Toggle(isOn: preference(keyPath)) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).scaledFont(size: 15.5).foregroundStyle(palette.ink)
                Text(subtitle).scaledFont(size: 13).foregroundStyle(palette.ink3)
            }
        }
        .tint(palette.accent)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .frame(minHeight: 56)
        .accessibilityIdentifier(id)
    }

    private var savedDataSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            MikaSettingsGroupLabel(title: copy.text(.storedData)).padding(.top, 8)
            MikaSettingsCard {
                VStack(spacing: 0) {
                    // Android pushes 網站登入 inside Memory; back returns here.
                    NavigationLink {
                        WebsiteSignInsView(workspace: workspace, openSite: { url in
                            onOpenBrowser()
                            workspace.openSignIn(url)
                        })
                    } label: {
                        iconRow(icon: .globe, title: copy.text(.webLogins), value: signInCountText(workspace.signInSites.count))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("memory.manageWebsites")
                    hairline
                    NavigationLink { SavedRoutesView(store: store) } label: {
                        iconRow(systemImage: "point.topleft.down.curvedto.point.bottomright.up", title: copy.text(.routeTitle),
                                value: copy.text(store.routes.routes.count == 1 ? .routeCountOne : .routeCount, Int64(store.routes.routes.count)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("memory.routes")
                }
            }
        }
    }

    private var clearSection: some View {
        MikaSettingsCard {
            Button {
                store.dismissNotice()
                // Play's 全部清除 works on a file it could not read; this one rereads it first, so the
                // two confirmations that follow are against what is stored now.
                store.reloadIfNeeded()
                #if WOOWTECHBOT
                dialog = .clear(stage: 1)
                #else
                sheet = .clear
                #endif
            } label: {
                HStack(spacing: 12) {
                    // Android MikaIcons.Close on the bad tile.
                    Image(systemName: "xmark").scaledFont(size: 14, weight: .semibold).foregroundStyle(palette.bad)
                        .frame(width: 30, height: 30)
                        .background(palette.bad.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(copy.text(.clearAll)).scaledFont(size: 15.5).foregroundStyle(palette.bad)
                        Text(copy.text(.clearSubtitle)).scaledFont(size: 13).foregroundStyle(palette.ink3)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .frame(minHeight: 56)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("memory.clear")
        }
        .padding(.top, 16)
    }

    // MARK: Dialogs (bot build)

    #if WOOWTECHBOT
    private func showNotice(_ text: String?) {
        guard let text else { return }
        if case .importSkill = dialog { return }
        dialog = .notice(AppLocalizer(language: copy.language).stored(text))
    }

    @ViewBuilder private func dialogView(_ dialog: MemoryDialog) -> some View {
        switch dialog {
        case .memory(let item):
            MemoryEditDialog(store: store, item: item, copy: copy, close: {
                #if DEBUG && targetEnvironment(simulator)
                MemorySaveDiagnostics.closeRequested()
                #endif
                self.dialog = nil
            })
        case .importSkill:
            SkillEditDialog(store: store, draft: nil, toolNames: toolNames, copy: copy,
                            close: { self.dialog = nil },
                            imported: { segment = .pending; self.dialog = .notice(copy.text(.skillImportedNotice)) })
        case .editSkill(let draft):
            SkillEditDialog(store: store, draft: draft, toolNames: toolNames, copy: copy,
                            // Android approveSkill leaves the page on 待確認.
                            close: { self.dialog = nil }, imported: { self.dialog = nil })
        case .clear(let stage):
            BotDialogSurface {
                BotDialogTitle(text: copy.text(stage == 1 ? .clearQuestion : .clearSure))
                    .accessibilityIdentifier("memory.clear.stage")
                BotDialogBody(text: copy.text(stage == 1 ? .clearBody : .clearFinal))
                HStack(spacing: 8) {
                    BotDialogButton(title: copy.text(.cancel), identifier: "memory.clear.cancel") { self.dialog = nil }
                    BotDialogButton(title: copy.text(stage == 1 ? .continueClear : .clearAll), kind: .confirm,
                                    identifier: stage == 1 ? "memory.clear.continue" : "memory.clear.confirm") {
                        if stage == 1 { self.dialog = .clear(stage: 2) }
                        else { _ = store.clearAll(); self.dialog = nil }
                    }
                }
                .padding(.top, 20)
            }
        case .notice(let text):
            BotDialogSurface {
                BotDialogBody(text: text).padding(.top, -16).accessibilityIdentifier("memory.notice")
                HStack {
                    Spacer()
                    BotDialogButton(title: copy.text(.gotIt), kind: .confirm, identifier: "memory.notice.done") {
                        self.dialog = nil
                        store.dismissNotice()
                    }
                    .frame(maxWidth: 160)
                }
                .padding(.top, 20)
            }
        }
    }
    #endif

    // MARK: Rows and helpers

    private func listText(title: String, subtitle: String?, detail: String?, padded: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title).scaledFont(size: 15.5).foregroundStyle(palette.ink)
            if let subtitle, !subtitle.isEmpty {
                Text(verbatim: subtitle).scaledFont(size: 13).foregroundStyle(palette.ink3)
            }
            if let detail {
                Text(verbatim: detail).scaledFont(size: 12).foregroundStyle(palette.ink3)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, padded ? 16 : 0).padding(.vertical, padded ? 12 : 0)
        .contentShape(Rectangle())
    }

    private func iconRow(icon: MikaSettingsIcon? = nil, systemImage: String? = nil, title: String, value: String? = nil,
                         tint: Color? = nil) -> some View {
        HStack(spacing: 12) {
            if let icon { MikaSettingsIconTile(icon: icon, tint: tint) }
            if let systemImage {
                Image(systemName: systemImage).scaledFont(size: 14, weight: .medium).foregroundStyle(palette.ink)
                    .frame(width: 30, height: 30)
                    .background(palette.fill, in: RoundedRectangle(cornerRadius: 9))
                    .accessibilityHidden(true)
            }
            Text(title).scaledFont(size: 15.5).foregroundStyle(tint ?? palette.ink)
            Spacer(minLength: 8)
            if let value { Text(value).scaledFont(size: 15).foregroundStyle(palette.ink3) }
            if tint == nil {
                Image(systemName: "chevron.right").scaledFont(size: 13, weight: .semibold)
                    .foregroundStyle(palette.ink3).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 16).frame(minHeight: 52)
        .contentShape(Rectangle())
    }

    private func rowActions<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        MemoryButtonFlow(spacing: 8) { content() }
            .padding(.horizontal, 16).padding(.bottom, 12)
    }

    /// Android MikaButton(size = Small): 32 high, round, 13.5 semibold; primary on the accent, tonal on the fill.
    private func smallButton(_ title: String, primary: Bool = false, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).scaledFont(size: 13.5, weight: .semibold)
                .foregroundStyle(primary ? palette.onAccent : palette.ink)
                .padding(.horizontal, 14).frame(minHeight: 32)
                .background(primary ? palette.accent : palette.fill, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private func emptyNote(_ text: String, id: String) -> some View {
        Text(text)
            .scaledFont(size: 13.5).foregroundStyle(palette.ink3)
            .frame(maxWidth: .infinity, minHeight: 120)
            .accessibilityIdentifier(id)
    }

    private func footnote(_ text: String, id: String) -> some View {
        Text(text)
            .scaledFont(size: 12).foregroundStyle(palette.ink3)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16).padding(.top, 8)
            .accessibilityIdentifier(id)
    }

    private var hairline: some View {
        Rectangle().fill(palette.hair).frame(height: 0.5).padding(.leading, 16).accessibilityHidden(true)
    }

    private func preference(_ keyPath: WritableKeyPath<MemoryPreferences, Bool>) -> Binding<Bool> {
        Binding(get: { store.memory.preferences[keyPath: keyPath] }, set: { value in
            if !store.updatePreferences({ $0[keyPath: keyPath] = value }) {
                // UIKit can optimistically animate the switch before SwiftUI
                // rereads the unchanged persisted value. Recreate that control.
                preferenceRefreshID = UUID()
                // A store that could not be read already says Play's 記憶暫時讀不出來，稍後再試.
                if store.available { preferenceFailure = keyPath }
            }
        })
    }

    private func preferenceName(_ keyPath: WritableKeyPath<MemoryPreferences, Bool>) -> MemoryDataKey {
        if keyPath == \MemoryPreferences.useMemory { return .useMemory }
        if keyPath == \MemoryPreferences.autoRemember { return .autoRemember }
        return .learnSkills
    }

    private func matchingMemories(status: MemoryStatus) -> [MemoryItem] {
        let text = normalizedMemorySearch(query)
        return store.memory.search(text, limit: 500, includePending: true)
            .filter { $0.status == status }
    }

    /// Play's settings_count_sites: 「%d 個」.
    private func signInCountText(_ count: Int) -> String {
        copy.text(count == 1 ? .signInsCountOne : .signInsCount, Int64(count))
    }
}

private struct MemoryPalette {
    let background: Color
    let surface: Color
    let fill: Color
    let ink: Color
    let ink2: Color
    let ink3: Color
    let hair: Color
    let accent: Color
    /// Text on the accent fill.
    let onAccent: Color
    let ok: Color
    let warn: Color
    let bad: Color

    #if WOOWTECHBOT
    /// Android's Direct theme paints this page from the same tokens as the rest of the app.
    init(dark: Bool) {
        let direct = MikaVisualPalette(dark ? .dark : .light)
        background = direct.background; surface = direct.surface; fill = direct.glass
        ink = direct.ink; ink2 = direct.secondaryInk; ink3 = direct.hintInk
        hair = direct.hair; accent = direct.accent; onAccent = direct.onAccent
        ok = direct.ok; warn = direct.warn; bad = direct.destructive
    }
    #else
    init(dark: Bool) {
        background = Color(hex: dark ? 0x0E0E10 : 0xF7F7F8)
        surface = Color(hex: dark ? 0x1A1A1D : 0xFFFFFF)
        fill = Color(hex: dark ? 0x222225 : 0xECECF0)
        ink = Color(hex: dark ? 0xF2F2F4 : 0x1C1C1E)
        ink2 = Color(hex: dark ? 0xA4A5AD : 0x5F6068)
        ink3 = Color(hex: dark ? 0x8F9099 : 0x73747D)
        hair = Color(hex: dark ? 0x303034 : 0xE8E8EC)
        accent = Color(hex: dark ? 0x5D80FF : 0x0A7CFF)
        onAccent = .white
        ok = Color(hex: dark ? 0x3CCF7A : 0x1F9D55)
        warn = Color(hex: dark ? 0xFFB340 : 0xB86E00)
        bad = Color(hex: dark ? 0xFF6961 : 0xE5483D)
    }
    #endif
}

private extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

private extension View {
    @ViewBuilder func memoryNavigationBackground(_ color: Color) -> some View {
        #if os(iOS)
        self.toolbarBackground(color, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
        #else
        self
        #endif
    }
}

private enum LearningSegment: String, CaseIterable, Identifiable {
    case memories, skills, pending
    var id: String { rawValue }
    var textKey: MemoryDataKey {
        switch self { case .memories: return .tabMemory; case .skills: return .tabSkills; case .pending: return .tabPending }
    }
}

private enum LearningSheet: Identifiable {
    case memoryActions(MemoryItem), skillActions(PersonalSkill), share(String, String)
    #if !WOOWTECHBOT
    case memory(MemoryItem?), importSkill, editSkill(SkillDraft), clear
    #endif
    var id: String {
        switch self {
        case .memoryActions(let item): return "actions-" + item.id.uuidString
        case .skillActions(let skill): return "skill-" + skill.name
        case .share: return "share"
        #if !WOOWTECHBOT
        case .memory(let item): return "memory-" + (item?.id.uuidString ?? "new")
        case .importSkill: return "import"
        case .editSkill(let draft): return "edit-" + draft.id.uuidString
        case .clear: return "clear"
        #endif
        }
    }
}

#if WOOWTECHBOT
/// The memory page's dialogs in the bot build (Android MikaDialog).
private enum MemoryDialog {
    case memory(MemoryItem?), importSkill, editSkill(SkillDraft), clear(stage: Int), notice(String)
}
#endif

private let memoryKinds: [MemoryKind] = [.fact, .preference, .procedure]

extension AppKnowledgeRow {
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
}

private func memoryKindKey(_ kind: MemoryKind) -> MemoryDataKey {
    switch kind { case .fact: return .kindAbout; case .preference: return .kindPreferences; case .procedure: return .kindProcedures }
}
/// Play's add dialog (KIND_NAMES): 事實／偏好／做法.
private func memoryEditorKindKey(_ kind: MemoryKind) -> MemoryDataKey {
    kind == .fact ? .kindFact : memoryKindKey(kind)
}
private func skillTitle(_ document: SkillDocument) -> String {
    document.frontMatter["display"]?.stringValue ?? document.name
}
/// Android SkillsUi.changedLines: "+ " for a line the update adds, "- " for one it drops (blank lines aside).
private func changedLines(from old: String, to new: String) -> [String] {
    let before = old.components(separatedBy: .newlines).map { $0.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) }
        .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    let after = new.components(separatedBy: .newlines).map { $0.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) }
        .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    return after.filter { !before.contains($0) }.map { "+ " + $0 } + before.filter { !after.contains($0) }.map { "- " + $0 }
}

// MARK: - Action sheet and sharing

private struct MemorySheetAction: Identifiable {
    let id: String
    let title: String
    var destructive = false
    let perform: () -> Void
}

/// Android ActionSheet: what is acted on in small grey text (two lines at most), then one row per action;
/// a row runs its action and closes the sheet.
private struct MemoryActionSheet: View {
    let title: String?
    let palette: MemoryPalette
    let actions: [MemorySheetAction]
    let close: () -> Void
    @State private var height: CGFloat = 240

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title, !title.isEmpty {
                Text(verbatim: title)
                    .scaledFont(size: 12).foregroundStyle(palette.ink3)
                    .lineLimit(2)
                    .padding(.horizontal, 16).padding(.vertical, 4)
                    .accessibilityIdentifier("memory.sheet.title")
            }
            ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
                if index > 0 { Rectangle().fill(palette.hair).frame(height: 0.5).padding(.leading, 16).accessibilityHidden(true) }
                Button {
                    action.perform()
                    close()
                } label: {
                    Text(verbatim: action.title)
                        .scaledFont(size: 15.5).foregroundStyle(action.destructive ? palette.bad : palette.ink)
                        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                        .padding(.horizontal, 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(action.id)
            }
        }
        .padding(.top, 24).padding(.bottom, 8)
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { proxy in
            Color.clear.preference(key: MemorySheetHeight.self, value: proxy.size.height)
        })
        .onPreferenceChange(MemorySheetHeight.self) { height = $0 }
        .frame(maxHeight: .infinity, alignment: .top)
        .presentationDetents([.height(height)])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(20)
        .presentationBackground(palette.surface)
    }
}

private struct MemorySheetHeight: PreferenceKey {
    static let defaultValue: CGFloat = 240
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Android's ACTION_SEND chooser for 分享技能: the skill's full text, with its name as the subject.
private struct MemoryShareSheet: UIViewControllerRepresentable {
    let subject: String
    let text: String

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        controller.setValue(subject, forKey: "subject")
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// Android RowActions: the buttons in a row, wrapping when they do not fit.
private struct MemoryButtonFlow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width { x = 0; y += row + spacing; row = 0 }
            x += size.width + spacing
            row = max(row, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX { x = bounds.minX; y += row + spacing; row = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            row = max(row, size.height)
        }
    }
}

// MARK: - Bot dialogs

#if WOOWTECHBOT
/// Android EditDialog: 手寫一條 (with 事實／偏好／做法) or 改一改, the content and the keywords; 儲存 always
/// answers, and a refused change shows its reason once the dialog has closed.
@MainActor
private struct MemoryEditDialog: View {
    @ObservedObject var store: LearningStore
    let item: MemoryItem?
    let copy: MemoryDataCopy
    let close: () -> Void
    @State private var kind: MemoryKind
    @State private var content: String
    @State private var keywords: String
    @FocusState private var focused: Int?
    @Environment(\.colorScheme) private var scheme

    init(store: LearningStore, item: MemoryItem?, copy: MemoryDataCopy, close: @escaping () -> Void) {
        self.store = store; self.item = item; self.copy = copy; self.close = close
        _kind = State(initialValue: item?.kind ?? .fact)
        _content = State(initialValue: item?.content ?? "")
        _keywords = State(initialValue: item?.keywords.joined(separator: " ") ?? "")
    }

    var body: some View {
        let palette = MikaVisualPalette(scheme)
        BotDialogSurface {
            HStack {
                BotDialogTitle(text: copy.text(item == nil ? .memoryEditorAddTitle : .memoryEditorEditTitle))
                if focused != nil {
                    Button { focused = nil } label: {
                        Text(copy.text(.doneTyping)).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }.accessibilityIdentifier("memory.editor.done")
                }
            }
            if item == nil {
                HStack(spacing: 0) {
                    ForEach(memoryKinds, id: \.rawValue) { value in
                        Button { kind = value } label: {
                            Text(copy.text(memoryEditorKindKey(value)))
                                .scaledFont(size: 13.5, weight: .medium)
                                .foregroundStyle(kind == value ? palette.ink : palette.secondaryInk)
                                .frame(maxWidth: .infinity, minHeight: 32)
                                .background { if kind == value { RoundedRectangle(cornerRadius: 8).fill(palette.surface) } }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(kind == value ? .isSelected : [])
                        .accessibilityIdentifier("memory.kind.\(value.rawValue)")
                    }
                }
                .padding(2)
                .background(palette.glass, in: RoundedRectangle(cornerRadius: 10))
                .padding(.top, 16)
            }
            field(copy.text(.memoryEditorContent), text: $content, lines: 3, focus: 0, id: "memory.editor.content")
                .padding(.top, item == nil ? 8 : 16)
            field(copy.text(.memoryEditorKeywords), text: $keywords, lines: 1, focus: 1, id: "memory.editor.keywords")
                .padding(.top, 8)
            HStack(spacing: 8) {
                BotDialogButton(title: copy.text(.cancel), identifier: "memory.editor.cancel", action: close)
                BotDialogButton(title: copy.text(.save), kind: .confirm, identifier: "memory.editor.save") { save() }
            }
            .padding(.top, 20)
        }
        #if DEBUG && targetEnvironment(simulator)
        .onAppear { MemorySaveDiagnostics.opened() }
        #endif
    }

    private func field(_ label: String, text: Binding<String>, lines: Int, focus: Int, id: String) -> some View {
        let palette = MikaVisualPalette(scheme)
        return VStack(alignment: .leading, spacing: 4) {
            Text(label).scaledFont(size: 12).foregroundStyle(palette.hintInk)
            TextField("", text: text, axis: .vertical)
                .lineLimit(lines...max(lines, 6))
                .focused($focused, equals: focus)
                .autocorrectionDisabled()
                .scaledFont(size: 15.5).foregroundStyle(palette.ink).tint(palette.accent)
                .padding(12)
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(palette.hair, lineWidth: 1))
                .accessibilityLabel(label)
                .accessibilityIdentifier(id)
        }
    }

    private func save() {
        #if DEBUG && targetEnvironment(simulator)
        MemorySaveDiagnostics.action()
        #endif
        let words = keywords.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let item = item, kind = kind, content = content
        close()
        store.mutateMemory { memory in
            if let item { _ = try memory.edit(id: item.id, content: content, keywords: words) }
            else { _ = try memory.add(kind: kind, content: content, keywords: words) }
        }
    }
}

/// Android's 匯入技能 dialog (hint, a 240-point box, the problem in red, 匯入 when not blank) and 改一改再試用
/// (the box, 收下試用 always).
@MainActor
private struct SkillEditDialog: View {
    @ObservedObject var store: LearningStore
    let draft: SkillDraft?
    let toolNames: Set<String>
    let copy: MemoryDataCopy
    let close: () -> Void
    let imported: () -> Void
    @State private var markdown: String
    @State private var problem: String?
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme

    init(store: LearningStore, draft: SkillDraft?, toolNames: Set<String>, copy: MemoryDataCopy,
         close: @escaping () -> Void, imported: @escaping () -> Void) {
        self.store = store; self.draft = draft; self.toolNames = toolNames; self.copy = copy
        self.close = close; self.imported = imported
        _markdown = State(initialValue: draft?.markdown ?? "")
    }

    var body: some View {
        let palette = MikaVisualPalette(scheme)
        BotDialogSurface {
            HStack {
                BotDialogTitle(text: copy.text(draft == nil ? .skillEditorImportTitle : .skillEditorEditTitle))
                if focused {
                    Button { focused = false } label: {
                        Text(copy.text(.doneTyping)).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }.accessibilityIdentifier("skills.editor.done")
                }
            }
            // Kept for App Review on 改一改再試用: it is text, never code or tool access (Q7).
            Text(copy.text(draft == nil ? .skillEditorImportHelp : .skillEditorEditHelp))
                .scaledFont(size: 12).foregroundStyle(palette.hintInk)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 12)
            TextEditor(text: Binding(get: { markdown }, set: { markdown = $0; problem = nil }))
                .focused($focused)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .scrollContentBackground(.hidden)
                .scaledFont(size: 14).foregroundStyle(palette.ink).tint(palette.accent)
                // The enclosing dialog already scrolls within the keyboard-safe
                // viewport. Keep its actions in that viewport on compact phones
                // while typing; restore the larger editing area after focus ends.
                .frame(minHeight: focused ? 96 : 240, maxHeight: focused ? 120 : 320)
                .padding(8)
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(palette.hair, lineWidth: 1))
                .padding(.top, 8)
                .accessibilityIdentifier("skills.editor.markdown")
            if let problem {
                Text(verbatim: problem).scaledFont(size: 12).foregroundStyle(palette.destructive)
                    .padding(.top, 6)
                    .accessibilityIdentifier("skills.editor.error")
            }
            HStack(spacing: 8) {
                BotDialogButton(title: copy.text(.cancel), identifier: "skills.editor.cancel") { store.dismissNotice(); close() }
                BotDialogButton(title: copy.text(draft == nil ? .importAction : .acceptTrial), kind: .confirm,
                                identifier: "skills.editor.save") { save() }
                    .disabled(draft == nil && markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.top, 20)
        }
    }

    private func save() {
        if let draft {
            // Android approveSkill(id, text): the dialog closes; a refusal shows as a notice.
            let markdown = markdown
            close()
            if store.mutateSkills({ _ = try $0.approveDraft(id: draft.id, editedMarkdown: markdown, availableToolNames: toolNames) }) {
                imported()
            }
            return
        }
        let succeeded = store.mutateSkills { skills in
            // Built-in skill names cannot be used, like Play's import.
            _ = try skills.importMarkdown(markdown, availableToolNames: toolNames, builtinNames: Set(BundledSkillCatalog.entryIDs))
        }
        if succeeded {
            imported()
        } else {
            // Android keeps the import dialog open with the problem under the box.
            problem = store.error.map { AppLocalizer(language: copy.language).stored($0) }
            store.dismissNotice()
        }
    }
}
#endif

// MARK: - Store build editors

#if !WOOWTECHBOT
@MainActor
private struct MemoryEditor: View {
    @ObservedObject var store: LearningStore
    let item: MemoryItem?
    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    @Environment(\.appLocalizer) private var appLocalizer
    private var copy: MemoryDataCopy { MemoryDataCopy(language: appLocalizer.language) }
    #else
    private var copy: MemoryDataCopy { MemoryDataCopy(language: .traditionalChinese) }
    #endif
    private enum Field { case content, keywords }
    @FocusState private var focusedField: Field?
    @State private var kind: MemoryKind
    @State private var content: String
    @State private var keywords: String

    init(store: LearningStore, item: MemoryItem?) {
        self.store = store; self.item = item
        _kind = State(initialValue: item?.kind ?? .fact)
        _content = State(initialValue: item?.content ?? "")
        _keywords = State(initialValue: item?.keywords.joined(separator: " ") ?? "")
    }

    var body: some View {
        Form {
            if item == nil {
                Picker(copy.text(.memoryEditorKind), selection: $kind) {
                    ForEach(memoryKinds, id: \.rawValue) { value in
                        Text(copy.text(memoryEditorKindKey(value))).tag(value)
                            .accessibilityIdentifier("memory.kind.\(value.rawValue)")
                    }
                }
                .pickerStyle(.segmented)
            }
            Section(copy.text(.memoryEditorContent)) {
                TextEditor(text: $content).frame(minHeight: 100)
                    .focused($focusedField, equals: .content).autocorrectionDisabled()
                    .accessibilityIdentifier("memory.editor.content")
                TextField(copy.text(.memoryEditorKeywords), text: $keywords)
                    .focused($focusedField, equals: .keywords)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("memory.editor.keywords")
            }
            if let error = store.error {
                Text(verbatim: AppLocalizer(language: copy.language).stored(error)).foregroundStyle(.red)
                    .accessibilityIdentifier("memory.editor.error")
            }
        }
        .navigationTitle(copy.text(item == nil ? .memoryEditorAddTitle : .memoryEditorEditTitle))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(copy.text(.cancel)) { dismiss() }.accessibilityIdentifier("memory.editor.cancel")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(copy.text(.save)) { save() }
                    .disabled(!store.available)
                    .accessibilityIdentifier("memory.editor.save")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if focusedField != nil {
                MikaKeyboardDoneBar(title: copy.text(.doneTyping), identifier: "memory.editor.done") { focusedField = nil }
            }
        }
        .interactiveDismissDisabled(!content.isEmpty)
    }

    private func save() {
        let words = keywords.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let succeeded = store.mutateMemory { memory in
            if let item { _ = try memory.edit(id: item.id, content: content, keywords: words) }
            else { _ = try memory.add(kind: kind, content: content, keywords: words) }
        }
        if succeeded { dismiss() }
    }
}

@MainActor
private struct SkillEditor: View {
    @ObservedObject var store: LearningStore
    let draft: SkillDraft?
    let toolNames: Set<String>
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    @Environment(\.appLocalizer) private var appLocalizer
    private var copy: MemoryDataCopy { MemoryDataCopy(language: appLocalizer.language) }
    #else
    private var copy: MemoryDataCopy { MemoryDataCopy(language: .traditionalChinese) }
    #endif
    @FocusState private var editing: Bool
    @State private var markdown: String

    init(store: LearningStore, draft: SkillDraft?, toolNames: Set<String>, onSaved: @escaping () -> Void) {
        self.store = store; self.draft = draft; self.toolNames = toolNames; self.onSaved = onSaved
        _markdown = State(initialValue: draft?.markdown ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(copy.text(draft == nil ? .skillEditorImportHelp : .skillEditorEditHelp))
                .font(.callout)
            TextEditor(text: $markdown)
                .focused($editing)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityIdentifier("skills.editor.markdown")
            if let error = store.error {
                Text(verbatim: AppLocalizer(language: copy.language).stored(error)).foregroundStyle(.red)
                    .accessibilityIdentifier("skills.editor.error")
            }
        }
        .padding()
        .navigationTitle(copy.text(draft == nil ? .skillEditorImportTitle : .skillEditorEditTitle))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(copy.text(.cancel)) { dismiss() }.accessibilityIdentifier("skills.editor.cancel")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(copy.text(draft == nil ? .importAction : .acceptTrial)) {
                    let succeeded = store.mutateSkills { skills in
                        if let draft { _ = try skills.approveDraft(id: draft.id, editedMarkdown: markdown, availableToolNames: toolNames) }
                        // Built-in skill names cannot be used, like Play's import.
                        else { _ = try skills.importMarkdown(markdown, availableToolNames: toolNames,
                                                             builtinNames: Set(BundledSkillCatalog.entryIDs)) }
                    }
                    if succeeded { onSaved(); dismiss() }
                }
                .disabled((draft == nil && markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) || !store.available)
                .accessibilityIdentifier("skills.editor.save")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if editing {
                MikaKeyboardDoneBar(title: copy.text(.doneTyping), identifier: "skills.editor.done") { editing = false }
            }
        }
        .interactiveDismissDisabled(!markdown.isEmpty)
    }
}

/// Android's two steps: 全部清除？ (what goes) and 真的要清除嗎？ (it can't be undone).
@MainActor
private struct LearningClearView: View {
    @ObservedObject var store: LearningStore
    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    @Environment(\.appLocalizer) private var appLocalizer
    private var copy: MemoryDataCopy { MemoryDataCopy(language: appLocalizer.language) }
    #else
    private var copy: MemoryDataCopy { MemoryDataCopy(language: .traditionalChinese) }
    #endif
    @State private var stage = 1

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text(copy.text(stage == 1 ? .clearQuestion : .clearSure))
                    .font(.headline).accessibilityIdentifier("memory.clear.stage")
                Text(copy.text(stage == 1 ? .clearBody : .clearFinal))
                if stage == 1 {
                    Button(copy.text(.continueClear)) { stage = 2 }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("memory.clear.continue")
                } else {
                    Button(copy.text(.clearAll), role: .destructive) {
                        if store.clearAll() { dismiss() }
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("memory.clear.confirm")
                }
                if let error = store.error {
                    Text(verbatim: AppLocalizer(language: copy.language).stored(error)).foregroundStyle(.red)
                        .accessibilityIdentifier("memory.clear.error")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding()
        }
        .navigationTitle(copy.text(.clearAll)).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(copy.text(.cancel)) { dismiss() }.accessibilityIdentifier("memory.clear.cancel")
            }
        }
    }
}
#endif

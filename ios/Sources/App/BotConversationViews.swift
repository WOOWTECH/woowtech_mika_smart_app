#if WOOWTECHBOT
import AssistantBrowser
import AssistantPersistence
import SwiftUI

enum BotLocalDestination { case tools, memory, browser, settings, about, files, notifications }

/// Android `conversationTime`: today as a clock time, yesterday by name, within a week the weekday, this year month and
/// day, earlier with the year.
enum BotTime {
    /// Always the Gregorian calendar, as Android's java.time (a device set to another calendar keeps 2026, not 115).
    static let gregorian: Calendar = { var calendar = Calendar(identifier: .gregorian); calendar.timeZone = .current; return calendar }()
    static func conversation(_ date: Date, now: Date = Date(), english: Bool, calendar: Calendar = BotTime.gregorian) -> String {
        let locale = Locale(identifier: english ? "en_US" : "zh_Hant_TW")
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let formatter = DateFormatter()
        formatter.locale = locale; formatter.calendar = calendar
        switch days {
        case ...0: return String(format: "%d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        case 1: return english ? "Yesterday" : "昨天"
        case 2..<7: formatter.setLocalizedDateFormatFromTemplate("EEE"); return formatter.string(from: date)
        default:
            let sameYear = calendar.component(.year, from: now) == parts.year
            let month = formatter.shortMonthSymbols[(parts.month ?? 1) - 1]
            if english { return sameYear ? "\(month) \(parts.day ?? 1)" : "\(month) \(parts.day ?? 1), \(parts.year ?? 0)" }
            return sameYear ? "\(parts.month ?? 1) 月 \(parts.day ?? 1) 日" : "\(parts.year ?? 0) 年 \(parts.month ?? 1) 月 \(parts.day ?? 1) 日"
        }
    }
}

private enum BotHistoryPopover: BotPopoverID {
    case account, new, shortcuts
    case row(String)
    var anchorID: String {
        switch self {
        case .account: return "history.account"
        case .new: return "history.new"
        case .shortcuts: return "history.shortcuts"
        case .row(let id): return "history.row.\(id)"
        }
    }
    var placement: BotPopoverPlacement {
        switch self {
        case .account: return .belowLeading
        case .new, .row: return .belowTrailing
        case .shortcuts: return .aboveLeading
        }
    }
}

private struct BotServicesRequest: Identifiable {
    let id = UUID()
    let adding: Bool
}

struct BotHistoryRow: Identifiable {
    let id: String
    let title: String
    let excerpt: String
    let date: Date
    let pinnedAt: Date?
    let record: ArchivedConversation?
    /// The open conversation before anything is saved: a selected-looking row with only its title (no time, preview or "…").
    var isCurrentUnsaved = false
}

/// The inbox's conversations (saved, unsaved with something typed, and the open one before its first save) in the inbox's
/// order, also listed by the bot panel's 對話 section.
@MainActor struct BotConversationIndex {
    let chat: ChatSession
    let archive: ConversationArchiveStore
    let workspace: BotWorkspaceStore
    /// Trimmed; blank is no search.
    let query: String
    let english: Bool
    private func t(_ zh: String, _ en: String) -> String { english ? en : zh }

    /// Saved chats whose name or messages match (Android: the title and every text of the conversation).
    var records: [ArchivedConversation] {
        archive.drawerConversations.filter { row in
            Self.matches(query: query, titles: [row.title, savedTitle(row)],
                         texts: row.turns.flatMap { [$0.userText, $0.assistantText] })
        }
    }
    /// Android botUiFilterHistory: blank matches everything; otherwise the name the row shows (Android's
    /// ConversationSummary.title is the renamed title), the stored title or any text of the chat, ignoring case.
    static func matches(query: String, titles: [String], texts: [String]) -> Bool {
        query.isEmpty || (titles + texts).contains { $0.localizedCaseInsensitiveContains(query) }
    }
    func draftText(_ id: String) -> String { id == chat.conversationID ? chat.draft : workspace.presentation(id).draft }
    /// Android: unsaved chats with words typed, a name, or attachments or a quote left waiting (also a custom icon here).
    var drafts: [String] {
        let parked = chat.parkedBotConversationIDs
        return Set(workspace.state.chats.keys).union(parked).filter { id in
            guard !archive.conversations.contains(where: { $0.id.uuidString == id }) else { return false }
            let presentation = workspace.presentation(id)
            let typed = !draftText(id).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            guard typed || presentation.title != nil || !presentation.avatar.isDefault || parked.contains(id) else { return false }
            return query.isEmpty || draftText(id).localizedCaseInsensitiveContains(query) || draftTitle(id).localizedCaseInsensitiveContains(query)
        }.sorted { workspace.presentation($0).shownAt > workspace.presentation($1).shownAt }
    }
    /// Android: the name, or the first line of what was typed (80 characters), or 新對話.
    func draftTitle(_ id: String) -> String {
        if let title = workspace.presentation(id).title { return title }
        let line = draftText(id).components(separatedBy: .newlines).lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        return line.map { String($0.prefix(80)) } ?? t("新對話", "New chat")
    }
    /// Android `ChatCopy.plainTitle` of the first message, unless the chat was named.
    func savedTitle(_ record: ArchivedConversation) -> String {
        chat.botDisplayTitle(record.id.uuidString, workspace: workspace) ?? record.title
    }
    /// The open conversation before its first save, also while its first reply runs: a selected-looking row with only
    /// its title (no time, preview or "…"), the first message's first line or 新對話.
    var currentUnsaved: BotHistoryRow? {
        guard query.isEmpty, !archive.conversations.contains(where: { $0.id.uuidString == chat.conversationID }),
              !drafts.contains(chat.conversationID) else { return nil }
        let title = chat.botFirstMessageTitle
        var row = BotHistoryRow(id: chat.conversationID, title: title.isEmpty ? t("新對話", "New chat") : title, excerpt: "",
                                date: Date(), pinnedAt: nil, record: nil)
        row.isCurrentUnsaved = true
        return row
    }
    func draftRow(_ id: String) -> BotHistoryRow {
        let presentation = workspace.presentation(id)
        return .init(id: id, title: draftTitle(id), excerpt: draftText(id), date: presentation.shownAt, pinnedAt: presentation.pinnedAt, record: nil)
    }
    /// Saved and unsaved chats (not the open one before its first save): running first, then pinned (newest pin first),
    /// then by last activity. Android's preview is the conversation's last text, never the draft.
    var listed: [BotHistoryRow] {
        let saved = records.map { record -> BotHistoryRow in
            // A question asked on a browser page shows its words, not the page's block (b6).
            let last = record.turns.reversed().lazy.flatMap { [$0.assistantText, ChatWebPageAttachment.shownWords($0.userText)] }
                .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? ""
            return .init(id: record.id.uuidString, title: savedTitle(record), excerpt: last,
                         date: record.updatedAt, pinnedAt: record.pinnedAt, record: record)
        }
        return (drafts.map(draftRow) + saved).sorted { left, right in
            let leftRunning = isRunning(left), rightRunning = isRunning(right)
            if leftRunning != rightRunning { return leftRunning }
            if (left.pinnedAt != nil) != (right.pinnedAt != nil) { return left.pinnedAt != nil }
            if let a = left.pinnedAt, let b = right.pinnedAt, a != b { return a > b }
            return left.date > right.date
        }
    }
    func isRunning(_ row: BotHistoryRow) -> Bool { row.id == chat.conversationID && chat.isSubmitting }
}

/// Android `BotUiHistoryHost`, since 11/28 woowtechbot's own list (owner, preview 10): four round controls on top, the
/// 收件匣 row, the assistant's card, the conversations, and the shortcuts button with the search pill at the bottom. Menus are popovers, switching and notifications are bottom sheets, deletion is a dialog.
struct BotConversationList: View {
    @ObservedObject var chat: ChatSession
    @ObservedObject var archive: ConversationArchiveStore
    @ObservedObject var workspace: BotWorkspaceStore
    let localizer: AppLocalizer
    let close: () -> Void
    let new: () -> Void
    let select: (BotLocalDestination) -> Void
    /// Kept by the caller, as Android's rememberSaveable query and list state: closing and reopening the history keeps both.
    @Binding var search: String
    @Binding var scrollID: String?
    /// Owner 11/28 (tablets): the phone page as it is, kept open on the left of the chat in a wide window, without 返回對話.
    var pinned = false
    /// Beside the chat, a tap there closes this page's popover too: the caller covers the chat while one is open and counts
    /// the taps here.
    var popoverOpened: (Bool) -> Void = { _ in }
    var popoverDismissals = 0
    /// This page's own sheet and cover (切換助理／服務 and 名稱與圖示) are reported to the caller: open as soon as one is
    /// asked for, closed once it has finished closing. A notification tap opens its service only after they have gone,
    /// as Play's nav.reset leaves every page over the inbox first; the caller counts that request here.
    var presentationOpened: (Bool) -> Void = { _ in }
    var presentationDismissals = 0
    @FocusState private var searchFocused: Bool
    @State private var servicesRequest: BotServicesRequest?
    @State private var popover: BotHistoryPopover?
    @State private var editID: String?
    @State private var deleteID: UUID?
    @State private var robotsExpanded = true
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize
    private var palette: MikaVisualPalette { .init(colorScheme) }
    private var english: Bool { localizer.language == .english }
    private func t(_ zh: String, _ en: String) -> String { english ? en : zh }

    /// Android trims the query; blank is no search.
    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// The rows, shared with the bot panel's 對話 list.
    private var index: BotConversationIndex {
        BotConversationIndex(chat: chat, archive: archive, workspace: workspace, query: query, english: english)
    }
    private var currentUnsaved: BotHistoryRow? { index.currentUnsaved }
    private var listed: [BotHistoryRow] { index.listed }
    private func isRunning(_ row: BotHistoryRow) -> Bool { index.isRunning(row) }
    private func savedTitle(_ record: ArchivedConversation) -> String { index.savedTitle(record) }
    private func draftTitle(_ id: String) -> String { index.draftTitle(id) }

    var body: some View {
        VStack(spacing: 0) {
            // Q23: the round buttons reach the screen's edges; the list keeps the column.
            header
            VStack(spacing: 0) {
                titleRow
                if !chat.canSwitchBotConversation {
                    Text(t("任務進行中，結束後才能切換對話", "A task is running. You can switch chats when it ends."))
                        .scaledFont(size: 12).foregroundStyle(palette.hintInk).padding(.horizontal, 16).frame(maxWidth: .infinity, alignment: .leading)
                }
                list
                bottomBar
            }
            .mikaReadableColumn()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background.ignoresSafeArea())
        .tint(palette.accent)
        .botPopoverHost(active: $popover) { menu(for: $0) }
        .onChange(of: popover != nil) { _, open in popoverOpened(open) }
        .onDisappear { popoverOpened(false) }
        .onChange(of: popoverDismissals) { _, _ in popover = nil }
        .botDialog(isPresented: deleteID != nil, dismiss: { deleteID = nil }) { deleteDialog }
        .onChange(of: presentationShown) { _, shown in if shown { presentationOpened(true) } }
        .onChange(of: presentationDismissals) { _, _ in servicesRequest = nil; editID = nil }
        .sheet(item: $servicesRequest, onDismiss: presentationClosed) { request in
            BotServicesSheet(workspace: workspace, localizer: localizer, selectedID: nil, startAdding: request.adding,
                             onLocal: { servicesRequest = nil },
                             onOpen: { id in switchTo(id, manage: false) },
                             onManage: { id in switchTo(id, manage: true) },
                             onWebOpen: { id, url in
                                 servicesRequest = nil
                                 Task { try? await Task.sleep(for: .milliseconds(350)); workspace.openWebService(id, pairingURL: url) }
                             },
                             onClose: { servicesRequest = nil })
            #if DEBUG && targetEnvironment(simulator)
            // -UITestLegacyServicesPushTap: a synthetic notification tap while this sheet is open (BotWorkspaceUITestFixture).
            .overlay(alignment: .bottomTrailing) {
                if BotWorkspaceUITestFixture.deliversPushTap(ProcessInfo.processInfo.arguments) {
                    Button("送出測試通知點按") { BotWorkspaceUITestFixture.deliverPushTap(to: workspace) }
                        .font(.caption2).padding(8)
                        .accessibilityIdentifier("uitest.push.deliver")
                }
            }
            #endif
        }
        .fullScreenCover(isPresented: Binding(get: { editID != nil }, set: { if !$0 { editID = nil } }),
                         onDismiss: presentationClosed) {
            if let editID {
                // Android opens it with the row's title.
                BotProfileEditor(id: editID, archive: archive, workspace: workspace, localizer: localizer,
                                 fallbackName: rowTitle(editID)) { self.editID = nil }
            }
        }
    }

    /// 切換助理／服務 or 名稱與圖示 is open or asked for.
    private var presentationShown: Bool { servicesRequest != nil || editID != nil }

    /// One of them has finished closing; the caller hears of it once neither is left.
    private func presentationClosed() {
        if !presentationShown { presentationOpened(false) }
    }

    // MARK: Top

    private var header: some View {
        HStack(spacing: 0) {
            HStack(spacing: 4) {
                BotRoundButton(symbol: "gearshape", label: t("設定", "Settings"), identifier: "bot.history.settings") { toggle(.account) }
                    .botPopoverAnchor(BotHistoryPopover.account.anchorID)
                BotRoundButton(symbol: "arrow.left.arrow.right", label: t("切換助理／服務", "Switch assistant or service"),
                               identifier: "bot.serviceSwitcher") { popover = nil; servicesRequest = .init(adding: false) }
            }
            Spacer(minLength: 0)
            HStack(spacing: 14) {
                // 🔔 only where bot push is on: the App Store app waits for the push relay (AppEditionFeatures.botPush).
                if AppEditionFeatures.botPush {
                    BotRoundButton(symbol: "bell", label: t("通知", "Notifications"), identifier: "bot.history.notifications") {
                        popover = nil; select(.notifications)
                    }
                }
                BotRoundButton(symbol: "plus", label: t("新對話", "New chat"), identifier: "bot.history.new") { toggle(.new) }
                    .botPopoverAnchor(BotHistoryPopover.new.anchorID)
            }
        }.frame(height: 64).padding(.leading, 12).padding(.trailing, 4)
    }

    /// The website's 收件匣 row: a 36-point circle with the tray, then the name; 返回對話 on a phone.
    private var titleRow: some View {
        HStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "tray").font(.system(size: 17, weight: .regular)).foregroundStyle(palette.secondaryInk)
                    .frame(width: 36, height: 36).background(palette.glass, in: Circle()).accessibilityHidden(true)
                Text(t("收件匣", "Inbox")).scaledFont(size: 17, weight: .semibold).foregroundStyle(palette.ink).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !pinned {
                Button(action: close) {
                    HStack(spacing: 2) {
                        Text(t("返回對話", "Back to conversation")).scaledFont(size: 12).foregroundStyle(palette.hintInk)
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .regular)).foregroundStyle(palette.hintInk).accessibilityHidden(true)
                    }.padding(.horizontal, 4).padding(.vertical, 10).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("bot.history.back")
            }
        }
        .frame(height: 48)
        .padding(.leading, 20).padding(.trailing, 12)
        // Like the chat's top bar, the inbox row keeps its height at the largest sizes.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    /// The website's bot card above its list: the local assistant's blue robot, its name and 本機助理.
    private var assistantCard: some View {
        VStack(spacing: 6) {
            BotAvatar(avatar: BotConversationAvatar()).frame(width: 80, height: 80)
            Text(BotBrand.appName(localizer)).scaledFont(size: 17, weight: .semibold).foregroundStyle(palette.ink)
                .frame(minHeight: 24).lineLimit(1)
            Text(t("本機助理", "Local assistant")).scaledFont(size: 13).foregroundStyle(palette.secondaryInk)
                .frame(minHeight: 16).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 20).padding(.bottom, 16)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("bot.history.assistant")
    }

    // MARK: List

    private var robotSection: some View {
        Button { robotsExpanded.toggle() } label: {
            HStack(spacing: 6) {
                Text(localizer.text(.botInboxRobots)).scaledFont(size: 13, weight: .medium)
                    .foregroundStyle(palette.secondaryInk).fixedSize(horizontal: false, vertical: true)
                Image(systemName: robotsExpanded ? "chevron.down" : "chevron.forward")
                    .font(.system(size: 14)).foregroundStyle(palette.hintInk).accessibilityHidden(true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(.isHeader)
        .accessibilityValue(localizer.text(robotsExpanded ? .botInboxExpanded : .botInboxCollapsed))
        .accessibilityIdentifier("bot.history.robotSection")
    }

    private var list: some View {
        let listed = listed
        return ScrollView {
            LazyVStack(spacing: 2) {
                if query.isEmpty { assistantCard }
                if query.isEmpty && archive.available { robotSection }
                // Only for a search that matches nothing (agreed with the Android line, 11/28): an empty inbox shows the
                // assistant's card and the new chat, nothing that reads like an error.
                if listed.isEmpty && !query.isEmpty {
                    Text(t("沒有符合的對話", "No matching conversations"))
                        .scaledFont(size: 16).foregroundStyle(palette.hintInk).frame(maxWidth: .infinity, alignment: .leading)
                }
                if !archive.available {
                    Text(t("對話暫時無法讀取，原檔保留。", "Conversations cannot be read yet; the original file is preserved."))
                        .scaledFont(size: 13).foregroundStyle(palette.secondaryInk).frame(maxWidth: .infinity, alignment: .leading).padding(8)
                    Button(t("重新讀取", "Reload")) { archive.reload() }.scaledFont(size: 14, weight: .medium).padding(.horizontal, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                // One ForEach for the open chat and the rest, so a new chat ID replaces its row instead of leaving the old
                // one behind in the lazy stack.
                if robotsExpanded || !query.isEmpty {
                    ForEach((currentUnsaved.map { [$0] } ?? []) + listed) { row in rowView(row) }
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 8).padding(.bottom, 8)
        }
        .scrollPosition(id: $scrollID, anchor: .top)
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .frame(maxHeight: .infinity)
    }

    /// woowtechbot's list row: at least 64 high, 7 / 6 / 8 inside, 24 corners, the raised fill only when picked; a 38-point
    /// tile 8 from the text; the name 15 medium with the time (12, ink-tertiary) on its line, the preview 13 below, and
    /// "⋯" at the top right. The open chat before its first save is a row like the others.
    private func rowView(_ row: BotHistoryRow) -> some View {
        let selected = row.id == chat.conversationID
        let running = isRunning(row)
        let enabled = selected || chat.canSwitchBotConversation
        let avatar = workspace.presentation(row.id).avatar
        let time = BotTime.conversation(row.date, english: english)
        let title = Text(row.title).scaledFont(size: 15, weight: .medium).foregroundStyle(enabled ? palette.ink : palette.hintInk).lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
        let pin = Image(systemName: "pin").font(.system(size: 12, weight: .regular)).foregroundStyle(palette.hintInk).accessibilityLabel(t("置頂", "Pinned"))
        // Android's route mark on a chat branched from another one.
        let branched = row.record?.branchOrigin != nil
        let branch = Image(systemName: "arrow.triangle.branch").font(.system(size: 12, weight: .regular)).foregroundStyle(palette.hintInk)
            .accessibilityLabel(t("從另一個對話分支", "Branched from another chat"))
        let excerpt = row.isCurrentUnsaved ? t("和\(BotBrand.appName(localizer))開始新的對話", "Start a new chat with \(BotBrand.appName(localizer))")
            : row.excerpt
        let preview = Text(running ? t("進行中", "Running") : excerpt.isEmpty ? " " : excerpt)
            .scaledFont(size: 13).foregroundStyle(running ? palette.accent : palette.secondaryInk).lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
        let stamp = Text(time).scaledFont(size: 12).foregroundStyle(palette.hintInk).monospacedDigit().lineLimit(1)
        // Android's site line under the preview: the site this chat was last asked about on a browser page (b6).
        let site = row.record.flatMap { BrowserPageConversations.lastPage($0.turns.map(\.userText))?.host }
        let siteLine = site.map {
            Text(verbatim: $0).scaledFont(size: 12).foregroundStyle(palette.hintInk).lineLimit(1)
                .accessibilityIdentifier("bot.chat.\(row.id).site")
        }
        return ZStack(alignment: .topTrailing) {
            Button { open(row) } label: {
                HStack(spacing: 8) {
                    BotAvatar(avatar: avatar).frame(width: 38, height: 38)
                    if typeSize.isAccessibilitySize {
                        // The time no longer fits beside the name at accessibility sizes: stack the lines.
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) { if row.pinnedAt != nil { pin }; if branched { branch }; title }
                            if !row.isCurrentUnsaved { stamp }
                            preview
                            siteLine
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                if row.pinnedAt != nil { pin }
                                if branched { branch }
                                title.frame(maxWidth: .infinity, alignment: .leading)
                                if !row.isCurrentUnsaved { stamp.padding(.leading, 4) }
                            }
                            preview
                            siteLine
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    // Room for "⋯", which sits over this corner.
                    Color.clear.frame(width: 24, height: 1)
                }
                .padding(.leading, 7).padding(.vertical, 6).padding(.trailing, 8)
                .frame(minHeight: 64)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(!enabled)
            .accessibilityIdentifier(row.record == nil ? "bot.draft.\(row.id)" : "bot.chat.\(row.id)")
            if !row.isCurrentUnsaved {
                Button { toggle(.row(row.id)) } label: {
                    Image(systemName: "ellipsis").font(.system(size: 15, weight: .regular)).foregroundStyle(palette.secondaryInk)
                        .frame(width: 40, height: 40).contentShape(Circle())
                }
                .buttonStyle(.plain)
                // The website's "⋯" at the top right; the menu hangs from its 40-point target.
                .botPopoverAnchor(BotHistoryPopover.row(row.id).anchorID)
                .offset(y: -2)
                .accessibilityLabel(t("對話操作", "Chat options")).accessibilityIdentifier("bot.row.menu.\(row.id)")
            }
        }
        .background(selected ? palette.glass : .clear, in: RoundedRectangle(cornerRadius: 24))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func open(_ row: BotHistoryRow) {
        popover = nil
        if row.id == chat.conversationID { close(); return }
        if chat.switchBotConversation(to: UUID(uuidString: row.id), workspace: workspace) { close() }
    }

    // MARK: Bottom

    private var bottomBar: some View {
        HStack(spacing: 8) {
            BotRoundButton(symbol: "square.grid.2x2", label: t("快捷功能", "Shortcuts"), identifier: "bot.history.shortcuts", size: 44) { toggle(.shortcuts) }
                .botPopoverAnchor(BotHistoryPopover.shortcuts.anchorID)
            BotSearchPill(text: $search, placeholder: t("搜尋", "Search"), clearLabel: t("關閉", "Close"),
                          identifier: "bot.history.search", focused: $searchFocused, textSize: 15)
        }.padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 12)
    }

    // MARK: Popovers and dialog

    private func toggle(_ next: BotHistoryPopover) {
        searchFocused = false
        withAnimation(BotMotion.pop) { popover = popover == next ? nil : next }
    }
    private func dismissPopover() { withAnimation(BotMotion.pop) { popover = nil } }

    @ViewBuilder private func menu(for id: BotHistoryPopover) -> some View {
        switch id {
        case .account:
            BotPopoverSurface(minWidth: 220) {
                BotPopoverRow(symbol: "gearshape", title: t("設定", "Settings"), identifier: "bot.popover.settings") { dismissPopover(); select(.settings) }
                BotPopoverDivider()
                BotPopoverRow(symbol: "info.circle", title: MikaAboutCopy(language: localizer.language).text(.title), identifier: "bot.popover.about") {
                    dismissPopover(); select(.about)
                }
            }
        case .new:
            BotPopoverSurface(minWidth: 220) {
                BotPopoverRow(symbol: "square.and.pencil", title: t("新對話", "New chat"), enabled: chat.canSwitchBotConversation, identifier: "bot.popover.new") {
                    dismissPopover(); new()
                }
                BotPopoverDivider()
                BotPopoverRow(symbol: "link", title: t("新增 woowtechbot 服務", "Add woowtechbot service"), identifier: "bot.popover.addService") {
                    dismissPopover(); servicesRequest = .init(adding: true)
                }
            }
        case .shortcuts:
            // Only tools this app really has; settings and About sit under the top-left control instead.
            BotPopoverSurface(minWidth: 240) {
                tool(t("記憶與技能", "Memory & skills"), "heart", .memory)
                tool(t("MCP 伺服器", "MCP servers"), "link", .tools)
                tool(t("瀏覽器", "Browser"), "globe", .browser)
                tool(t("檔案", "Files"), "doc.text", .files)
            }
        case .row(let rowID):
            let record = archive.conversations.first { $0.id.uuidString == rowID }
            BotPopoverSurface(minWidth: 200) {
                BotPopoverRow(symbol: "pencil", title: t("名稱與圖示", "Name and icon"), identifier: "bot.row.edit") { dismissPopover(); editID = rowID }
                if let record {
                    BotPopoverRow(symbol: "pin", title: record.pinnedAt == nil ? t("置頂", "Pin") : t("取消置頂", "Unpin"), identifier: "bot.row.pin") {
                        dismissPopover()
                        do { try archive.setPinned(id: record.id, expectedPinnedAt: record.pinnedAt, pinned: record.pinnedAt == nil) }
                        catch { workspace.notice = .changesUnsaved }
                    }
                } else {
                    // Android pins unsaved chats too; the pin moves into the archive with the first save.
                    let pinned = workspace.presentation(rowID).pinnedAt != nil
                    BotPopoverRow(symbol: "pin", title: pinned ? t("取消置頂", "Unpin") : t("置頂", "Pin"), identifier: "bot.row.pin") {
                        dismissPopover()
                        do { try workspace.setDraftPinned(rowID, !pinned) } catch { workspace.notice = .changesUnsaved }
                    }
                }
                BotPopoverDivider()
                BotPopoverRow(symbol: "trash", title: t("刪除", "Delete"), destructive: true, identifier: "bot.row.delete") {
                    dismissPopover(); deleteID = UUID(uuidString: rowID)
                }
            }
        }
    }

    private func tool(_ title: String, _ symbol: String, _ destination: BotLocalDestination) -> some View {
        BotPopoverRow(symbol: symbol, title: title, identifier: "bot.tool.\(destination)") { dismissPopover(); select(destination) }
    }

    private func rowTitle(_ id: String) -> String {
        if let record = archive.conversations.first(where: { $0.id.uuidString == id }) { return savedTitle(record) }
        return draftTitle(id)
    }

    private var deleteTitle: String {
        guard let id = deleteID else { return "" }
        if let record = archive.conversations.first(where: { $0.id == id }) { return savedTitle(record) }
        return draftTitle(id.uuidString)
    }

    private var deleteDialog: some View {
        let running = chat.isSubmitting && deleteID?.uuidString == chat.conversationID
        let body = english ? "“\(deleteTitle)” and the files in it will be deleted." : "「\(deleteTitle)」和裡面的檔案都會刪掉。"
        return BotDialogSurface {
            BotDialogTitle(text: t("刪除這個對話？", "Delete this chat?"))
            BotDialogBody(text: running ? body + "\n" + t("正在進行的任務會被停止。", "Its running task will be stopped.") : body)
            HStack(spacing: 10) {
                BotDialogButton(title: t("取消", "Cancel"), kind: .dismiss, identifier: "bot.delete.cancel") { deleteID = nil }
                BotDialogButton(title: t("刪除", "Delete"), kind: .destructive, identifier: "bot.delete.confirm") {
                    if let id = deleteID { Task { _ = await chat.deleteBotConversation(id, workspace: workspace) } }
                    deleteID = nil
                }
            }.padding(.top, 24)
        }
    }

    /// The sheet closes first, then the service opens, so the cover is never raised under a dismissing sheet.
    private func switchTo(_ id: UUID, manage: Bool) {
        servicesRequest = nil
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            workspace.openService(id, manage: manage)
        }
    }
}
#endif

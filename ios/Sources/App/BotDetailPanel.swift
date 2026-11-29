#if WOOWTECHBOT
import AssistantPersistence
import SwiftUI

/// How the bot panel sits beside the chat (owner 11/29, Android #21): docked right of the chat when the chat keeps at
/// least 400 points, floating over the chat's right edge from 768 points, and over the whole chat below that.
enum BotPanelMode: Equatable { case docked, floating, cover }

/// The website's bot panel in simple mode (`Yi` in woowtechbot's BotSettingsDialog), opened from the chat's name capsule
/// (owner 11/29: "點擊上方的機器人圖例以後要跟 woowtechbot 一樣跳出右邊的編輯側邊欄"). For the local assistant, as agreed
/// with Android (#15, #21): ⚙ opens Settings and ✕ closes; the 64-point avatar and the name open the avatar editor; 詳細資料
/// has the model, the conversations, 試著問問 and 這個對話 (find and files); 資料庫 has memory and skills; 電腦 has this
/// device with website sign-ins and MCP servers. No share, reasoning or routines: the local assistant has none.
struct BotDetailPanel: View {
    enum Tab: String, CaseIterable { case details, library, computer }

    @ObservedObject var chat: ChatSession
    @ObservedObject var archive: ConversationArchiveStore
    @ObservedObject var learning: LearningStore
    @ObservedObject var workspace: BotWorkspaceStore
    let localizer: AppLocalizer
    let mode: BotPanelMode
    let mcpServerCount: Int
    let close: () -> Void
    let openEditor: () -> Void
    let openSettings: () -> Void
    let openModel: () -> Void
    let openPage: (BotChatPage) -> Void
    let openSection: (BotLocalDestination) -> Void
    let newConversation: () -> Void
    let select: (String) -> Void
    let ask: (String) -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var tab: Tab = .details
    @State private var searching = false
    @State private var query = ""
    @State private var showsAll = false
    @FocusState private var searchFocused: Bool

    /// The website shows five conversations before 更多 (and always the open one).
    private static let shownConversations = 5

    private var palette: MikaVisualPalette { MikaVisualPalette(scheme) }
    private var english: Bool { localizer.language == .english }
    private func t(_ zh: String, _ en: String) -> String { english ? en : zh }

    var body: some View {
        VStack(spacing: 0) {
            // The website's top row: 50 high, right-aligned, 10 apart, 13 in.
            HStack(spacing: 10) {
                Spacer(minLength: 0)
                BotRoundButton(symbol: "gearshape", label: t("設定", "Settings"), identifier: "bot.panel.settings", size: 32, action: openSettings)
                BotRoundButton(symbol: "xmark", label: t("關閉", "Close"), identifier: "bot.panel.close", size: 32, action: close)
            }
            .padding(.horizontal, 5).frame(height: 50)
            ScrollView {
                VStack(spacing: 0) {
                    hero.padding(.top, 14)
                    tabs.padding(.top, 15).padding(.bottom, 10)
                    switch tab {
                    case .details: details
                    case .library: library
                    case .computer: computer
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 28)
            }
            .scrollDismissesKeyboard(.immediately)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(palette.background.ignoresSafeArea())
        // Docked, a hairline at the left edge as on the site; floating, the site's shadow over the chat.
        .overlay(alignment: .leading) {
            if mode != .cover { palette.ink.opacity(0.06).frame(width: 0.5).ignoresSafeArea() }
        }
        .shadow(color: .black.opacity(mode == .floating ? 0.3 : 0), radius: 20, x: -4, y: 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("bot.panel")
        .accessibilityAction(.escape, close)
    }

    // MARK: Hero

    private var hero: some View {
        VStack(spacing: 8) {
            Button(action: openEditor) {
                BotAvatar(avatar: workspace.presentation(chat.conversationID).avatar)
                    .frame(width: 64, height: 64)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "pencil").font(.system(size: 10, weight: .semibold)).foregroundStyle(palette.ink)
                            .frame(width: 20, height: 20).background(palette.glass, in: Circle())
                            .overlay(Circle().stroke(palette.background, lineWidth: 2)).offset(x: 3, y: 3)
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel(t("編輯頭像", "Edit avatar")).accessibilityIdentifier("bot.panel.avatar")
            Button(action: openEditor) {
                Text(chat.botDisplayTitle(chat.conversationID, workspace: workspace) ?? BotBrand.appName(localizer))
                    .scaledFont(size: 17, weight: .semibold).foregroundStyle(palette.ink).lineLimit(2).multilineTextAlignment(.center)
            }
            .buttonStyle(.plain).accessibilityIdentifier("bot.panel.name")
            Text(t("本機助理", "Local assistant")).scaledFont(size: 13).foregroundStyle(palette.secondaryInk)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Tabs

    private func tabTitle(_ tab: Tab) -> String {
        switch tab {
        case .details: t("詳細資料", "Details")
        case .library: t("資料庫", "Library")
        case .computer: t("電腦", "Computer")
        }
    }

    /// The site's pill: 26 high, 13-point text, a 5 % ink track and the chosen tab on 10 % ink.
    private var tabs: some View {
        HStack(spacing: 2) {
            ForEach(Tab.allCases, id: \.self) { item in
                Button { tab = item } label: {
                    Text(tabTitle(item)).scaledFont(size: 13, weight: tab == item ? .medium : .regular)
                        .foregroundStyle(tab == item ? palette.ink : palette.secondaryInk).lineLimit(1)
                        .padding(.horizontal, 12).frame(minHeight: 26)
                        .background(tab == item ? palette.ink.opacity(0.1) : .clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(tab == item ? [.isSelected] : [])
                .accessibilityIdentifier("bot.panel.tab.\(item.rawValue)")
            }
        }
        .padding(3).background(palette.ink.opacity(0.05), in: Capsule())
        .frame(maxWidth: .infinity)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    // MARK: Details

    private var modelName: String {
        guard chat.hasStoredKey, let saved = chat.savedSettings else { return t("未設定", "Not set") }
        return saved.model
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 0) {
            row(symbol: "sparkles", title: t("模型", "Model"), value: modelName, chevron: true, identifier: "bot.panel.model", action: openModel)
                .padding(.top, 8)
            conversations
            sectionLabel(t("試著問問", "Try asking"))
            VStack(spacing: 0) {
                ForEach(Array(examples.enumerated()), id: \.offset) { index, example in
                    if index > 0 { palette.hair.opacity(0.5).frame(height: 0.5).padding(.leading, 14) }
                    Button { ask(example) } label: {
                        Text(example).scaledFont(size: 14).foregroundStyle(palette.ink).lineLimit(1)
                            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading).padding(.horizontal, 14)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(!canAsk).opacity(canAsk ? 1 : 0.45)
                    .accessibilityIdentifier("bot.panel.ask.\(index)")
                }
            }
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            sectionLabel(t("這個對話", "This conversation"))
            row(symbol: "magnifyingglass", title: t("尋找", "Find"), identifier: "bot.panel.find") { openPage(.search) }
            row(symbol: "doc.text", title: t("檔案", "Files"), chevron: true, identifier: "bot.panel.files") { openPage(.files) }
        }
    }

    /// Android #22: not while a reply runs or attachments are being added, so a line is never sent into a running task.
    private var canAsk: Bool { !chat.isSubmitting && !chat.isAddingAttachments }

    /// The local assistant's own six examples (the chat's empty page has the same ones).
    private var examples: [String] {
        let texts: [AppText] = [.shellReplyExample, .shellNewsExample, .shellWebExample, .shellShoppingExample, .shellRememberExample,
                                .shellRecallExample]
        return texts.map { localizer.text($0) }
    }

    /// The inbox's own rows in its order (Android #15: the same list), filtered by the search.
    private var index: BotConversationIndex {
        BotConversationIndex(chat: chat, archive: archive, workspace: workspace,
                             query: query.trimmingCharacters(in: .whitespacesAndNewlines), english: english)
    }

    @ViewBuilder private var conversations: some View {
        HStack(spacing: 0) {
            Text(t("對話", "Conversations")).scaledFont(size: 13, weight: .medium).foregroundStyle(palette.secondaryInk)
            Spacer(minLength: 0)
            Button {
                searching.toggle()
                if searching { searchFocused = true } else { query = ""; searchFocused = false }
            } label: {
                Image(systemName: searching ? "xmark" : "magnifyingglass").font(.system(size: 14))
                    .foregroundStyle(palette.secondaryInk).frame(width: 32, height: 32).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(searching ? t("關閉搜尋", "Close search") : t("搜尋對話", "Search conversations"))
            .accessibilityIdentifier("bot.panel.search")
        }
        .padding(.top, 18).padding(.leading, 4)
        if searching {
            TextField(t("搜尋對話", "Search conversations"), text: $query)
                .scaledFont(size: 14).foregroundStyle(palette.ink).focused($searchFocused)
                .padding(.horizontal, 12).frame(minHeight: 36)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityIdentifier("bot.panel.searchField")
                .padding(.bottom, 4)
        }
        if query.isEmpty {
            row(symbol: "square.and.pencil", title: t("新對話", "New chat"), enabled: chat.canSwitchBotConversation,
                identifier: "bot.panel.new", action: newConversation)
        }
        // Android #22: not the open chat before its first save; 新對話 above already stands for it.
        let all = index.listed
        // The site: the first five, and the open one wherever it is.
        let shown = showsAll || !query.isEmpty ? all
            : all.enumerated().filter { $0.offset < Self.shownConversations || $0.element.id == chat.conversationID }.map(\.element)
        ForEach(shown) { item in conversationRow(item) }
        if all.isEmpty && !query.isEmpty {
            Text(t("沒有符合的對話", "No matching conversations")).scaledFont(size: 13).foregroundStyle(palette.hintInk)
                .padding(.horizontal, 12).padding(.vertical, 8)
        }
        if !showsAll && query.isEmpty && all.count > shown.count {
            Button { showsAll = true } label: {
                Text(t("更多（\(all.count - shown.count)）", "More (\(all.count - shown.count))"))
                    .scaledFont(size: 13, weight: .medium).foregroundStyle(palette.secondaryInk)
                    .padding(.horizontal, 12).frame(minHeight: 32, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityIdentifier("bot.panel.more")
        }
    }

    private func conversationRow(_ item: BotHistoryRow) -> some View {
        let current = item.id == chat.conversationID
        return Button { select(item.id) } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(item.title).scaledFont(size: 14, weight: .medium).foregroundStyle(palette.ink).lineLimit(1)
                    Spacer(minLength: 0)
                    // As in the inbox: the open chat before its first save has only its title.
                    if !item.isCurrentUnsaved {
                        Text(BotTime.conversation(item.date, english: english)).scaledFont(size: 12).monospacedDigit()
                            .foregroundStyle(palette.hintInk).lineLimit(1)
                    }
                }
                let preview = item.excerpt.trimmingCharacters(in: .whitespacesAndNewlines)
                if !preview.isEmpty {
                    Text(preview).scaledFont(size: 13).foregroundStyle(palette.secondaryInk).lineLimit(1)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
            .background(current ? palette.ink.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!current && !chat.canSwitchBotConversation)
        .accessibilityAddTraits(current ? [.isSelected] : [])
        .accessibilityIdentifier("bot.panel.conversation.\(item.id)")
    }

    // MARK: Library

    private var memoryValue: String {
        let count = learning.memory.memories.count
        return count == 0 ? t("還沒有", "Nothing yet") : t("\(count) 則", count == 1 ? "1 note" : "\(count) notes")
    }

    private var skillsValue: String {
        let count = learning.skills.installed.count
        return count == 0 ? t("還沒有", "None yet") : t("\(count) 個", count == 1 ? "1 skill" : "\(count) skills")
    }

    private var library: some View {
        VStack(alignment: .leading, spacing: 0) {
            row(symbol: "brain", title: t("記憶", "Memory"), value: memoryValue, chevron: true, identifier: "bot.panel.memory") { openSection(.memory) }
                .padding(.top, 8)
            row(symbol: "wand.and.stars", title: t("技能", "Skills"), value: skillsValue, chevron: true, identifier: "bot.panel.skills") { openSection(.memory) }
        }
    }

    // MARK: Computer

    private var computer: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The site's 16:10 screen card; the local assistant has no remote screen, so it says where it runs.
            VStack(spacing: 10) {
                BotAvatar(avatar: workspace.presentation(chat.conversationID).avatar).frame(width: 44, height: 44).opacity(0.6)
                Text(BotBrand.isTablet ? t("在這台裝置上執行", "Runs on this device") : t("在這支手機上執行", "Runs on this phone"))
                    .scaledFont(size: 13, weight: .medium).foregroundStyle(palette.ink)
                Text(t("你送出的內容由你設定的模型服務處理。", "What you send is processed by the model service you set up."))
                    .scaledFont(size: 12).foregroundStyle(palette.secondaryInk).multilineTextAlignment(.center).padding(.horizontal, 16)
            }
            .frame(maxWidth: .infinity).aspectRatio(16.0 / 10.0, contentMode: .fit)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(palette.ink.opacity(0.06)))
            .padding(.top, 10)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("bot.panel.device")
            row(symbol: "person.badge.key", title: t("網站登入", "Website sign-ins"), chevron: true, identifier: "bot.panel.signIns") { openSection(.memory) }
                .padding(.top, 10)
            row(symbol: "server.rack", title: t("MCP 伺服器", "MCP servers"), value: mcpServerCount == 0 ? t("沒有", "None") : "\(mcpServerCount)",
                chevron: true, identifier: "bot.panel.mcp") { openSection(.tools) }
        }
    }

    // MARK: Parts

    private func sectionLabel(_ text: String) -> some View {
        Text(text).scaledFont(size: 13, weight: .medium).foregroundStyle(palette.secondaryInk)
            .padding(.top, 18).padding(.bottom, 6).padding(.leading, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }

    /// The site's panel row: 40 high, a 16-point icon, the name in 14 medium, a value and a chevron at the end, 8-point corners.
    private func row(symbol: String, title: String, value: String? = nil, chevron: Bool = false, enabled: Bool = true,
                     identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 15)).foregroundStyle(palette.secondaryInk).frame(width: 18)
                Text(title).scaledFont(size: 14, weight: .medium).foregroundStyle(palette.ink).lineLimit(1)
                Spacer(minLength: 8)
                if let value {
                    Text(value).scaledFont(size: 13).foregroundStyle(palette.secondaryInk).lineLimit(1).truncationMode(.middle)
                }
                if chevron {
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.hintInk)
                }
            }
            .padding(.horizontal, 12).frame(minHeight: 40).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1 : 0.45)
        .accessibilityIdentifier(identifier)
    }
}
#endif

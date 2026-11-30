#if WOOWTECHBOT
import SwiftUI
import AssistantBrowser

/// 問這一頁's own marks (b6, Android BrowserPageAsk.kt).
enum BrowserPageAskStyle {
    /// The pale violet of 渥屋助理 working on a page, apart from the page's own colours (Android GlowColor).
    static let glow = Color(red: 123 / 255, green: 92 / 255, blue: 255 / 255)
    /// The panel's share of the page area; the page above it is the one the task works on (Android PANEL_SHARE).
    static let panelShare: CGFloat = 0.58
    /// The continued conversation's name in 接著「…」 (Android TITLE_MAX).
    static let titleLength = 16
}

/// Android PageAskOverlay: what lies over the page while asking on it. The
/// glowing edge while the task works; 你在操作，渥屋助理已暫停 · 繼續 at the top
/// once the person touches the page; the panel over the lower part, or the
/// small card when it is folded and the task is not over. The ask bar itself
/// is under the page (BrowserPageAskBar).
struct BrowserPageAskOverlay: View {
    @ObservedObject var ask: BrowserPageAskState
    @ObservedObject var chat: ChatSession
    let site: String
    let pageTitle: String
    let localizer: AppLocalizer
    let colors: ChatWebTaskColors
    let openChat: () -> Void
    let send: () -> Void

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if BrowserPageAskModel.glow(ask.taskState) { BrowserPageGlow() }
                VStack(spacing: 0) {
                    if BrowserPageAskModel.pausedForUser(ask.taskState) {
                        BrowserPagePausedBanner(localizer: localizer, resume: { ask.resume() }).padding(10)
                    }
                    Spacer(minLength: 0)
                    switch ask.mode {
                    case .panel:
                        BrowserPageAskPanel(ask: ask, chat: chat, site: site, pageTitle: pageTitle, localizer: localizer,
                                            colors: colors, openChat: openChat, send: send)
                            .frame(height: proxy.size.height * BrowserPageAskStyle.panelShare)
                    case .card:
                        if let task = ask.task {
                            BrowserPageAskCard(task: task, localizer: localizer, expand: { ask.open = true }, resume: { ask.resume() })
                                .padding(10)
                        }
                    case .bar: EmptyView()
                    }
                }
            }
        }
    }
}

/// Android PageGlow: four thin rounded lines round the page, fading inward, while the task works on it. No touches.
struct BrowserPageGlow: View {
    var body: some View {
        ZStack {
            ForEach(0..<4, id: \.self) { layer in
                RoundedRectangle(cornerRadius: 6).inset(by: 1 + CGFloat(layer) * 4)
                    .stroke(BrowserPageAskStyle.glow.opacity(0.7 / Double(layer + 1)), lineWidth: 2)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Android PausedBanner: 你在操作，渥屋助理已暫停 with 繼續, at the top of the page.
struct BrowserPagePausedBanner: View {
    let localizer: AppLocalizer
    let resume: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "hand.raised").font(.system(size: 15)).foregroundStyle(Color.white).accessibilityHidden(true)
            Text(localizer.text(.browserAskPaused)).scaledFont(size: 13).foregroundStyle(Color.white).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: resume) {
                Text(localizer.text(.browserAskContinue)).scaledFont(size: 14, weight: .semibold)
                    .foregroundStyle(Color(white: 17 / 255))
                    .padding(.horizontal, 12).padding(.vertical, 5)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("pageAsk.paused.resume")
        }
        .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 6)
        .background(Color(red: 29 / 255, green: 31 / 255, blue: 36 / 255), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pageAsk.paused")
    }
}

/// Android PageAskBar: under a page, 「✦ 問問渥屋助理…」; above it 接著「…」 · 新對話
/// when the page continues a conversation, and the selected text when 問渥屋助理
/// was picked on it.
struct BrowserPageAskBar: View {
    @ObservedObject var ask: BrowserPageAskState
    let localizer: AppLocalizer
    let send: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = MikaVisualPalette(scheme)
        VStack(spacing: 6) {
            if let picked = ask.picked, !ask.started {
                HStack(spacing: 0) {
                    Text(ask.fresh ? localizer.text(.shellNewConversation)
                         : localizer.text(.browserAskContinuing(title: String(picked.title.prefix(BrowserPageAskStyle.titleLength)))))
                        .scaledFont(size: 12).foregroundStyle(palette.hintInk).lineLimit(1)
                        .accessibilityIdentifier("pageAsk.continuing")
                    Text(verbatim: " · ").scaledFont(size: 12).foregroundStyle(palette.hintInk).accessibilityHidden(true)
                    Button { ask.fresh.toggle() } label: {
                        Text(localizer.text(ask.fresh ? .browserAskContinueLast : .shellNewConversation))
                            .scaledFont(size: 12).foregroundStyle(palette.accent)
                            .padding(.horizontal, 4).padding(.vertical, 2).contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("pageAsk.fresh")
                    Spacer(minLength: 0)
                }
            }
            if let selection = ask.selection {
                BrowserPageSelectionChip(text: selection, localizer: localizer) { ask.selection = nil }
            }
            BrowserPageAskField(text: $ask.draft, hint: localizer.text(.browserAskHint), canSend: ask.canSend,
                                focusRequests: ask.focusRequests, identifier: "pageAsk", localizer: localizer, send: send)
            if let refusal = ask.refusal { BrowserPageAskRefusalLine(refusal: refusal, localizer: localizer) }
        }
        .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 6)
        .background(palette.background)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pageAsk.bar")
    }
}

/// Android AskField: ✦, the words, and the send circle once there is something to send.
struct BrowserPageAskField: View {
    @Binding var text: String
    let hint: String
    let canSend: Bool
    let focusRequests: Int
    let identifier: String
    let localizer: AppLocalizer
    let send: () -> Void
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = MikaVisualPalette(scheme)
        HStack(spacing: 8) {
            Image(systemName: "sparkle").font(.system(size: 16)).foregroundStyle(BrowserPageAskStyle.glow).accessibilityHidden(true)
            TextField("", text: $text, prompt: Text(hint).foregroundStyle(palette.hintInk))
                .textFieldStyle(.plain)
                .scaledFont(size: 14.5).foregroundStyle(palette.ink).tint(palette.accent)
                .focused($focused).submitLabel(.send)
                .onSubmit { if canSend { focused = false; send() } }
                .padding(.vertical, 11)
                .accessibilityLabel(hint)
                .accessibilityIdentifier(identifier + ".field")
            Button { focused = false; send() } label: {
                Image(systemName: "arrow.up").font(.system(size: 15, weight: .semibold)).foregroundStyle(palette.background)
                    .frame(width: 32, height: 32)
                    .background(canSend ? palette.ink : palette.hintInk.opacity(0.3), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain).disabled(!canSend)
            .accessibilityLabel(localizer.text(.shellSend))
            .accessibilityIdentifier(identifier + ".send")
        }
        .padding(.leading, 12).padding(.trailing, 5)
        .frame(minHeight: 44)
        .background(palette.glass, in: RoundedRectangle(cornerRadius: 16))
        .onChange(of: focusRequests) { _, _ in focused = true }
    }
}

/// Android SelectionChip: the selected text over the field, × leaves it out.
struct BrowserPageSelectionChip: View {
    let text: String
    let localizer: AppLocalizer
    let remove: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = MikaVisualPalette(scheme)
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 1) {
                Text(localizer.text(.browserAskSelection)).scaledFont(size: 12).foregroundStyle(palette.hintInk)
                Text(verbatim: text).scaledFont(size: 13).foregroundStyle(palette.secondaryInk).lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("pageAsk.selection")
            Button(action: remove) {
                Image(systemName: "xmark").font(.system(size: 13)).foregroundStyle(palette.hintInk)
                    .frame(width: 28, height: 28).contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(localizer.text(.browserAskDropSelection))
            .accessibilityIdentifier("pageAsk.selection.remove")
        }
        .padding(.leading, 10).padding(.trailing, 4).padding(.vertical, 6)
        .background(palette.ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
    }
}

/// Why the question did not go out, with the chat's own words for it.
struct BrowserPageAskRefusalLine: View {
    let refusal: ChatSession.PageAskRefusal
    let localizer: AppLocalizer
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let detail = refusal == .noModel ? " " + localizer.text(.chatSendBlockedNoModel) : ""
        Text(verbatim: localizer.text(.chatSendBlockedTitle) + detail)
            .scaledFont(size: 12).foregroundStyle(MikaVisualPalette(scheme).destructive)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("pageAsk.refusal")
    }
}

/// Android PageCard: the folded panel while the task is not over. What it does
/// now, tap to open the panel; paused because the person touched the page,
/// 已暫停 with 繼續.
struct BrowserPageAskCard: View {
    @ObservedObject var task: ChatWebTaskSession
    let localizer: AppLocalizer
    let expand: () -> Void
    let resume: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = MikaVisualPalette(scheme)
        let paused = task.pageState == .pausedForUser
        let warn = paused || task.waitsForUser
        let line = paused ? localizer.text(.browserAskPausedCard)
            : ChatWebTaskText(localizer: localizer).activity(task.activity, phase: task.phase)
        HStack(spacing: 10) {
            Circle().fill(warn ? palette.warn : BrowserPageAskStyle.glow).frame(width: 8, height: 8).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: line).scaledFont(size: 14, weight: .medium).foregroundStyle(palette.ink).lineLimit(1)
                    .accessibilityIdentifier("pageAsk.card.line")
                if paused {
                    Text(localizer.text(.browserAskPausedHint)).scaledFont(size: 12).foregroundStyle(palette.hintInk).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if paused {
                Button(action: resume) {
                    Text(localizer.text(.browserAskContinue)).scaledFont(size: 13, weight: .medium).foregroundStyle(palette.background)
                        .padding(.horizontal, 12).frame(minHeight: 30).background(palette.ink, in: Capsule()).contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("pageAsk.card.resume")
            }
            Image(systemName: "chevron.up").font(.system(size: 15)).foregroundStyle(palette.hintInk).accessibilityHidden(true)
        }
        .padding(.leading, 12).padding(.trailing, 8).padding(.vertical, 10)
        .background(palette.background, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(palette.hair, lineWidth: 0.5))
        .shadow(color: .black.opacity(scheme == .dark ? 0.35 : 0.12), radius: 10, y: 3)
        .contentShape(RoundedRectangle(cornerRadius: 16))
        .onTapGesture(perform: expand)
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: Text(localizer.text(.browserAskExpand)), expand)
        .accessibilityIdentifier("pageAsk.card")
    }
}

/// Android PagePanel: the half page over the page's lower part, so the page
/// above it is the one the task works on. The site, 「從這一頁開始 · 頁名」,
/// 在聊天中打開 and 收起; the conversation's latest rounds and, while the task
/// runs, its card (steps, 允許這一次, 我來處理, 需要你回答, 停止); 處理好了 while
/// the page is the person's; once it is over, 接著說… asks again on this page.
struct BrowserPageAskPanel: View {
    @ObservedObject var ask: BrowserPageAskState
    @ObservedObject var chat: ChatSession
    let site: String
    let pageTitle: String
    let localizer: AppLocalizer
    let colors: ChatWebTaskColors
    let openChat: () -> Void
    let send: () -> Void
    @Environment(\.colorScheme) private var scheme
    /// Android shows a page of rounds and loads earlier ones on demand; the panel keeps the latest ones.
    private static let shownEntries = 6

    private var entries: [ChatEntry] {
        guard let id = ask.conversationID, chat.conversationID == id else { return [] }
        return Array(chat.entries.suffix(Self.shownEntries))
    }

    var body: some View {
        let palette = MikaVisualPalette(scheme)
        let shape = UnevenRoundedRectangle(topLeadingRadius: 22, bottomLeadingRadius: 0, bottomTrailingRadius: 0, topTrailingRadius: 22)
        let live = ask.taskState?.isActive == true
        VStack(spacing: 0) {
            Button { ask.open = false } label: {
                Capsule().fill(palette.hair).frame(width: 36, height: 4).frame(maxWidth: .infinity).padding(.vertical, 8)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(localizer.text(.browserAskCollapse))
            .accessibilityIdentifier("pageAsk.panel.grabber")
            header(palette)
            palette.hair.frame(height: 0.5)
            thread
            if let task = ask.task, live, task.isUserControlled, task.pendingHandover != nil {
                VStack(alignment: .leading, spacing: 8) {
                    Text(localizer.text(.browserAskHandling)).scaledFont(size: 13).foregroundStyle(palette.secondaryInk)
                    BotPillButton(title: localizer.text(.chatWebHandBack), primary: true, look: .app,
                                  identifier: "pageAsk.panel.handBack") { task.endHandover(.handedBack) }
                }
                .padding(.top, 8).padding(.bottom, 10)
            } else if !live {
                VStack(spacing: 6) {
                    if let selection = ask.selection {
                        BrowserPageSelectionChip(text: selection, localizer: localizer) { ask.selection = nil }
                    }
                    BrowserPageAskField(text: $ask.draft, hint: localizer.text(.browserAskHintContinue), canSend: ask.canSend,
                                        focusRequests: ask.focusRequests, identifier: "pageAsk.panel", localizer: localizer, send: send)
                    if let refusal = ask.refusal { BrowserPageAskRefusalLine(refusal: refusal, localizer: localizer) }
                }
                .padding(.top, 8).padding(.bottom, 10)
            } else {
                Color.clear.frame(height: 10)
            }
        }
        .padding(.horizontal, 14)
        .background(palette.background, in: shape)
        .overlay(shape.stroke(palette.hair, lineWidth: 0.5))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pageAsk.panel")
    }

    private func header(_ palette: MikaVisualPalette) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: site).scaledFont(size: 14, weight: .semibold).foregroundStyle(palette.ink).lineLimit(1)
                    .accessibilityIdentifier("pageAsk.panel.site")
                Text(verbatim: [localizer.text(.browserAskFromPage), pageTitle].filter { !$0.isEmpty }.joined(separator: " · "))
                    .scaledFont(size: 12).foregroundStyle(palette.hintInk).lineLimit(1)
                    .accessibilityIdentifier("pageAsk.panel.fromPage")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if ask.conversationID != nil {
                Button(action: openChat) {
                    HStack(spacing: 3) {
                        Text(localizer.text(.browserAskOpenChat)).scaledFont(size: 12.5)
                        Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(palette.accent).padding(.horizontal, 6).padding(.vertical, 6).contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("pageAsk.panel.openChat")
            }
            Button { ask.open = false } label: {
                Image(systemName: "xmark").font(.system(size: 15)).foregroundStyle(palette.hintInk)
                    .frame(width: 30, height: 30).contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(localizer.text(.browserAskCollapse))
            .accessibilityIdentifier("pageAsk.panel.collapse")
        }
        .padding(.bottom, 8)
    }

    private var thread: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(entries) { entry in
                        BrowserPageThreadRow(entry: entry, localizer: localizer, colors: colors)
                    }
                    if let task = ask.task, task.isRunning, !task.isUserControlled {
                        ChatWebTaskCard(task: task, localizer: localizer, colors: colors, onStop: { chat.cancel() }, onPage: true)
                    }
                    Color.clear.frame(height: 1).id("pageAsk.panel.end")
                }
                .padding(.vertical, 8)
            }
            .scrollIndicators(.hidden)
            .accessibilityIdentifier("pageAsk.panel.thread")
            .onChange(of: entries.count) { _, _ in reader.scrollTo("pageAsk.panel.end", anchor: .bottom) }
            .onChange(of: ask.task?.steps.count) { _, _ in reader.scrollTo("pageAsk.panel.end", anchor: .bottom) }
            .onAppear { reader.scrollTo("pageAsk.panel.end", anchor: .bottom) }
        }
        .frame(maxHeight: .infinity)
    }
}

/// One message in the panel: your question (its words, under 「網頁 · host」) or the answer.
private struct BrowserPageThreadRow: View {
    let entry: ChatEntry
    let localizer: AppLocalizer
    let colors: ChatWebTaskColors
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = MikaVisualPalette(scheme)
        if entry.role == "user" {
            let page = ChatWebPageAttachment.parse(entry.content).page
            let words = ChatWebPageAttachment.words(entry.content)
            VStack(alignment: .trailing, spacing: 4) {
                if let page { ChatSentPage(page: page, localizer: localizer) }
                if !words.isEmpty || page == nil {
                    Text(verbatim: ChatAttachmentLines.displayText(words, items: entry.attachments))
                        .scaledFont(size: 14.5).foregroundStyle(palette.onUserBubble)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(palette.userBubble, in: RoundedRectangle(cornerRadius: 18))
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        } else if let outcome = entry.outcome {
            // As the chat shows a turn without an answer: 沒有完成 and its reason, or 已停止。
            VStack(alignment: .leading, spacing: 4) {
                Text(localizer.text(outcome == .failed ? .chatTurnNotDone : .chatTurnStopped))
                    .scaledFont(size: 14.5, weight: outcome == .failed ? .semibold : .regular)
                    .foregroundStyle(outcome == .failed ? palette.ink : palette.secondaryInk)
                if outcome == .failed {
                    Text(verbatim: localizer.stored(entry.content)).scaledFont(size: 13).foregroundStyle(palette.secondaryInk)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        } else {
            Text(ChatReplyMarkdown.parse(entry.content).text)
                .scaledFont(size: 14.5).foregroundStyle(palette.ink).lineSpacing(3)
                .textSelection(.enabled)
                .padding(.horizontal, 12).padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(colors.fill, in: RoundedRectangle(cornerRadius: 16))
                .accessibilityIdentifier("pageAsk.panel.answer")
        }
    }
}

/// Android SentPage: above a question asked on a browser page, 「網頁 · 網站」
/// and the selected text it carried; the page's block is not shown (b6).
struct ChatSentPage: View {
    let page: ChatWebPageAttachment.Page
    let localizer: AppLocalizer
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = MikaVisualPalette(scheme)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Image(systemName: "globe").font(.system(size: 12)).foregroundStyle(palette.secondaryInk).accessibilityHidden(true)
                Text(verbatim: localizer.text(.browserAskWeb) + " · " + (page.host ?? page.url))
                    .scaledFont(size: 12).foregroundStyle(palette.secondaryInk).lineLimit(1)
            }
            if let selection = page.selection {
                Text(verbatim: selection).scaledFont(size: 13).foregroundStyle(palette.secondaryInk).lineLimit(3)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(palette.ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }
}
#endif

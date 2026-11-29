import AssistantBrowser
import Combine
import Foundation

/// What 問這一頁 needs from the rest of the app (b6); the root view supplies it.
struct BrowserPageAskHost {
    /// Opens conversation `id` in the chat (nil: a new one); false when the chat cannot switch now (it says why).
    let switchConversation: (_ id: String?) -> Bool
    /// The name a conversation goes by in the inbox.
    let title: (_ id: String) -> String?
    /// 在聊天中打開: the chat comes to the front, on the page's conversation.
    let openChat: () -> Void
}

/// Android PageChat: asking 渥屋助理 about the page in the browser (b6). Which
/// conversation the page continues (BrowserPageConversations, or 新對話 when
/// `fresh`), whether the panel is open, the words and the selected text in the
/// ask field, and the task of the page's conversation, whose changes open or
/// fold the panel (BrowserPageAskModel.follow). The first question goes out with
/// the page's block (ChatWebPageAttachment) and lends the page to its task
/// (BrowserPageLoans). Main actor only.
@MainActor final class BrowserPageAskState: ObservableObject {
    /// 問這一頁 in this edition: on in the Bot app, off in the App Store app until its privacy policy says so.
    static var isEnabled: Bool { true }

    struct Picked: Equatable {
        let id: String
        let title: String
    }

    @Published var draft = ""
    /// The selected text that goes with the next question (問渥屋助理 in the selection menu).
    @Published var selection: String?
    /// 新對話 rather than the conversation picked for this page.
    @Published var fresh = false
    @Published var open = false
    /// Asked on this page already: the page stays with that conversation and the 接著 · 新對話 line goes.
    @Published private(set) var started = false
    /// The conversation this page continues, before anything is asked on it.
    @Published private(set) var picked: Picked?
    /// The conversation asked in on this page.
    @Published private(set) var conversationID: String?
    /// Why the last question did not go out.
    @Published private(set) var refusal: ChatSession.PageAskRefusal?
    /// 問渥屋助理 in the selection menu: the field takes the focus (one more each time).
    @Published private(set) var focusRequests = 0
    /// The consent asked before the first question to a provider never agreed to (App Review 5.1.2(i)).
    @Published var consent: ModelConsentPrompt?
    /// The task of the page's conversation, while it runs and a moment after.
    @Published private(set) var task: ChatWebTaskSession?
    /// Where that task was when last seen; `.finished` once it ended.
    @Published private(set) var taskState: BrowserPageTaskState?
    private var pageKey: String?
    private var watching: AnyCancellable?

    /// The panel, the card or the bar (Android PageAskModel.mode).
    var mode: BrowserPageAskMode { BrowserPageAskModel.mode(taskState, open: open) }

    var canSend: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selection != nil }

    /// A page opened (or another one): before anything is asked on it, look for the conversation it continues.
    func onPage(_ url: URL?, chat: ChatSession, host: BrowserPageAskHost) {
        guard let url else { reset(); return }
        let key = BrowserPageConversations.pageKey(url.absoluteString)
        guard key != pageKey else { return }
        pageKey = key
        guard !started else { return }
        let candidates = (chat.archive?.conversations ?? []).map { record in
            BrowserPageConversations.Candidate(id: record.id.uuidString, updatedAt: record.updatedAt,
                                               pageURL: BrowserPageConversations.lastPage(record.turns.map(\.userText))?.url)
        }
        picked = BrowserPageConversations.pick(candidates, url: url.absoluteString, now: Date())
            .map { Picked(id: $0.id, title: host.title($0.id) ?? "") }
    }

    /// The page closed: back to nothing, the words typed kept.
    func reset() {
        started = false; fresh = false; open = false; selection = nil
        picked = nil; conversationID = nil; refusal = nil; pageKey = nil
        watching = nil; task = nil; taskState = nil
    }

    /// 問渥屋助理 on selected text: it goes with the next question and the field takes the focus.
    func askAbout(_ text: String?) {
        guard let clipped = ChatWebPageAttachment.clip(text) else { return }
        selection = clipped
        focusRequests += 1
    }

    /// The question on this page: in the page's conversation (the picked one or a new one the first time), as a web
    /// task on this page, which is offered to that conversation's task.
    func send(browser: BrowserSession, workspace: BrowserWorkspace, chat: ChatSession, host: BrowserPageAskHost) {
        guard canSend, let url = browser.lendablePage else { return }
        refusal = nil
        let target = started ? conversationID : (fresh ? nil : picked?.id)
        guard host.switchConversation(target) else { return }
        let title = browser.webView.title.flatMap { $0 == url.absoluteString ? nil : $0 } ?? ""
        let page = ChatWebPageAttachment.Page(url: url.absoluteString, title: title, selection: selection)
        workspace.pageLoans.offer(chat.conversationID)
        if let refused = chat.askFromPage(page, words: draft) {
            workspace.pageLoans.withdraw()
            if refused == .needsConsent, let provider = chat.savedSettings?.providerID {
                consent = chat.consentPrompt(forProvider: provider, purpose: .send)
            } else { refusal = refused }
            return
        }
        conversationID = chat.conversationID
        draft = ""; selection = nil; fresh = false; started = true; open = true
        watch(chat.webTask, chat: chat)
    }

    /// Agreeing records the consent for the main provider and asks again; declining keeps the words.
    func resolveConsent(agreed: Bool, browser: BrowserSession, workspace: BrowserWorkspace, chat: ChatSession,
                        host: BrowserPageAskHost) {
        consent = nil
        guard agreed else { return }
        chat.agreeToMainProvider()
        send(browser: browser, workspace: workspace, chat: chat, host: host)
    }

    /// Follows the chat's web task when it is the page conversation's (Android PageChat.watch).
    func watch(_ next: ChatWebTaskSession?, chat: ChatSession?) {
        let ours = next.flatMap { task in
            started && chat?.conversationID == conversationID ? task : nil
        }
        guard ours !== task else { return }
        watching = nil
        if let ours {
            task = ours
            changed(to: ours.pageState)
            // The panel and the card redraw with the task; objectWillChange comes before the change, so its state is
            // read once it is made.
            watching = ours.objectWillChange.sink { [weak self, weak ours] _ in
                self?.objectWillChange.send()
                DispatchQueue.main.async { if let self, let ours, self.task === ours { self.changed(to: ours.pageState) } }
            }
        } else {
            if task != nil { changed(to: .finished) }
            task = nil
        }
    }

    /// 繼續 on the banner or the card.
    func resume() { task?.resumeFromUser() }

    private func changed(to state: BrowserPageTaskState) {
        let before = taskState
        guard before != state else { return }
        taskState = state
        if let change = BrowserPageAskModel.follow(before, state) { open = change }
    }
}

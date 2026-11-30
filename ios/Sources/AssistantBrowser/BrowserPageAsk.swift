import Foundation

/// Android AttachedPage: how a message asked on a browser page is written. A
/// fixed English block names the page (the model reads it; the chat, the
/// inbox and the titles recognize it), then a blank line and the person's own
/// words as typed, for example
///
///     [Web page I'm viewing in the app's browser. It is attached to this task as your current web tab.]
///     Title: 降噪耳機 - 搜尋結果
///     URL: https://shop.example.com/s?k=降噪耳機
///     Selected text:
///     | 入耳式降噪耳機 B2 Pro
///     [End of page]
///
///     這頁裡 700 以內的挑一個
///
/// The message is stored and sent like this. Language checks, memory and titles
/// use only the words after the block (`words`). Selected lines start with "| ",
/// so they stay apart from the block's other lines; the title, the address and
/// the selection are shortened.
public enum ChatWebPageAttachment {
    public static let header = "[Web page I'm viewing in the app's browser. It is attached to this task as your current web tab.]"
    public static let end = "[End of page]"
    private static let titlePrefix = "Title: "
    private static let urlPrefix = "URL: "
    private static let selectedHeading = "Selected text:"
    private static let selectedLine = "| "
    public static let maximumTitle = 200
    /// The selected text the model gets; more is cut and ends with "…".
    public static let maximumSelection = 2000
    /// Very long tracking parameters are not all carried.
    public static let maximumURL = 1000

    /// The page being looked at; `selection` is the text the person selected on it.
    public struct Page: Equatable, Sendable {
        public let url: String
        public let title: String
        public let selection: String?
        public init(url: String, title: String, selection: String? = nil) {
            self.url = url; self.title = title; self.selection = selection
        }
        /// The site in 「網頁 · host」 and the inbox's site line (Android WebUrlPolicy.host).
        public var host: String? { URL(string: url).map(ChatWebTaskPolicy.site(of:)).flatMap { $0.isEmpty ? nil : $0 } }
    }

    /// A message taken apart: the page (nil when none is named) and the person's words (the whole text when none is named).
    public struct Parsed: Equatable, Sendable {
        public let page: Page?
        public let words: String
    }

    /// The block first, then the words; only the block when there are no words.
    public static func compose(_ page: Page, words: String) -> String {
        var lines = [header]
        let title = String(oneLine(page.title).prefix(maximumTitle))
        if !title.isEmpty { lines.append(titlePrefix + title) }
        lines.append(urlPrefix + String(oneLine(page.url).prefix(maximumURL)))
        if let selection = clip(page.selection) {
            lines.append(selectedHeading)
            lines += selection.components(separatedBy: "\n").map { selectedLine + $0 }
        }
        lines.append(end)
        let block = lines.joined(separator: "\n")
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty ? block : block + "\n\n" + words
    }

    public static func parse(_ text: String) -> Parsed {
        let lines = text.components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == header,
              let close = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == end }) else {
            return Parsed(page: nil, words: text)
        }
        var title = "", url = "", selected: [String] = [], inSelection = false
        for line in lines[1..<close] {
            let marker = selectedLine.trimmingCharacters(in: .whitespaces)
            if inSelection && line.hasPrefix(marker) {
                var rest = String(line.dropFirst(marker.count))
                if rest.hasPrefix(" ") { rest.removeFirst() }
                selected.append(rest)
            } else if line.hasPrefix(titlePrefix) {
                title = String(line.dropFirst(titlePrefix.count))
            } else if line.hasPrefix(urlPrefix) {
                url = String(line.dropFirst(urlPrefix.count))
            } else if line.trimmingCharacters(in: .whitespaces) == selectedHeading {
                inSelection = true
            }
        }
        let selection = selected.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let words = lines[(close + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return Parsed(page: Page(url: url.trimmingCharacters(in: .whitespaces), title: title.trimmingCharacters(in: .whitespaces),
                                 selection: selection.isEmpty ? nil : selection), words: words)
    }

    /// The words without the block; a message without one as it is.
    public static func words(_ text: String) -> String { parse(text).words }

    /// The message names a page.
    public static func has(_ text: String) -> Bool {
        text.components(separatedBy: "\n").first?.trimmingCharacters(in: .whitespaces) == header
    }

    /// What a bubble, a preview or a title shows (Android UserMessage): the words, or the selected text in quotes when
    /// only that was sent; a message without a block as it is.
    public static func shownWords(_ text: String) -> String {
        let parsed = parse(text)
        guard parsed.words.isEmpty, let selection = parsed.page?.selection else { return parsed.words }
        return "“" + selection + "”"
    }

    /// What a model names the conversation by (Android ConversationTitler): the words typed, or the selected text when
    /// nothing was typed; never the page's block. A message without a block as it is.
    public static func titleWords(_ text: String) -> String {
        let parsed = parse(text)
        guard let page = parsed.page else { return text }
        return parsed.words.isEmpty ? (page.selection ?? "") : parsed.words
    }

    /// The selected text: outer blank space and each line's trailing spaces removed, cut at `maximumSelection` with "…";
    /// nil when empty. The block's end line never appears inside it.
    public static func clip(_ selection: String?) -> String? {
        guard let selection else { return nil }
        let text = selection.components(separatedBy: .newlines)
            .map { line in String(line.reversed().drop(while: { $0 == " " || $0 == "\t" }).reversed()) }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let cut = text.count <= maximumSelection ? text
            : String(text.prefix(maximumSelection)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
        return cut.replacingOccurrences(of: end, with: "[End]")
    }

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}

/// Android PageConversations: which conversation a question asked on a page
/// continues.
/// 1. One asked on the same page (the address without "#…" and a trailing
///    slash), the latest, however long ago;
/// 2. otherwise one asked on the same site within `sameSiteSeconds`, the
///    latest: following links through one site (results, an item, the cart)
///    is still one errand;
/// 3. otherwise a new conversation. The person can always pick 新對話.
public enum BrowserPageConversations {
    public static let sameSiteSeconds: TimeInterval = 2 * 60 * 60

    /// A conversation with the page it was last asked about (nil when it never was) and its last change.
    public struct Candidate: Equatable, Sendable {
        public let id: String
        public let updatedAt: Date
        public let pageURL: String?
        public init(id: String, updatedAt: Date, pageURL: String?) {
            self.id = id; self.updatedAt = updatedAt; self.pageURL = pageURL
        }
    }

    public static func pick(_ all: [Candidate], url: String, now: Date) -> Candidate? {
        let page = pageKey(url)
        let host = URL(string: url).map(ChatWebTaskPolicy.site(of:))
        let asked = all.filter { $0.pageURL != nil }.sorted { $0.updatedAt > $1.updatedAt }
        if let same = asked.first(where: { pageKey($0.pageURL!) == page }) { return same }
        return asked.first { candidate in
            guard let host, !host.isEmpty, let shown = URL(string: candidate.pageURL!) else { return false }
            let age = now.timeIntervalSince(candidate.updatedAt)
            return ChatWebTaskPolicy.site(of: shown) == host && age >= 0 && age <= sameSiteSeconds
        }
    }

    /// The address that counts as "the same page": without "#…" and a trailing slash.
    public static func pageKey(_ url: String) -> String {
        var key = url.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? url
        while key.hasSuffix("/") { key.removeLast() }
        return key
    }

    /// The page a conversation was last asked about: its latest message asked on a page (Android stores it with every
    /// such question, ConversationStore.setPageOrigin).
    public static func lastPage(_ userTexts: [String]) -> ChatWebPageAttachment.Page? {
        userTexts.reversed().lazy.compactMap { ChatWebPageAttachment.has($0) ? ChatWebPageAttachment.parse($0).page : nil }
            .first { !$0.url.isEmpty }
    }
}

/// Android PageLoans: the page the person is looking at is lent to the task
/// their question on it starts. Asking `offer`s it to that conversation; the
/// conversation's task `claim`s it when it starts and `bind`s its side. One page
/// is lent at a time (only one is in sight). The browser keeps the page:
/// - the task ends (`end`): it comes back and stays in front of the person;
/// - the person closes the page or leaves the browser (`closing`): the task
///   keeps the page as its own tab and goes on, otherwise the browser closes it;
/// - the person touches the page (`touched`): the task is told and pauses.
/// `Tab` is the browser's page (a test passes its own). Main actor only.
@MainActor public final class BrowserPageLoans<Tab: AnyObject> {
    /// The task's side of a loan.
    public struct Borrower {
        /// Use the page as the task's own tab; false when it cannot.
        public var take: (Tab) -> Bool
        /// Stop using the page.
        public var giveBack: (Tab) -> Void
        /// The person closed the page: keep it as the task's own tab; false when it cannot.
        public var adopt: (Tab) -> Bool
        /// The person touched the page.
        public var touched: () -> Void
        public init(take: @escaping (Tab) -> Bool, giveBack: @escaping (Tab) -> Void,
                    adopt: @escaping (Tab) -> Bool, touched: @escaping () -> Void) {
            self.take = take; self.giveBack = giveBack; self.adopt = adopt; self.touched = touched
        }
    }

    /// The page lent to the task `runID` of conversation `conversationID`; `touches` counts the person's touches meanwhile.
    public final class Loan {
        public let conversationID: String
        public let runID: UUID
        public let tab: Tab
        public fileprivate(set) var touches = 0
        fileprivate var borrower: Borrower?
        fileprivate init(conversationID: String, runID: UUID, tab: Tab) {
            self.conversationID = conversationID; self.runID = runID; self.tab = tab
        }
    }

    /// The conversation offered the page and not yet claiming it.
    public private(set) var offeredTo: String?
    /// The page lent now; nil when none is.
    public private(set) var current: Loan?
    /// A loan started or ended (the browser redraws its page).
    public var onChange: (() -> Void)?

    public init() {}

    /// The conversation that has the page now.
    public var lentTo: String? { current?.conversationID }

    /// The person asked on the page: it goes to conversation `conversationID`'s next task (replacing an earlier offer).
    public func offer(_ conversationID: String) { offeredTo = conversationID }

    /// The page went away: the offer lapses.
    public func withdraw() { offeredTo = nil }

    /// The task `runID` of `conversationID` starts: it gets `tab` when the page was offered to that conversation, is still
    /// there and is not lent to another task; the offer is used up.
    public func claim(_ conversationID: String, runID: UUID, tab: Tab?) -> Loan? {
        guard offeredTo == conversationID, let tab, current == nil else { return nil }
        offeredTo = nil
        let loan = Loan(conversationID: conversationID, runID: runID, tab: tab)
        current = loan
        onChange?()
        return loan
    }

    /// The task's side is ready: it takes the page. False, and the loan is over, when the page came back before (it was
    /// closed) or the task could not take it.
    public func bind(_ loan: Loan, _ borrower: Borrower) -> Bool {
        guard current === loan else { return false }
        guard borrower.take(loan.tab) else { clear(); return false }
        loan.borrower = borrower
        return true
    }

    /// Task `runID` ended: the page comes back. Another task's loan stays.
    public func end(runID: UUID) {
        guard let loan = current, loan.runID == runID else { return }
        clear()
        loan.borrower?.giveBack(loan.tab)
    }

    /// The browser is about to close `tab`. True when the task kept it (the browser then leaves it alone), else false.
    /// Either way the loan ends, and an offer not yet claimed lapses.
    public func closing(_ tab: Tab) -> Bool {
        offeredTo = nil
        guard let loan = current, loan.tab === tab else { return false }
        clear()
        guard let borrower = loan.borrower else { return false }
        if borrower.adopt(tab) { return true }
        borrower.giveBack(tab)
        return false
    }

    /// The person touched `tab` themselves: the task that has it is told.
    public func touched(_ tab: Tab) {
        guard let loan = current, loan.tab === tab else { return }
        loan.touches += 1
        loan.borrower?.touched()
    }

    private func clear() {
        current = nil
        onChange?()
    }
}

/// What the bottom of the browser page is now: the ask bar, the half-page panel or the small card.
public enum BrowserPageAskMode: Equatable, Sendable { case bar, panel, card }

/// Where the task of the page's conversation is, for the panel and the page around it.
public enum BrowserPageTaskState: Equatable, Sendable {
    case running
    /// The person touched the page: the task waits for 繼續 (Android TaskGate.USER_ON_PAGE).
    case pausedForUser
    /// A question, a step that spends money or a hand-over waits for the person.
    case waitingForYou
    /// The app is in the background: the task waits until it is back.
    case held
    case finished

    public var isActive: Bool { self != .finished }
}

/// Android PageAskModel: how the ask area of a browser page shows. `state` is
/// the task of the page's conversation (nil when none), `open` whether the panel
/// is open (the person asked, opened the card, or the task needs them; closed
/// by the person, or when they touch the page).
/// - Open: the panel.
/// - Closed while the task is not over: the small card (what it does now); paused
///   because the person touched the page, the card says 已暫停 and the top of the
///   page 你在操作，渥屋助理已暫停 · 繼續.
/// - Otherwise (no task, or over and closed): the ask bar.
public enum BrowserPageAskModel {
    public static func mode(_ state: BrowserPageTaskState?, open: Bool) -> BrowserPageAskMode {
        if open { return .panel }
        if let state, state.isActive { return .card }
        return .bar
    }

    /// The person works on the page; the task waits for 繼續.
    public static func pausedForUser(_ state: BrowserPageTaskState?) -> Bool { state == .pausedForUser }

    /// A glowing edge round the page: the task is working (not waiting for the person, not paused).
    public static func glow(_ state: BrowserPageTaskState?) -> Bool { state == .running }

    /// The task needs the person (an answer, an OK, the page): the panel opens by itself when this starts.
    public static func needsYou(_ state: BrowserPageTaskState?) -> Bool { state == .waitingForYou }

    /// How the panel follows a change from `before` to `after`: true opens it, false closes it, nil leaves it. Touching
    /// the page folds it into the card (the page is the person's); the task newly needing the person opens it.
    public static func follow(_ before: BrowserPageTaskState?, _ after: BrowserPageTaskState?) -> Bool? {
        if pausedForUser(after) && !pausedForUser(before) { return false }
        if needsYou(after) && !needsYou(before) { return true }
        return nil
    }
}

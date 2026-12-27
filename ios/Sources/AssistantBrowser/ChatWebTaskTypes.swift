import AssistantModels
import Foundation

public enum ChatWebScrollDirection: String, Equatable, Sendable { case down, up }

public enum ChatWebWaitCondition: String, Equatable, Sendable {
    case textPresent = "text_present", textAbsent = "text_absent", urlContains = "url_contains"
}

public enum ChatWebCommandError: Error, Equatable, Sendable { case invalidCommand }

/// Play's RetryPolicy for a web task's model calls. A passing fault (rate limit
/// 429, a server error 5xx, a dropped, failed or timed-out connection) is sent
/// again up to three times, after waits of 1, 2 and 4 s (half fixed, half
/// random, at most 8 s), as long as the task's waits stay within five minutes.
/// Other errors (key, quota, model name, other 4xx) end the task at once.
public enum ChatWebModelRetry {
    public static let maximumRetries = 3
    public static let taskWaitBudget = 300.0

    /// Seconds to wait before sending the call again, or nil to give up.
    public static func delay(for error: Error, retriesSoFar: Int, waitedInTask: Double, jitter: Double) -> Double? {
        guard retriesSoFar < maximumRetries, transient(error) else { return nil }
        let ceiling = min(8.0, pow(2.0, Double(retriesSoFar)))
        let wait = ceiling / 2 + ceiling / 2 * min(max(jitter, 0), 1)
        return waitedInTask + wait <= taskWaitBudget ? wait : nil
    }

    public static func transient(_ error: Error) -> Bool {
        if let error = error as? HTTPChatModelError {
            switch error {
            case .httpStatus(let code): return code == 429 || (500...599).contains(code)
            case .timedOut, .transportFailure, .incompleteResponse: return true
            // Play: a proxy that is not up yet or just restarted may work a moment later; a refused password will not.
            case .proxy(let failure): return failure == .unreachable
            default: return false
            }
        }
        if let error = error as? URLError {
            let passing: [URLError.Code] = [.timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost,
                                            .cannotFindHost, .dnsLookupFailed, .resourceUnavailable, .badServerResponse]
            return passing.contains(error.code)
        }
        return false
    }
}

/// One step a model asks for in a web task started from chat. A structured
/// text protocol, one JSON object per reply; names follow the Play build's web
/// tools so prompts stay comparable. No scripts, downloads or uploads.
public enum ChatWebCommand: Equatable, Sendable {
    case navigate(url: String)
    case readPage(url: String?, offset: Int, maxChars: Int)
    case openLink(id: Int)
    case find(text: String)
    case scroll(ChatWebScrollDirection)
    case back
    case waitFor(ChatWebWaitCondition, value: String, seconds: Int)
    case endNotDone(reason: String)
    case finish(answer: String, sources: [Int])
    /// The page's controls with refs for web_tap, web_type_text and web_select.
    case observe
    case tap(ref: String, snapshot: String)
    case typeText(ref: String, snapshot: String, text: String, pressEnter: Bool)
    case select(ref: String, snapshot: String, option: String)
    /// Asks the user before a step that spends money (Android request_confirmation).
    case requestConfirmation(kind: ChatWebSpending.Action, target: String, content: String?, amount: String?)
    /// The user's hands are needed on this page (Android hand_to_user).
    case handToUser(ChatWebHandover)
    /// A question with 2–8 choices, or free text (Android ask_user).
    case askUser(prompt: String, options: [String])

    public static let defaultReadCharacters = 12_000
    public static let maximumReadCharacters = 30_000
    public static let maximumAnswerCharacters = 24_000
    public static let maximumWaitSeconds = 15
    /// The two commands that start a web task from an ordinary chat reply.
    public static let entryActions: Set<String> = ["web_navigate", "web_read_page"]
    /// Every command a web task offers, for skills that name the tools they use.
    public static let toolNames: Set<String> = ["web_navigate", "web_read_page", "web_open_link", "web_find", "web_scroll",
                                                "web_back", "web_wait_for", "end_not_done", "web_observe", "web_tap",
                                                "web_type_text", "web_select", "request_confirmation", "hand_to_user", "ask_user"]

    public var action: String {
        switch self {
        case .navigate: return "web_navigate"
        case .readPage: return "web_read_page"
        case .openLink: return "web_open_link"
        case .find: return "web_find"
        case .scroll: return "web_scroll"
        case .back: return "web_back"
        case .waitFor: return "web_wait_for"
        case .endNotDone: return "end_not_done"
        case .finish: return "finish"
        case .observe: return "web_observe"
        case .tap: return "web_tap"
        case .typeText: return "web_type_text"
        case .select: return "web_select"
        case .requestConfirmation: return "request_confirmation"
        case .handToUser: return "hand_to_user"
        case .askUser: return "ask_user"
        }
    }

    /// A reply that may start a web task: web_navigate, or web_read_page with a URL.
    public static func parseEntry(_ text: String) throws -> ChatWebCommand {
        let command = try parse(text)
        switch command {
        case .navigate: return command
        case .readPage(let url, _, _) where url != nil: return command
        default: throw ChatWebCommandError.invalidCommand
        }
    }

    /// Exactly one JSON object with exactly the keys of one command. Duplicate
    /// keys are refused. A single surrounding Markdown code fence is tolerated,
    /// and so is tool-call markup leaked around the object (see withoutCallTags).
    public static func parse(_ reply: String) throws -> ChatWebCommand {
        let body = withoutCallTags(unfenced(reply))
        guard body.utf8.count <= 64 * 1024, let fields = try? RawCommandEnvelope.fields(in: body),
              let envelope = try? JSONDecoder().decode(Envelope.self, from: Data(body.utf8)) else {
            throw ChatWebCommandError.invalidCommand
        }
        let keys = Set(fields.keys)
        func only(_ allowed: Set<String>, requiring required: Set<String> = []) throws {
            guard keys.isSubset(of: allowed.union(["action"])), required.isSubset(of: keys) else {
                throw ChatWebCommandError.invalidCommand
            }
        }
        func checked(_ value: String?, max: Int) throws -> String {
            guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  value.utf16.count <= max else { throw ChatWebCommandError.invalidCommand }
            return value
        }
        switch envelope.action {
        case "web_navigate":
            try only(["url"], requiring: ["url"])
            return .navigate(url: try checked(envelope.url, max: ChatWebTaskPolicy.maximumURLBytes))
        case "web_read_page":
            try only(["url", "offset", "maxChars"])
            let url = try envelope.url.map { try checked($0, max: ChatWebTaskPolicy.maximumURLBytes) }
            let offset = envelope.offset ?? 0
            let maxChars = envelope.maxChars ?? defaultReadCharacters
            guard (0...10_000_000).contains(offset), (1_000...maximumReadCharacters).contains(maxChars) else {
                throw ChatWebCommandError.invalidCommand
            }
            return .readPage(url: url, offset: offset, maxChars: maxChars)
        case "web_open_link":
            try only(["linkID"], requiring: ["linkID"])
            guard let id = envelope.linkID, (1...ChatWebPageReading.maximumLinks).contains(id) else {
                throw ChatWebCommandError.invalidCommand
            }
            return .openLink(id: id)
        case "web_find":
            try only(["text"], requiring: ["text"])
            return .find(text: try checked(envelope.text, max: 120))
        case "web_scroll":
            try only(["direction"])
            guard let direction = ChatWebScrollDirection(rawValue: envelope.direction ?? "down") else {
                throw ChatWebCommandError.invalidCommand
            }
            return .scroll(direction)
        case "web_back":
            try only([])
            return .back
        case "web_wait_for":
            try only(["condition", "value", "seconds"], requiring: ["condition", "value"])
            guard let condition = ChatWebWaitCondition(rawValue: envelope.condition ?? ""),
                  (1...maximumWaitSeconds).contains(envelope.seconds ?? 10) else { throw ChatWebCommandError.invalidCommand }
            return .waitFor(condition, value: try checked(envelope.value, max: 200), seconds: envelope.seconds ?? 10)
        case "end_not_done":
            try only(["reason"], requiring: ["reason"])
            return .endNotDone(reason: try checked(envelope.reason, max: 2_000))
        case "finish":
            try only(["answer", "sources"], requiring: ["answer"])
            let sources = envelope.sources ?? []
            guard sources.count <= 20, sources.allSatisfy({ $0 > 0 }) else { throw ChatWebCommandError.invalidCommand }
            return .finish(answer: try checked(envelope.answer, max: maximumAnswerCharacters), sources: sources)
        case "web_observe":
            try only([])
            return .observe
        case "web_tap":
            try only(["ref", "snapshotId"], requiring: ["ref", "snapshotId"])
            return .tap(ref: try checked(envelope.ref, max: 20), snapshot: try checked(envelope.snapshotId, max: 40))
        case "web_type_text":
            try only(["ref", "snapshotId", "text", "pressEnter"], requiring: ["ref", "snapshotId", "text"])
            guard let text = envelope.text, !text.isEmpty, text.utf16.count <= 4_096,
                  !text.unicodeScalars.contains(where: { $0.value < 32 && $0 != "\n" && $0 != "\t" }) else {
                throw ChatWebCommandError.invalidCommand
            }
            return .typeText(ref: try checked(envelope.ref, max: 20), snapshot: try checked(envelope.snapshotId, max: 40),
                             text: text, pressEnter: envelope.pressEnter ?? false)
        case "web_select":
            try only(["ref", "snapshotId", "option"], requiring: ["ref", "snapshotId", "option"])
            return .select(ref: try checked(envelope.ref, max: 20), snapshot: try checked(envelope.snapshotId, max: 40),
                           option: try checked(envelope.option, max: 200))
        case "request_confirmation":
            try only(["kind", "target", "content", "amount"], requiring: ["kind", "target"])
            guard let kind = ChatWebSpending.Action(rawValue: envelope.kind ?? "") else { throw ChatWebCommandError.invalidCommand }
            return .requestConfirmation(kind: kind, target: try checked(envelope.target, max: 200),
                                        content: try envelope.content.map { try checked($0, max: 2_000) },
                                        amount: try envelope.amount.map { try checked($0, max: 60) })
        case "hand_to_user":
            try only(["reason", "message", "item", "amount", "address"], requiring: ["reason", "message"])
            guard let reason = ChatWebHandover.Reason(rawValue: envelope.reason ?? "") else { throw ChatWebCommandError.invalidCommand }
            return .handToUser(ChatWebHandover(reason: reason, message: try checked(envelope.message, max: 500),
                                               item: try envelope.item.map { try checked($0, max: 200) },
                                               amount: try envelope.amount.map { try checked($0, max: 60) },
                                               address: try envelope.address.map { try checked($0, max: 300) }))
        case "ask_user":
            try only(["prompt", "options"], requiring: ["prompt"])
            let options = try (envelope.options ?? []).map { try checked($0, max: 120) }
            guard options.isEmpty || (2...8).contains(options.count), Set(options).count == options.count else {
                throw ChatWebCommandError.invalidCommand
            }
            return .askUser(prompt: try checked(envelope.prompt, max: 500), options: options)
        default:
            throw ChatWebCommandError.invalidCommand
        }
    }

    /// The JSON object alone when the only other text around it is tool-call
    /// markup a model leaked from its own format (<invoke>, </invoke>,
    /// <function_calls> and the like: the review model wrote them in half of
    /// the replies on 2026-11-24); any other text around it keeps the reply as it is.
    public static func withoutCallTags(_ text: String) -> String {
        guard let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}"), open < close else { return text }
        let outside = String(text[..<open]) + "\n" + String(text[text.index(after: close)...])
        let range = NSRange(outside.startIndex..., in: outside)
        guard callTags.firstMatch(in: outside, range: range) != nil,
              callTags.stringByReplacingMatches(in: outside, range: range, withTemplate: "")
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return text }
        return String(text[open...close])
    }

    /// A reply that is plain text instead of a command (no JSON command and no
    /// call markup), trimmed, when it is long enough to be an answer.
    public static func plainAnswer(_ reply: String) -> String? {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 80, text.utf16.count <= maximumAnswerCharacters, !text.contains("\"action\""),
              callTags.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) == nil else { return nil }
        return text
    }

    // A constant pattern; a typo shows on the first check run.
    private static let callTags = try! NSRegularExpression(
        pattern: "</?(?:invoke|function_calls|tool_calls?|tool_use)\\b[^<>]*>", options: [.caseInsensitive])

    /// Removes one surrounding ``` or ```json fence and outer whitespace.
    public static func unfenced(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("```"), trimmed.hasSuffix("```"), trimmed.count >= 6 else { return trimmed }
        var inner = trimmed.dropFirst(3).dropLast(3)
        if let newline = inner.firstIndex(of: "\n") {
            let label = inner[..<newline].trimmingCharacters(in: .whitespaces)
            if label.isEmpty || label.lowercased() == "json" { inner = inner[inner.index(after: newline)...] }
        }
        return inner.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private struct Envelope: Decodable {
        let action: String
        let url: String?
        let offset: Int?
        let maxChars: Int?
        let linkID: Int?
        let text: String?
        let direction: String?
        let condition: String?
        let value: String?
        let seconds: Int?
        let reason: String?
        let answer: String?
        let sources: [Int]?
        let ref: String?
        let snapshotId: String?
        let pressEnter: Bool?
        let option: String?
        let kind: String?
        let target: String?
        let content: String?
        let amount: String?
        let message: String?
        let item: String?
        let address: String?
        let prompt: String?
        let options: [String]?
    }
}

/// What the user is asked to do on the task's page (Android hand_to_user).
public struct ChatWebHandover: Equatable, Sendable {
    /// download: the page started a download, which a task never does; the host hands it over itself.
    public enum Reason: String, Equatable, Sendable { case login, captcha, accessBlocked = "access_blocked", payment, download, decision, other }
    public enum Outcome: String, Equatable, Sendable {
        /// 處理好了: the task goes on and checks the page first.
        case handedBack = "handed_back"
        /// 我自己做完了: the task only reads the result.
        case finishedByUser = "user_finished"
        /// 跳過
        case skipped
        /// Nobody answered in 15 minutes.
        case noAnswer = "no_answer"
    }
    public let reason: Reason
    public let message: String
    public let item: String?
    public let amount: String?
    public let address: String?
    public init(reason: Reason, message: String, item: String? = nil, amount: String? = nil, address: String? = nil) {
        self.reason = reason; self.message = message; self.item = item; self.amount = amount; self.address = address
    }
}

/// What the task tab reports after a page has loaded.
public struct ChatWebLoad: Equatable, Sendable {
    public let url: URL
    public let title: String
    public let httpStatus: Int?
    /// False when the page was still loading when the wait ran out.
    public let settled: Bool
    public init(url: URL, title: String, httpStatus: Int?, settled: Bool) {
        self.url = url; self.title = String(title.prefix(200)); self.httpStatus = httpStatus; self.settled = settled
    }
}

public struct ChatWebCapturedLink: Equatable, Sendable {
    public let title: String
    public let url: URL
    public init(title: String, url: URL) { self.title = title; self.url = url }
}

/// The rendered text of the whole page (not only what is on screen), its
/// links, and signs of a sign-in or a CAPTCHA. Field values are never read.
public struct ChatWebPageCapture: Equatable, Sendable {
    public static let maximumCharacters = 300_000
    public let url: URL
    public let title: String
    public let text: String
    public let truncated: Bool
    public let links: [ChatWebCapturedLink]
    public let hasPasswordField: Bool
    public let hasCaptcha: Bool
    public let omittedRegions: Int
    public init(url: URL, title: String, text: String, truncated: Bool = false, links: [ChatWebCapturedLink],
                hasPasswordField: Bool = false, hasCaptcha: Bool = false, omittedRegions: Int = 0) {
        self.url = url; self.title = String(title.prefix(200))
        let bounded = text.count > Self.maximumCharacters
        self.text = bounded ? String(text.prefix(Self.maximumCharacters)) : text
        self.truncated = truncated || bounded
        self.links = links; self.hasPasswordField = hasPasswordField; self.hasCaptcha = hasCaptcha
        self.omittedRegions = omittedRegions
    }
}

/// A step the task tab could not complete. These go back to the model as a
/// result, like a failed tool call on Android; only cancellation ends a task.
public enum ChatWebExecutionError: Error, Equatable, Sendable {
    case blocked(ChatWebTaskPolicy.Reason)
    case signInRequired
    case navigationFailed(String)
    case navigationTimedOut
    case pageUnavailable
    case readTimedOut
    /// The web content process ended or the app left the foreground; the
    /// read-only step can be done again.
    case interrupted
    /// The page refused a tap, typing or a choice (stale snapshot, covered
    /// control, unknown option); nothing was done.
    case actionRefused(String)
    /// The page started a download. A task never downloads: the runner hands
    /// the page to the person, who can download it there.
    case downloadNeedsUser

    public var code: String {
        switch self {
        case .blocked(let reason): return "blocked_url:" + reason.rawValue
        case .signInRequired: return "needs_sign_in"
        case .navigationFailed(let detail): return "navigation_failed:" + detail
        case .navigationTimedOut: return "navigation_timeout"
        case .pageUnavailable: return "page_unavailable"
        case .readTimedOut: return "read_timeout"
        case .interrupted: return "interrupted"
        case .actionRefused(let reason): return reason
        case .downloadNeedsUser: return "download_needs_user"
        }
    }
}

/// The task tab. It applies ChatWebTaskPolicy again to every main-frame
/// navigation, including redirects, so a model URL cannot bypass it.
@MainActor public protocol ChatWebTaskExecuting: AnyObject {
    var currentURL: URL? { get }
    func load(_ url: URL) async throws -> ChatWebLoad
    func capture() async throws -> ChatWebPageCapture
    /// True when the page moved.
    func scroll(_ direction: ChatWebScrollDirection) async throws -> Bool
    /// Nil when there is no earlier page.
    func goBack() async throws -> ChatWebLoad?
    /// True when the condition was met within the time.
    func waitFor(_ condition: ChatWebWaitCondition, value: String, seconds: Int) async throws -> Bool
    /// Visible controls a task may use; never passwords, codes, card numbers
    /// or sign-in names, and never field values.
    func observe() async throws -> ChatWebControls
    /// Does one action on a control from `snapshot` (one action per snapshot).
    /// `allowsSubmission` lets the page send a form (POST) right after it.
    /// An action is never done again after a failure: it may have reached the site.
    func act(_ action: ChatWebControlAction, snapshot: String, allowsSubmission: Bool) async throws -> ChatWebActResult
}

public struct ChatWebControl: Equatable, Sendable {
    public let ref: String
    /// link, button, toggle, text or select.
    public let kind: String
    public let label: String
    public let enabled: Bool
    public let checked: Bool?
    public let options: [String]
    public init(ref: String, kind: String, label: String, enabled: Bool = true, checked: Bool? = nil, options: [String] = []) {
        self.ref = ref; self.kind = kind; self.label = String(label.prefix(160)); self.enabled = enabled
        self.checked = checked; self.options = Array(options.prefix(100))
    }
}

public struct ChatWebControls: Equatable, Sendable {
    public let snapshotID: String
    public let url: URL
    public let controls: [ChatWebControl]
    public let truncated: Bool
    public init(snapshotID: String, url: URL, controls: [ChatWebControl], truncated: Bool = false) {
        self.snapshotID = snapshotID; self.url = url; self.controls = Array(controls.prefix(200)); self.truncated = truncated
    }
}

public enum ChatWebControlAction: Equatable, Sendable {
    case tap(ref: String)
    case type(ref: String, text: String, pressEnter: Bool)
    case select(ref: String, option: String)
}

public struct ChatWebActResult: Equatable, Sendable {
    /// The page moved to another document.
    public let navigated: Bool
    public let load: ChatWebLoad?
    public init(navigated: Bool, load: ChatWebLoad?) { self.navigated = navigated; self.load = load }
}

/// One line in the task card and in 「檢視過程」. No page text is kept.
public struct ChatWebStep: Identifiable, Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable { case open, read, find, scroll, back, wait, observe, tap, type, select, confirm, handover, ask }
    public let id: Int
    public let kind: Kind
    public let site: String
    public let title: String
    public let url: URL?
    public let succeeded: Bool
    /// Sending, submitting, applying or deleting: done without asking, like
    /// Android, and marked so the user can see it in 檢視過程.
    public let outward: Bool
    /// What the step took, for 執行過程 (Play's StepTiming): the model reply that asked for it, retry waits included
    /// and also given in `retryMilliseconds`, and carrying it out. Nil when not measured: the chat reply that started
    /// the task, and a step that waits for the user (Play's note: not the time spent waiting for you).
    public var modelMilliseconds: Int?
    public var toolMilliseconds: Int?
    public var retryMilliseconds: Int
    public init(id: Int, kind: Kind, site: String, title: String, url: URL?, succeeded: Bool, outward: Bool = false,
                modelMilliseconds: Int? = nil, toolMilliseconds: Int? = nil, retryMilliseconds: Int = 0) {
        self.id = id; self.kind = kind; self.site = site; self.title = String(title.prefix(120))
        self.url = url; self.succeeded = succeeded; self.outward = outward
        self.modelMilliseconds = modelMilliseconds; self.toolMilliseconds = toolMilliseconds
        self.retryMilliseconds = retryMilliseconds
    }
}

/// A page the task actually read; `id` is the n of "page-n" given to the model.
public struct ChatWebSource: Identifiable, Equatable, Sendable {
    public let id: Int
    public let title: String
    /// ChatWebTaskPolicy.displayURL of the page.
    public let url: URL
    public let site: String
    public init(id: Int, title: String, url: URL, site: String) {
        self.id = id; self.title = String(title.prefix(120)); self.url = url; self.site = site
    }
}

/// What the task is doing now, for the card's one-line status.
public enum ChatWebActivity: Equatable, Sendable {
    case thinking
    case opening(site: String)
    case reading(site: String)
    case finding(site: String)
    case scrolling(site: String)
    case goingBack
    case waiting(site: String)
    /// Like a person who finishes a page before turning it (Android PagePacing).
    case pacing(site: String)
    case acting(site: String)
    /// A step that spends money, a hand-over or a question waits for the user.
    case waitingForYou
    /// After 停止: the model writes what was done (Android StopSummary).
    case summarizing
}

/// Used on the main actor; `error` is the immutable model error of a failed task.
public struct ChatWebTaskResult: @unchecked Sendable {
    public enum Status: String, Equatable, Sendable { case succeeded, notDone, stopped, failed }
    /// Why the host ended a task the model did not finish.
    public enum Stop: String, Equatable, Sendable {
        case repeating, tooManyFailures, invalidCommands, modelFailed
        /// The user's 每個任務的步數上限 ran out (Play StopRules.stepLimit); the limit is `stepLimit`.
        case stepLimit
    }
    public let status: Status
    public let answer: String?
    /// The model's own end_not_done reason.
    public let reason: String?
    public let stop: Stop?
    /// The model error behind a failed task, for its fixed explanation.
    public let error: Error?
    /// Up to six pages the answer used, chosen from pages actually read.
    public let sources: [ChatWebSource]
    public let pagesRead: [ChatWebSource]
    public let steps: [ChatWebStep]
    public let modelCalls: Int
    /// After 停止, the model's short account of what was done, if it came in time.
    public var stopSummary: String?
    /// What each read or find step returned (step id → at most 2,000 characters),
    /// for the outcome judgment after the answer (Play's RunLearning). Kept in
    /// memory for this result only: never saved, archived or shown.
    public let evidence: [Int: String]
    /// Part of the work was not the task's own: the user finished or skipped a
    /// handed-over step, or refused a confirmation (Play's Eligibility.interrupted).
    public let userInterrupted: Bool
    /// The step limit that ended the task, with stop == .stepLimit.
    public var stepLimit: Int?

    public init(status: Status, answer: String?, reason: String?, stop: Stop?, error: Error?, sources: [ChatWebSource],
                pagesRead: [ChatWebSource], steps: [ChatWebStep], modelCalls: Int, stopSummary: String? = nil,
                evidence: [Int: String] = [:], userInterrupted: Bool = false) {
        self.status = status; self.answer = answer; self.reason = reason; self.stop = stop; self.error = error
        self.sources = sources; self.pagesRead = pagesRead; self.steps = steps; self.modelCalls = modelCalls
        self.stopSummary = stopSummary
        self.evidence = evidence.mapValues { String($0.prefix(Self.maximumEvidenceCharacters)) }
        self.userInterrupted = userInterrupted
    }

    public static let maximumEvidenceCharacters = 2_000
}

/// Pages the model can read in one go and the links it can open by number.
public enum ChatWebPageReading {
    public static let maximumLinks = 50
}

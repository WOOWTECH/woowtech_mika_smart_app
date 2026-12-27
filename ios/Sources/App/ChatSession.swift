import AssistantBrowser
import AssistantDomain
import AssistantModels
import AssistantMCP
import AssistantMemory
import AssistantPersistence
import AssistantSkills
import Combine
import Foundation
#if canImport(UIKit)
import UIKit
#endif

struct ModelAccess {
    let client: any ChatModelClient
    let configuration: ModelConfiguration
    let key: String
    /// Provider, model and Keychain item. Running work compares this, never
    /// the key, to notice that the settings changed under it.
    let identity: ModelAccessIdentity
}

/// What the AI-sharing consent (App Review 5.1.2(i)) names: the service and
/// the host that would receive the user's content, and what asks for it.
struct ModelConsentPrompt: Identifiable, Equatable {
    enum Purpose: Equatable {
        /// Saving the provider that becomes the first main model.
        case save
        /// Making another provider's model the main model.
        case switchMain
        /// The first send to a main model set up before the consent existed.
        case send
        /// Choosing a vision or light model of a provider not agreed to yet.
        case role
        /// Choosing a provider's model for 語音轉文字 (b12): it receives only
        /// the recordings (ModelSpeechConsentItem), none of ModelSharedContent.
        case speech
    }
    let id = UUID()
    let providerName: String
    /// The host, with its port when it is not 443.
    let host: String
    let purpose: Purpose

    init(name: String, baseURL: URL, purpose: Purpose) {
        providerName = name
        let parts = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        host = (parts?.host ?? baseURL.absoluteString) + (parts?.port.flatMap { $0 == 443 ? nil : ":\($0)" } ?? "")
        self.purpose = purpose
    }

    init(provider: ModelProvider, purpose: Purpose) {
        self.init(name: provider.name, baseURL: provider.baseURL, purpose: purpose)
    }

    /// The opening line: a speech model turns what it receives into text.
    var lead: AppText {
        purpose == .speech ? .voiceConsentLead(provider: providerName, host: host)
            : .consentLead(provider: providerName, host: host)
    }

    /// What the consent lists: everything below for the chat's models; a
    /// speech model receives only the recordings, its own item.
    var sharedContent: [ModelSharedContent] { purpose == .speech ? [] : ModelSharedContent.allCases }
}

/// Everything the App can send to the main model's provider, in the order the
/// AI-sharing consent lists it. This is the one list: the privacy policy uses
/// the same items and words (AppText consent.item.*).
enum ModelSharedContent: String, CaseIterable {
    case chat, attachments, images, profile, memory, skills, memoryOrganizing, web, researchJudgment, mcp

    var text: AppText {
        switch self {
        case .chat: return .consentItemChat
        case .attachments: return .consentItemAttachments
        case .images: return .consentItemImages
        case .profile: return .consentItemProfile
        case .memory: return .consentItemMemory
        case .skills: return .consentItemSkills
        case .memoryOrganizing: return .consentItemMemoryOrganizing
        case .web: return .consentItemWeb
        case .researchJudgment: return .consentItemResearchJudgment
        case .mcp: return .consentItemMCP
        }
    }
}

struct ChatEntry: Identifiable {
    let id: UUID
    let role: String
    /// What the model saw in later turns, including one "附件:" line per attachment.
    let content: String
    let pdf: ArchivedPDFAnswer?
    let attachments: [ChatAttachmentItem]
    /// A reply that did not come: 沒有完成 with its reason, or 已停止。 Like the
    /// Play build these stay in the conversation; nil is an answer.
    let outcome: ArchivedConversationTurn.Outcome?
    /// An ended turn's elapsed time and tokens, on its assistant entry (the line above the answer).
    let metrics: ArchivedTurnMetrics?
    init(id: UUID = UUID(), role: String, content: String, pdf: ArchivedPDFAnswer? = nil,
         attachments: [ChatAttachmentItem] = [], outcome: ArchivedConversationTurn.Outcome? = nil,
         metrics: ArchivedTurnMetrics? = nil) {
        self.id = id; self.role = role; self.content = content
        self.pdf = pdf
        self.attachments = attachments
        self.outcome = outcome
        self.metrics = metrics
    }

    func with(metrics: ArchivedTurnMetrics?) -> ChatEntry {
        ChatEntry(id: id, role: role, content: content, pdf: pdf, attachments: attachments, outcome: outcome, metrics: metrics)
    }
}

/// Display-only text of the reply still arriving. It never becomes a
/// ChatEntry, archive turn, learning utterance or notification completion;
/// a stop or a failure replaces it with the turn's 已停止。 or 沒有完成.
struct ChatReplyPreview: Identifiable, Equatable {
    enum Phase { case receiving }
    static let maximumUTF8Bytes = 4 * 1024 * 1024
    let id: UUID
    let text: String
    var phase: Phase
}

/// Why a typed message cannot start yet. Mirrors the Android store build's
/// chat card (還不能開始任務 / chat.sendBlocked.noModel 「還缺：還沒有能用的模型」) so a tap on
/// send is never silent.
enum ChatSendBlocker: Equatable {
    case noModel
}

/// Which messages the long-press menu can quote, branch from or ask again
/// from right now (Android MessageMenu shows those entries only when they
/// work). Built once per transcript render; copy and select text need none.
struct ChatMessageActionTargets: Equatable {
    static let none = ChatMessageActionTargets(saved: [], replies: [], questions: [])
    /// Saved messages of the conversation on screen; quoting works on these.
    let saved: Set<UUID>
    /// Finished, saved replies to branch from (從這裡分支).
    let replies: Set<UUID>
    /// Your saved messages to ask again from (從這裡重新問).
    let questions: Set<UUID>
}

/// A plain chat request's model failure, worded like the Android store
/// build's ModelErrorCopy.failure (呼叫模型失敗：…). Provider error bodies are
/// never shown, so the reason comes from the HTTP status alone; failures it
/// cannot name keep the generic message.
enum ChatModelFailure: Equatable {
    case auth, quota, rateLimited, notFound, network, streamCut, truncated, unreadable
    case server(Int), status(Int), chatGPTUnsupported
    /// An account sign-in (ChatGPT, xAI) failed for its own reason; the
    /// associated value is the account's brand name.
    case signedOut(String), chatGPTLimit, chatGPTNotEligible, planNotAllowed(String), refused, context
    /// The network proxy failed on the way: Play says only the proxy's sentence (ModelErrorCopy.failure).
    case proxy(ProxyFailure)

    init?(_ error: Error) {
        if error is ChatGPTUnsupportedResponse { self = .chatGPTUnsupported; return }
        if let account = error as? ModelAccountError {
            switch account {
            case .signInExpired(let kind), .unauthorized(let kind): self = .signedOut(kind.accountName)
            case .planLimitReached: self = .chatGPTLimit
            case .planNotEligible: self = .chatGPTNotEligible
            case .planNotAllowed(let kind): self = .planNotAllowed(kind.accountName)
            case .contentRefused: self = .refused
            case .contextTooLong: self = .context
            }
            return
        }
        guard let error = error as? HTTPChatModelError else { return nil }
        switch error {
        case .httpStatus(401), .httpStatus(403): self = .auth
        case .httpStatus(402): self = .quota
        case .httpStatus(404): self = .notFound
        case .httpStatus(429): self = .rateLimited
        case .httpStatus(let status) where (500...599).contains(status): self = .server(status)
        case .httpStatus(let status) where (400...499).contains(status): self = .status(status)
        case .transportFailure: self = .network
        case .proxy(let failure): self = .proxy(failure)
        case .incompleteResponse: self = .streamCut
        case .truncatedResponse: self = .truncated
        case .invalidResponse: self = .unreadable
        default: return nil
        }
    }

    var text: AppText {
        switch self {
        case .auth: return .chatModelFailedAuth
        case .quota: return .chatModelFailedQuota
        case .rateLimited: return .chatModelFailedRateLimited
        case .notFound: return .chatModelFailedNotFound
        case .network: return .chatModelFailedNetwork
        case .streamCut: return .chatModelFailedStreamCut
        case .truncated: return .chatModelFailedTruncated
        case .unreadable: return .chatModelFailedUnreadable
        case .chatGPTUnsupported: return .chatModelFailedChatGPTUnsupported
        case .server(let status): return .chatModelFailedServer(status: status)
        case .status(let status): return .chatModelFailedStatus(status: status)
        case .signedOut(let account): return .chatModelFailedSignedOut(account: account)
        case .chatGPTLimit: return .chatModelFailedChatGPTLimit
        case .chatGPTNotEligible: return .chatModelFailedChatGPTNotEligible
        case .planNotAllowed(let account): return .chatModelFailedPlan(account: account)
        case .refused: return .chatModelFailedRefused
        case .context: return .chatModelFailedContext
        case .proxy(.unreachable): return .netProxyUnreachable
        case .proxy(.authFailed): return .netProxyAuthFailed
        }
    }
}

/// What 從這裡分支 or 從這裡重新問 did; the chat view says it in a toast
/// like the Android store build.
enum ChatBranchOutcome: Equatable {
    /// A new branch conversation is open (已建立分支).
    case created
    /// As created, but the message's attachments stay behind (附件需要重新加入).
    case needsReattach
    /// The first message asked again: a new conversation with its words back.
    case startedOver
    /// Busy, changed or unsaved conversation, or a failed save (沒能建立分支).
    case failed
}

/// An ordinary chat reply, or the command that starts a web task or the MCP step.
enum ChatPathReply {
    case answer(String)
    /// `exchange` is what an MCP step before it did (MCPConversationHandoffRequest).
    case web(ChatWebCommand, raw: String, exchange: [ModelMessage] = [])
    /// A first MCP command, and the memory search a memory chat made before it.
    case mcp(MCPConversationEntry, memory: MemoryToolRun?)

    /// A plain reply is a web entry only when it is exactly that command.
    static func plain(_ text: String, allowsWeb: Bool) -> ChatPathReply {
        if allowsWeb, let command = try? ChatWebCommand.parseEntry(text) {
            return .web(command, raw: ChatWebCommand.unfenced(text))
        }
        return .answer(text)
    }
}

/// Draft edits should update the composer without invalidating the transcript.
@MainActor
final class ChatDraft: ObservableObject {
    @Published var text = ""
}

@MainActor
final class ChatSession: ObservableObject {
    /// MCP runs keep a host deadline; ordinary chat has none, like the Play build.
    /// Just past the MCP runner's own 30-minute limit, so the runner's stop comes first.
    static let mcpRequestDeadlineSeconds: UInt64 = 1830
    /// The archived marker of a stopped turn, shown as 已停止。 (Play's CANCELLED_OUTCOME).
    nonisolated static let stoppedMarker = "已取消"
    let learning: LearningStore
    let archive: ConversationArchiveStore?
    @Published private(set) var conversationID = UUID().uuidString
    /// The question on its way: already in the transcript, saved with its outcome.
    private struct PendingTurn {
        let requestID: UUID
        let user: ChatEntry
        let archiveID: UUID
        let destination: ConversationDestination?
        var prior: ArchivedConversation?
    }
    private var pendingTurn: PendingTurn?
    /// The request whose turn was already saved as unfinished when the app left the screen.
    private var checkpointedRequestID: UUID?
    /// When the request on its way started; the working row shows the time since.
    @Published private(set) var requestStartedAt: Date?
    /// What the request's validated model replies reported, side calls included (owner 11/29); sealed when its turn ends.
    private var requestTally: ModelUsageTally?
    @Published private(set) var archiveNotice: String?
    private var pendingArchiveSave: (record: ArchivedConversation, expected: ArchivedConversation?, replacingLastTurn: Bool)?
    var canRetryArchiveSave: Bool { pendingArchiveSave != nil && !isSubmitting }
    let draftModel = ChatDraft()
    var draft: String {
        get { draftModel.text }
        set { draftModel.text = newValue }
    }
    @Published private(set) var pendingQuote: ConversationQuote.Quote?
    private var quoteSource: ArchivedConversation?
    #if WOOWTECHBOT
    private struct BotParkedComposer {
        let attachments: [ChatAttachmentItem]
        let quote: ConversationQuote.Quote?
        let source: ArchivedConversation?
    }
    private var botComposers: [String: BotParkedComposer] = [:]
    /// Conversations left with attachments or a quote waiting (Android `botUiPendingDraftIds`): the history lists them.
    var parkedBotConversationIDs: Set<String> {
        Set(botComposers.filter { !$0.value.attachments.isEmpty || $0.value.quote != nil }.keys)
    }
    /// Android `canSwitch`: no reply running or arriving, no attachment being added, no reply left unsaved.
    var canSwitchBotConversation: Bool {
        !isSubmitting && !isSendingFollowUps && !isAddingAttachments && replyPreview == nil && pendingArchiveSave == nil
            && archiveNotice == nil
    }
    /// The open conversation's name before it is saved (Android `ChatCopy.title`): its first message without the quote
    /// and attachment lines, the first line of it; only attachments, their label; empty for an empty conversation.
    var botFirstMessageTitle: String {
        guard let first = entries.first(where: { $0.role == "user" }) else { return "" }
        return Self.botPlainTitle(first.content, attachments: first.attachments, localizer: AppLocalizer(language: interfaceLanguage()))
    }
    /// The name a chat goes by (the chat's top bar, its name and icon page, its history row): the name given to it, else
    /// its first message as a title (at most 60 characters); nil when neither exists (the caller falls back to the app's
    /// name or 新對話, as Android).
    func botDisplayTitle(_ id: String, workspace: BotWorkspaceStore) -> String? {
        let record = archive?.conversations.first { $0.id.uuidString == id }
        if let custom = record?.customTitle { return custom }
        if let title = workspace.presentation(id).title { return title }
        let localizer = AppLocalizer(language: interfaceLanguage())
        let title: String
        if let first = record?.turns.first {
            title = Self.botPlainTitle(first.userText, attachments: first.attachments.map(ChatAttachmentItem.init(archived:)), localizer: localizer)
        } else if id == conversationID {
            title = botFirstMessageTitle
        } else { return nil }
        return title.isEmpty ? nil : String(title.prefix(60))
    }
    /// Android `ChatCopy.plainTitle`: a message as a title.
    static func botPlainTitle(_ text: String, attachments: [ChatAttachmentItem], localizer: AppLocalizer) -> String {
        // A question asked on a browser page goes by its words, not the page's block (b6).
        let words = ConversationQuote.parse(ChatAttachmentLines.displayText(ChatWebPageAttachment.shownWords(text), items: attachments)).words
        let line = words.components(separatedBy: .newlines).lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        return line.isEmpty && !attachments.isEmpty ? ChatAttachmentLines.label(for: attachments, localizer: localizer) : line
    }

    /// A switch parks waiting attachments without deleting their files. Active
    /// requests and unsaved replies still have to finish before switching.
    @discardableResult func switchBotConversation(to id: UUID?, workspace: BotWorkspaceStore) -> Bool {
        if id?.uuidString == conversationID { return true }
        guard canSwitchBotConversation else { workspace.notice = .busy; return false }
        let record = id.flatMap { id in archive?.conversations.first { $0.id == id } }
        if let id, record == nil, workspace.state.chats[id.uuidString] == nil { return false }
        if let record, !canOpenConversation(record) { return false }
        do { try workspace.saveDraft(conversationID, text: draft) }
        catch { workspace.notice = .draftUnsaved; return false }
        let previous = conversationID
        // Only something to come back to is parked: an empty composer leaves no draft behind (Android lists only chats with
        // attachments or a quote waiting).
        if pendingAttachments.isEmpty && pendingQuote == nil { botComposers[previous] = nil }
        else { botComposers[previous] = .init(attachments: pendingAttachments, quote: pendingQuote, source: quoteSource) }
        // newConversation's cleanup sees an empty tray; ownership stays parked.
        pendingAttachments = []
        if let record {
            guard openConversation(id: record.id) else {
                let parked = botComposers.removeValue(forKey: previous)
                pendingAttachments = parked?.attachments ?? []; return false
            }
        } else {
            newConversation()
            if let id { conversationID = id.uuidString }
        }
        let parked = botComposers.removeValue(forKey: conversationID)
        pendingAttachments = parked?.attachments ?? []
        pendingQuote = parked?.quote; quoteSource = parked?.source
        draft = workspace.presentation(conversationID).draft
        do { try workspace.saveDraft(conversationID, text: draft) }
        catch { workspace.notice = .draftUnsaved }
        // Android shows no line about it: opening a chat from the history or starting a new one is quiet.
        chatNotice = nil
        return true
    }

    /// Android: any chat can be deleted while a task runs; deleting the running one stops its task first (a web task
    /// stops at its next step, so this waits for it, up to 5 s).
    @discardableResult func deleteBotConversation(_ id: UUID, workspace: BotWorkspaceStore) async -> Bool {
        let current = conversationID == id.uuidString
        if current, isSubmitting || isAddingAttachments {
            cancel()
            for _ in 0..<50 where isSubmitting || isAddingAttachments { try? await Task.sleep(for: .milliseconds(100)) }
            guard !isSubmitting, !isAddingAttachments else { workspace.notice = .busy; return false }
        }
        if archive?.conversations.contains(where: { $0.id == id }) == true {
            guard deleteConversation(id: id) else { return false }
            do { try workspace.forgetChat(id.uuidString) }
            catch { workspace.notice = .deletedMetadataUnsaved }
        } else {
            do { try workspace.forgetChat(id.uuidString) }
            catch { workspace.notice = .changesUnsaved; return false }
            if current { newConversation() }
        }
        if let parked = botComposers.removeValue(forKey: id.uuidString) { attachmentStore.discard(parked.attachments) }
        if current { draft = ""; chatNotice = nil }
        return true
    }
    #endif
    @Published var baseURLDraft = ""
    @Published var modelDraft = ""
    @Published var keyDraft = ""
    private var contentRevision = ChatTranscriptRevision()
    /// Changes only when transcript data changes, never on a layout pass.
    var transcriptContentRevision: UInt64 { contentRevision.value }
    @Published private(set) var entries: [ChatEntry] = [] {
        didSet { contentRevision.entriesChanged() }
    }
    @Published private(set) var replyPreview: ChatReplyPreview? {
        didSet {
            if replyPreview != oldValue { contentRevision.replyPreviewChanged() }
        }
    }
    /// Photos and files waiting for the next prompt, in the order picked (Android's tray).
    @Published private(set) var pendingAttachments: [ChatAttachmentItem] = []
    /// While picked files are copied, "+" and send wait, as on Android.
    @Published private(set) var isAddingAttachments = false
    @Published var attachmentNotice: ChatAttachmentNotice?
    let attachmentStore: ChatAttachmentStore
    private var attachmentImport: Task<Void, Never>?
    /// The App's file_create, set by the root view; without it chat offers no files.
    var fileTool: ChatFileTool?
    /// Settings › 任務執行 › 允許渥屋助理改自己的設定 and the settings it covers,
    /// set by the root view. While its switch is on the chat offers Play's
    /// settings_list and settings_set (ChatSelfConfigurationTools).
    weak var selfConfiguration: SelfConfigurationStore?
    /// 設定 › 任務執行 › 每個任務的步數上限 as it was when the request started
    /// (Play TaskRun reads taskStepLimit once per task); nil is 不限制.
    private var requestStepLimit: Int?
    /// 設定 › 任務執行 › 自主模式 as it was when the request started (Play
    /// ApprovalControl.start reads it once per task); web tasks get it with
    /// the store build's rule that paying always asks first (ChatWebApproval).
    private var requestAutonomous = false
    /// Files the assistant made, as cards under the reply that made them. A card is new
    /// transcript content when it comes and when it changes (ChatTranscriptRevision).
    @Published private(set) var createdFiles: [UUID: [ChatCreatedFile]] = [:] {
        didSet { contentRevision.createdFilesChanged() }
    }
    /// A file is being made for the request on its way (the working row says so).
    @Published private(set) var creatingFile = false
    /// Files made in the request on its way; its reply gets their cards.
    private var requestCreatedFiles: [ChatCreatedFile] = []
    let createdFileStore: ChatCreatedFileStore
    /// Play's run records (RunStore): one an ended turn, under its assistant entry, on this device only.
    let runTimelineStore: RunTimelineStore
    /// The turns that have a record: 查看執行過程 and the 來源 chip under them.
    @Published private(set) var runTimelineIndex: [UUID: RunTimelineSummary] = [:]
    /// The record of the turn on its way: 查看執行過程 opens it while the turn runs (Play opens the run as it goes).
    @Published private(set) var runDraft: RunTimelineDraft?
    /// The answer each ended turn's record went under, by the record's id while it ran: a 執行過程 page opened while the
    /// turn ran goes on with the saved record.
    private(set) var endedRunAnswers: [UUID: UUID] = [:]
    @Published private(set) var savedSettings: SavedModelSettings?
    @Published private(set) var hasStoredKey = false
    @Published private(set) var isSubmitting = false
    @Published private(set) var chatError: String? {
        didSet { chatErrorText = nil }
    }
    /// chatError in the interface language, when it is a named model failure.
    @Published private(set) var chatErrorText: AppText?
    @Published private(set) var chatNotice: String?
    /// Shown after a send attempt that lacks a prerequisite; closed content only.
    @Published private(set) var shownSendBlocker: ChatSendBlocker?
    @Published private(set) var settingsError: String?
    @Published private(set) var settingsNotice: String?
    /// The provider list, roles and consent behind Settings › 模型; empty
    /// before the first provider.
    @Published private(set) var providerDocument = ModelProvidersDocument()
    /// Providers whose key item exists; nil when the Keychain could not list them.
    @Published private(set) var keyedProviders: Set<UUID>?
    /// What the last change in Settings › 模型 did, in the interface language.
    @Published private(set) var providerNotice: AppText?
    /// The consent asked before a send to a provider never agreed to.
    @Published private(set) var pendingSendConsent: ModelConsentPrompt?
    /// Android pickToProbe: the provider just saved without a test while no
    /// main model is chosen; Settings › 模型 offers 選主模型 for it.
    @Published private(set) var pickMainProvider: UUID?
    private var consentMCP: MCPServers?
    @Published private(set) var mcpActivity: String?
    /// The vision model is looking at this turn's pictures for the main model (ChatVisionHandoff).
    @Published private(set) var visionLooking = false
    @Published private(set) var mcpSteps: [MCPConversationStep] = []
    /// Which server and tool each step used, for the results list.
    @Published private(set) var mcpStepOwners: [UUID: MCPStepOwner] = [:]
    /// Enabled servers the last request could not reach (the user's names, ""
    /// for an unnamed one); the request went on with the others.
    @Published private(set) var mcpUnavailableServers: [String] = []
    /// Tools and resources the last request left out to stay within the limits.
    @Published private(set) var mcpOmitted = 0
    /// The skill tool running in this request (Play's chat step labels).
    @Published private(set) var skillStep: ChatSkillStep?
    /// The skills a skill step read, for learning after the reply (ChatLearning.swift).
    var pendingSkillLearning: ChatSkillLearningInput?
    @Published private(set) var mcpDiagnostics: String?
    @Published private(set) var profileReceipt: UserProfileToolReceipt?
    private var profileReceiptRequestID: UUID?
    @Published private(set) var memoryReceipt: MemoryToolReceipt?
    /// The web task this request started, while it runs and three seconds after.
    @Published private(set) var webTask: ChatWebTaskSession?
    /// The browser's website data and search engine; set by the root view.
    /// Without it (MCP conversations, hosted tests) chat offers no web tasks.
    var webTaskEnvironment: (@MainActor () -> ChatWebTaskEnvironment?)?
    /// The interface language for text a web task writes into the conversation.
    var interfaceLanguage: @MainActor () -> AppDisplayLanguage = { .traditionalChinese }
    private var memoryReceiptRequestID: UUID?
    /// The request whose own memory tool forgot an entry; its words are not
    /// organized again afterwards (see LearningStore.rememberAfterReply).
    private var memoryForgotRequestID: UUID?
    /// A successful skill save already handled this request's procedure.
    private var skillSavedRequestID: UUID?
    private var mcpPhase = "idle"
    private var mcpModelCalls = 0
    private var mcpFormatCorrections = 0
    /// The MCP step of this request is running: leaving the app or changing a
    /// server stops it (cancelMCP), as iOS stops MCP work in the background.
    private var isMCPRun = false
    /// This request reached its MCP step; its failures read as MCP failures.
    private var mcpReached = false
    /// The servers this request connected, while it runs.
    private var mcpRequestCatalog: MCPChatCatalog?
    private var mcpSentCount = 0
    /// b10: the last compression of this conversation's history (Android
    /// ContextCompressor's view); the next requests append to it.
    private var contextCompaction: (conversationID: String, value: ChatContextCompaction)?

    #if DEBUG
    #endif
    let isUITestMode: Bool
    private let repository: ModelSettingsRepository
    /// Shares the exact repository used by this session, including UI-test
    /// isolation. The provider choice remains unavailable in the public UI.
    var voiceModelRepository: ModelSettingsRepository { repository }
    private let client: any ChatModelClient
    /// The Token usage ledger: every metered model request of this app (Settings › 模型 › Token 用量).
    let usageLedger: ModelUsageLedger
    private let assistantQuoteText: @MainActor (String) -> String
    private var request: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var requestID: UUID?
    /// The request that was still arriving when the app left the screen (keptReply).
    private var requestLeftScreen: UUID?
    /// The request whose memory or profile command the host refused: organizing
    /// its words into memory afterwards would save what was just turned down.
    private var localCommandRefusedRequestID: UUID?
    /// Read-only completion handle for joining an already captured task after cancellation.
    var capturedArchiveRequest: Task<Void, Never>? { request }

    init() {
        assistantQuoteText = Self.plainAssistantQuote
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        let streamFixture: UITestChatStreamingConfiguration?
        do {
            streamFixture = try UITestChatStreamingConfiguration.resolve(arguments: arguments)
        }
        catch { preconditionFailure("Chat UI fixture requires one isolated UI test mode and UUID namespace; no Live mode") }
        #endif
        learning = LearningStore()
        archive = ConversationArchiveStore()
        attachmentStore = ChatAttachmentStore.live()
        createdFileStore = ChatCreatedFileStore.live()
        runTimelineStore = RunTimelineStore.live()
        usageLedger = Self.liveUsageLedger()
        var bootstrapFailure: String?
        #if DEBUG
        precondition(!(arguments.contains("-UITestMode") && arguments.contains("-LiveModelUITest")), "Choose one UI test mode")
        if arguments.contains("-LiveModelUITest") {
            repository = LiveModelUITestSupport.repository(arguments: arguments)
            client = Self.providerClient(repository, usage: usageLedger)
            isUITestMode = false
            do {
                if arguments.contains("-LiveModelUITestCleanup") {
                    try repository.remove()
                } else {
                    try LiveModelUITestSupport.bootstrap(repository, environment: ProcessInfo.processInfo.environment)
                }
            }
            catch { bootstrapFailure = Self.settingsMessage(error) }
        } else if arguments.contains("-UITestMode") {
            repository = UITestModelFixture.repository(arguments: arguments)
            if let streamFixture { client = UITestStreamingChatModelClient(configuration: streamFixture) }
            else { client = UITestChatModelClient() }
            isUITestMode = true
        } else {
            repository = Self.liveRepository()
            client = Self.providerClient(repository, usage: usageLedger)
            isUITestMode = false
        }
        #else
        repository = Self.liveRepository()
        client = Self.providerClient(repository, usage: usageLedger)
        isUITestMode = false
        #endif
        loadSettings()
        createdFiles = createdFileStore.load()
        runTimelineIndex = runTimelineStore.index()
        if let bootstrapFailure { settingsError = "Live UI 測試設定未完成。\(bootstrapFailure)" }
        #if DEBUG
        if arguments.contains(UITestModelFixture.usageFlag) { UITestModelFixture.seedUsage(usageLedger, repository: repository) }
        #endif
    }

    /// Dependency boundary for exercising actual App transactions and request
    /// lifecycles with isolated storage; production uses the initializer above.
    init(learning: LearningStore, repository: ModelSettingsRepository, client: any ChatModelClient,
         archive: ConversationArchiveStore? = nil, attachmentStore: ChatAttachmentStore? = nil,
         createdFileStore: ChatCreatedFileStore? = nil, runTimelineStore: RunTimelineStore? = nil,
         assistantQuoteText: @escaping @MainActor (String) -> String = ChatSession.plainAssistantQuote) {
        self.learning = learning
        self.archive = archive
        // Hosted tests get a throwaway folder, never the user's attachments.
        self.attachmentStore = attachmentStore ?? ChatAttachmentStore(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("ChatAttachments-" + UUID().uuidString, isDirectory: true))
        self.createdFileStore = createdFileStore ?? ChatCreatedFileStore(folder: PendingFileFolder(root: FileManager.default
            .temporaryDirectory.appendingPathComponent("CreatedFiles-" + UUID().uuidString, isDirectory: true)))
        self.runTimelineStore = runTimelineStore ?? RunTimelineStore(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("RunTimelines-" + UUID().uuidString, isDirectory: true))
        usageLedger = ModelUsageLedger(fileURL: nil)
        self.repository = repository
        self.client = client
        self.assistantQuoteText = assistantQuoteText
        isUITestMode = false
        namesNewConversations = false
        loadSettings()
        runTimelineIndex = self.runTimelineStore.index()
    }

    static func plainAssistantQuote(_ text: String) -> String {
        #if os(iOS)
        return ChatReplyMarkdown.parse(text).visibleText
        #else
        // Hosted tests inject the platform renderer; SwiftUI is unavailable in CLT.
        return text
        #endif
    }

    private func loadSettings() {
        do {
            savedSettings = try repository.load()
            if let savedSettings {
                baseURLDraft = savedSettings.baseURL.absoluteString
                modelDraft = savedSettings.model
                _ = try repository.key(for: savedSettings)
                hasStoredKey = true
            }
        } catch {
            settingsError = Self.settingsMessage(error)
        }
        // Keys no provider uses: an interrupted save, or the v1 setting that
        // could not be read. A locked Keychain waits for the next launch.
        _ = try? repository.sweepOrphanedCredentials()
        reloadProviders()
    }

    /// Reads the provider list for Settings › 模型 again, and which providers
    /// still have their key (a restored device has the list but no keys).
    func reloadProviders() {
        let document = (try? repository.document()) ?? nil
        providerDocument = document ?? ModelProvidersDocument()
        keyedProviders = document.flatMap { repository.providersWithKeys(in: $0) }
    }

    /// The main model's provider was never agreed to (App Review 5.1.2(i)):
    /// a setting from before the consent existed. Nothing is sent to it until
    /// the user agrees.
    var mainNeedsConsent: Bool { savedSettings?.providerID != nil && providerDocument.mainNeedsConsent }

    /// What the consent screen names for the main model's provider.
    func consentPrompt(forProvider id: UUID, purpose: ModelConsentPrompt.Purpose) -> ModelConsentPrompt? {
        providerDocument.provider(id: id).map { ModelConsentPrompt(provider: $0, purpose: purpose) }
    }

    var canSend: Bool {
        savedSettings != nil && hasStoredKey && !isSubmitting && !isAddingAttachments
            && quoteSourceIsCurrent
            && hasSomethingToSend
    }

    /// Words, attachments, or both: on Android a photo alone can start a task.
    private var hasSomethingToSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pendingAttachments.isEmpty
    }

    /// Whether the send key accepts a tap. Like the Android store build, a
    /// non-empty draft or any attachment is enough; `attemptSend` explains
    /// whatever is still missing. Picked files still being copied make it wait.
    var canAttemptSend: Bool {
        !isWorking && !isAddingAttachments && hasSomethingToSend
    }

    /// Send when every guard passes; otherwise say why and keep the draft.
    /// A main model whose provider was never agreed to asks first.
    /// Every chat may use the enabled MCP servers in `mcp`; nothing is switched on per chat.
    func attemptSend(mcp: MCPServers? = nil) {
        guard canAttemptSend else { return }
        guard savedSettings != nil, hasStoredKey else { shownSendBlocker = .noModel; return }
        shownSendBlocker = nil
        if mainNeedsConsent, let provider = savedSettings?.providerID {
            consentMCP = mcp
            pendingSendConsent = consentPrompt(forProvider: provider, purpose: .send)
            if pendingSendConsent != nil { return }
        }
        send(mcp: mcp)
    }

    /// The answer to the consent asked before a send. Declining sends
    /// nothing and keeps the draft; agreeing records it and sends.
    func resolveSendConsent(agreed: Bool) {
        guard let prompt = pendingSendConsent else { return }
        let mcp = consentMCP
        pendingSendConsent = nil; consentMCP = nil
        guard agreed else {
            let text = AppText.chatConsentDeclined(provider: prompt.providerName)
            chatError = String(format: text.traditionalFallback, arguments: text.arguments)
            chatErrorText = text
            return
        }
        do { try repository.recordConsentForMain() }
        catch { chatError = Self.settingsMessage(error); return }
        reloadProviders()
        attemptSend(mcp: mcp)
    }

    func dismissSendBlocker() { shownSendBlocker = nil }

    // MARK: Words sent while a reply runs (b1, owner 11/29)

    /// What was sent while a reply ran, waiting under it (ChatFollowUpQueue). The bubbles are
    /// transcript content too.
    @Published private(set) var followUps = ChatFollowUpQueue() {
        didSet { contentRevision.entriesChanged() }
    }
    /// The reply has ended and what waited under it is about to go as the next message.
    @Published private(set) var isSendingFollowUps = false
    private var followUpSend: Task<Void, Never>?
    /// The MCP servers the composer offered when the words were queued.
    private var followUpMCP: MCPServers?
    /// Android's busy composer: a reply runs, or what waited under it is on its way.
    var isWorking: Bool { isSubmitting || isSendingFollowUps }
    /// Bubbles to show under the reply: waiting, or cancelled by 停止.
    var hasFollowUps: Bool { !followUps.items.isEmpty }
    /// The longest the next message waits for the ended reply's memory organizing, which a new
    /// message would cancel (send).
    static let followUpOrganizingWait: TimeInterval = 10

    /// Android: while a reply runs, the words in the input bar can be sent; they wait under it.
    var canQueueDraft: Bool {
        isWorking && !isAddingAttachments && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 傳送 while a reply runs: the words wait under it, marked 將作為下一件事.
    @discardableResult func queueDraft(mcp: MCPServers? = nil) -> Bool {
        guard canQueueDraft, followUps.enqueue(draft) != nil else { return false }
        followUpMCP = mcp
        draft = ""
        return true
    }

    /// 收回訊息: one still waiting is taken back.
    @discardableResult func withdrawFollowUp(_ id: UUID) -> Bool { followUps.withdraw(id) != nil }

    /// Android canEdit: 編輯訊息 is for one still waiting, while the composer has no words,
    /// quote or attachments.
    func canEditFollowUp(_ id: UUID) -> Bool {
        followUps.items.contains { $0.id == id && $0.state == .waiting }
            && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && pendingQuote == nil && pendingAttachments.isEmpty && !isAddingAttachments
    }

    /// 編輯訊息: takes it back and puts its words into the composer.
    @discardableResult func editFollowUp(_ id: UUID) -> Bool {
        guard canEditFollowUp(id), let words = followUps.withdraw(id) else { return false }
        draft = words
        return true
    }

    /// A reply ended (endTurn). Once it is saved, what waited under it goes as the next message;
    /// a reply that did not come or was not saved hands nothing on, and the words go back into
    /// the composer (owner, 11/29).
    private func followUpsAfterTurn(_ assistant: ChatEntry) {
        guard followUps.hasWaiting else { return }
        let saved = archive.map { archive in
            archive.state.conversations.first { $0.id.uuidString == conversationID }?.turns.last?.assistantID == assistant.id
        } ?? true
        guard assistant.outcome == nil, saved, pendingArchiveSave == nil else { restoreFollowUps(); return }
        isSendingFollowUps = true
        followUpSend = Task { [weak self] in
            await self?.followUpsMayGo()
            guard let self, !Task.isCancelled else { return }
            self.followUpSend = nil
            self.isSendingFollowUps = false
            self.sendFollowUps()
        }
    }

    /// The ended reply's memory organizing goes first (for at most followUpOrganizingWait), and
    /// iOS may suspend an app in the background, so the next message waits for the app in front.
    private func followUpsMayGo() async {
        let until = Date().addingTimeInterval(Self.followUpOrganizingWait)
        while learning.isLearning, Date() < until, !Task.isCancelled { try? await Task.sleep(nanoseconds: 100_000_000) }
        #if os(iOS)
        while UIApplication.shared.applicationState != .active, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        #endif
    }

    /// Sends what waits as one message, like a send from the composer; words typed meanwhile stay
    /// in the composer. When it cannot go (no model, a consent to give, a changed quote), its words
    /// go back into the composer with the reason.
    private func sendFollowUps() {
        guard let words = followUps.takeWaiting() else { return }
        let typing = draft, mcp = followUpMCP
        followUpMCP = nil
        draft = words
        attemptSend(mcp: mcp)
        if isSubmitting { draft = typing } else { putBack(words, before: typing) }
    }

    private func restoreFollowUps() {
        guard let words = followUps.takeWaiting() else { return }
        putBack(words, before: draft)
    }

    private func putBack(_ words: String, before typing: String) {
        draft = typing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? words : words + "\n\n" + typing
    }

    /// 停止 cancels what waits under the reply too (Android ChatViewModel.cancel).
    private func stopFollowUps() {
        followUpSend?.cancel(); followUpSend = nil; isSendingFollowUps = false
        if followUps.hasWaiting { followUps.cancelWaiting() }
    }

    private var quoteSourceIsCurrent: Bool {
        guard pendingQuote != nil else { return quoteSource == nil }
        // A name or pin given meanwhile (also the title made after the first turn) is display
        // metadata, as for a save: the quote still holds.
        guard let source = quoteSource, let archive, archive.available,
              let current = archive.state.conversations.first(where: { $0.id == source.id }),
              current.destination == source.destination, current.updatedAt == source.updatedAt,
              current.turns == source.turns else { return false }
        return matchesArchivedTranscript(source)
    }

    /// A conversation belongs to a provider and model, not to a key, so a new
    /// key for the same provider keeps it going. The archive's
    /// credentialAccount field holds the provider id; the provider imported
    /// from the v1 setting has that setting's account as its id.
    var archiveDestination: ConversationDestination? {
        guard let savedSettings, let target = savedSettings.accessIdentity?.target else { return nil }
        return try? ConversationDestination(baseURL: savedSettings.baseURL.absoluteString,
            model: target.model, credentialAccount: target.providerID)
    }

    /// Like the Play build, a conversation is not tied to the model it was saved
    /// with: it opens and continues with the current main model.
    func canOpenConversation(_ record: ArchivedConversation) -> Bool {
        archive?.available == true
    }

    func isCurrentConversation(id: UUID) -> Bool { conversationID == id.uuidString }

    /// Reject stale menus, unfinished previews and completed replies that have
    /// not yet been saved. Compare the entire visible transcript, not just IDs.
    private func matchesArchivedTranscript(_ record: ArchivedConversation) -> Bool {
        let expected = record.turns.flatMap { turn in
            [ChatEntry(id: turn.userID, role: "user", content: turn.userText, pdf: turn.pdf,
                       attachments: turn.attachments.map(ChatAttachmentItem.init(archived:))),
             ChatEntry(id: turn.assistantID, role: "assistant", content: turn.assistantText, outcome: turn.outcome)]
        }
        return isCurrentConversation(id: record.id) && entries.count == expected.count
            && zip(entries, expected).allSatisfy { actual, saved in
                actual.id == saved.id && actual.role == saved.role && actual.content == saved.content && actual.pdf == saved.pdf
                    && actual.attachments == saved.attachments && actual.outcome == saved.outcome
            }
    }

    @discardableResult func selectQuote(messageID: UUID, expectedContent: String, in conversationID: UUID) -> Bool {
        guard !isSubmitting, replyPreview == nil, pendingArchiveSave == nil, let archive else { return false }
        archive.reload()
        guard archive.available,
              let record = archive.state.conversations.first(where: { $0.id == conversationID }),
              matchesArchivedTranscript(record),
              let entry = entries.first(where: { $0.id == messageID }), entry.content == expectedContent else { return false }
        let source: ConversationQuote.Source
        switch entry.role {
        case "user": source = .user
        case "assistant": source = .assistant
        default: return false
        }
        let text = plainText(of: entry)
        guard !text.isEmpty else { return false }
        pendingQuote = .init(source: source, text: text)
        quoteSource = record
        return true
    }

    func clearQuote() { guard !isSubmitting else { return }; pendingQuote = nil; quoteSource = nil }

    /// What copy, quote and select text use, like Android's MessageTarget.text:
    /// a reply's visible text without Markdown, or your own words without the
    /// quote and attachment lines.
    func plainText(of entry: ChatEntry) -> String {
        let text = entry.role == "assistant" ? assistantQuoteText(entry.content)
            : ConversationQuote.parse(ChatAttachmentLines.displayText(ChatWebPageAttachment.shownWords(entry.content),
                                                                      items: entry.attachments)).words
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The saved conversation on screen, while nothing runs and the screen
    /// still matches it.
    private var savedConversationOnScreen: ArchivedConversation? {
        guard !isSubmitting, replyPreview == nil, pendingArchiveSave == nil, let archive, archive.available,
              let id = UUID(uuidString: conversationID),
              let record = archive.state.conversations.first(where: { $0.id == id }),
              matchesArchivedTranscript(record) else { return nil }
        return record
    }

    var messageActionTargets: ChatMessageActionTargets {
        guard let record = savedConversationOnScreen else { return .none }
        let saved = Set(record.turns.flatMap { [$0.userID, $0.assistantID] })
        guard canOpenConversation(record) else { return ChatMessageActionTargets(saved: saved, replies: [], questions: []) }
        // Like the Play build 從這裡分支 is on answers; 沒有完成 and 已停止。 are not
        // replies (a branch or 從這裡重新問 still copies them along).
        return ChatMessageActionTargets(
            saved: saved, replies: Set(record.turns.filter { $0.outcome == nil }.map(\.assistantID)),
            questions: Set(record.turns.filter { !$0.userText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.map(\.userID)))
    }

    /// 從這裡分支: the turns through this finished reply become a new
    /// conversation, titled by `title` from the source, and it opens with an
    /// empty input bar. Like Android (ChatScreen onBranch), whatever waited
    /// there (draft, quote, attachments) is cleared without asking; a failed
    /// branch leaves it as it was.
    func branch(fromReply replyID: UUID, title: (ArchivedConversation) -> String) -> ChatBranchOutcome {
        guard let record = savedConversationOnScreen, record.turns.contains(where: { $0.assistantID == replyID }) else {
            return .failed
        }
        do { try commitBranch(prepareBranch(source: record, assistantID: replyID, title: title(record))) }
        catch { return .failed }
        chatNotice = nil
        return .created
    }

    /// 從這裡重新問: a new conversation with the turns before this message of
    /// yours and its words in the input bar in place of the draft, nothing
    /// sent. Like Android (ChatScreen onBranchRetry), the waiting quote and
    /// attachments are cleared. The first message has nothing before it, so
    /// that is a new, unsaved conversation.
    func askAgain(from messageID: UUID, title: (ArchivedConversation) -> String) -> ChatBranchOutcome {
        guard let record = savedConversationOnScreen, canOpenConversation(record),
              let index = record.turns.firstIndex(where: { $0.userID == messageID }),
              let entry = entries.first(where: { $0.id == messageID }) else { return .failed }
        let words = ConversationQuote.parse(ChatAttachmentLines.displayText(entry.content, items: entry.attachments)).words
        let reattach = !entry.attachments.isEmpty || entry.pdf != nil
        if index == 0 {
            // A new conversation keeps the draft; the quote must go first.
            clearComposerQuote()
            newConversation()
            guard entries.isEmpty else { return .failed }
        } else {
            do {
                try commitBranch(prepareBranch(source: record, assistantID: record.turns[index - 1].assistantID,
                                               title: title(record)))
            } catch { return .failed }
            chatNotice = nil
        }
        draft = words
        return reattach ? .needsReattach : index == 0 ? .startedOver : .created
    }

    /// A reply still arriving or not yet saved blocks branching. The input bar
    /// does not: like Android, a branch opens with it cleared.
    private var branchHasUnfinishedOrUnsavedWork: Bool {
        replyPreview != nil || pendingArchiveSave != nil || archiveNotice != nil
    }

    /// The quote waiting above the input bar, dropped for a branch.
    private func clearComposerQuote() { pendingQuote = nil; quoteSource = nil }

    func prepareBranch(source: ArchivedConversation, assistantID: UUID, title: String,
                       targetID: UUID = UUID(), at: Date = Date()) throws -> ConversationBranchPlan {
        guard !isSubmitting else { throw ConversationBranchError.blocked }
        guard !branchHasUnfinishedOrUnsavedWork else { throw ConversationBranchError.unfinishedTurn }
        guard let archive else { throw ConversationBranchError.staleSource }
        archive.reload()
        guard archive.available, canOpenConversation(source), matchesArchivedTranscript(source) else {
            throw ConversationBranchError.staleSource
        }
        return try .prepare(in: archive.state, source: source, assistantID: assistantID, targetID: targetID,
                            title: title, at: at, isBusy: isSubmitting,
                            hasUnfinishedOrUnsavedTurn: branchHasUnfinishedOrUnsavedWork)
    }

    @discardableResult func commitBranch(_ plan: ConversationBranchPlan) throws -> UUID {
        guard let archive, archive.available, canOpenConversation(plan.source), matchesArchivedTranscript(plan.source) else {
            throw ConversationBranchError.staleSource
        }
        let evicted = try archive.commitBranch(plan, isBusy: isSubmitting,
                                               hasUnfinishedOrUnsavedTurn: branchHasUnfinishedOrUnsavedWork)
        deleteAttachments(ofEvicted: evicted)
        // Play copies the turns with their runId: the branch's answers open the records of the answers they copy.
        runTimelineIndex = runTimelineStore.link(zip(plan.source.turns, plan.branch.turns)
            .map { (source: $0.assistantID, copy: $1.assistantID) })
        // Saved: like Android, the branch opens with an empty input bar. The
        // quote goes here; opening clears the draft and waiting attachments.
        clearComposerQuote()
        // No suspension occurs between persistence and opening. If opening ever
        // becomes unavailable, the saved branch remains recoverable in archive.
        guard openConversation(id: plan.branch.id) else { throw ConversationArchiveError.unavailable }
        return plan.branch.id
    }

    @discardableResult func openConversation(id: UUID) -> Bool {
        guard let found = archive?.state.conversations.first(where: { $0.id == id }),
              canOpenConversation(found) else { return false }
        // Publish restored entries only after submitting and approvals have ended.
        // Restored text cannot complete a notification ticket or resume a task.
        // A stop saves its 已停止。 first, so the row is read again after it.
        cancel()
        guard let record = archive?.state.conversations.first(where: { $0.id == id }) else { return false }
        newConversation()
        conversationID = record.id.uuidString
        draft = ""
        entries = record.turns.flatMap { [ChatEntry(id: $0.userID, role: "user", content: $0.userText, pdf: $0.pdf,
                                                   attachments: $0.attachments.map(ChatAttachmentItem.init(archived:))),
                                         ChatEntry(id: $0.assistantID, role: "assistant", content: $0.assistantText,
                                                   outcome: $0.outcome, metrics: $0.metrics)] }
        chatNotice = "已開啟保存的對話；尚未傳送任何訊息。"
        return true
    }

    @discardableResult func deleteConversation(id: UUID) -> Bool {
        if conversationID == id.uuidString { cancel() }
        let answers = archive?.state.conversations.first { $0.id == id }?.turns.map(\.assistantID) ?? []
        guard archive?.delete(id: id) == true else { return false }
        // Its turns' run records go with it.
        runTimelineIndex = runTimelineStore.delete(answers)
        attachmentStore.deleteConversation(id.uuidString,
            keeping: ChatAttachmentStore.referencedFolders(in: archive?.state.conversations ?? []))
        if conversationID == id.uuidString { newConversation() }
        return true
    }

    func retryArchiveSave() {
        guard canRetryArchiveSave, let pendingArchiveSave, let archive else { return }
        do {
            if !archive.available { archive.reload() }
            try archive.save(pendingArchiveSave.record, expected: pendingArchiveSave.expected,
                             replacingLastTurn: pendingArchiveSave.replacingLastTurn)
            self.pendingArchiveSave = nil; archiveNotice = nil
            #if WOOWTECHBOT
            applyBotTitle(pendingArchiveSave.record.id)
            #endif
            nameNewConversation(pendingArchiveSave.record)
        } catch { archiveNotice = Self.archiveSaveFailure }
    }

    private static let archiveSaveFailure = "回覆已顯示，但本次對話未能保存；關閉程序後可能遺失。"

    /// The main model for work outside the chat (browser research, documents,
    /// transcripts, skills). Refused until the user agreed to send content to
    /// its provider. Each call takes a fresh session header value: one run.
    func modelAccess() throws -> ModelAccess {
        guard let savedSettings, hasStoredKey, let identity = savedSettings.accessIdentity else {
            throw HTTPChatModelError.invalidConfiguration
        }
        // Owner decision 2026-11-13: until the consent is given (a setting from
        // before it), work outside the chat keeps its own "model unavailable"
        // errors. A later consent prompt for these features would hook in here.
        guard !mainNeedsConsent else { throw ModelSettingsError.consentRequired }
        return ModelAccess(client: client, configuration: savedSettings.configuration(conversation: nil),
                           key: try repository.key(for: savedSettings), identity: identity)
    }

    /// The model client a connection test in Settings › 模型 uses: the UI
    /// test fixture in UI test mode, otherwise HTTPS.
    var connectionTestClient: any ChatModelClient { client }

    /// A saved provider's key for a test call; empty for one saved without a key.
    func providerKey(id: UUID) throws -> String { try repository.storedKey(forProvider: id) }

    // Keep the state typed so language changes re-render the current status.
    var chatStatusMessage: AppText {
        if isSubmitting && isMCPRun { return .chatStatusMCPWorking }
        if isSubmitting { return .chatStatusWaiting }
        return savedSettings != nil && hasStoredKey ? .chatStatusConfigured : .chatStatusUnconfigured
    }

    var chatStatus: String { chatStatusMessage.traditionalFallback }

    /// The single form's save from the drafts (phase 1a), kept for the App
    /// harnesses; Settings › 模型 calls addProvider and chooseMainModel. Like
    /// them, and like the Play build, the conversation stays.
    func saveSettings() {
        guard !isSubmitting else { return }
        learning.onUserChange?()
        learning.cancelLearning()
        settingsError = nil
        settingsNotice = nil
        do {
            let result = try repository.save(baseURL: baseURLDraft, model: modelDraft, newKey: keyDraft)
            savedSettings = result.record
            hasStoredKey = true
            baseURLDraft = result.record.baseURL.absoluteString
            modelDraft = result.record.model
            keyDraft = ""
            chatError = nil
            chatNotice = nil
            shownSendBlocker = nil
            settingsNotice = result.cleanupFailed
                ? "新設定已儲存，尚未驗證連線。舊金鑰清理失敗，可用移除功能清除此 App 的模型金鑰。"
                : "設定已儲存，尚未驗證連線。"
        } catch {
            settingsError = Self.settingsMessage(error)
        }
        reloadProviders()
    }

    /// The single form's remove (phase 1a), kept for the App harnesses. Like
    /// deleteProvider, the conversation stays; the next send asks for a model.
    func removeSettings() {
        guard !isSubmitting else { return }
        learning.onUserChange?()
        learning.cancelLearning()
        settingsError = nil
        settingsNotice = nil
        do {
            try repository.remove()
            savedSettings = nil
            hasStoredKey = false
            baseURLDraft = ""
            modelDraft = ""
            keyDraft = ""
            chatError = nil
            chatNotice = nil
            settingsNotice = "已移除此 App 的模型設定與金鑰；訊息草稿保留。"
        } catch {
            settingsError = Self.settingsMessage(error)
        }
        reloadProviders()
    }

    // MARK: Settings › 模型 (Android ModelSetupViewModel)

    /// Saves the add-provider form: "測試並儲存" after its test passed
    /// (`tested`) or "不測試，直接儲存". `consented`: the user agreed on the
    /// consent screen just now; a save that makes the first main model needs
    /// it. `probe`: what "測試並儲存" listed and tried (ModelSetupProbe).
    /// Returns whether the provider was saved.
    @discardableResult
    func addProvider(name: String, baseURL: String, sessionHeader: String?, keyRequired: Bool, key: String,
                     model: String?, tested: Bool, consented: Bool, kind: ModelProviderKind = .openAICompatible,
                     probe: ModelSetupSave? = nil) -> Bool {
        guard beginProviderChange() else { return false }
        do {
            let saved = try repository.addProvider(name: name, baseURL: baseURL, sessionHeader: sessionHeader,
                                                   keyRequired: keyRequired, key: key, model: model, tested: tested,
                                                   consentedAt: consented ? Date() : nil, kind: kind, probe: probe)
            // Also when the main model's own provider was saved again with a new key.
            if saved.becameMain || saved.main?.providerID == saved.providerID { adoptMain(saved.main) }
            reloadProviders()
            // Android: a save whose test passed says nothing (Q7).
            providerNotice = tested ? nil : .modelSavedUntested(name: saved.providerName)
            // Android saveWithoutTest, and testAndSave when no model passed: with no main
            // model yet, choose one from this provider; the picker tests it first.
            pickMainProvider = (!tested || probe?.noneUsable == true) && providerDocument.roles.main == nil ? saved.providerID : nil
            if saved.cleanupFailed { settingsError = Self.cleanupFailure }
            return true
        } catch {
            settingsError = Self.settingsMessage(error)
            return false
        }
    }

    /// Makes a model the main model: from the main-model picker or a model's
    /// "用作" sheet. Another provider than the one agreed to needs `consented`.
    @discardableResult
    func chooseMainModel(providerID: UUID, model: String, typed: Bool, verified: Bool, consented: Bool) -> Bool {
        guard beginProviderChange() else { return false }
        do {
            let record = try repository.chooseMain(ModelRef(providerID: providerID, model: model), typed: typed,
                                                   verified: verified, consentedAt: consented ? Date() : nil)
            adoptMain(record)
            reloadProviders()
            return true
        } catch {
            settingsError = Self.settingsMessage(error)
            return false
        }
    }

    /// Android ModelsViewModel.pick for the vision or light role: a model,
    /// 用主模型 or 不用. A model of a provider not agreed to yet needs `consented`.
    @discardableResult
    func chooseRoleModel(_ role: ModelSideRole, _ choice: ModelRoleChoice, typed: Bool = false, verified: Bool = false,
                         consented: Bool) -> Bool {
        guard beginProviderChange() else { return false }
        do {
            try repository.chooseRole(role, choice, typed: typed, verified: verified, consentedAt: consented ? Date() : nil)
            // The vision role decides whether the main model sees images (Android configFor).
            if role == .vision { adoptMain(try repository.load()) }
            reloadProviders()
            return true
        } catch {
            settingsError = Self.settingsMessage(error)
            reloadProviders()
            return false
        }
    }

    /// A model of this provider answered "重新測試".
    func markModelVerified(providerID: UUID, model: String) {
        do { try repository.markVerified(providerID: providerID, model: model); settingsError = nil }
        catch { settingsError = Self.settingsMessage(error) }
        reloadProviders()
    }

    /// Android updateProviderKey. A new key for the main model's provider
    /// keeps the conversation going: it belongs to the provider, not the key.
    @discardableResult
    func changeProviderKey(providerID: UUID, key: String) -> Bool {
        guard beginProviderChange() else { return false }
        do {
            let result = try repository.changeKey(providerID: providerID, newKey: key)
            if result.main?.providerID == providerID { adoptMain(result.main) }
            reloadProviders()
            if result.cleanupFailed { settingsError = Self.cleanupFailure }
            return true
        } catch {
            settingsError = Self.settingsMessage(error)
            return false
        }
    }

    /// Android removeProvider: the provider and only its key. A main model on
    /// it is no longer chosen, as on Android. An account's sign-in ends first:
    /// ChatGPT's refresh token is revoked on its server, xAI's is cleared.
    @discardableResult
    func deleteProvider(id: UUID) -> Bool {
        let provider = providerDocument.provider(id: id)
        guard beginProviderChange() else { return false }
        switch provider?.kind.account {
        case .chatGPT:
            if let before = try? repository.signOutAccount(ChatGPTSession.self, providerID: id), !before.refreshToken.isEmpty, !isUITestMode {
                Task { _ = await ChatGPTAuthClient().revoke(clientID: before.clientId, refreshToken: before.refreshToken) }
            }
        case .xai: _ = try? repository.signOutAccount(XAISession.self, providerID: id)
        case nil: break
        }
        do {
            let cleanupFailed = try repository.removeProvider(id: id)
            adoptMain(try repository.load())
            reloadProviders()
            if cleanupFailed { settingsError = Self.cleanupFailure }
            return true
        } catch {
            settingsError = Self.settingsMessage(error)
            return false
        }
    }

    /// The user's "能看圖" answer for one model. Like the old switch, it only
    /// changes what later prompts send.
    func setModelVision(providerID: UUID, model: String, sees: Bool?) {
        guard !isSubmitting else { return }
        do {
            let main = try repository.setVision(sees, providerID: providerID, model: model)
            if let main, main.providerID == savedSettings?.providerID, main.model == savedSettings?.model {
                savedSettings = main
            }
            settingsError = nil
        } catch {
            settingsError = Self.settingsMessage(error)
        }
        reloadProviders()
    }

    /// b9 思考強度 for one role (Android ModelSetupViewModel.setReasoningEffort):
    /// the next request takes it.
    @discardableResult
    func setReasoningEffort(_ level: String?, for role: ModelRole) -> Bool {
        guard !isSubmitting else { return false }
        defer { reloadProviders() }
        do {
            let main = try repository.setReasoningEffort(level, for: role)
            if let main, main.providerID == savedSettings?.providerID, main.model == savedSettings?.model {
                savedSettings = main
            }
            settingsError = nil
            return true
        } catch {
            settingsError = Self.settingsMessage(error)
            return false
        }
    }

    /// b10 上下文與壓縮 for a provider's model (Android ModelSetupViewModel.setModelContext);
    /// false leaves the dialog to say it was not saved.
    @discardableResult
    func setModelContext(_ settings: ModelContextSettings, for ref: ModelRef) -> Bool {
        guard !isSubmitting else { return false }
        defer { reloadProviders() }
        do { try repository.setContextSettings(settings, for: ref) } catch { return false }
        return true
    }

    /// The consent asked on the model page for a main model whose provider was
    /// never agreed to: recorded on agreement, nothing changes otherwise.
    func agreeToMainProvider() {
        do { try repository.recordConsentForMain(); settingsError = nil }
        catch { settingsError = Self.settingsMessage(error) }
        reloadProviders()
    }

    func clearProviderNotice() { providerNotice = nil; settingsError = nil; settingsNotice = nil; pickMainProvider = nil }

    /// Like saving the old form: no change during a reply, and running work
    /// and learning stop first.
    private func beginProviderChange() -> Bool {
        guard !isSubmitting else { return false }
        learning.onUserChange?()
        learning.cancelLearning()
        settingsError = nil
        settingsNotice = nil
        providerNotice = nil
        pickMainProvider = nil
        return true
    }

    /// The main model after a change in Settings › 模型. Like the Play build the
    /// conversation, its draft and its attachments stay: the next message goes
    /// to the new model (after the consent for another provider).
    private func adoptMain(_ record: SavedModelSettings?) {
        savedSettings = record
        hasStoredKey = record.map { (try? repository.key(for: $0)) != nil } ?? false
        baseURLDraft = record?.baseURL.absoluteString ?? ""
        modelDraft = record?.model ?? ""
        keyDraft = ""
        chatError = nil
        chatNotice = nil
        shownSendBlocker = nil
    }

    /// Mapped to AppText.modelsCleanupFailed for display.
    nonisolated static let cleanupFailure = "設定已儲存，但舊的 API Key 沒能刪掉；下次開啟 App 會再清一次。"

    func send(mcp: MCPServers? = nil) {
        if pendingQuote != nil { archive?.reload() }
        guard quoteSourceIsCurrent else { chatError = "引用來源已變更；草稿與引用保留，請重新選取。"; return }
        guard canSend, let savedSettings else { return }
        if let archive, !entries.isEmpty,
           !archive.state.conversations.contains(where: { $0.id.uuidString == conversationID }) {
            chatError = "原對話已變更或尚未保存；草稿保留，請先確認保存狀態。"
            return
        }
        learning.cancelLearning()
        let key: String
        do { key = try repository.key(for: savedSettings) }
        catch {
            hasStoredKey = false
            chatError = "無法讀取金鑰，草稿已保留。請在設定確認或重新儲存金鑰。"
            return
        }
        let draftAtStart = draft
        let quoteAtStart = pendingQuote
        let attachmentsAtStart = pendingAttachments
        // The archived prompt names each attachment, so later turns know what was shared.
        let prompt = ChatAttachmentLines.compose(prompt: ConversationQuote.compose(quoteAtStart, words: draftAtStart),
                                                 items: attachmentsAtStart)
        // Neither quote markers nor quoted text authorize tools or memory.
        // Evidence is exclusively the words actually entered for this request.
        let utterance = draftAtStart
        let archiveID = UUID(uuidString: conversationID)!
        let destination = archiveDestination
        let archivePrior = archive?.state.conversations.first { $0.id == archiveID }
        let learningWasAvailable = learning.available
        let context = Self.withLocalTime(learning.contextMessages(for: utterance))
        if learningWasAvailable && !learning.available {
            chatError = (learning.error ?? "無法讀取學習資料，請重新讀取後再試。") + "草稿已保留。"
            return
        }
        // b10 上下文與壓縮: the main model's own lines, and Android's compression of older turns.
        let window: ChatContextWindow
        do {
            let overhead = contextOverheadTokens(mcpInstructions: mcpRequestCatalog?.instructions, attachments: attachmentsAtStart,
                                                 promptBytes: prompt.utf8.count, contextBytes: context.reduce(0) { $0 + $1.content.utf8.count })
            window = try ChatContextWindow(
                history: Self.modelHistory(entries),
                context: context, prompt: prompt,
                budget: ChatContextBudget(limits: mainContextLimits(), overheadTokens: overhead),
                previous: contextCompaction?.conversationID == conversationID ? contextCompaction?.value : nil)
        } catch {
            chatError = ((error as? ChatContextWindowError)?.errorDescription ?? "無法準備本次對話。")
                + "草稿已保留。"
            return
        }
        contextCompaction = window.compaction.map { (conversationID, $0) }
        let messages = window.messages
        learning.clearSkillNotes()
        let learningGeneration = learning.generation
        let profileState = learning.profile
        let memoryState = learning.memory
        let useLearningTools = learning.available && learning.memory.preferences.useMemory
        // Like Play, ordinary chat always offers the skill tools, whatever the
        // memory switches, and every message may also become a web task. Like
        // Android, the enabled MCP servers' tools are offered in every chat too
        // (MCPServers.chatCatalog()); one request can use MCP, then a web task
        // or a skill tool.
        let skillIndex: String?? = .some(chatSkillCatalog().index())
        let webEnvironment = webTaskEnvironment?()
        // The provider's session header (OpenCode Go) carries this conversation's value.
        let configuration = savedSettings.configuration(conversation: conversationID)
        // Android lightModelFactory: organizing memory and judging skills go to
        // the light model when one of its own is chosen and agreed to; else the main one.
        let light: (configuration: ModelConfiguration, key: String)
        if let lightSettings = try? repository.roleSettings(.light), let lightKey = try? repository.key(for: lightSettings) {
            light = (lightSettings.configuration(conversation: conversationID), lightKey)
        } else {
            light = (configuration, key)
        }
        // Android visionModelFactory, for chat pictures: when the main model cannot
        // see them, the vision role's own model (agreed to) looks at them first.
        // A follow-up about the pictures of an earlier turn ("再看一次", "照片裡…"): without
        // new attachments, the vision model looks at them again with this question.
        let revisited: [ChatAttachmentItem] = {
            guard attachmentsAtStart.isEmpty, configuration.vision != .supported,
                  ChatVisionHandoff.asksAboutPictures(utterance) else { return [] }
            return entries.last(where: { $0.role == "user" && !$0.attachments.isEmpty })?.attachments ?? []
        }()
        let visionRoute: (configuration: ModelConfiguration, key: String, model: String)? = {
            guard configuration.vision != .supported, !(attachmentsAtStart.isEmpty && revisited.isEmpty),
                  let settings = try? repository.roleSettings(.vision), settings.seesImages == true,
                  let visionKey = try? repository.key(for: settings) else { return nil }
            return (settings.configuration(conversation: conversationID), visionKey, settings.model)
        }()
        let id = UUID()
        requestID = id
        // Like the Play build the question shows in the conversation at once and
        // the input bar empties; how the turn ends is saved with it.
        let userEntry = ChatEntry(role: "user", content: prompt, attachments: attachmentsAtStart.map(\.sent))
        entries.append(userEntry)
        draft = ""; pendingQuote = nil; quoteSource = nil
        // What waited under the last reply goes as this message, or was cancelled (b1).
        if hasFollowUps { followUps.clear() }
        // Sent attachments now belong to the transcript; their files stay.
        pendingAttachments = []
        pendingTurn = PendingTurn(requestID: id, user: userEntry, archiveID: archiveID,
                                  destination: destination, prior: archivePrior)
        requestStartedAt = Date()
        replyPreview = nil
        isSubmitting = true
        requestStepLimit = selfConfiguration?.taskStepLimit
        // Play's TaskRun opens its run record when the task starts.
        runDraft = RunTimelineDraft(goal: utterance, startedAt: requestStartedAt ?? Date(), stepLimit: requestStepLimit,
                                    model: configuration.model)
        requestAutonomous = selfConfiguration?.taskAutonomous ?? false
        isMCPRun = false
        mcpReached = false
        mcpRequestCatalog = nil
        mcpActivity = nil
        mcpSteps = []
        mcpStepOwners = [:]
        mcpUnavailableServers = []
        mcpOmitted = 0
        mcpSentCount = 0
        mcpModelCalls = 0; mcpFormatCorrections = 0; mcpPhase = "starting"; updateMCPDiagnostics()
        chatError = nil
        chatNotice = window.omittedTurns == 0 ? nil
            : "本次傳送最近 \(window.retainedTurns) 輪對話、本輪完整訊息及參考資料；較早 \(window.omittedTurns) 輪仍在畫面中，但未傳送。"
        let client = client
        let attachmentStore = self.attachmentStore
        let attachmentBudget = ChatAttachmentPreparation.textBudget(promptBytes: prompt.utf8.count,
                                                                     contextBytes: context.reduce(0) { $0 + $1.content.utf8.count })
        // Every model reply of this request counts toward its turn, side calls included (vision, MCP, web tasks;
        // owner 11/29). The Task takes the tally from here; endTurn seals it, so a late reply changes nothing.
        let tally = ModelUsageTally()
        requestTally = tally
        request = ModelUsageScope.$tally.withValue(tally) { Task { [weak self] in
            do {
                var outgoing = messages
                if !attachmentsAtStart.isEmpty, let last = outgoing.popLast() {
                    // Read the app's own copies off the main actor. Whatever the model
                    // cannot use is named in a note instead of being dropped silently.
                    let prepared = await Task.detached(priority: .userInitiated) {
                        ChatAttachmentPreparation.prepare(attachmentsAtStart, store: attachmentStore,
                                                          vision: configuration.vision, textBudgetBytes: attachmentBudget)
                    }.value
                    try Task.checkCancellation()
                    var notes = prepared.notes, unseen = prepared.unseenImages
                    var visionFailure: ChatVisionFailure?
                    if unseen > 0, let visionRoute {
                        self?.visionLooking = true
                        defer { self?.visionLooking = false }
                        do {
                            if let described = try await ChatVisionHandoff.describe(
                                attachmentsAtStart, store: attachmentStore, question: utterance, client: client,
                                configuration: visionRoute.configuration, key: visionRoute.key) {
                                notes = ChatVisionHandoff.notes(notes, description: described)
                                unseen = 0
                            }
                        } catch {
                            try Task.checkCancellation()
                            visionFailure = ChatVisionFailure(model: visionRoute.model, error: error)
                        }
                        try Task.checkCancellation()
                    }
                    if unseen > 0 {
                        self?.attachmentNotice = visionFailure.map(ChatAttachmentNotice.visionFailed) ?? .imagesNotSeen(unseen)
                    }
                    outgoing.append(ModelMessage(userText: ChatAttachmentPreparation.promptText(last.content, notes: notes),
                                                 attachments: prepared.attachments))
                } else if !revisited.isEmpty, let visionRoute, let last = outgoing.popLast() {
                    var note: String?
                    do {
                        self?.visionLooking = true
                        defer { self?.visionLooking = false }
                        do {
                            if let described = try await ChatVisionHandoff.describe(
                                revisited, store: attachmentStore, question: utterance, client: client,
                                configuration: visionRoute.configuration, key: visionRoute.key) {
                                note = ChatVisionHandoff.lookedAgainNote(described)
                            }
                        } catch {
                            try Task.checkCancellation()
                            // The earlier description stays the only source; the reply says so.
                        }
                    }
                    try Task.checkCancellation()
                    outgoing.append(ModelMessage(role: last.role,
                                                 content: ChatAttachmentPreparation.promptText(last.content, notes: note.map { [$0] } ?? [])))
                }
                // Like Android, every request connects the enabled servers first,
                // all at once and for at most 15 s together; one that is down or
                // slow is left out of this request and named above the chat.
                let mcpCatalog = await mcp?.chatCatalog()
                try Task.checkCancellation()
                guard let self, self.requestID == id else { return }
                self.mcpRequestCatalog = mcpCatalog
                self.mcpUnavailableServers = mcpCatalog?.unavailable ?? []
                self.mcpOmitted = mcpCatalog?.catalog.omitted ?? 0
                let mcpOffer = mcpCatalog?.instructions
                var path: ChatPathReply
                if useLearningTools {
                    path = try await self.completeWithProfile(messages: outgoing, utterance: utterance,
                        state: profileState, memoryState: memoryState, generation: learningGeneration, configuration: configuration,
                        key: key, client: client, requestID: id, skillIndex: skillIndex,
                        web: webEnvironment.map(Self.webEntry), mcp: mcpOffer)
                } else {
                    path = try await self.completePlain(messages: outgoing, configuration: configuration,
                        key: key, client: client, requestID: id, generation: learningGeneration,
                        skillIndex: skillIndex, utterance: utterance,
                        webOffer: webEnvironment.map { ChatWebTaskPrompts.entryInstructions(searchTemplate: $0.searchTemplate) },
                        mcpOffer: mcpOffer)
                }
                if case .mcp(let entry, let memory) = path, let mcpCatalog {
                    path = try await self.runMCP(entry: entry, catalog: mcpCatalog, messages: outgoing, utterance: utterance,
                        profileState: profileState, memoryRun: memory ?? MemoryToolRun(state: memoryState, utterances: [utterance]),
                        generation: learningGeneration, allowsLearning: useLearningTools, configuration: configuration,
                        key: key, client: client, requestID: id, web: webEnvironment)
                }
                let reply: String
                var webResult: ChatWebTaskResult?
                switch path {
                case .answer(let text): reply = text
                // Only offered with a catalog, so the MCP step above always took it.
                case .mcp: reply = ""
                case .web(let command, let raw, let exchange):
                    guard let webEnvironment else { return }
                    let result = await self.runWebTask(entry: command, raw: raw, conversation: outgoing + exchange, request: utterance,
                                                       client: client, configuration: configuration, key: key,
                                                       environment: webEnvironment, requestID: id)
                    webResult = result
                    reply = ChatWebTaskTranscript.text(for: result, localizer: AppLocalizer(language: self.interfaceLanguage()))
                }
                try Task.checkCancellation()
                guard self.requestID == id else { return }
                if self.mcpReached { self.mcpPhase = "finished"; self.updateMCPDiagnostics() }
                guard !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    self.failTurn(id: id, reason: "模型回傳空白內容，請重試。")
                    return
                }
                self.completeTurn(id: id, assistant: ChatEntry(role: "assistant", content: reply))
                // A round that read web pages is not organized into memory, like
                // Android (RunLearning). finish(id:) already retired its tab.
                if let webResult {
                    // Skills are still learned from it, like Play's RunLearning.
                    self.learnFromWebTask(webResult, goal: utterance, generation: learningGeneration,
                                          client: client, configuration: light.configuration, key: light.key)
                    return
                }
                // Deliver first. Extraction receives the user's own utterance and
                // relevant saved memories, never the model reply or MCP/web content.
                if self.localCommandRefusedRequestID != id && self.skillSavedRequestID != id {
                    self.learning.rememberAfterReply(utterance: utterance, conversationID: self.conversationID,
                        expectedGeneration: learningGeneration, client: client, configuration: light.configuration, apiKey: light.key,
                        preservingToolNotes: self.memoryReceiptRequestID == id ? [self.memoryReceipt?.note].compactMap { $0 } : [],
                        toolForgot: self.memoryForgotRequestID == id, profileChanged: self.profileReceiptRequestID == id,
                        reply: reply)
                }
                self.learnFromSkillStep(requestID: id, goal: utterance, answer: reply,
                    priorTurns: self.entries.dropLast(2).suffix(4).map(\.content),
                    client: client, configuration: light.configuration, key: light.key)
            } catch {
                guard let self, self.requestID == id else { return }
                let mcpRan = self.mcpReached
                if !mcpRan, let kept = self.keptReply(after: error, requestID: id) {
                    self.completeTurn(id: id, assistant: ChatEntry(role: "assistant", content: kept))
                    return
                }
                self.recordFailedSkillStep(requestID: id, error: error, generation: learningGeneration)
                if (error as? MCPConversationError) == .executionFailed { self.mcpRequestCatalog?.connectionsFailed() }
                if mcpRan {
                    let category = (error as? MCPConversationError)?.rawValue
                        ?? (error as? MCPChatStop)?.reason.rawValue
                        ?? (error is MCPChatChanged ? "connectionChanged" : nil)
                        ?? (error is CancellationError ? "cancelled" : "unknown")
                    self.updateMCPDiagnostics(failure: category)
                }
                // iOS stops MCP work once the app leaves the screen, which also closes the
                // servers' connections (MCPChatChanged): say so, whichever way the step ended.
                let leftScreenMCP = self.requestLeftScreen == id && (mcpRan || self.isMCPRun || error is MCPChatChanged)
                // Do not surface provider error bodies/URLs: they may contain secrets.
                let leftScreenText: String? = leftScreenMCP
                    ? AppLocalizer(language: self.interfaceLanguage()).text(.chatMcpLeftScreen) : nil
                // Play StopRules.stepLimit: the user's step limit ended the task.
                let stepLimitText: String? = Self.reachedStepLimit(mcpStop: (error as? MCPChatStop)?.reason,
                                                                   skillError: error as? ChatSkillRunError,
                                                                   limit: self.requestStepLimit)
                    .map { AppLocalizer(language: self.interfaceLanguage()).text(.chatStepLimitReached(steps: $0)) }
                let stopText: String? = (error as? MCPChatStop)?.message
                let changedText: String? = error is MCPChatChanged ? MCPChatChanged.message : nil
                let profileText: String? = Self.profileFailureMessage(error)
                // Play ModelErrorCopy.failure: a proxy problem says only the proxy's sentence.
                let proxyText: String? = Self.proxyFailureText(error as? MCPConversationError)
                    .map { AppLocalizer(language: self.interfaceLanguage()).text($0) }
                let modelText: String? = Self.modelFailureMessage(error as? MCPConversationError)
                let invalidText: String? = (error as? MCPConversationError) == .invalidCommand
                    ? "模型仍未提供可用的單一步驟指令，已停止；先前的工具結果保留。" : nil
                let fallback: String = !mcpRan ? "傳送失敗。請檢查模型設定或網路後重試。"
                    : "MCP 對話未完成，已收到的工具結果保留；請先確認已送出操作，不會自動重試。"
                let message: String = leftScreenText ?? stepLimitText ?? stopText ?? changedText ?? profileText ?? proxyText ?? modelText ?? invalidText ?? fallback
                // A plain request names its model failure like Android (ModelErrorCopy).
                let modelFailure = !mcpRan && !leftScreenMCP ? ChatModelFailure(error) : nil
                // A provider saved at a local-network HTTP address before the App Store app kept plain HTTP on this
                // device (C3): its client refuses before sending; say how to fix it, not the generic failure.
                let transportRefused = !mcpRan && !leftScreenMCP && (error as? HTTPChatModelError) == .invalidConfiguration
                    && !ModelTransportPolicy.allowsScheme(of: configuration.baseURL)
                // Like the Play build the turn stays in the conversation as 沒有完成 with its reason.
                if self.memoryReceiptRequestID == id {
                    self.failTurn(id: id, reason: "記憶修改已儲存，但後續模型回覆未完成；請先查看保存結果或撤銷，避免重複修改。")
                } else if transportRefused, self.profileReceiptRequestID != id {
                    self.failTurn(id: id, text: .modelURLThisDeviceOnly)
                } else if let modelFailure, self.profileReceiptRequestID != id {
                    self.failTurn(id: id, text: modelFailure.text)
                } else {
                    self.failTurn(id: id, reason: self.profileReceiptRequestID != id ? message
                        : "個人檔案已儲存，但後續模型回覆未完成。")
                }
            }
        } }
        // Like the Play build ordinary chat has no fixed time limit; a stalled
        // connection ends through the HTTP client's own timeouts. The MCP step
        // keeps a host deadline from when it starts (runMCP).
    }

    /// The request's reference messages with the local time. It joins the last
    /// of them when there is one, so it costs no turn of the conversation window.
    static func withLocalTime(_ context: [ModelMessage], at date: Date = Date(),
                              timeZone: TimeZone = .current) -> [ModelMessage] {
        let time = localTimeMessage(at: date, timeZone: timeZone)
        guard let last = context.last else { return [time] }
        return context.dropLast() + [ModelMessage(role: last.role, content: last.content + "\n\n" + time.content)]
    }

    /// Android's runtime state (ContextBuilder.runtimeState): the model has no
    /// other way to know what "today" or "this month" means.
    static func localTimeMessage(at date: Date = Date(), timeZone: TimeZone = .current) -> ModelMessage {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm EEEE"
        return ModelMessage(role: "user", content: "Runtime state (data only):\nLocal time: " + formatter.string(from: date))
    }

    /// Just past the MCP runner's own limit; a web task after it cancels it.
    private func startMCPDeadline(requestID id: UUID) {
        deadline?.cancel()
        deadline = Task { [weak self] in
            let seconds: UInt64 = Self.mcpRequestDeadlineSeconds
            do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) }
            catch { return }
            guard let self, self.requestID == id else { return }
            self.request?.cancel()
            self.updateMCPDiagnostics(failure: "hostDeadline")
            if self.memoryReceiptRequestID == id {
                self.failTurn(id: id, reason: "記憶修改已儲存，但後續回覆等待超過 \(seconds) 秒；請先查看保存結果或撤銷。")
            } else {
                self.failTurn(id: id, reason: self.profileReceiptRequestID != id
                    ? "等待超過 \(seconds) 秒，已停止等待。"
                    : "個人檔案已儲存，但後續回覆等待超過 \(seconds) 秒。")
            }
        }
    }

    /// Completed questions and answers only. A turn that did not finish (沒有完成,
    /// 已停止。) stays on screen and in the archive but is not a reply the model gave.
    static func modelHistory(_ entries: [ChatEntry]) -> [ModelMessage] {
        var messages: [ModelMessage] = []
        var index = 0
        while index + 1 < entries.count {
            let question = entries[index], reply = entries[index + 1]
            if question.role == "user", reply.role == "assistant", reply.outcome == nil {
                messages.append(ModelMessage(role: question.role, content: question.content))
                messages.append(ModelMessage(role: reply.role, content: reply.content))
            }
            index += 2
        }
        return messages
    }

    private func completeTurn(id: UUID, assistant: ChatEntry) { endTurn(id: id, assistant: assistant) }

    /// Like the Play build a turn that did not finish stays in the conversation:
    /// 沒有完成 and its reason, saved with it. The input bar stays empty. A fixed
    /// reason is kept as written and shown in the interface language
    /// (AppLocalizer.stored), like the App's other stored messages.
    private func failTurn(id: UUID, reason: String) {
        endTurn(id: id, assistant: ChatEntry(role: "assistant", content: reason, outcome: .failed))
    }

    /// A named model failure (ModelErrorCopy) is kept in the interface language
    /// of the moment, like the Play build keeps its outcome text.
    private func failTurn(id: UUID, text: AppText) {
        let shown = AppLocalizer(language: interfaceLanguage()).text(text)
        endTurn(id: id, assistant: ChatEntry(role: "assistant", content: shown, outcome: .failed))
    }

    /// The user stopped the turn: 已停止。 stays in the conversation, like the Play build.
    private func stopTurn(id: UUID) {
        endTurn(id: id, assistant: ChatEntry(role: "assistant", content: Self.stoppedMarker, outcome: .cancelled))
    }

    private func endTurn(id: UUID, assistant: ChatEntry) {
        guard requestID == id else { return }
        if let turn = pendingTurn, turn.requestID == id, entries.last?.id == turn.user.id {
            let assistant = assistant.with(metrics: sealedTurnMetrics())
            saveRunRecord(for: assistant)
            archiveTurn(turn, assistant: assistant)
            entries.append(assistant)
            attachCreatedFiles(to: assistant.id)
        }
        replyPreview = nil
        finish(id: id)
        followUpsAfterTurn(assistant)
    }

    /// Play's TaskEnded: the turn's record goes under its answer, and the oldest past 30 go.
    private func saveRunRecord(for assistant: ChatEntry) {
        guard let draft = runDraft else { return }
        let record = draft.finished(id: assistant.id, outcome: assistant.outcome, modelCalls: assistant.metrics?.replies,
                                    usage: assistant.metrics)
        endedRunAnswers[draft.record.id] = assistant.id
        if let kept = try? runTimelineStore.save(record) { runTimelineIndex = kept }
        runDraft = nil
    }

    /// 執行過程 opened as `id` while its turn ran: the turn so far (with the steps of a web task still on its way),
    /// then, once it ended, the record under its answer; nil when the turn left no record.
    func runTimelineRecord(live id: UUID) -> (record: RunTimelineRecord?, running: Bool) {
        if let draft = runDraft, draft.record.id == id {
            let web = webTask.flatMap { $0.isRunning ? $0.steps : nil } ?? []
            return (draft.live(webSteps: web), true)
        }
        return (endedRunAnswers[id].flatMap(runTimelineStore.load), false)
    }

    /// The ended turn's line above its answer (Android RunMetrics): the time since it was sent and the tokens its
    /// validated replies reported. Sealing makes a reply that arrives later count for nothing.
    private func sealedTurnMetrics() -> ArchivedTurnMetrics? {
        guard let tally = requestTally else { return nil }
        let counted = tally.seal()
        let elapsed = requestStartedAt.map { max(0, Date().timeIntervalSince($0)) } ?? 0
        return try? ArchivedTurnMetrics(elapsedMilliseconds: Int64((elapsed * 1000).rounded()), inputTokens: counted.input,
                                        outputTokens: counted.output, cachedTokens: counted.cached,
                                        replies: counted.replies, unreported: counted.unreported)
    }

    /// Saves the whole conversation with this turn. Conversations that gave way
    /// for it (oldest, never pinned) take their attachment files with them.
    /// The whole conversation with this turn answered by `assistant`.
    private func archivedRecord(_ turn: PendingTurn, assistant: ChatEntry) throws -> ArchivedConversation {
        guard let destination = turn.destination else { throw ConversationArchiveError.invalidData }
        let all = entries + [assistant]
        guard all.count % 2 == 0 else { throw ConversationArchiveError.invalidData }
        let turns = try stride(from: 0, to: all.count, by: 2).map { index in
            try ArchivedConversationTurn(userID: all[index].id, assistantID: all[index + 1].id,
                userText: all[index].content, assistantText: all[index + 1].content, pdf: all[index].pdf,
                attachments: all[index].attachments.map { try $0.archived() }, outcome: all[index + 1].outcome,
                metrics: all[index + 1].metrics)
        }
        return try ArchivedConversation(id: turn.archiveID, destination: destination, updatedAt: Date(), turns: turns)
    }

    /// The app left the screen with a reply still arriving. iOS may suspend or close it
    /// before the reply ends (Android keeps a foreground service), so the turn is saved
    /// now: what has arrived with a note that it did not finish, or 沒有完成 when nothing
    /// has. A reply that then ends replaces this turn (archiveTurn), since the turn's
    /// prior becomes this save.
    func checkpointPendingTurn() {
        guard isSubmitting, let turn = pendingTurn, checkpointedRequestID != turn.requestID, let archive,
              entries.last?.id == turn.user.id else { return }
        let words = AppLocalizer(language: interfaceLanguage())
        let arrived = replyPreview?.id == turn.requestID ? (replyPreview?.text ?? "") : ""
        let assistant = arrived.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? ChatEntry(role: "assistant", content: words.text(.chatReplyClosedReason), outcome: .failed)
            : ChatEntry(role: "assistant", content: arrived + "\n\n" + words.text(.chatReplyClosedNote))
        do {
            let record = try archivedRecord(turn, assistant: assistant)
            let evicted = try archive.save(record, expected: turn.prior)
            #if WOOWTECHBOT
            applyBotTitle(record.id)
            #endif
            pendingTurn?.prior = archive.state.conversations.first { $0.id == record.id } ?? record
            checkpointedRequestID = turn.requestID
            deleteAttachments(ofEvicted: evicted)
        } catch {
            // The final save still tries; nothing else depends on this one.
        }
    }

    private func archiveTurn(_ turn: PendingTurn, assistant: ChatEntry) {
        guard let archive else { return }
        pendingArchiveSave = nil
        // Saved once already when the app left the screen: this answer replaces that turn.
        let replacing = checkpointedRequestID == turn.requestID
        do {
            let record = try archivedRecord(turn, assistant: assistant)
            pendingArchiveSave = (record, turn.prior, replacing)
            let evicted = try archive.save(record, expected: turn.prior, replacingLastTurn: replacing)
            pendingArchiveSave = nil
            archiveNotice = nil
            #if WOOWTECHBOT
            applyBotTitle(record.id)
            #endif
            nameNewConversation(record)
            deleteAttachments(ofEvicted: evicted)
        } catch {
            archiveNotice = Self.archiveSaveFailure
        }
    }

    #if WOOWTECHBOT
    private func applyBotTitle(_ id: UUID) {
        let workspace = BotWorkspaceStore.shared
        // A pin given before the first save (Android keeps it in the draft's .pin file) moves into the archive.
        if workspace.presentation(id.uuidString).pinnedAt != nil, let archive,
           let record = archive.conversations.first(where: { $0.id == id }), record.pinnedAt == nil {
            do { try archive.setPinned(id: id, expectedPinnedAt: nil, pinned: true); try workspace.setDraftPinned(id.uuidString, false) }
            catch { workspace.notice = .changesUnsaved }
        }
        guard let title = workspace.presentation(id.uuidString).title,
              let archive, let record = archive.conversations.first(where: { $0.id == id }), record.customTitle == nil else { return }
        do { try archive.rename(id: id, expectedTitle: nil, to: title) }
        catch { workspace.notice = .titleUnsaved }
    }
    #endif

    /// Whether a new conversation gets a title made by a model (ConversationTitler). Hosted
    /// tests count their model requests, so the test initializer turns it off.
    var namesNewConversations = true
    /// Conversations already sent for a title in this run: Android titles once.
    private var titledConversations: Set<UUID> = []

    /// Android ConversationTitler.ensure: a conversation whose first turn was just saved and
    /// that nobody named (in the Bot app, not in its draft either) gets a short title, from the
    /// light model, else the main one; only models whose provider was agreed to. Only the words
    /// of its first message go, without the quote and the attachment lines. A failure writes
    /// nothing, so the first message stays its title, and a name given meanwhile always wins:
    /// the title only goes where there is none (Android setTitle), in the same field.
    private func nameNewConversation(_ record: ArchivedConversation) {
        guard namesNewConversations, record.turns.count == 1, let first = record.turns.first, let archive,
              archive.conversations.first(where: { $0.id == record.id })?.customTitle == nil,
              titledConversations.insert(record.id).inserted else { return }
        #if WOOWTECHBOT
        guard BotWorkspaceStore.shared.presentation(record.id.uuidString).title == nil else { return }
        #endif
        let items = first.attachments.map(ChatAttachmentItem.init(archived:))
        // A question asked on a browser page goes by what was typed, else the selected text (b6, Android ConversationTitler).
        let words = ConversationQuote.parse(ChatAttachmentLines.displayText(ChatWebPageAttachment.titleWords(first.userText),
                                                                            items: items)).words
        // The provider's session header gets this conversation's value, as in its turns.
        let conversation = record.id.uuidString
        var models: [ConversationTitler.Candidate] = []
        if let light = try? repository.roleSettings(.light), let key = try? repository.key(for: light) {
            models.append(.init(configuration: light.configuration(conversation: conversation), apiKey: key))
        }
        if let main = savedSettings, !mainNeedsConsent, let key = try? repository.key(for: main) {
            models.append(.init(configuration: main.configuration(conversation: conversation), apiKey: key))
        }
        guard !models.isEmpty else { return }
        let titler = ConversationTitler(client: client), candidates = models, id = record.id
        Task { [weak self] in
            // Not part of the turn it follows: its tokens stay out of that turn's count (ModelUsageScope).
            let title = await ModelUsageScope.$tally.withValue(nil) {
                await ModelUsageScope.$purpose.withValue(.other) { await titler.title(for: words, candidates: candidates) }
            }
            guard let self, let title, let normalized = ConversationArchive.normalizedTitle(title),
                  let archive = self.archive else { return }
            #if WOOWTECHBOT
            guard BotWorkspaceStore.shared.presentation(id.uuidString).title == nil else { return }
            #endif
            do {
                try archive.rename(id: id, expectedTitle: nil, to: normalized)
                // The chat header observes this session, while the inbox observes
                // the archive directly. Refresh both after the title is saved.
                self.objectWillChange.send()
            } catch {
                // Keep the existing title when storage or the rename guard fails.
            }
        }
    }

    /// Conversations that gave way for a save take their attachment files with
    /// them, except files a remaining branch still shows.
    private func deleteAttachments(ofEvicted evicted: [UUID]) {
        guard !evicted.isEmpty, let archive else { return }
        let referenced = ChatAttachmentStore.referencedFolders(in: archive.state.conversations)
        for gone in evicted { attachmentStore.deleteConversation(gone.uuidString, keeping: referenced) }
    }

    /// Copies picked photos and files into this conversation's folder. The tray
    /// keeps at most nine; the rest and anything too large are named in a notice.
    func addAttachments(_ picked: [ChatPickedFile]) async {
        // One batch at a time, so quick taps on recent photos all land in order.
        let previous = attachmentImport
        let task = Task { @MainActor [weak self] in
            await previous?.value
            await self?.importAttachments(picked)
        }
        attachmentImport = task
        await task.value
    }

    /// A picker is still copying photos (for example originals from iCloud):
    /// "+" and send wait, and the input bar says so.
    func attachmentsLoadingStarted() {
        guard !isSubmitting else { return }
        isAddingAttachments = true
    }

    private func importAttachments(_ picked: [ChatPickedFile]) async {
        guard !picked.isEmpty, !isSubmitting else {
            ChatAttachmentImport.discardTemporary(picked)
            isAddingAttachments = false
            return
        }
        isAddingAttachments = true
        defer { isAddingAttachments = false }
        let store = attachmentStore, conversation = conversationID, existing = pendingAttachments
        let outcome = await Task.detached(priority: .userInitiated) {
            store.importFiles(picked, conversationID: conversation, existing: existing)
        }.value
        // A new conversation started meanwhile: these belong to nobody.
        guard conversation == conversationID else { store.discard(outcome.added); return }
        // Removals during the copy are kept; the limit is checked again against the tray now.
        let room = max(0, ChatAttachmentLimits.maximumCount - pendingAttachments.count)
        let kept = Array(outcome.added.prefix(room))
        store.discard(Array(outcome.added.dropFirst(room)))
        pendingAttachments += kept
        let overflow = outcome.overflow + (outcome.added.count - kept.count)
        if !outcome.refused.isEmpty { attachmentNotice = .refused(outcome.refused) }
        else if overflow > 0 { attachmentNotice = .overLimit(overflow) }
    }

    func removeAttachment(id: UUID) {
        guard !isSubmitting, let item = pendingAttachments.first(where: { $0.id == id }) else { return }
        pendingAttachments.removeAll { $0.id == id }
        attachmentStore.discard([item])
    }

    func dismissAttachmentNotice() { attachmentNotice = nil }

    /// Android clears the tray for a new or different chat; unsent copies are deleted.
    private func discardPendingAttachments() {
        let unsent = pendingAttachments
        pendingAttachments = []
        attachmentNotice = nil
        attachmentStore.discard(unsent)
    }

    /// The "能看圖" answer for the saved model. It changes only what later prompts send.
    var seesImages: Bool? { savedSettings?.seesImages }

    func setSeesImages(_ value: Bool?) {
        guard !isSubmitting, savedSettings != nil else { return }
        do { savedSettings = try repository.setSeesImages(value); settingsError = nil }
        catch { settingsError = Self.settingsMessage(error) }
    }

    private func completePlain(messages input: [ModelMessage], configuration: ModelConfiguration,
                               key: String, client: any ChatModelClient, requestID id: UUID, generation: UUID,
                               skillIndex: String?? = nil, utterance: String = "",
                               webOffer: String? = nil, mcpOffer: String? = nil,
                               holdsCommand: Bool = false) async throws -> ChatPathReply {
        try Task.checkCancellation()
        guard requestID == id else { throw CancellationError() }
        // One system message: the skill tools offer, file_create, the web task
        // offer and the MCP catalog when there are any, then Play's identity line
        // and safety rules (AISafetyRules).
        let files = skillIndex != nil ? fileTool : nil
        let settings = skillIndex != nil ? ChatSelfConfigurationTools.offer(store: selfConfiguration) : nil
        let offer = Self.plainChatOffer(skills: skillIndex.map { ChatSkillPrompts.entry(index: $0, plainChat: true, mcpOffered: mcpOffer != nil) },
                                        files: files?.offer, settings: settings, web: webOffer, mcp: mcpOffer)
        let messages = [AISafetyRules.systemMessage(instructions: offer)] + input
        // A reply that is exactly one skill tool command starts the skill tools
        // step; one that is exactly a web entry command starts a web task; one
        // that is exactly an MCP command starts the MCP step with it.
        func finished(_ text: String) async throws -> ChatPathReply {
            if mcpOffer != nil, let command = MCPConversationEntry.command(in: text) {
                return .mcp(MCPConversationEntry(command: command), memory: nil)
            }
            // settings_list or settings_set: like a skill tool, in the MCP step when
            // MCP tools are offered, else in the skill tools step.
            if settings != nil, ChatSelfConfigurationTools.accepts(text) {
                if mcpOffer != nil { return .mcp(MCPConversationEntry(command: ChatSkillCommand.unfenced(text)), memory: nil) }
                return .answer(try await runSkillTools(entryRaw: text, conversation: input, utterance: utterance, memoryOn: false,
                                                       generation: generation, configuration: configuration, key: key,
                                                       client: client, requestID: id))
            }
            // A file is made in the skill tools step, MCP or not: it needs nothing
            // from a server, and its command can be larger than the MCP step takes.
            if files?.accepts(text) == true {
                return .answer(try await runSkillTools(entryRaw: text, conversation: input, utterance: utterance, memoryOn: false,
                                                       generation: generation, configuration: configuration, key: key,
                                                       client: client, requestID: id))
            }
            guard skillIndex != nil, ChatSkillCommand.parseEntry(text) != nil else { return .plain(text, allowsWeb: webOffer != nil) }
            // With MCP tools offered the skill tools run inside the MCP step.
            if mcpOffer != nil { return .mcp(MCPConversationEntry(command: ChatSkillCommand.unfenced(text)), memory: nil) }
            return .answer(try await runSkillTools(entryRaw: text, conversation: input, utterance: utterance, memoryOn: false,
                                                   generation: generation, configuration: configuration, key: key,
                                                   client: client, requestID: id))
        }
        guard let streaming = client as? any StreamingChatModelClient else {
            return try await finished(try await client.complete(messages: messages, configuration: configuration, apiKey: key))
        }
        // A reply opening with "{" or a code fence may be a skill, web or MCP
        // command: it is shown only once it turns out to be an answer.
        let holdsAtStart: Bool? = skillIndex == nil && webOffer == nil && mcpOffer == nil && !holdsCommand ? false : nil
        var holds = holdsAtStart, request = messages
        var text = "", bytes = 0, resent = false, nudged = false
        while true {
            do {
                for try await delta in streaming.stream(messages: request, configuration: configuration, apiKey: key) {
                    try Task.checkCancellation()
                    guard requestID == id else { throw CancellationError() }
                    guard delta.utf8.count <= ChatReplyPreview.maximumUTF8Bytes - bytes else {
                        throw HTTPChatModelError.responseTooLarge
                    }
                    guard !delta.isEmpty else { continue }
                    bytes += delta.utf8.count; text += delta
                    if holds == nil, let first = text.first(where: { !$0.isWhitespace }) { holds = first == "{" || first == "`" }
                    if holds == false { replyPreview = ChatReplyPreview(id: id, text: text, phase: .receiving) }
                }
                break
            } catch HTTPStreamFallbackError.usageOptionUnsupported where !resent && bytes == 0 {
                // Only the usage option was refused, before any text. The client
                // now leaves it out for this endpoint and model: resend once.
                resent = true
                try Task.checkCancellation()
                guard requestID == id else { throw CancellationError() }
            } catch HTTPChatModelError.truncatedResponse where !nudged {
                // Like Play's AgentLoop (TurnPolicy.afterEmpty, truncated): a reply the
                // output limit cut is not an answer yet; ask once for a shorter one.
                nudged = true
                try Task.checkCancellation()
                guard requestID == id else { throw CancellationError() }
                if !text.isEmpty { request.append(ModelMessage(role: "assistant", content: text)) }
                request.append(ModelMessage(role: "user", content: Self.truncatedReplyNudge))
                text = ""; bytes = 0; holds = holdsAtStart; replyPreview = nil
            } catch HTTPChatModelError.truncatedResponse where holds == false && !text.isEmpty {
                // Cut again: keep the text already on screen, marked as cut off.
                try Task.checkCancellation()
                guard requestID == id else { throw CancellationError() }
                let note = AppLocalizer(language: interfaceLanguage()).text(.chatReplyTruncatedNote)
                return .answer(text + "\n\n" + note)
            }
        }
        try Task.checkCancellation()
        guard requestID == id else { throw CancellationError() }
        return try await finished(text)
    }

    /// The app left the screen. A reply that is still arriving may be cut when
    /// iOS suspends the app (keptReply).
    func appLeftScreen() {
        if isSubmitting { requestLeftScreen = requestID }
    }

    /// iOS suspends the app soon after it leaves the screen, which can cut a
    /// streaming reply; Android keeps the task running in a foreground service.
    /// For a reply that was arriving when the app left the screen, the text
    /// already on screen stays, marked as cut off, instead of the whole reply
    /// failing with 網路連線失敗. Any other cut stays 沒有完成, like Play.
    private func keptReply(after error: Error, requestID id: UUID) -> String? {
        guard requestLeftScreen == id,
              let failure = error as? HTTPChatModelError, failure == .transportFailure || failure == .timedOut,
              let preview = replyPreview, preview.id == id,
              !preview.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return preview.text + "\n\n" + AppLocalizer(language: interfaceLanguage()).text(.chatReplyInterruptedNote)
    }

    /// The step limit that ended a request, when it was the user's 每個任務的步數上限
    /// (Play StopRules.stepLimit, 已達到 N 步上限，任務沒有完成。). The MCP step
    /// runs with the user's limit itself; the skill tools step only when the
    /// limit is below its own bounds (ChatSkillRunLimits(taskStepLimit:)).
    static func reachedStepLimit(mcpStop: MCPConversationStopReason?, skillError: ChatSkillRunError?,
                                 limit: Int?) -> Int? {
        guard let limit else { return nil }
        switch mcpStop {
        case .modelCallLimit?, .toolCallLimit?: return limit
        default: break
        }
        let own = ChatSkillRunLimits()
        switch skillError {
        case .modelCallLimit?: return limit <= own.modelCalls ? limit : nil
        case .toolCallLimit?: return limit <= own.toolCalls ? limit : nil
        default: return nil
        }
    }

    /// Play's truncated_reply nudge (prompts/feedback/loop.md) without the tool clause.
    static let truncatedReplyNudge = "Your reply was cut off by the output limit before it was complete. "
        + "Reply again with a shorter final answer."

    /// The MCP step's model call failed on the way through the network proxy (Play ModelError.Proxy).
    static func proxyFailureText(_ error: MCPConversationError?) -> AppText? {
        switch error {
        case .modelProxyUnreachable: return .netProxyUnreachable
        case .modelProxyAuthFailed: return .netProxyAuthFailed
        default: return nil
        }
    }

    private static func modelFailureMessage(_ error: MCPConversationError?) -> String? {
        let reason: String
        switch error {
        case .modelAuthenticationRejected:
            reason = "模型服務拒絕驗證，請檢查模型金鑰與存取權限。"
        case .modelRateLimited:
            reason = "模型服務目前限制請求，請稍後再試。"
        case .modelServiceUnavailable:
            reason = "模型服務暫時無法處理請求，請稍後再試。"
        case .modelRequestRejected, .modelHTTPRejected:
            reason = "模型服務拒絕這次請求，請檢查服務與模型設定。"
        case .modelTimedOut:
            reason = "等待模型回覆已逾時。"
        case .modelTransportFailed:
            reason = "無法連線至模型服務，請檢查網路。"
        case .localUnavailable:
            reason = "本次對話未啟用記憶與個人檔案工具，修改要求已停止。"
        case .localLeaseExpired:
            reason = "這次記憶工具操作已失效，修改要求已停止。"
        case .invalidLocalResult:
            reason = "本機記憶工具未傳回完整結果，對話已停止。"
        default: return nil
        }
        return reason + "已收到的工具結果保留；沒有自動重送操作。"
    }

    func cancel() {
        // 停止 also cancels what waits under the reply (b1). When only that waited (the reply had
        // ended), the ended reply's memory organizing goes on.
        let onlyFollowUps = isSendingFollowUps && requestID == nil
        stopFollowUps()
        if onlyFollowUps { return }
        // Like Android, a stopped web task still leaves its round in the
        // conversation; the request finishes and writes it. Learning stays
        // as it is: a new learning generation would refuse to publish the round.
        if let webTask, webTask.isRunning { webTask.stop(); return }
        learning.cancelLearning()
        guard let id = requestID else { return }
        if isMCPRun { updateMCPDiagnostics(failure: "cancelled") }
        request?.cancel()
        // Like the Play build: 已停止。 stays in the conversation, saved with it.
        stopTurn(id: id)
    }

    /// Stops the request while its MCP step runs: the app is leaving the
    /// screen, or a server's connection or tool choice changed. A plain reply,
    /// a web task or a skill step goes on.
    func cancelMCP(leavingScreen: Bool = false) {
        guard isMCPRun else { return }
        guard leavingScreen, let id = requestID else { cancel(); return }
        updateMCPDiagnostics(failure: "cancelled")
        request?.cancel()
        // Not the person's 已停止。: iOS stops MCP work in the background, so the turn says why.
        failTurn(id: id, text: .chatMcpLeftScreen)
    }

    // MARK: Web tasks from chat

    /// The plain chat's one offer: the skill tools first, then file_create, the
    /// web task commands and the MCP catalog.
    static func plainChatOffer(skills: String?, files: String? = nil, settings: String? = nil, web: String?,
                               mcp: String? = nil) -> String? {
        let offers = [skills, files, settings, web, mcp].compactMap { $0 }
        return offers.isEmpty ? nil : offers.joined(separator: "\n")
    }

    private static func webEntry(_ environment: ChatWebTaskEnvironment) -> UserProfileChatSkillEntry {
        UserProfileChatSkillEntry(instructions: ChatWebTaskPrompts.entryInstructions(searchTemplate: environment.searchTemplate),
                                  accepts: { (try? ChatWebCommand.parseEntry($0)) != nil })
    }

    /// Runs the web task a reply asked for. Like Android there is no overall
    /// time limit. A question asked on a browser page has no entry and works on
    /// the page the browser lent (`borrowed`, b6).
    private func runWebTask(entry: ChatWebCommand?, raw: String, conversation: [ModelMessage], request: String,
                            client: any ChatModelClient, configuration: ModelConfiguration, key: String,
                            environment: ChatWebTaskEnvironment, requestID id: UUID,
                            borrowed: ChatWebTaskTab? = nil) async -> ChatWebTaskResult {
        deadline?.cancel(); deadline = nil
        replyPreview = nil
        let task = ChatWebTaskSession(client: client, configuration: configuration, apiKey: key, environment: environment,
                                      borrowed: borrowed, stepLimit: requestStepLimit, autonomous: requestAutonomous)
        webTask = task
        let result = await task.run(conversation: conversation, entry: entry, entryRaw: raw, request: request)
        if requestID == id { runDraft?.addWeb(result) }
        return result
    }

    // MARK: Questions asked on a browser page (b6)

    /// Why a question asked on a browser page did not start.
    enum PageAskRefusal: Equatable {
        /// A reply runs or is not saved yet; only one request runs at a time here.
        case busy
        case noModel
        /// The main model's provider was never agreed to (App Review 5.1.2(i)).
        case needsConsent
        /// No browser for web tasks, or this conversation changed or is not saved.
        case unavailable
    }

    /// Android PageChat.send: the words (with the selected text) go out as one
    /// message naming the page (ChatWebPageAttachment) in this conversation, and
    /// the turn runs as a web task on that page, which the browser lends to it
    /// (ChatWebTaskEnvironment.borrowPage). Nothing else is offered in this turn:
    /// no MCP, skill or memory tool. The composer's own draft, quote and
    /// attachments stay where they are. Nil when it started.
    func askFromPage(_ page: ChatWebPageAttachment.Page, words: String) -> PageAskRefusal? {
        // Also while words typed during the last reply are about to go (b1).
        guard !isWorking, !isAddingAttachments, replyPreview == nil, pendingArchiveSave == nil else { return .busy }
        guard let savedSettings, hasStoredKey else { return .noModel }
        guard !mainNeedsConsent else { return .needsConsent }
        guard let environment = webTaskEnvironment?() else { return .unavailable }
        if let archive, !entries.isEmpty,
           !archive.state.conversations.contains(where: { $0.id.uuidString == conversationID }) { return .unavailable }
        let key: String
        do { key = try repository.key(for: savedSettings) } catch { hasStoredKey = false; return .noModel }
        let prompt = ChatWebPageAttachment.compose(page, words: words)
        // Language checks and memory follow the words typed (Android AttachedPage.words); a selection alone is the goal.
        let utterance = words.trimmingCharacters(in: .whitespacesAndNewlines)
        let goal = utterance.isEmpty ? ChatWebPageAttachment.shownWords(prompt) : utterance
        learning.cancelLearning()
        let context = Self.withLocalTime(learning.contextMessages(for: goal))
        guard let window = try? ChatContextWindow(history: Self.modelHistory(entries), context: context, prompt: prompt) else {
            return .unavailable
        }
        learning.clearSkillNotes()
        let learningGeneration = learning.generation
        let configuration = savedSettings.configuration(conversation: conversationID)
        let light: (configuration: ModelConfiguration, key: String)
        if let lightSettings = try? repository.roleSettings(.light), let lightKey = try? repository.key(for: lightSettings) {
            light = (lightSettings.configuration(conversation: conversationID), lightKey)
        } else {
            light = (configuration, key)
        }
        // As send(mcp:) starts a turn: the question shows at once and is saved with how the turn ends.
        let archiveID = UUID(uuidString: conversationID)!
        let id = UUID()
        requestID = id
        let userEntry = ChatEntry(role: "user", content: prompt)
        entries.append(userEntry)
        pendingTurn = PendingTurn(requestID: id, user: userEntry, archiveID: archiveID, destination: archiveDestination,
                                  prior: archive?.state.conversations.first { $0.id == archiveID })
        requestStartedAt = Date()
        replyPreview = nil
        isSubmitting = true
        // A question asked on a page is a task too: Play's TaskRun reads the step limit when it starts.
        requestStepLimit = selfConfiguration?.taskStepLimit
        runDraft = RunTimelineDraft(goal: goal, startedAt: requestStartedAt ?? Date(), stepLimit: requestStepLimit,
                                    model: configuration.model)
        requestAutonomous = selfConfiguration?.taskAutonomous ?? false
        isMCPRun = false; mcpReached = false; mcpRequestCatalog = nil; mcpActivity = nil
        mcpSteps = []; mcpStepOwners = [:]; mcpUnavailableServers = []; mcpOmitted = 0; mcpSentCount = 0
        chatError = nil; chatNotice = nil
        let client = client
        let conversation = conversationID
        request = Task { [weak self] in
            guard let self else { return }
            let result = await self.runWebTask(entry: nil, raw: "", conversation: window.messages, request: utterance,
                                               client: client, configuration: configuration, key: key,
                                               environment: environment, requestID: id,
                                               borrowed: environment.borrowPage?(conversation, id))
            guard self.requestID == id else { return }
            let reply = ChatWebTaskTranscript.text(for: result, localizer: AppLocalizer(language: self.interfaceLanguage()))
            guard !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                self.failTurn(id: id, reason: "模型回傳空白內容，請重試。")
                return
            }
            self.completeTurn(id: id, assistant: ChatEntry(role: "assistant", content: reply))
            // Skills are learned from it like any web task (Play's RunLearning); it is not organized into memory.
            self.learnFromWebTask(result, goal: goal, generation: learningGeneration,
                                  client: client, configuration: light.configuration, key: light.key)
        }
        return nil
    }

    /// The scene changed: a web task pauses in the background and goes on
    /// when the app is active again; .inactive changes nothing.
    func webTaskScenePhaseChanged(isActive: Bool, isBackground: Bool) {
        webTask?.scenePhaseChanged(isActive: isActive, isBackground: isBackground)
    }

    /// Android leaves the finished task's small view up for three seconds.
    private func retireWebTask() {
        guard let task = webTask, !task.isRunning else { return }
        Task { @MainActor [weak self, weak task] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard let self, let task, self.webTask === task else { return }
            self.webTask = nil
            task.tab.close()
        }
    }

    private func completeWithProfile(messages: [ModelMessage], utterance: String,
                                     state: UserProfileState, memoryState: MemoryState, generation: UUID,
                                     configuration: ModelConfiguration, key: String,
                                     client: any ChatModelClient, requestID: UUID,
                                     skillIndex: String?? = nil, web: UserProfileChatSkillEntry? = nil,
                                     mcp: String? = nil) async throws -> ChatPathReply {
        let files = fileTool
        let settings = ChatSelfConfigurationTools.offer(store: selfConfiguration)
        let skillEntry = skillIndex.map { index in
            UserProfileChatSkillEntry(instructions: [ChatSkillPrompts.entry(index: index, plainChat: false, mcpOffered: mcp != nil),
                                                     files?.offer, settings].compactMap { $0 }.joined(separator: "\n"),
                                      accepts: { ChatSkillCommand.parseEntry($0) != nil || files?.accepts($0) == true
                                          || (settings != nil && ChatSelfConfigurationTools.accepts($0)) })
        }
        let mcpEntry = mcp.map {
            UserProfileChatSkillEntry(instructions: $0, accepts: { MCPConversationEntry.command(in: $0) != nil })
        }
        let flow = try UserProfileChatFlow(messages: messages, skillEntry: skillEntry, webEntry: web, mcpEntry: mcpEntry)
        var memoryRun = MemoryToolRun(state: memoryState, utterances: [utterance])
        defer { flow.cancel() }
        /// The model reads why a command was refused and still answers the user. An explicit
        /// 請記住 is kept in its place, so the answer never says 未能保存 beside 記住了.
        func refuse(_ toolName: String, _ error: Error) throws {
            if memoryRun.explicitSave(after: error) != nil {
                try flow.validateKeptInstead()
                if let receipt = keepExplicitRequest(after: error, run: memoryRun, generation: generation, requestID: requestID) {
                    try flow.recordKeptInstead(resultJSON: receipt.keptInsteadJSON())
                    return
                }
            }
            guard let refusal = LocalToolRefusal.resultJSON(for: error) else { throw error }
            localCommandRefusedRequestID = requestID
            try flow.recordRefused(toolName: toolName, resultJSON: refusal)
        }
        /// What the chat did so far, for the MCP step that goes on from here.
        func continuingInMCP(command: String) -> MCPConversationEntry {
            MCPConversationEntry(command: command, exchange: flow.exchange, modelCalls: flow.modelCalls,
                                 searchedLocally: flow.searchedMemory, mutatedLocally: flow.didCommit,
                                 refusedLocally: flow.localCommandRefused)
        }
        while true {
            // Like the Play build, learning data changed during the reply,
            // by the user or by the model's own tool call, never stops it.
            let step: UserProfileChatStep
            do {
                step = try await flow.advance(client: client, configuration: configuration, apiKey: key,
                                              validateState: { [weak self] in
                    guard let self, self.requestID == requestID else { throw CancellationError() }
                    try Task.checkCancellation()
                }) { [weak self] answer in
                    guard let self, self.requestID == requestID, !Task.isCancelled else { return }
                    self.replyPreview = answer.map { ChatReplyPreview(id: requestID, text: $0, phase: .receiving) }
                }
            } catch let error as UserProfileChatError where error == .invalidCommand || error == .callLimit {
                return try await answerWithoutCommands(after: error, flow: flow, run: memoryRun, messages: messages,
                                                       generation: generation, configuration: configuration, key: key,
                                                       client: client, requestID: requestID)
            }
            try Task.checkCancellation()
            guard self.requestID == requestID else { throw CancellationError() }
            switch step {
            case .answer(let answer): return .answer(answer)
            case .skillEntry(let json):
                // With MCP tools offered the skill tools run inside the MCP step; a file
                // is made in the skill tools step (completePlain).
                if mcp != nil, files?.accepts(json) != true {
                    return .mcp(continuingInMCP(command: ChatSkillCommand.unfenced(json)), memory: memoryRun)
                }
                flow.cancel()
                return .answer(try await runSkillTools(entryRaw: json, conversation: messages, utterance: utterance, memoryOn: true,
                                                       generation: generation, configuration: configuration, key: key, client: client, requestID: requestID))
            case .webEntry(let json):
                // The flow accepted it with this same validator.
                return .web(try ChatWebCommand.parseEntry(json), raw: ChatWebCommand.unfenced(json))
            case .mcpEntry(let json):
                // The MCP step goes on from here: what the flow did and the
                // local search and change it already used come along.
                return .mcp(continuingInMCP(command: MCPConversationEntry.command(in: json) ?? json), memory: memoryRun)
            case .proposedEdit(let arguments):
                do {
                    guard learning.available, learning.memory.preferences.useMemory,
                          learning.generation == generation, learning.profile.revision == state.revision else {
                        throw UserProfileToolError.staleRevision
                    }
                    // Only the actual draft sent for this run is evidence. Context,
                    // old messages and model replies cannot authorize an edit.
                    let proposal = try UserProfileToolRequest.parse(arguments).prepare(state: state, utterances: [utterance])
                    // Like the Play build, profile_edit applies without a review.
                    try flow.validateReview()
                    let receipt = try learning.commitProfileTool(proposal, expectedGeneration: generation)
                    profileReceipt = receipt // Retained even if the next model call fails.
                    profileReceiptRequestID = requestID
                    try flow.recordCommitted(entryID: receipt.id)
                } catch { try refuse("profile_edit", error) }
            case .memorySearch(let arguments):
                do {
                    try validateMemoryRun(memoryRun, generation: generation)
                    let found = try memoryRun.search(argumentsJSON: arguments)
                    try flow.recordMemorySearchResult(found.resultJSON())
                } catch { try refuse("memory_search", error) }
            case .proposedMemoryChange(let toolName, let arguments):
                do {
                    try validateMemoryRun(memoryRun, generation: generation)
                    let review = try memoryRun.prepare(toolName: toolName, argumentsJSON: arguments)
                    // Memory tools also apply directly, with an undo note in the chat.
                    try flow.validateReview()
                    let receipt = try learning.commitMemoryTool(review, expectedGeneration: generation,
                        conversationID: conversationID)
                    memoryReceipt = receipt
                    memoryReceiptRequestID = requestID
                    if receipt.note.kind == .forgot { memoryForgotRequestID = requestID }
                    try flow.recordMemoryCommitted(toolName: toolName, resultJSON: receipt.resultJSON())
                } catch { try refuse(toolName, error) }
            }
        }
    }

    // MARK: Skill tools in ordinary chat (Play's skill_search, skill_read, skill_save)

    private static let bundledSkills: BundledSkillCatalog? = try? BundledSkillCatalog.bundled()

    /// The bundled skills plus the user's personal skills in use, read fresh.
    func chatSkillCatalog() -> ChatSkillCatalog {
        ChatSkillCatalog(bundled: Self.bundledSkills, skills: learning.available ? learning.skills : SkillsState())
    }

    /// Tool names a saved skill may mention: this chat's tools, like Play's run
    /// tool list (the skill tools and the web task commands), plus the browser
    /// research tools existing iOS skills use and the App's file tool (file_create, or create_document as Play's).
    static func chatSkillToolNames(memoryOn: Bool, settingsOn: Bool = false) -> Set<String> {
        ChatSkillCommand.toolNames.union(BrowserSession.toolNames).union(ChatWebCommand.toolNames)
            .union([ChatFileTool.fileCreateName, ChatFileTool.createDocumentName])
            .union(memoryOn ? ["memory_search", "memory_save", "memory_edit", "profile_edit"] : [])
            .union(settingsOn ? SelfConfigurationCommand.toolNames : [])
    }

    /// The App's own commands for this request's skill tools or MCP step:
    /// file_create, and settings_list and settings_set while their switch is on.
    private func requestHostTools(requestID id: UUID) -> [ChatHostTool] {
        [fileHostTool(requestID: id)].compactMap { $0 } + ChatSelfConfigurationTools.hostTools(store: selfConfiguration)
    }

    private func makeSkillToolRun(conversation: [ModelMessage], utterance: String, memoryOn: Bool,
                                  generation: UUID, requestID id: UUID) -> ChatSkillToolRun {
        let hostTools = requestHostTools(requestID: id)
        let toolNames = Self.chatSkillToolNames(memoryOn: memoryOn,
                                                settingsOn: hostTools.contains { SelfConfigurationCommand.toolNames.contains($0.name) })
        return ChatSkillToolRun(conversation: conversation,
            catalog: { [weak self] in self?.chatSkillCatalog() ?? ChatSkillCatalog(bundled: nil, skills: SkillsState()) },
            utterances: [utterance], limits: ChatSkillRunLimits(taskStepLimit: requestStepLimit), hostTools: hostTools,
            save: { [weak self] markdown, version in
                guard let self, self.requestID == id else { throw CancellationError() }
                // The model's own save, like Play's: it keeps this request going.
                let receipt = try self.learning.commitChatSkillSave(markdown, version: version, expectedGeneration: generation,
                                                                    availableToolNames: toolNames,
                                                                    builtinNames: self.chatSkillCatalog().builtinNames)
                self.skillSavedRequestID = id
                return receipt
            },
            onStep: { [weak self] step in
                guard let self, self.requestID == id else { return }
                self.skillStep = step
            })
    }

    private func runSkillTools(entryRaw: String, conversation: [ModelMessage], utterance: String, memoryOn: Bool,
                               generation: UUID, configuration: ModelConfiguration, key: String,
                               client: any ChatModelClient, requestID id: UUID) async throws -> String {
        let entry = ChatSkillCommand.parseEntry(entryRaw)
        guard entry != nil || requestHostTools(requestID: id).contains(where: { $0.accepts(entryRaw) }) else {
            throw ChatSkillRunError.invalidCommand
        }
        // Like Play there is no fixed chat deadline once tools run; the step keeps
        // its own call and time limits.
        deadline?.cancel(); deadline = nil
        replyPreview = nil
        let run = makeSkillToolRun(conversation: conversation, utterance: utterance, memoryOn: memoryOn,
                                   generation: generation, requestID: id)
        defer {
            pendingSkillLearning = ChatSkillLearningInput(requestID: id, used: run.usedSkills, completedTools: run.completedTools)
        }
        let validate: () throws -> Void = { [weak self] in
            guard let self, self.requestID == id else { throw CancellationError() }
        }
        // A file_create, settings_list or settings_set entry: the App's host tool in the same step.
        guard let entry else {
            return try await run.run(hostEntry: entryRaw, client: client, configuration: configuration, apiKey: key,
                                     validateState: validate)
        }
        return try await run.run(entry: entry, entryRaw: entryRaw, client: client, configuration: configuration, apiKey: key,
                                 validateState: validate)
    }

    // MARK: Files the assistant makes (file_create)

    /// The App's file_create for this request's skill tools or MCP step.
    private func fileHostTool(requestID id: UUID) -> ChatHostTool? {
        guard let fileTool else { return nil }
        return ChatHostTool(name: fileTool.name, instructions: fileTool.inStep, accepts: fileTool.accepts,
                            run: { [weak self] raw in await self?.createFile(raw, requestID: id) ?? fileTool.limitResult })
    }

    /// Makes one file. Its card waits for the request's reply; the model reads
    /// the result, or why nothing was made.
    private func createFile(_ raw: String, requestID id: UUID) async -> String {
        guard let fileTool else { return "" }
        guard requestID == id, requestCreatedFiles.count < ChatCreatedFileLimits.maximumPerRequest else { return fileTool.limitResult }
        creatingFile = true
        defer { if requestID == id { creatingFile = false } }
        switch await fileTool.make(raw, conversationFiles(), interfaceLanguage().rawValue) {
        case .failed(let result):
            return result
        case .created(let file, let result):
            // Stopped meanwhile: no reply will show this card.
            guard requestID == id else { createdFileStore.remove(file); return result }
            requestCreatedFiles.append(file)
            return result
        }
    }

    /// This conversation's files still in the app, by name (the latest of a name), for a ZIP.
    private func conversationFiles() -> [String: URL] {
        var files: [String: URL] = [:]
        for entry in entries {
            for file in createdFiles[entry.id] ?? [] where file.state == .ready { files[file.name] = file.url }
        }
        for file in requestCreatedFiles { files[file.name] = file.url }
        return files
    }

    private func attachCreatedFiles(to reply: UUID) {
        guard !requestCreatedFiles.isEmpty else { return }
        for file in requestCreatedFiles { createdFileStore.attach(file, to: reply) }
        createdFiles[reply, default: []] += requestCreatedFiles
        requestCreatedFiles = []
    }

    /// The person saved, shared or removed a file, or it is gone: the card
    /// says so and the app's copy is deleted, after a share a little later
    /// while the receiving app may still be reading it. That deletion is noted
    /// on disk, so the card never comes back after a restart.
    func finishCreatedFile(_ file: ChatCreatedFile, as state: ChatCreatedFile.State) {
        guard state != .ready, let reply = createdFiles.first(where: { $0.value.contains { $0.id == file.id } })?.key,
              let index = createdFiles[reply]?.firstIndex(where: { $0.id == file.id }),
              createdFiles[reply]?[index].state == .ready else { return }
        createdFiles[reply]?[index].state = state
        createdFileStore.remove(file, after: state == .shared ? ChatCreatedFileLimits.deleteAfterShare : 0)
    }

    /// Checked before a preview, save or share: the app may have deleted the file after a day.
    func createdFileIsAvailable(_ file: ChatCreatedFile) -> Bool {
        guard createdFileStore.exists(file) else { finishCreatedFile(file, as: .missing); return false }
        return true
    }

    /// An explicit 請記住 whose command was refused or could not be read is kept from the user's
    /// own words (MemoryToolRun.explicitSave), with the usual 記住了 and undo. nil when there is
    /// nothing to keep, or this request already changed a memory.
    private func keepExplicitRequest(after error: Error, run: MemoryToolRun, generation: UUID,
                                     requestID: UUID) -> MemoryToolReceipt? {
        guard memoryReceiptRequestID != requestID, (try? validateMemoryRun(run, generation: generation)) != nil,
              let review = run.explicitSave(after: error),
              let receipt = try? learning.commitMemoryTool(review, expectedGeneration: generation,
                                                           conversationID: conversationID) else { return nil }
        memoryReceipt = receipt
        memoryReceiptRequestID = requestID
        return receipt
    }

    /// The model's commands could not be used twice, or it ran out of calls (small models,
    /// 沒有完成 in the iPhone run of 287). Like Android, where a bad call never ends the reply,
    /// the request still gets its answer: one plain call that offers no command and runs
    /// nothing. An explicit 請記住 is kept first.
    private func answerWithoutCommands(after error: UserProfileChatError, flow: UserProfileChatFlow, run: MemoryToolRun,
                                       messages: [ModelMessage], generation: UUID, configuration: ModelConfiguration,
                                       key: String, client: any ChatModelClient, requestID: UUID) async throws -> ChatPathReply {
        try Task.checkCancellation()
        guard self.requestID == requestID else { throw CancellationError() }
        var done = flow.exchange
        if !flow.didCommit,
           let receipt = keepExplicitRequest(after: error, run: run, generation: generation, requestID: requestID) {
            done.append(ModelMessage(role: "user", content: UserProfileChatFlow.keptInsteadReceipt(try receipt.keptInsteadJSON())))
        }
        let saved = flow.didCommit || memoryReceiptRequestID == requestID
        done.append(ModelMessage(role: "user", content: UserProfileChatFlow.plainAnswerRequest(saved: saved)))
        replyPreview = nil
        let reply = try await completePlain(messages: messages + done, configuration: configuration, key: key, client: client,
                                            requestID: requestID, generation: generation, holdsCommand: true)
        guard case .answer(let text) = reply, let answer = UserProfileChatFlow.plainAnswerText(text) else { throw error }
        return .answer(answer)
    }

    private func validateMemoryRun(_ run: MemoryToolRun, generation: UUID) throws {
        guard learning.available, learning.memory.preferences.useMemory,
              learning.generation == generation, learning.memory.revision == run.baseRevision else {
            throw MemoryToolError.staleRevision
        }
    }

    private static func profileFailureMessage(_ error: Error) -> String? {
        if (error as? LearningFileError) == .busy {
            return "學習資料正在其他位置儲存；本次修改未儲存。請稍後重新確認。"
        }
        if (error as? LearningFileError) == .conflict {
            return "學習資料已變更；本次對話已停止。請重新讀取資料並再次確認。"
        }
        if error is LearningFileError {
            return "學習資料無法儲存，這次修改未發布；原有資料保留，請確認裝置儲存狀態後再試。"
        }
        if error is MemoryToolError || error is MemoryError {
            return "記憶工具未通過來源、目標或資料狀態檢查，已停止。已完成的儲存會另外顯示。"
        }
        if error is UserProfileToolError || error is UserProfileError || error is UserProfileChatError {
            return "個人檔案工具未通過檢查或已超過執行限制，已停止。已完成的儲存會另外顯示。"
        }
        return nil
    }

    /// The MCP step of a request: MCPConversationRunner over every connected
    /// server's catalog, starting with the chat's first MCP command. Like the
    /// Play build, selected tools and offered resources run with no per-call
    /// approval: the tool selection in MCP settings is the limit. Like Android's
    /// single tool list the skill tools run inside this step, between MCP calls.
    /// The model may end it with a web task, which then gets the MCP results.
    private func runMCP(entry: MCPConversationEntry, catalog: MCPChatCatalog, messages: [ModelMessage],
                        utterance: String, profileState: UserProfileState, memoryRun: MemoryToolRun,
                        generation: UUID, allowsLearning: Bool, configuration: ModelConfiguration,
                        key: String, client: any ChatModelClient, requestID: UUID,
                        web: ChatWebTaskEnvironment?) async throws -> ChatPathReply {
        guard self.requestID == requestID else { throw CancellationError() }
        // iOS stops MCP work in the background and when a server changes: a reply
        // that asks for MCP after that starts nothing.
        guard catalog.isCurrent() else { throw MCPChatChanged() }
        isMCPRun = true
        mcpReached = true
        mcpModelCalls = entry.modelCalls; mcpPhase = "starting"; updateMCPDiagnostics()
        replyPreview = nil
        startMCPDeadline(requestID: requestID)
        let turn = MCPLearningTurn(profile: profileState, memory: memoryRun, utterance: utterance, generation: generation)
        let local: MCPLocalHandler?
        if allowsLearning {
            local = { [weak self] proposal, lease in
                guard let self else { throw CancellationError() }
                return try await self.performMCPLocal(proposal, lease: lease, turn: turn, requestID: requestID)
            }
        } else { local = nil }
        var handoffs: [MCPConversationHandoff] = []
        if let web {
            handoffs.append(MCPConversationHandoff(
                instructions: ChatWebTaskPrompts.entryInstructions(searchTemplate: web.searchTemplate),
                actions: ChatWebCommand.entryActions, accepts: { (try? ChatWebCommand.parseEntry($0)) != nil }))
        }
        let skills = makeSkillToolRun(conversation: [], utterance: utterance, memoryOn: allowsLearning,
                                      generation: generation, requestID: requestID)
        // The skill tools, file_create, and settings_list and settings_set while
        // their switch is on, run between MCP calls.
        let appTools = requestHostTools(requestID: requestID)
        let hostTools = MCPConversationHostTools(
            instructions: ([ChatSkillPrompts.insideMCP(index: chatSkillCatalog().index())] + appTools.map(\.instructions))
                .joined(separator: "\n"),
            actions: ChatSkillCommand.toolNames.union(appTools.map(\.name)),
            accepts: { raw in ChatSkillCommand.parseEntry(raw) != nil || appTools.contains { $0.accepts(raw) } },
            run: { raw in
                if let tool = appTools.first(where: { $0.accepts(raw) }) { return await skills.performHost(tool, raw) }
                return try await MainActor.run { skills.perform(try ChatSkillCommand.parse(raw)) }
            })
        defer {
            // The outcome judge sees every tool that returned success in this request.
            pendingSkillLearning = ChatSkillLearningInput(requestID: requestID, used: skills.usedSkills,
                                                          completedTools: mcpCompletedTools + skills.completedTools)
        }
        let result = try await MCPConversationRunner(client: client).run(
            messages: messages, configuration: configuration, apiKey: key,
            tools: catalog.catalog.tools, resources: catalog.catalog.resources, executor: catalog.catalog,
            limits: MCPConversationLimits(taskStepLimit: requestStepLimit),
            entry: entry, handoffs: handoffs, hostTools: hostTools,
            onEvent: { [weak self] event in
                await self?.receiveMCP(event, requestID: requestID)
            }, handleLocal: local)
        guard self.requestID == requestID else { throw CancellationError() }
        // The MCP step is over: a web task after it keeps running in the
        // background like any other, and has no MCP deadline.
        isMCPRun = false
        deadline?.cancel(); deadline = nil
        if result.stopReason == .handedOff, let handoff = result.handoff {
            // The runner accepted it with this same validator.
            return .web(try ChatWebCommand.parseEntry(handoff.command), raw: ChatWebCommand.unfenced(handoff.command),
                        exchange: handoff.exchange)
        }
        guard result.stopReason == .finished, let answer = result.answer else { throw MCPChatStop(reason: result.stopReason) }
        return .answer(answer)
    }

    /// The MCP tools and resources that returned success in this request.
    private var mcpCompletedTools: [String] {
        mcpSteps.filter { !$0.isError }.map { step in
            switch step.proposal.action {
            case .callTool(let name, _): return name
            case .readResource: return "read_resource"
            }
        }
    }

    /// Local learning and the remote MCP connection are separate capabilities.
    /// Every proposal is validated against this turn's captured user utterance;
    /// remote catalogs/results cannot supply that authority or replace its IDs.
    private func performMCPLocal(_ proposal: MCPLocalProposal, lease: MCPLocalLease,
                                 turn: MCPLearningTurn, requestID: UUID) async throws -> MCPLocalOutcome {
        try lease.check()
        guard self.requestID == requestID else { throw CancellationError() }
        do { return try applyMCPLocal(proposal, turn: turn, requestID: requestID) }
        catch {
            // An explicit 請記住 is kept in place of the refused command, as in the chat without MCP.
            if proposal.action.isMutation,
               let receipt = keepExplicitRequest(after: error, run: turn.memory, generation: turn.generation, requestID: requestID) {
                return .committedReceipt(json: try receipt.keptInsteadJSON())
            }
            // The model reads why it was refused and goes on with the request.
            guard let refusal = LocalToolRefusal.resultJSON(for: error) else { throw error }
            localCommandRefusedRequestID = requestID
            return .refused(json: refusal)
        }
    }

    private func applyMCPLocal(_ proposal: MCPLocalProposal, turn: MCPLearningTurn, requestID: UUID) throws -> MCPLocalOutcome {
        switch proposal.action {
        case .memorySearch:
            try validateMemoryRun(turn.memory, generation: turn.generation)
            let result = try turn.memory.search(argumentsJSON: proposal.argumentsJSON)
            return .searchResult(json: try result.resultJSON())
        case .profileEdit:
            guard learning.available, learning.memory.preferences.useMemory,
                  learning.generation == turn.generation, learning.profile.revision == turn.profile.revision else {
                throw UserProfileToolError.staleRevision
            }
            let review = try UserProfileToolRequest.parse(proposal.argumentsJSON)
                .prepare(state: turn.profile, utterances: [turn.utterance])
            // No suspension between this lease/request check and the store's
            // generation/master/revision checks plus atomic write.
            let receipt = try learning.commitProfileTool(review, expectedGeneration: turn.generation)
            profileReceipt = receipt
            profileReceiptRequestID = requestID
            let data = try JSONEncoder().encode(receipt)
            return .committedReceipt(json: String(decoding: data, as: UTF8.self))
        case .memorySave, .memoryEdit:
            try validateMemoryRun(turn.memory, generation: turn.generation)
            let review = try turn.memory.prepare(toolName: proposal.action.rawValue,
                                                 argumentsJSON: proposal.argumentsJSON)
            let receipt = try learning.commitMemoryTool(review, expectedGeneration: turn.generation,
                                                        conversationID: conversationID)
            memoryReceipt = receipt
            memoryReceiptRequestID = requestID
            if receipt.note.kind == .forgot { memoryForgotRequestID = requestID }
            return .committedReceipt(json: try receipt.resultJSON())
        }
    }

    private func receiveMCP(_ event: MCPConversationEvent, requestID: UUID) {
        guard self.requestID == requestID else { return }
        switch event {
        case .requestingModel(let count): mcpPhase = "requestingModel"; mcpModelCalls = count; runDraft?.modelRequested()
        case .correctingCommand: mcpPhase = "correctingCommand"; mcpFormatCorrections += 1
        case .executing: mcpPhase = "executing"; mcpSentCount += 1; skillStep = nil; runDraft?.toolStarted()
        case .completed(let step):
            mcpPhase = "receivedResult"
            mcpSteps.append(step)
            if let catalog = mcpRequestCatalog?.catalog {
                switch step.proposal.action {
                case .callTool(let name, _):
                    if let owner = catalog.owner(ofTool: name) {
                        mcpStepOwners[step.proposal.id] = MCPStepOwner(server: owner.server, target: owner.tool)
                    }
                case .readResource(let uri):
                    if let owner = catalog.owner(ofResource: uri) {
                        mcpStepOwners[step.proposal.id] = MCPStepOwner(server: owner.server, target: owner.uri)
                    }
                }
            }
            runDraft?.addMCP(step, owner: mcpStepOwners[step.proposal.id])
        }
        mcpActivity = "MCP 嘗試呼叫 \(mcpSentCount) 次；結果紀錄 \(mcpSteps.count) 筆；異常 \(mcpSteps.filter(\.isError).count) 筆。"
        updateMCPDiagnostics()
    }

    /// Test-only, fixed enums and counters. Never include proposals, tool
    /// outputs, model text, endpoint, or underlying error descriptions.
    private func updateMCPDiagnostics(failure: String = "none") {
        #if DEBUG
        guard isUITestMode || ProcessInfo.processInfo.arguments.contains("-LiveMCPConversationUITest") else { return }
        mcpDiagnostics = "phase=\(mcpPhase);modelCalls=\(mcpModelCalls);formatCorrections=\(mcpFormatCorrections);attempts=\(mcpSentCount);results=\(mcpSteps.count);toolErrors=\(mcpSteps.filter(\.isError).count);failure=\(failure)"
        #endif
    }

    func newConversation() {
        guard !isSubmitting else { return }
        followUpSend?.cancel(); followUpSend = nil; isSendingFollowUps = false
        if hasFollowUps { followUps.clear() }
        discardPendingAttachments()
        learning.resetConversationPresentation()
        entries = []; conversationID = UUID().uuidString
        replyPreview = nil
        pendingQuote = nil
        quoteSource = nil
        archiveNotice = nil; pendingArchiveSave = nil
        mcpActivity = nil; mcpSteps = []; mcpStepOwners = [:]; mcpSentCount = 0
        mcpUnavailableServers = []; mcpOmitted = 0
        mcpDiagnostics = nil
        profileReceipt = nil
        profileReceiptRequestID = nil
        memoryReceipt = nil
        memoryReceiptRequestID = nil
        memoryForgotRequestID = nil
        chatError = nil; chatNotice = "已開啟新對話；已確認的記憶與技能保留。"
        shownSendBlocker = nil
    }

    private func finish(id: UUID) {
        guard requestID == id else { return }
        retireWebTask()
        if pendingTurn?.requestID == id { pendingTurn = nil }
        runDraft = nil
        requestStartedAt = nil
        requestID = nil
        isSubmitting = false
        isMCPRun = false
        mcpReached = false
        mcpRequestCatalog = nil
        skillStep = nil
        // Files of a request whose reply never reached the conversation have no card.
        for file in requestCreatedFiles { createdFileStore.remove(file) }
        requestCreatedFiles = []
        creatingFile = false
        request = nil
        deadline?.cancel()
        deadline = nil
        chatError = nil
    }

    /// The client each provider's kind chooses: chat/completions with the key
    /// for API-key providers, Responses with the account's token for a sign-in.
    /// Every request it makes lands in the Token usage ledger.
    private static func providerClient(_ repository: ModelSettingsRepository, usage: ModelUsageLedger) -> any ChatModelClient {
        ModelProviderClient(accounts: ModelAccountTokens(repository: repository), usageSink: usage)
    }

    /// Application Support/TokenUsage/<scope>/usage-v1.json, in the conversation archive's scope ("personal", or an
    /// isolated UI test namespace, cleared with it); written out when the app goes to the background.
    private static func liveUsageLedger(arguments: [String] = ProcessInfo.processInfo.arguments) -> ModelUsageLedger {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let location = try? ConversationArchiveStore.location(arguments: arguments)
        let scope = location?.url.deletingLastPathComponent().lastPathComponent ?? "personal"
        let file = support.appendingPathComponent("TokenUsage/" + scope, isDirectory: true).appendingPathComponent("usage-v1.json")
        if location?.reset == true { try? FileManager.default.removeItem(at: file) }
        let ledger = ModelUsageLedger(fileURL: file)
        #if canImport(UIKit)
        _ = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil,
                                                   queue: nil) { _ in try? ledger.flush() }
        #endif
        return ledger
    }

    private static func liveRepository() -> ModelSettingsRepository {
        ModelSettingsRepository(defaults: .standard, credentials: KeychainModelCredentials(service: "io.woowtech.assistant.model-credentials.v1"),
                                providers: ModelProvidersFile.live())
    }

    private static func settingsMessage(_ error: Error) -> String {
        (error as? ModelSettingsError)?.errorDescription ?? "無法讀取或儲存模型設定，請移除設定後重新填寫。"
    }
}

/// Mutable search candidates belong to exactly one MainActor conversation.
/// Captured snapshots are never refreshed from model or remote-tool output.
@MainActor private final class MCPLearningTurn {
    let profile: UserProfileState
    var memory: MemoryToolRun
    let utterance: String
    let generation: UUID

    /// `memory` holds the search a memory chat made before its MCP step, if any.
    init(profile: UserProfileState, memory: MemoryToolRun, utterance: String, generation: UUID) {
        self.profile = profile
        self.memory = memory
        self.utterance = utterance
        self.generation = generation
    }
}

/// The server and its own tool name or resource URI behind one MCP step.
struct MCPStepOwner: Equatable {
    /// The user's name for the server; "" for an unnamed one.
    let server: String
    let target: String
}

/// The MCP connection closed or a server changed between the start of the
/// request and its first MCP command: nothing ran.
private struct MCPChatChanged: Error {
    static let message = "MCP 連線或設定在回覆時變更，已停止；沒有執行任何 MCP 工具。"
}

private struct MCPChatStop: Error {
    let reason: MCPConversationStopReason
    var message: String {
        switch reason {
        case .approvalDenied: return "你已拒絕這次呼叫，MCP 對話已停止；先前的工具結果保留。"
        case .toolError: return "工具回報錯誤，已停止；請檢視工具結果。不會自動重試。"
        case .localCallLimit: return "本次對話的記憶搜尋或修改額度已用完，已停止；先前的結果保留。"
        default: return "已達 MCP 執行限制或偵測到重複呼叫；已收到的工具結果保留。"
        }
    }
}

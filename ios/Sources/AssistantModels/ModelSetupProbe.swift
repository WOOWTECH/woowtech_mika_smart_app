import Foundation

/// How one test call ended (Android ModelSetupViewModel.ProbeOutcome): the
/// model called the test tool, it answered without calling it, or the call failed.
public enum ModelProbeOutcome: Equatable, Sendable {
    case passed
    case noToolCall
    case failed(ModelProbeFailure)
}

/// Why a test call failed, in fixed categories: the provider's own words are
/// never kept or shown (owner, 11/29). Android tells more apart by reading the
/// error body (ModelAccessErrors: not activated, tools unsupported); iOS clients
/// keep only the status, so it reads the status as Android does when the body
/// says nothing it knows (ModelHttp.openAiError).
public enum ModelProbeFailure: Equatable, Sendable {
    /// HTTP 404: the provider has no such model (Android ModelNotFound).
    case notFound
    /// HTTP 5xx, maybe only this model's upstream (Android Server).
    case server(Int)
    /// Another HTTP 4xx or 402: the provider refused this request, often only
    /// this model's route or its credit (Android, WOOWTECH fork: BadResponse
    /// with a status, QuotaExceeded).
    case refused(Int)
    /// HTTP 401 or 403, or an account's sign-in was refused (Android Auth).
    case authentication
    /// HTTP 429, or an account's plan limit (Android RateLimited).
    case rateLimited
    /// No answer within the 20 seconds (Android model_probe_timeout).
    case timeout
    case network
    /// The address, model name or key cannot make a request.
    case configuration
    /// The service asked to redirect; the key never follows one.
    case redirect
    /// The reply could not be read or ended early (Android BadResponse without a status).
    case unreadable
    /// An account's model refused the content.
    case declined
    /// The saved key could not be read; the App reports this before any call.
    case credentials
    /// The network proxy failed on the way (Play ModelError.Proxy): the proxy's problem, not the model's.
    case proxy(ProxyFailure)

    /// The model's own problem, so another model may work: "測試並儲存" tries
    /// the next candidate (Android ProbeOutcome.Failed.modelReason).
    public var modelSide: Bool {
        switch self {
        case .notFound, .server, .refused: return true
        default: return false
        }
    }

    /// The server failed or refused (Android serverSide or refused): when every
    /// candidate tried ends like this the provider is not saved.
    public var serverOrRefused: Bool {
        switch self {
        case .server, .refused: return true
        default: return false
        }
    }

    /// The category of an error a model client threw.
    public init(_ error: Error) {
        if let account = error as? ModelAccountError {
            switch account {
            case .signInExpired, .unauthorized, .planNotEligible, .planNotAllowed: self = .authentication
            case .planLimitReached: self = .rateLimited
            case .contentRefused, .contextTooLong: self = .declined
            }
            return
        }
        guard let error = error as? HTTPChatModelError else { self = .network; return }
        switch error {
        case .invalidConfiguration: self = .configuration
        case .httpStatus(let status):
            switch status {
            case 401, 403: self = .authentication
            case 404: self = .notFound
            case 429: self = .rateLimited
            case 500...599: self = .server(status)
            default: self = .refused(status)
            }
        case .timedOut: self = .timeout
        case .invalidResponse, .incompleteResponse, .truncatedResponse, .responseTooLarge: self = .unreadable
        case .redirectRejected: self = .redirect
        case .consumerTooSlow, .transportFailure: self = .network
        case .proxy(let failure): self = .proxy(failure)
        }
    }
}

/// A candidate that did not pass, and why (Android ModelSetupViewModel.Rejected).
public struct ModelProbeRejection: Equatable, Sendable {
    public let model: String
    /// noToolCall or a failure; never passed.
    public let outcome: ModelProbeOutcome

    public init(model: String, outcome: ModelProbeOutcome) {
        self.model = model; self.outcome = outcome
    }

    var serverOrRefused: Bool {
        if case .failed(let failure) = outcome { return failure.serverOrRefused }
        return false
    }

    var refused: Bool {
        if case .failed(.refused) = outcome { return true }
        return false
    }
}

/// What "測試並儲存" needs to know about the provider being added (Android AddForm).
public struct ModelSetupRequest: Sendable {
    /// A test call's request to one model: the address, the key rule and a
    /// fresh session header value, as a task sends them.
    public let configuration: @Sendable (String) -> ModelConfiguration
    public let apiKey: String
    /// Android AddForm.typedModel: only this model is tried, whatever the list
    /// says; empty tries the likeliest listed ones.
    public let typed: String
    /// Android AddForm.familyTokens: the provider's own models go first.
    public let familyTokens: [String]
    /// Android AddForm.isCustom: with nothing listed, a typed model that is not
    /// found more likely means a wrong address or interface.
    public let custom: Bool

    public init(configuration: @escaping @Sendable (String) -> ModelConfiguration, apiKey: String, typed: String,
                familyTokens: [String], custom: Bool) {
        self.configuration = configuration; self.apiKey = apiKey
        self.typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        self.familyTokens = familyTokens; self.custom = custom
    }
}

/// Why "測試並儲存" saved nothing (Android ListState.Failed).
public enum ModelSetupBlock: Equatable, Sendable {
    /// The models could not be listed, and no model was typed.
    case list(AccountModelList.Failure)
    /// A test call failed for a reason that is not the model's own, or every
    /// candidate tried failed on the server side or was refused (`tried`
    /// names them when there were several and one was refused).
    /// `listMissing`: a typed model was not found and nothing was listed.
    case model(String, ModelProbeFailure, listMissing: Bool, tried: [String])
}

/// What "測試並儲存" saves (Android ProviderStore.connect after testAndSave).
public struct ModelSetupSave: Equatable, Sendable {
    /// The provider's list as just read; empty when it lists none.
    public let models: [ListedModel]
    /// The model that called the test tool; it becomes the main model while none is chosen.
    public let main: String?
    /// The models that answered a test call (Android connect's verified).
    public let verified: Set<String>
    /// The typed model when the list does not have it (Android connect's typed).
    public let typed: String?
    /// The candidates tried before `main`, or all that were tried when none passed.
    public let rejected: [ModelProbeRejection]

    public init(models: [ListedModel], main: String?, verified: Set<String>, typed: String?, rejected: [ModelProbeRejection]) {
        self.models = models; self.main = main; self.verified = verified; self.typed = typed; self.rejected = rejected
    }

    /// Android noneUsable: the provider is saved without a main model; the
    /// model picked for it is tried first (pickToProbe).
    public var noneUsable: Bool { main == nil && !rejected.isEmpty }

    /// Android model_probe_no_tools: the typed model answered without calling
    /// the tool, so it is saved but not made the main model.
    public var typedWithoutTools: Bool { main == nil && rejected.isEmpty && !verified.isEmpty }
}

/// How "測試並儲存" ended (Android testAndSave).
public enum ModelSetupResult: Equatable, Sendable {
    /// Nothing is saved; `expandManual` opens 「手動填寫模型名」.
    case blocked(ModelSetupBlock, expandManual: Bool)
    /// No models were listed and none was typed: ask for a model name (Android AddForm.noList).
    case noList
    case saved(ModelSetupSave)
}

/// "測試並儲存" as Android does it (ModelSetupViewModel.testAndSave, probe and
/// probeModel; ProviderStore.probe): list the models, then ask the likeliest
/// ones (ModelCandidates) to call a test tool, at most three, 20 seconds each.
///
/// iOS has no native tool calls: tasks offer a tool as one JSON command the
/// whole reply consists of (MCPConversationRunner). So the test call offers
/// get_time that way and passes only when the reply is that command (the App
/// checks it with MCPConversationEntry.command(in:)): a pass means the model
/// works with the format tasks use. As on Android, chat/completions and
/// Responses get no reply limit (a reasoning model cut short would fail the
/// test), and Messages and generateContent, which count thinking in theirs,
/// get room for one tool call after it. Test calls are not metered.
public enum ModelSetupProbe {
    /// Android PROBE_TIMEOUT_MS.
    public static let timeoutSeconds = 20
    /// Android PROBE_CANDIDATES: the first one tried and two more after it.
    public static let maximumCandidates = 3
    /// Android PROBE_MAX_TOKENS, for the interfaces that need a reply limit.
    public static let replyLimit = 1024
    /// The test tool's command, exactly as a passing reply holds it.
    public static let command = #"{"action":"call_tool","name":"get_time","arguments":{}}"#

    /// Android PROBE_SYSTEM and PROBE_TEXT, with PROBE_TOOL ("get_time",
    /// "Returns the current time.", no arguments) offered as tasks offer tools.
    public static let messages = [
        ModelMessage(role: "system", content: """
        This is a connection test. Call the get_time tool now. Do not answer with text.
        Tools: get_time (Returns the current time. It takes no arguments.)
        To call a tool, reply with exactly one JSON object and nothing else:
        \(command)
        """),
        ModelMessage(role: "user", content: "What time is it? Use the get_time tool."),
    ]

    /// Android buildModel's reply limit: only Messages (where one is required)
    /// and generateContent get one.
    static func limited(_ configuration: ModelConfiguration) -> ModelConfiguration {
        switch configuration.api {
        case .anthropicMessages, .geminiGenerateContent: return configuration.withMaxOutputTokens(replyLimit)
        case .chatCompletions, .responses: return configuration
        }
    }

    /// Whether a command (the reply without its code fence) calls the test tool.
    public static func callsTestTool(_ command: String) -> Bool {
        guard let fields = try? RawCommandEnvelope.fields(in: command),
              let action = fields["action"].flatMap(decodedString), let name = fields["name"].flatMap(decodedString) else { return false }
        return action == "call_tool" && name == "get_time"
    }

    private static func decodedString(_ raw: String) -> String? {
        try? JSONDecoder().decode(String.self, from: Data(raw.utf8))
    }

    /// One test call (Android probeModel). `accepts` says whether the reply is
    /// the test tool's command. Throws only when cancelled.
    public static func probe(configuration: ModelConfiguration, apiKey: String, client: any ChatModelClient,
                             accepts: @escaping @Sendable (String) -> Bool,
                             timeoutNanoseconds: UInt64 = UInt64(timeoutSeconds) * 1_000_000_000) async throws -> ModelProbeOutcome {
        let messages = Self.messages, configuration = limited(configuration)
        do {
            let reply = try await ModelProbeDeadline.run(nanoseconds: timeoutNanoseconds) {
                // Not usage: Android does not meter its test call either.
                try await ModelUsageScope.$metered.withValue(false) {
                    try await client.complete(messages: messages, configuration: configuration, apiKey: apiKey)
                }
            }
            try Task.checkCancellation()
            return accepts(reply) ? .passed : .noToolCall
        } catch is ModelProbeDeadline.Expired {
            return .failed(.timeout)
        } catch {
            // Only this task's own cancellation ends the test; a client's stray one is a failed connection.
            try Task.checkCancellation()
            return .failed(ModelProbeFailure(error))
        }
    }

    /// "測試並儲存" (Android testAndSave with probe). `lister` lists the
    /// provider's models; AccountModelList.Failure.notSupported means it has no
    /// list. Throws only when cancelled.
    public static func run(_ request: ModelSetupRequest, client: any ChatModelClient,
                           lister: @Sendable () async throws -> [ListedModel],
                           accepts: @escaping @Sendable (String) -> Bool,
                           timeoutNanoseconds: UInt64 = UInt64(timeoutSeconds) * 1_000_000_000) async throws -> ModelSetupResult {
        func probe(_ model: String) async throws -> ModelProbeOutcome {
            try await Self.probe(configuration: request.configuration(model), apiKey: request.apiKey, client: client,
                                 accepts: accepts, timeoutNanoseconds: timeoutNanoseconds)
        }
        var models: [ListedModel] = []
        do {
            models = try await lister()
        } catch {
            try Task.checkCancellation()
            let failure = error as? AccountModelList.Failure ?? .network
            // Some services only have a list that does not work: a typed name can still connect.
            if failure != .notSupported && request.typed.isEmpty { return .blocked(.list(failure), expandManual: true) }
        }
        try Task.checkCancellation()
        // No list: maybe the provider has none, maybe the address or interface is wrong.
        if models.isEmpty && request.typed.isEmpty { return .noList }
        // A typed model: only it is tried; the list, if any, is saved all the same.
        if !request.typed.isEmpty {
            let typed = request.typed
            let listed = models.contains { $0.id == typed }
            switch try await probe(typed) {
            case .failed(let failure):
                return .blocked(.model(typed, failure, listMissing: models.isEmpty && request.custom, tried: []), expandManual: false)
            case .passed:
                return .saved(ModelSetupSave(models: models, main: typed, verified: [typed], typed: listed ? nil : typed, rejected: []))
            case .noToolCall:
                return .saved(ModelSetupSave(models: models, main: nil, verified: [typed], typed: listed ? nil : typed, rejected: []))
            }
        }
        // No candidate at all (everything looks like embeddings, speech…): the first model still gets its try.
        var order = ModelCandidates.ranked(models, familyTokens: request.familyTokens)
        if order.isEmpty, let first = ModelCandidates.fallback(models) { order = [first] }
        var rejected: [ModelProbeRejection] = []
        // The first server error or refusal: until a model passes, the key is not proven.
        var firstServerSide: (model: String, failure: ModelProbeFailure)?
        tries: for (index, model) in order.prefix(maximumCandidates).enumerated() {
            let outcome = try await probe(model)
            switch outcome {
            case .passed:
                return .saved(ModelSetupSave(models: models, main: model, verified: [model], typed: nil, rejected: rejected))
            case .noToolCall:
                rejected.append(ModelProbeRejection(model: model, outcome: outcome))
            case .failed(let failure) where failure.modelSide:
                rejected.append(ModelProbeRejection(model: model, outcome: outcome))
                if failure.serverOrRefused && firstServerSide == nil { firstServerSide = (model, failure) }
            case .failed(let failure):
                // The key, the network or the address: on the first try, or after only server errors, nothing is saved.
                if firstServerSide != nil || index == 0 {
                    return .blocked(.model(model, failure, listMissing: false, tried: []), expandManual: false)
                }
                rejected.append(ModelProbeRejection(model: model, outcome: outcome))
                break tries
            }
        }
        // Every model tried failed on the server side or was refused: likely the whole
        // provider, so nothing is saved. With a refusal, the person types a model that works.
        if let first = firstServerSide, !rejected.isEmpty, rejected.allSatisfy(\.serverOrRefused) {
            let refused = rejected.contains(where: \.refused)
            let tried = refused && rejected.count > 1 ? rejected.map(\.model) : []
            return .blocked(.model(first.model, first.failure, listMissing: false, tried: tried), expandManual: refused)
        }
        return .saved(ModelSetupSave(models: models, main: nil, verified: [], typed: nil, rejected: rejected))
    }
}

/// Races an operation against a deadline without waiting for an operation
/// that ignores cancellation, like ModelConnectionCheck's timer.
enum ModelProbeDeadline {
    struct Expired: Error {}

    static func run(nanoseconds: UInt64, _ operation: @escaping @Sendable () async throws -> String) async throws -> String {
        let race = Race()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                race.start(continuation, nanoseconds: nanoseconds, operation: operation)
            }
        } onCancel: {
            race.finish(.failure(CancellationError()))
        }
    }

    private final class Race: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<String, Error>?
        private var tasks: [Task<Void, Never>] = []
        private var finished = false

        func start(_ continuation: CheckedContinuation<String, Error>, nanoseconds: UInt64,
                   operation: @escaping @Sendable () async throws -> String) {
            lock.lock()
            guard !finished else {
                lock.unlock()
                continuation.resume(throwing: CancellationError())
                return
            }
            self.continuation = continuation
            lock.unlock()
            let work = Task { [self] in
                do { finish(.success(try await operation())) } catch { finish(.failure(error)) }
            }
            let timer = Task { [self] in
                do { try await Task.sleep(nanoseconds: nanoseconds) } catch { return }
                finish(.failure(Expired()))
            }
            lock.lock()
            let late = finished
            if !late { tasks = [work, timer] }
            lock.unlock()
            if late { work.cancel(); timer.cancel() }
        }

        func finish(_ result: Result<String, Error>) {
            lock.lock()
            guard !finished else { lock.unlock(); return }
            finished = true
            let continuation = self.continuation, tasks = self.tasks
            self.continuation = nil; self.tasks = []
            lock.unlock()
            tasks.forEach { $0.cancel() }
            continuation?.resume(with: result)
        }
    }
}

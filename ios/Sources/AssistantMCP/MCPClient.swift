import AssistantModels
import Foundation

/// How a client authorizes its requests: "Authorization: Bearer <token>" on every request.
public enum MCPCredential: Sendable {
    /// A fixed access token, like the Play build's.
    case bearer(String)
    /// An OAuth sign-in (MCPOAuth): the provider's current token, refreshed
    /// before it expires and once after the server refused it.
    case oauth(any MCPAccessTokenProviding)
}

/// Gives an OAuth sign-in's access token (ModelAccountTokenGate, MCPOAuth.tokenGate).
/// `rejected` is a token the server just refused with HTTP 401: the provider then
/// refreshes, unless the saved token is already another one. A sign-in that ran
/// out throws MCPError.signInRequired.
public protocol MCPAccessTokenProviding: Sendable {
    func accessToken(rejected: String?) async throws -> String
}

/// A foreground Streamable HTTP client. It starts no server, discovers no URLs,
/// performs no automatic retries, and persists no endpoint/session/arguments.
/// The one exception: an OAuth token the server refused with 401 is refreshed and
/// the refused request sent once more, since the server ran none of it.
/// The 2024-11-05 version is accepted over this transport. With `.legacySSE` (b15,
/// Android's SSE transport) the server's event stream names the address requests are
/// POSTed to, on the same host (MCPLegacySSEChannel). Sampling, elicitation and
/// unsolicited server requests are not enabled.
public actor MCPClient {
    private let endpoint: URL
    /// Sent as "Authorization: Bearer <token>" on every request, like the Play
    /// build's access token or an OAuth sign-in's. Never logged, never part of an error.
    private let credential: MCPCredential?
    private let transport: MCPHTTPTransport
    private let timeout: Duration
    private let kind: MCPTransportKind
    private let channelConfiguration: URLSessionConfiguration
    private let channelLimits: MCPLegacySSEChannel.Limits
    /// The legacy SSE session: its event stream and POST address.
    private var channel: MCPLegacySSEChannel?
    private var streamEnded: (@Sendable () -> Void)?
    private var server: MCPServerInfo?
    private var sessionID: String?
    private var nextID = 0
    private var inFlight = false
    private var cancelOperation: (@Sendable () -> Void)?
    static let maximumPages = 32
    static let maximumItems = 10_000

    public init(endpoint: URL, token: String? = nil) {
        self.init(endpoint: endpoint, credential: token.map(MCPCredential.bearer))
    }

    public init(endpoint: URL, credential: MCPCredential?, transport kind: MCPTransportKind = .streamableHTTP) {
        self.endpoint = endpoint
        self.credential = credential
        transport = MCPHTTPTransport(configuration: .ephemeral)
        timeout = .seconds(60)
        self.kind = kind
        channelConfiguration = .ephemeral
        channelLimits = MCPLegacySSEChannel.Limits()
    }

    // Injection is internal so production clients always use an ephemeral session.
    init(endpoint: URL, configuration: URLSessionConfiguration, timeout: Duration = .seconds(60), token: String? = nil) {
        self.init(endpoint: endpoint, configuration: configuration, timeout: timeout, credential: token.map(MCPCredential.bearer))
    }

    init(endpoint: URL, configuration: URLSessionConfiguration, timeout: Duration = .seconds(60), credential: MCPCredential?,
         transport kind: MCPTransportKind = .streamableHTTP,
         channelLimits: MCPLegacySSEChannel.Limits = MCPLegacySSEChannel.Limits()) {
        self.endpoint = endpoint
        self.credential = credential
        transport = MCPHTTPTransport(configuration: configuration)
        self.timeout = max(.milliseconds(1), min(timeout, .seconds(60)))
        self.kind = kind
        channelConfiguration = configuration
        self.channelLimits = channelLimits
    }

    deinit { channel?.close() }

    public func initialize() async throws -> MCPServerInfo {
        guard !Task.isCancelled else { throw MCPError.cancelled }
        // An SSE session lasts as long as its stream.
        if !inFlight, let server = server, kind == .streamableHTTP || channel?.isOpen == true { return server }
        return try await perform { deadline in try await self.initializeSession(deadline: deadline) }
    }

    /// b15: `handler` runs when an SSE server's event stream ends by itself (the server restarted, the network
    /// dropped). That session is over; the next initialize connects again, as Android connects for each task.
    public func observeStreamEnd(_ handler: @escaping @Sendable () -> Void) { streamEnded = handler }

    public func listTools() async throws -> [MCPTool] {
        try await perform { deadline in
            let values = try await self.catalog("tools", deadline: deadline)
            return try values.map { value in
                guard let name = value["name"]?.stringValue, !name.isEmpty,
                      case .object? = value["inputSchema"], let schema = value["inputSchema"] else {
                    throw MCPError.invalidResponse
                }
                if let description = value["description"], description != .null,
                   description.stringValue == nil { throw MCPError.invalidResponse }
                // b17: the hints classify the tool (MCPToolRisk); they never authorize a call.
                return MCPTool(name: name, description: value["description"]?.stringValue, inputSchema: schema,
                               annotations: MCPToolAnnotations(value["annotations"]))
            }
        }
    }

    /// The caller must independently audit this allowlist. Server annotations
    /// (including readOnlyHint), model output and tool names are not authorization.
    /// No client can guarantee that an allowlisted server tool is actually read-only.
    public func callReadOnlyTool(name: String, arguments: JSONValue, allowlist: Set<String>) async throws -> JSONValue {
        guard allowlist.contains(name) else { throw MCPError.toolNotAllowed }
        return try await callAuthorizedTool(name: name, arguments: arguments)
    }

    /// Single invocation for trusted host integrations; the host decides what
    /// may run. MCPConversationRunner calls only the tools the user selected,
    /// without a per-call approval, like the Play build. Tool annotations do not
    /// widen that selection. Never retries a call.
    public func callAuthorizedTool(name: String, arguments: JSONValue) async throws -> JSONValue {
        guard !name.isEmpty, case .object = arguments else { throw MCPError.invalidRequest }
        return try await perform { deadline in
            try await self.requireCapability("tools")
            let reply = try await self.request("tools/call", params: .object([
                "name": .string(name), "arguments": arguments
            ]), deadline: deadline)
            guard let result = reply.result else { throw MCPError.invalidResponse }
            // Preserve content, structuredContent and isError. Tool errors are
            // application results; never convert their text into logged errors.
            return result
        }
    }

    public func listResources() async throws -> [MCPResource] {
        try await perform { deadline in
            let values = try await self.catalog("resources", deadline: deadline)
            return try values.map { value in
                guard let name = value["name"]?.stringValue, let uri = value["uri"]?.stringValue,
                      !name.isEmpty, !uri.isEmpty else { throw MCPError.invalidResponse }
                return MCPResource(uri: uri, name: name, mimeType: value["mimeType"]?.stringValue)
            }
        }
    }

    public func listPrompts() async throws -> [MCPPrompt] {
        try await perform { deadline in
            let values = try await self.catalog("prompts", deadline: deadline)
            return try values.map { value in
                guard let name = value["name"]?.stringValue, !name.isEmpty else { throw MCPError.invalidResponse }
                return MCPPrompt(name: name, description: value["description"]?.stringValue, arguments: value["arguments"])
            }
        }
    }

    public func listResourceTemplates() async throws -> [MCPResourceTemplate] {
        try await perform { deadline in
            let values = try await self.catalog("resourceTemplates", capability: "resources",
                                                method: "resources/templates/list", deadline: deadline)
            return try values.map { value in
                guard let name = value["name"]?.stringValue, let uri = value["uriTemplate"]?.stringValue,
                      !name.isEmpty, !uri.isEmpty else { throw MCPError.invalidResponse }
                return MCPResourceTemplate(uriTemplate: uri, name: name, mimeType: value["mimeType"]?.stringValue)
            }
        }
    }

    public func readResource(uri: String) async throws -> JSONValue {
        guard !uri.isEmpty else { throw MCPError.invalidRequest }
        return try await perform { deadline in
            try await self.requireCapability("resources")
            let reply = try await self.request("resources/read", params: .object(["uri": .string(uri)]), deadline: deadline)
            guard let result = reply.result, case .array? = result["contents"] else { throw MCPError.invalidResponse }
            return result
        }
    }

    public func ping() async throws {
        try await perform { deadline in try await self.performPing(deadline: deadline) }
    }

    private func performPing(deadline: ContinuousClock.Instant) async throws {
        guard server != nil else { throw MCPError.notInitialized }
        let reply = try await request("ping", params: nil, deadline: deadline)
        guard case .object? = reply.result else { throw MCPError.invalidResponse }
    }

    /// Cancels local HTTP work. Cancellation does not promise remote tool rollback.
    /// No cancellation POST/retry is sent after a timeout or caller cancellation.
    /// An SSE session ends with its stream; the next initialize connects again.
    public func cancel() {
        cancelOperation?()
        if kind == .legacySSE { closeChannel(); server = nil }
    }

    private func perform<T: Sendable>(_ body: @escaping @Sendable (ContinuousClock.Instant) async throws -> T) async throws -> T {
        guard !Task.isCancelled else { throw MCPError.cancelled }
        guard !inFlight else { throw MCPError.busy }
        // HTTPS, or HTTP to a local address (the app lets a server do that only when it allows it, b16).
        guard let parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: true),
              ModelTransportPolicy.allowsScheme(of: endpoint), let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.fragment == nil,
              parts.port.map({ (1...65535).contains($0) }) ?? true else { throw MCPError.invalidEndpoint }
        inFlight = true
        let deadline = ContinuousClock.now.advanced(by: timeout)
        let worker = Task {
            try Task.checkCancellation()
            let result = try await body(deadline)
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw MCPError.timedOut }
            return result
        }
        cancelOperation = { worker.cancel() }
        defer { inFlight = false; cancelOperation = nil }
        do {
            return try await withTaskCancellationHandler {
                return try await worker.value
            } onCancel: { worker.cancel() }
        } catch {
            let safe = MCPError.sanitized(error)
            // Expired sessions require explicit reinitialization; never replay a tool.
            if safe == .httpStatus(statusCode: 404), sessionID != nil { server = nil; sessionID = nil }
            throw safe
        }
    }

    private func initializeSession(deadline: ContinuousClock.Instant) async throws -> MCPServerInfo {
        sessionID = nil
        server = nil
        do {
            // Android LegacySseMcpEndpoint: the stream and its endpoint first, then the 2024-11-05 handshake.
            if kind == .legacySSE { try await openChannel(deadline: deadline) }
            let reply = try await request("initialize", params: .object([
                "protocolVersion": .string(kind == .legacySSE ? "2024-11-05" : "2025-03-26"), "capabilities": .object([:]),
                "clientInfo": .object(["name": .string("WoowAssistant-iOS"), "version": .string("0.1")])
            ]), deadline: deadline)
            guard let result = reply.result, let version = result["protocolVersion"]?.stringValue,
                  case .object(let capabilities)? = result["capabilities"],
                  result["serverInfo"]?["name"]?.stringValue != nil,
                  result["serverInfo"]?["version"]?.stringValue != nil else { throw MCPError.invalidResponse }
            guard ["2024-11-05", "2025-03-26", "2025-06-18"].contains(version) else { throw MCPError.unsupportedVersion }
            guard capabilities.values.allSatisfy({ if case .object = $0 { return true }; return false }) else {
                throw MCPError.invalidResponse
            }
            let info = MCPServerInfo(protocolVersion: version, capabilities: Set(capabilities.keys))
            sessionID = reply.sessionID
            // Store provisional state only inside the serialized operation so the
            // notification receives the negotiated headers. Failure clears it.
            server = info
            _ = try await request("notifications/initialized", params: nil, notification: true, deadline: deadline)
            return info
        } catch { server = nil; sessionID = nil; closeChannel(); throw error }
    }

    /// b15: opens the SSE stream, refreshing an OAuth sign-in once after a 401 like any request.
    private func openChannel(deadline: ContinuousClock.Instant) async throws {
        closeChannel()
        channel = try await authorized { token in
            let next = MCPLegacySSEChannel(configuration: self.channelConfiguration, limits: self.channelLimits) { [weak self] ended in
                Task { await self?.channelEnded(ended) }
            }
            do { try await next.open(self.endpoint, token: token, deadline: deadline) }
            catch { next.close(); throw error }
            return next
        }
    }

    private func channelEnded(_ ended: MCPLegacySSEChannel) {
        ended.close()
        guard channel === ended else { return }
        channel = nil
        server = nil
        streamEnded?()
    }

    private func closeChannel() {
        channel?.close()
        channel = nil
    }

    private func requireCapability(_ name: String) throws {
        guard let server = server else { throw MCPError.notInitialized }
        guard server.capabilities.contains(name) else { throw MCPError.capabilityUnavailable }
    }

    private func catalog(_ collection: String, capability: String? = nil, method: String? = nil,
                         deadline: ContinuousClock.Instant) async throws -> [JSONValue] {
        guard let server = server else { throw MCPError.notInitialized }
        guard server.capabilities.contains(capability ?? collection) else { return [] }
        var values: [JSONValue] = []
        var cursor: String?
        var seen = Set<String>()
        var bytes = 0
        for _ in 0..<Self.maximumPages {
            let params = cursor.map { JSONValue.object(["cursor": .string($0)]) } ?? .object([:])
            let reply = try await request(method ?? collection + "/list", params: params, deadline: deadline)
            bytes += reply.byteCount
            guard bytes <= MCPHTTPTransport.maximumResponseBytes else { throw MCPError.responseTooLarge }
            guard let result = reply.result, case .array(let page)? = result[collection] else { throw MCPError.invalidResponse }
            guard values.count + page.count <= Self.maximumItems else { throw MCPError.paginationLimit }
            values.append(contentsOf: page)
            guard let next = result["nextCursor"], next != .null else { return values }
            guard let nextCursor = next.stringValue, !nextCursor.isEmpty else { throw MCPError.invalidResponse }
            guard seen.insert(nextCursor).inserted else { throw MCPError.paginationLimit }
            cursor = nextCursor
        }
        throw MCPError.paginationLimit
    }

    private func request(_ method: String, params: JSONValue?, notification: Bool = false,
                         deadline: ContinuousClock.Instant) async throws -> MCPHTTPReply {
        try Task.checkCancellation()
        var body: [String: JSONValue] = ["jsonrpc": .string("2.0"), "method": .string(method)]
        if let params = params { body["params"] = params }
        var id: String?
        if !notification { nextID += 1; id = String(nextID); body["id"] = .string(String(nextID)) }
        let data: Data
        do { data = try JSONEncoder().encode(JSONValue.object(body)) }
        catch { throw MCPError.invalidRequest }
        guard data.count <= MCPHTTPTransport.maximumResponseBytes else { throw MCPError.invalidRequest }
        let reply = try await authorized { token in try await self.send(data, expectedID: id, token: token, deadline: deadline) }
        if method != "initialize", let received = reply.sessionID, received != sessionID { throw MCPError.invalidResponse }
        return reply
    }

    /// Runs `attempt` with the current token. A 401 refused the token before the server handled anything, so an
    /// OAuth sign-in is refreshed and `attempt` runs once more; a second 401 needs a new sign-in.
    /// TODO: step-up authorization. A 403 insufficient_scope (a token without a scope the
    /// server now wants) stays an HTTP 403; a new sign-in does not ask for that scope yet.
    private func authorized<T: Sendable>(_ attempt: (String?) async throws -> T) async throws -> T {
        let token = try await accessToken(rejected: nil)
        do {
            return try await attempt(token)
        } catch let refused as MCPAuthorizationFailure {
            guard refused.status == 401, case .oauth? = credential else {
                // A server that names its OAuth sign-in wants one instead of a fixed token or none.
                if refused.status == 401, refused.challenge?.resourceMetadata != nil { throw MCPError.signInRequired }
                throw MCPError.sanitized(refused)
            }
            let refreshed = try await accessToken(rejected: token)
            do { return try await attempt(refreshed) }
            catch let again as MCPAuthorizationFailure {
                throw again.status == 401 ? MCPError.signInRequired : MCPError.sanitized(again)
            }
        }
    }

    private func send(_ body: Data, expectedID: String?, token: String?,
                      deadline: ContinuousClock.Instant) async throws -> MCPHTTPReply {
        try Task.checkCancellation()
        if kind == .legacySSE {
            // b15: POSTed to the stream's endpoint; no session or version header (2024-11-05).
            guard let channel else { throw MCPError.transportFailure }
            return try await channel.send(body, expectedID: expectedID, token: token, deadline: deadline)
        }
        let remaining = ContinuousClock.now.duration(to: deadline)
        guard remaining > .zero else { throw MCPError.timedOut }
        let seconds = Double(remaining.components.seconds) + Double(remaining.components.attoseconds) / 1e18
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: min(60, seconds))
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("WoowAssistant/0.1", forHTTPHeaderField: "User-Agent")
        request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id")
        request.setValue(server?.protocolVersion, forHTTPHeaderField: "MCP-Protocol-Version")
        // Redirects are refused (MCPRejectRedirects), so the token only ever goes to this endpoint.
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        request.httpBody = body
        return try await transport.send(request, expectedID: expectedID, deadline: deadline)
    }

    /// The token for one request; nil without a credential.
    private func accessToken(rejected: String?) async throws -> String? {
        switch credential {
        case .bearer(let token)?: return token
        case .oauth(let tokens)?:
            let token: String
            do { token = try await tokens.accessToken(rejected: rejected) }
            catch { throw MCPError.sanitized(error) }
            // Like a fixed token: one line of visible ASCII, so the header can never be split.
            guard !token.isEmpty, token.utf8.allSatisfy({ (0x21...0x7e).contains($0) }) else { throw MCPError.signInRequired }
            return token
        case nil: return nil
        }
    }
}

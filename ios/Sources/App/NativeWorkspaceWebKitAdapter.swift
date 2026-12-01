import AssistantPersistence
import Foundation
import WebKit

/// Candidate callback boundary only. No production call site, renderer injection,
/// credentials, route dispatch or advertised request/cancel capabilities.
/// The random endpoint and native Receiver are not the woowWorkspace facade or
/// its wire encoder. The default receiver refuses every undispatched message.
/// The owner must forward lifecycle hooks BEFORE changing selection or allowing
/// navigation. A terminated content process can only be invalidated on notification.
@MainActor
final class NativeWorkspaceWebKitAdapter {
    /// Evidence supplied by native verification, never decoded from a JS message.
    /// The registry's nativeVerified marker alone is NOT a verified server profile.
    struct VerifiedServerProfile {
        let serviceID: UUID
        let profileID: UUID
        let origin: BotServiceOrigin
        let identifier: String
    }

    struct Message {
        let envelope: NativeWorkspaceEnvelope
        let hello: NativeWorkspaceHello?
    }

    typealias Completion = @MainActor (Result<[String: Any], NativeWorkspaceError>) -> Void
    typealias Cancellation = @MainActor () -> Void
    typealias Receiver = @MainActor (Message, @escaping Completion) -> Cancellation?

    struct PreparedDocument {
        let webView: WKWebView
        let adapter: NativeWorkspaceWebKitAdapter
    }

    /// Preload owns construction: url == nil alone cannot prove an existing view
    /// has never hosted a document. No scripts, credentials or facade are injected.
    static func prepare(configuration: WKWebViewConfiguration,
                        verifiedServerProfile: VerifiedServerProfile?,
                        selectedService: @escaping @MainActor () -> BotServiceRecord?,
                        receiver: @escaping Receiver = { _, reply in
                            reply(.failure(.unsupportedOperation)); return nil
                        }) throws -> PreparedDocument? {
        guard verifiedServerProfile != nil else { return nil }
        // This inactive candidate has no audio lease or capture permission owner.
        // Even a permissive supplied configuration must not enable autoplay.
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        let webView = WKWebView(frame: .zero, configuration: configuration)
        guard let adapter = try NativeWorkspaceWebKitAdapter(webView: webView, preload: true,
            verifiedServerProfile: verifiedServerProfile, selectedService: selectedService, receiver: receiver) else { return nil }
        return PreparedDocument(webView: webView, adapter: adapter)
    }

    /// A fresh name per document prevents late messages addressed to an old
    /// registration from entering a replacement generation in the same WKWebView.
    /// This is an internal candidate endpoint, not a renderer bootstrap contract.
    let handlerName = "woowNativeWorkspaceCandidate_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
    private(set) var isRegistered = false
    private(set) var generation: UInt64 = 0
    var pendingCount: Int { pending.count }

    private weak var webView: WKWebView?
    private weak var controller: WKUserContentController?
    private let webViewID = UUID()
    private let verified: VerifiedServerProfile
    private let selectedService: @MainActor () -> BotServiceRecord?
    private let receiver: Receiver
    private var context: NativeWorkspaceContext?
    private var pending: [UUID: PendingReply] = [:]
    private var ended = false
    private enum Phase: Equatable { case loaded, prepared, starting, provisional, committed }
    private var phase: Phase
    private var initialNavigation: WKNavigation?
    private var initialURL: URL?
    private var initialPolicyAllowed = false
    private var initialStarted = false
    private var waitingHello: (id: UUID, envelope: NativeWorkspaceEnvelope)?

    /// Install only after the document has loaded, with native verification for
    /// the currently selected service/profile. No verification means no handler.
    /// Each instance is single-use; navigation never automatically re-enables it.
    /// A failed hello (including its deadline) ends this instance and removes its
    /// handler. Recovery requires native installation of a fresh adapter, which
    /// rechecks the document and verified selection; JS cannot reset the context.
    convenience init?(webView: WKWebView, verifiedServerProfile: VerifiedServerProfile?,
          selectedService: @escaping @MainActor () -> BotServiceRecord?,
          receiver: @escaping Receiver = { _, reply in
              reply(.failure(.unsupportedOperation)); return nil
          }) throws {
        try self.init(webView: webView, preload: false, verifiedServerProfile: verifiedServerProfile,
                      selectedService: selectedService, receiver: receiver)
    }

    private init?(webView: WKWebView, preload: Bool, verifiedServerProfile: VerifiedServerProfile?,
                  selectedService: @escaping @MainActor () -> BotServiceRecord?, receiver: @escaping Receiver) throws {
        guard let verified = verifiedServerProfile else { return nil }
        guard verified.identifier == NativeWorkspaceProtocolProfile.core else {
            throw NativeWorkspaceError.unsupportedRoutePolicy
        }
        guard !verified.origin.insecureLAN, verified.origin.url.scheme == "https" else {
            throw NativeWorkspaceError.untrustedFrame
        }
        guard let selected = selectedService(), Self.matches(selected, verified) else {
            throw NativeWorkspaceError.sessionEnded
        }
        guard preload || (!webView.isLoading && webView.url.map(verified.origin.allows) == true) else {
            throw NativeWorkspaceError.untrustedFrame
        }
        self.webView = webView; controller = webView.configuration.userContentController
        self.verified = verified; self.selectedService = selectedService; self.receiver = receiver
        phase = preload ? .prepared : .loaded
        if !preload { context = try makeContext() }
        webView.configuration.userContentController.addScriptMessageHandler(
            Handler(owner: self), contentWorld: .page, name: handlerName)
        isRegistered = true
    }

    /// Install documentStart scripts before this call. The native loader must
    /// synchronously return the WKNavigation from its one load of the given URL.
    /// Reuse, redirects and subsequent documents require a NEW PreparedDocument.
    @discardableResult
    func beginInitialNavigation(to url: URL, load: () -> WKNavigation?) throws -> WKNavigation {
        guard !ended, phase == .prepared, let webView, !webView.isLoading, webView.url == nil,
              verified.origin.allows(url) else {
            invalidate(.staleContext); throw NativeWorkspaceError.staleContext
        }
        _ = try selectedRecord()
        initialURL = url; phase = .starting
        guard let navigation = load(), !ended else {
            invalidate(.networkFailure); throw NativeWorkspaceError.networkFailure
        }
        initialNavigation = navigation; phase = .provisional
        return navigation
    }

    /// Required before programmatic load/reload/back/forward, even for same-origin
    /// navigation. The existing navigation delegate remains owned by its session.
    func willStartNavigation(in webView: WKWebView) {
        guard webView === self.webView else { return }
        invalidate(.staleContext)
    }

    /// Forward before decisionHandler(.allow), including JS-initiated navigation.
    /// An iframe or a new window must not tear down the selected main document.
    func willAllowNavigation(in webView: WKWebView, action: WKNavigationAction) {
        guard webView === self.webView, action.targetFrame?.isMainFrame == true else { return }
        if !ended, (phase == .starting || phase == .provisional), !initialPolicyAllowed,
           action.request.url == initialURL {
            initialPolicyAllowed = true
            return
        }
        willStartNavigation(in: webView)
    }

    /// Also forward didStartProvisionalNavigation as a fail-closed backstop.
    func didStartProvisionalNavigation(in webView: WKWebView) { willStartNavigation(in: webView) }

    /// Preload hooks must carry WebKit's actual navigation identity, not a URL
    /// or a generation supplied by JS. The no-identity hook above stays closed.
    func didStartProvisionalNavigation(in webView: WKWebView, navigation: WKNavigation?) {
        guard webView === self.webView, !ended else { return }
        guard phase == .provisional, let expected = initialNavigation, navigation === expected,
              initialPolicyAllowed, !initialStarted else { invalidate(.staleContext); return }
        initialStarted = true
    }

    func didCommit(in webView: WKWebView, navigation: WKNavigation?) {
        guard webView === self.webView, !ended else { return }
        guard phase == .provisional, let expected = initialNavigation, navigation === expected,
              initialStarted, initialPolicyAllowed, webView.url == initialURL,
              webView.url.map(verified.origin.allows) == true else { invalidate(.staleContext); return }
        do {
            _ = try selectedRecord()
            context = try makeContext(); phase = .committed
            // Do not arm a second deadline: time queued before commit counts.
            if let waiting = waitingHello {
                waitingHello = nil
                try dispatch(waiting.envelope, id: waiting.id)
            }
        } catch { invalidate(error as? NativeWorkspaceError ?? .sessionEnded) }
    }

    func didFailNavigation(in webView: WKWebView, navigation: WKNavigation?) {
        guard webView === self.webView, !ended else { return }
        let matches = initialNavigation != nil && navigation === initialNavigation
        invalidate(matches ? .networkFailure : .staleContext)
    }

    func didReceiveServerRedirect(in webView: WKWebView) {
        guard webView === self.webView else { return }
        invalidate(.redirectRefused)
    }

    /// Call before publishing service/profile changes, disable, logout or retirement.
    func willChangeSelectedService() { invalidate(.sessionEnded) }

    /// Call first in webViewWebContentProcessDidTerminate, before reload/cleanup.
    func webContentProcessDidTerminate(in webView: WKWebView) {
        guard webView === self.webView else { return }
        invalidate(.sessionEnded)
    }

    func close() { invalidate(.sessionEnded) }

    private func invalidate(_ error: NativeWorkspaceError) {
        guard !ended else { return }
        ended = true; generation += 1
        // End admission and detach every pending reply before invoking any external
        // callback. Cancellation may synchronously invoke a late completion.
        _ = context?.invalidate()
        waitingHello = nil; initialNavigation = nil
        let replies = Array(pending.values); pending.removeAll()
        controller?.removeScriptMessageHandler(forName: handlerName, contentWorld: .page)
        isRegistered = false
        for reply in replies { reply.finish(.failure(error), cancelWork: true) }
    }

    private func receive(_ controller: WKUserContentController, message: WKScriptMessage,
                         reply: @escaping (Any?, String?) -> Void) {
        // Do not access message.body (including for logging/serialization) until
        // all source checks have used actual WebKit and current native state.
        guard let webView, controller === self.controller,
              message.name == handlerName, message.world === WKContentWorld.page,
              message.webView === webView, message.frameInfo.webView === webView,
              message.frameInfo.isMainFrame,
              let origin = Self.origin(message.frameInfo.securityOrigin), origin == verified.origin,
              let frameURL = message.frameInfo.request.url, origin.allows(frameURL) else {
            reply(nil, NativeWorkspaceError.untrustedFrame.rawValue); return
        }
        let envelope: NativeWorkspaceEnvelope
        do {
            guard !ended else { throw NativeWorkspaceError.sessionEnded }
            _ = try selectedRecord()
            if phase == .provisional {
                // This view was made by prepare and can host only its first
                // navigation. Parsing hello grants no context or dispatch.
                guard initialNavigation != nil, initialStarted, initialPolicyAllowed,
                      frameURL == initialURL else { throw NativeWorkspaceError.staleContext }
                guard waitingHello == nil else { throw NativeWorkspaceError.busy }
            } else {
                let snapshot = try liveSnapshot(origin: origin)
                guard let context else { throw NativeWorkspaceError.staleContext }
                try accept(context.checkSource(snapshot))
            }
            envelope = try NativeWorkspaceEnvelope(body: message.body)
            if phase == .provisional, envelope.operation != "hello" { throw NativeWorkspaceError.staleContext }
        } catch {
            reply(nil, (error as? NativeWorkspaceError ?? .invalidRequest).rawValue)
            return
        }
        let id = UUID()
        let pendingReply = PendingReply(origin: origin, reply: reply)
        pending[id] = pendingReply
        let deadline = pendingReply.deadline
        pendingReply.timeout = Task { @MainActor [weak self] in
            let remaining = max(0, deadline - ProcessInfo.processInfo.systemUptime)
            do { try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) } catch { return }
            guard let self, let reply = self.pending[id] else { return }
            if reply.ticket == nil { self.invalidate(.networkFailure) }
            else { self.finish(id, result: .failure(.networkFailure), cancelWork: true) }
        }
        if phase == .provisional {
            waitingHello = (id, envelope)
            return
        }
        do { try dispatch(envelope, id: id) }
        catch {
            if let rejected = pending.removeValue(forKey: id) {
                rejected.finish(.failure(error as? NativeWorkspaceError ?? .invalidRequest), cancelWork: true)
            }
        }
    }

    private func dispatch(_ envelope: NativeWorkspaceEnvelope, id: UUID) throws {
        guard let pendingReply = pending[id] else { return }
        guard ProcessInfo.processInfo.systemUptime < pendingReply.deadline else {
            invalidate(.networkFailure); return
        }
        let snapshot = try liveSnapshot(origin: pendingReply.origin)
        guard let context else { throw NativeWorkspaceError.staleContext }
        let hello: NativeWorkspaceHello?
        if envelope.operation == "hello" {
            hello = try accept(context.hello(envelope, snapshot: snapshot))
        } else {
            hello = nil
            pendingReply.ticket = try accept(context.admit(envelope, snapshot: snapshot))
        }
        let cancellation = receiver(Message(envelope: envelope, hello: hello)) { [weak self] result in
            self?.finish(id, result: result)
        }
        pendingReply.setCancellation(cancellation)
    }

    private func finish(_ id: UUID, result: Result<[String: Any], NativeWorkspaceError>, cancelWork: Bool = false) {
        guard let reply = pending[id] else { return }
        let expired = ProcessInfo.processInfo.systemUptime >= reply.deadline
        let result: Result<[String: Any], NativeWorkspaceError> = expired ? .failure(.networkFailure) : result
        do {
            let snapshot = try liveSnapshot(origin: reply.origin)
            guard let context else { throw NativeWorkspaceError.staleContext }
            if let ticket = reply.ticket { try accept(context.complete(ticket, snapshot: snapshot)) }
            else { try accept(context.checkSource(snapshot)) }
            if reply.ticket == nil, case .failure(let error) = result {
                // hello already minted a context. Do not strand a registered
                // handler whose next hello can only fail INVALID_REQUEST.
                // Detach admission/replies before any reentrant cancellation.
                invalidate(error)
                return
            }
            pending.removeValue(forKey: id)
            reply.finish(result, cancelWork: cancelWork || expired)
        } catch {
            // Invalidation may already have taken and resolved this reply.
            if pending.removeValue(forKey: id) != nil {
                reply.finish(.failure(error as? NativeWorkspaceError ?? .sessionEnded), cancelWork: true)
            }
        }
    }

    private func liveSnapshot(origin: BotServiceOrigin) throws -> NativeWorkspaceSnapshot {
        guard !ended else { throw NativeWorkspaceError.sessionEnded }
        guard let webView, let url = webView.url, verified.origin.allows(url) else {
            invalidate(.staleContext); throw NativeWorkspaceError.staleContext
        }
        switch phase {
        case .loaded:
            guard !webView.isLoading else { invalidate(.staleContext); throw NativeWorkspaceError.staleContext }
        case .committed:
            guard initialNavigation != nil, initialStarted, initialPolicyAllowed, url == initialURL else {
                invalidate(.staleContext); throw NativeWorkspaceError.staleContext
            }
        default:
            invalidate(.staleContext); throw NativeWorkspaceError.staleContext
        }
        let selected = try selectedRecord()
        return NativeWorkspaceSnapshot(webViewID: webViewID, isMainFrame: true, origin: origin,
            generation: generation, selectedServiceID: selected.id, selectedProfileID: selected.profileID,
            selectedEnabled: selected.enabled && selected.isSelectable)
    }

    private func selectedRecord() throws -> BotServiceRecord {
        guard let selected = selectedService(), Self.matches(selected, verified) else {
            invalidate(.sessionEnded); throw NativeWorkspaceError.sessionEnded
        }
        return selected
    }

    private func makeContext() throws -> NativeWorkspaceContext {
        try NativeWorkspaceContext(webViewID: webViewID, origin: verified.origin, generation: generation,
            serviceID: verified.serviceID, profileID: verified.profileID,
            independentlyVerifiedProfile: verified.identifier)
    }

    private func accept<Value>(_ decision: NativeWorkspaceDecision<Value>) throws -> Value {
        switch decision {
        case .accepted(let value): return value
        case .rejected(let error, let invalidated):
            if !invalidated.isEmpty { invalidate(error) }
            throw error
        }
    }

    private static func matches(_ service: BotServiceRecord, _ verified: VerifiedServerProfile) -> Bool {
        service.enabled && service.isSelectable && service.id == verified.serviceID
            && service.profileID == verified.profileID && service.origin == verified.origin.value
    }

    /// WebKit uses zero for the default port. Opaque/non-HTTPS origins fail closed;
    /// a URL/body-supplied origin or an inherited about:blank URL is not substituted.
    private static func origin(_ source: WKSecurityOrigin) -> BotServiceOrigin? {
        guard source.protocol.lowercased() == "https", !source.host.isEmpty,
              (0...65535).contains(source.port) else { return nil }
        var components = URLComponents()
        components.scheme = "https"; components.host = source.host
        components.port = source.port == 0 ? nil : source.port
        return components.string.flatMap { try? BotServiceOrigin($0) }
    }

    /// The controller retains this proxy, not its owner. A late callback still
    /// gets one fixed rejection after the candidate's native owner has gone away.
    @MainActor private final class Handler: NSObject, WKScriptMessageHandlerWithReply {
        weak var owner: NativeWorkspaceWebKitAdapter?
        init(owner: NativeWorkspaceWebKitAdapter) { self.owner = owner }
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                                   replyHandler: @escaping (Any?, String?) -> Void) {
            guard let owner else { replyHandler(nil, NativeWorkspaceError.sessionEnded.rawValue); return }
            owner.receive(userContentController, message: message, reply: replyHandler)
        }
    }

    @MainActor private final class PendingReply {
        var ticket: NativeWorkspaceTicket?
        let origin: BotServiceOrigin
        let deadline = ProcessInfo.processInfo.systemUptime + 30
        var timeout: Task<Void, Never>?
        private var reply: ((Any?, String?) -> Void)?
        private var cancellation: Cancellation?
        private var needsCancellation = false

        init(origin: BotServiceOrigin, reply: @escaping (Any?, String?) -> Void) {
            self.origin = origin; self.reply = reply
        }
        func setCancellation(_ cancellation: Cancellation?) {
            if needsCancellation { cancellation?() }
            else if reply != nil { self.cancellation = cancellation }
        }
        func finish(_ result: Result<[String: Any], NativeWorkspaceError>, cancelWork: Bool) {
            guard let callback = reply else { return }
            reply = nil; timeout?.cancel(); timeout = nil
            needsCancellation = cancelWork
            let cancel = cancellation; cancellation = nil
            switch result {
            case .success(let value): callback(value, nil)
            case .failure(let error): callback(nil, error.rawValue)
            }
            if cancelWork { cancel?() }
        }
    }

    deinit {
        // Explicit close/hooks above are synchronous. This fallback only prevents
        // orphaned replies if an owner is released without calling close.
        let context = context, replies = Array(pending.values)
        let controller = controller, name = handlerName
        Task { @MainActor in
            _ = context?.invalidate()
            controller?.removeScriptMessageHandler(forName: name, contentWorld: .page)
            for reply in replies { reply.finish(.failure(.sessionEnded), cancelWork: true) }
        }
    }
}

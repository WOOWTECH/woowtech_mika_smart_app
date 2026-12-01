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
    private let context: NativeWorkspaceContext
    private var pending: [UUID: PendingReply] = [:]
    private var ended = false

    /// Install only after the document has loaded, with native verification for
    /// the currently selected service/profile. No verification means no handler.
    /// Each instance is single-use; navigation never automatically re-enables it.
    /// A failed hello (including its deadline) ends this instance and removes its
    /// handler. Recovery requires native installation of a fresh adapter, which
    /// rechecks the document and verified selection; JS cannot reset the context.
    init?(webView: WKWebView, verifiedServerProfile: VerifiedServerProfile?,
          selectedService: @escaping @MainActor () -> BotServiceRecord?,
          receiver: @escaping Receiver = { _, reply in
              reply(.failure(.unsupportedOperation)); return nil
          }) throws {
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
        guard !webView.isLoading, let url = webView.url, verified.origin.allows(url) else {
            throw NativeWorkspaceError.untrustedFrame
        }
        self.webView = webView; controller = webView.configuration.userContentController
        self.verified = verified; self.selectedService = selectedService; self.receiver = receiver
        context = try NativeWorkspaceContext(webViewID: webViewID, origin: verified.origin, generation: 0,
            serviceID: verified.serviceID, profileID: verified.profileID,
            independentlyVerifiedProfile: verified.identifier)
        webView.configuration.userContentController.addScriptMessageHandler(
            Handler(owner: self), contentWorld: .page, name: handlerName)
        isRegistered = true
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
        guard action.targetFrame?.isMainFrame == true else { return }
        willStartNavigation(in: webView)
    }

    /// Also forward didStartProvisionalNavigation as a fail-closed backstop.
    func didStartProvisionalNavigation(in webView: WKWebView) { willStartNavigation(in: webView) }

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
        _ = context.invalidate()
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
        do {
            let snapshot = try liveSnapshot(origin: origin)
            try accept(context.checkSource(snapshot))
            let envelope = try NativeWorkspaceEnvelope(body: message.body)
            let hello: NativeWorkspaceHello?
            let ticket: NativeWorkspaceTicket?
            if envelope.operation == "hello" {
                hello = try accept(context.hello(envelope, snapshot: try liveSnapshot(origin: origin)))
                ticket = nil
            } else {
                hello = nil
                ticket = try accept(context.admit(envelope, snapshot: try liveSnapshot(origin: origin)))
            }
            let id = UUID()
            let pendingReply = PendingReply(ticket: ticket, origin: origin, reply: reply)
            pending[id] = pendingReply
            pendingReply.timeout = Task { @MainActor [weak self] in
                do { try await Task.sleep(nanoseconds: 30_000_000_000) } catch { return }
                self?.finish(id, result: .failure(.networkFailure), cancelWork: true)
            }
            let cancellation = receiver(Message(envelope: envelope, hello: hello)) { [weak self] result in
                self?.finish(id, result: result)
            }
            pendingReply.setCancellation(cancellation)
        } catch {
            reply(nil, (error as? NativeWorkspaceError ?? .invalidRequest).rawValue)
        }
    }

    private func finish(_ id: UUID, result: Result<[String: Any], NativeWorkspaceError>, cancelWork: Bool = false) {
        guard let reply = pending[id] else { return }
        do {
            let snapshot = try liveSnapshot(origin: reply.origin)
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
            reply.finish(result, cancelWork: cancelWork)
        } catch {
            // Invalidation may already have taken and resolved this reply.
            if pending.removeValue(forKey: id) != nil {
                reply.finish(.failure(error as? NativeWorkspaceError ?? .sessionEnded), cancelWork: true)
            }
        }
    }

    private func liveSnapshot(origin: BotServiceOrigin) throws -> NativeWorkspaceSnapshot {
        guard !ended else { throw NativeWorkspaceError.sessionEnded }
        guard let webView, let url = webView.url, !webView.isLoading, verified.origin.allows(url) else {
            invalidate(.staleContext); throw NativeWorkspaceError.staleContext
        }
        guard let selected = selectedService(), Self.matches(selected, verified) else {
            invalidate(.sessionEnded); throw NativeWorkspaceError.sessionEnded
        }
        return NativeWorkspaceSnapshot(webViewID: webViewID, isMainFrame: true, origin: origin,
            generation: generation, selectedServiceID: selected.id, selectedProfileID: selected.profileID,
            selectedEnabled: selected.enabled && selected.isSelectable)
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
        let ticket: NativeWorkspaceTicket?
        let origin: BotServiceOrigin
        var timeout: Task<Void, Never>?
        private var reply: ((Any?, String?) -> Void)?
        private var cancellation: Cancellation?
        private var needsCancellation = false

        init(ticket: NativeWorkspaceTicket?, origin: BotServiceOrigin, reply: @escaping (Any?, String?) -> Void) {
            self.ticket = ticket; self.origin = origin; self.reply = reply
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
            _ = context.invalidate()
            controller?.removeScriptMessageHandler(forName: name, contentWorld: .page)
            for reply in replies { reply.finish(.failure(.sessionEnded), cancelWork: true) }
        }
    }
}

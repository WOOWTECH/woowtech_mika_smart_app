import Foundation

/// Constructed solely from native WebKit and service state, never from a JS envelope.
public struct NativeWorkspaceSnapshot {
    public let webViewID: UUID
    public let isMainFrame: Bool
    public let origin: BotServiceOrigin?
    public let generation: UInt64
    public let selectedServiceID: UUID?
    public let selectedProfileID: UUID?
    public let selectedEnabled: Bool

    public init(webViewID: UUID, isMainFrame: Bool, origin: BotServiceOrigin?, generation: UInt64,
                selectedServiceID: UUID?, selectedProfileID: UUID?, selectedEnabled: Bool) {
        self.webViewID = webViewID; self.isMainFrame = isMainFrame; self.origin = origin
        self.generation = generation; self.selectedServiceID = selectedServiceID
        self.selectedProfileID = selectedProfileID; self.selectedEnabled = selectedEnabled
    }
}

/// The caller owns each reply callback and task. Tokens identify pending replies;
/// no callback, bearer, server session identifier, or request body is retained.
public struct NativeWorkspaceTicket: Hashable {
    public let id: String
    fileprivate let nonce: UUID
}

/// An invalidation returns every ticket to the caller for cancellation and one
/// fixed-error reply. A caller must process those tickets even on rejection.
public enum NativeWorkspaceDecision<Value> {
    case accepted(Value)
    case rejected(NativeWorkspaceError, invalidated: [NativeWorkspaceTicket])
}

/// One native-verified service and one document generation. Main actor isolation
/// serializes admission, invalidation, and completion; it does not dispatch work.
@MainActor public final class NativeWorkspaceContext {
    private let webViewID: UUID
    private let origin: BotServiceOrigin
    private let generation: UInt64
    private let serviceID: UUID
    private let profileID: UUID
    private var context: UUID?
    private var ended = false
    private var pending: [String: NativeWorkspaceTicket] = [:]
    private var pendingCancel: NativeWorkspaceTicket?

    /// The caller must independently verify this profile using trusted native
    /// evidence before construction. A renderer's hello is not such evidence.
    public init(webViewID: UUID, origin: BotServiceOrigin, generation: UInt64, serviceID: UUID, profileID: UUID,
                independentlyVerifiedProfile: String) throws {
        guard !origin.insecureLAN else { throw NativeWorkspaceError.untrustedFrame }
        guard independentlyVerifiedProfile == NativeWorkspaceProtocolProfile.core else { throw NativeWorkspaceError.unsupportedRoutePolicy }
        self.webViewID = webViewID; self.origin = origin; self.generation = generation
        self.serviceID = serviceID; self.profileID = profileID
    }

    /// The adapter must call this with native state before accessing or
    /// serializing a message body; handle any invalidated tickets immediately.
    /// Admission and completion recheck the snapshot after body parsing and awaits.
    public func checkSource(_ snapshot: NativeWorkspaceSnapshot) -> NativeWorkspaceDecision<Void> {
        if let failure: NativeWorkspaceDecision<Void> = validate(snapshot) { return failure }
        return .accepted(())
    }

    /// A new native context is minted once per document, after native session
    /// verification. It is unrelated to any server-side session identifier.
    public func hello(_ envelope: NativeWorkspaceEnvelope, snapshot: NativeWorkspaceSnapshot) -> NativeWorkspaceDecision<NativeWorkspaceHello> {
        if let failure: NativeWorkspaceDecision<NativeWorkspaceHello> = validate(snapshot) { return failure }
        guard envelope.operation == "hello", envelope.context == nil, context == nil else {
            return .rejected(.invalidRequest, invalidated: [])
        }
        let value = UUID(); context = value
        return .accepted(NativeWorkspaceHello(context: value))
    }

    /// Admission is bookkeeping, not route authorization. One bounded cancel
    /// slot stays available at the ordinary limit; completing it does not
    /// complete its target. Dispatch and cancellation are owned by the caller.
    /// No operation is authorized until the separate route contract validates it.
    public func admit(_ envelope: NativeWorkspaceEnvelope, snapshot: NativeWorkspaceSnapshot) -> NativeWorkspaceDecision<NativeWorkspaceTicket> {
        if let failure: NativeWorkspaceDecision<NativeWorkspaceTicket> = validate(snapshot) { return failure }
        guard envelope.operation != "hello", let current = context, envelope.context == current else {
            return .rejected(.staleContext, invalidated: [])
        }
        guard pending[envelope.id] == nil, pendingCancel?.id != envelope.id else {
            return .rejected(.invalidRequest, invalidated: [])
        }
        if envelope.operation == "cancel" {
            guard Set(envelope.arguments.keys) == Set(["requestId"]),
                  let target = envelope.arguments["requestId"] as? String,
                  (1...64).contains(target.utf8.count),
                  target.utf8.allSatisfy({ (33...126).contains($0) }) else {
                return .rejected(.invalidRequest, invalidated: [])
            }
            guard pendingCancel == nil else { return .rejected(.busy, invalidated: []) }
            let ticket = NativeWorkspaceTicket(id: envelope.id, nonce: UUID())
            pendingCancel = ticket
            return .accepted(ticket)
        }
        guard pending.count < NativeWorkspaceLimits().requests else { return .rejected(.busy, invalidated: []) }
        let ticket = NativeWorkspaceTicket(id: envelope.id, nonce: UUID())
        pending[envelope.id] = ticket
        return .accepted(ticket)
    }

    /// A completion wins only once, and only for its exact ticket and live
    /// native snapshot. Reusing a request ID cannot complete an older ticket.
    public func complete(_ ticket: NativeWorkspaceTicket, snapshot: NativeWorkspaceSnapshot) -> NativeWorkspaceDecision<Void> {
        if let failure: NativeWorkspaceDecision<Void> = validate(snapshot) { return failure }
        if pendingCancel == ticket {
            pendingCancel = nil
            return .accepted(())
        }
        guard pending[ticket.id] == ticket else { return .rejected(.staleContext, invalidated: []) }
        pending.removeValue(forKey: ticket.id)
        return .accepted(())
    }

    /// On navigation, switch, logout, or process loss call before asynchronous
    /// cancellation. The caller must resolve/cancel the returned tickets once.
    public func invalidate() -> [NativeWorkspaceTicket] {
        guard !ended else { return [] }
        ended = true; context = nil
        var tickets = Array(pending.values); pending.removeAll()
        if let cancel = pendingCancel { tickets.append(cancel); pendingCancel = nil }
        return tickets
    }

    private func validate<Value>(_ snapshot: NativeWorkspaceSnapshot) -> NativeWorkspaceDecision<Value>? {
        guard snapshot.webViewID == webViewID, snapshot.isMainFrame, snapshot.origin == origin else {
            return .rejected(.untrustedFrame, invalidated: [])
        }
        guard !ended else { return .rejected(.sessionEnded, invalidated: []) }
        guard snapshot.generation == generation else {
            return .rejected(.staleContext, invalidated: invalidate())
        }
        guard snapshot.selectedEnabled, snapshot.selectedServiceID == serviceID, snapshot.selectedProfileID == profileID else {
            return .rejected(.sessionEnded, invalidated: invalidate())
        }
        return nil
    }
}

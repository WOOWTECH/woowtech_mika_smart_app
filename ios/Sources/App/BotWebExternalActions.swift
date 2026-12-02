import Foundation

/// Native-only authority for one confirmation and its asynchronous handoff.
/// URLs are destinations, never evidence of a frame or document's identity.
@MainActor final class BotWebExternalActions {
    enum Kind: Equatable { case open, download }
    struct Binding: Equatable {
        let service: UUID
        let profile: UUID
        let webView: ObjectIdentifier
    }
    struct Context: Equatable {
        let binding: Binding
        let document: UUID
    }
    struct Action: Identifiable {
        let id: UUID
        let kind: Kind
        let url: URL
        let context: Context
        let expiresAt: TimeInterval
        fileprivate init(id: UUID, kind: Kind, url: URL, context: Context, expiresAt: TimeInterval) {
            self.id = id; self.kind = kind; self.url = url
            self.context = context; self.expiresAt = expiresAt
        }
    }

    static let lifetime: TimeInterval = 120
    private let binding: Binding
    private let now: () -> TimeInterval
    private(set) var document = UUID()
    private(set) var committed = false
    private var visible = false, active = false, ended = false
    private(set) var pending: Action?
    private var handoff: Action?

    init(binding: Binding, now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.binding = binding; self.now = now
    }
    var context: Context { Context(binding: binding, document: document) }
    var ready: Bool { !ended && committed && visible && active }
    var needsReload: Bool { !ended && !committed && visible && active }

    func setVisible(_ value: Bool) { visible = value; if !value { cancelAll() } }
    func setActive(_ value: Bool) { active = value; if !value { cancelAll() } }
    func navigationPermitted() { cancelAll(); committed = false }
    func navigationStarted() { cancelAll(); document = UUID(); committed = false }
    func navigationCommitted(_ generation: UUID) {
        if !ended, generation == document { committed = true }
    }
    func end() { ended = true; visible = false; navigationStarted() }
    func cancelAll() { pending = nil; handoff = nil }
    func cancel(_ id: UUID) {
        if pending?.id == id { pending = nil }
        if handoff?.id == id { handoff = nil }
    }

    /// The caller must derive these facts synchronously from native WK frame
    /// metadata, not page fields or a response URL. A response alone cannot offer.
    func offer(_ kind: Kind, url: URL, source: Context, trustedMainFrame: Bool, selected: Bool) -> Action? {
        guard trustedMainFrame, selected, ready, source == context,
              url.scheme == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.absoluteString.utf8.count <= 2048 else { return nil }
        cancelAll() // A replacement revokes even an already-started late handoff.
        let action = Action(id: UUID(), kind: kind, url: url, context: context,
                            expiresAt: now() + Self.lifetime)
        pending = action
        return action
    }

    /// Consume BEFORE invoking any OS API. A stale button must not consume its
    /// replacement, and reentrant/double confirmations cannot repeat an effect.
    func take(_ id: UUID, kind: Kind, binding current: Binding, selected: Bool) -> Action? {
        guard let action = pending, action.id == id else { return nil }
        pending = nil
        guard action.kind == kind, permits(action, binding: current, selected: selected) else { return nil }
        handoff = action
        return action
    }

    /// The result is single-use too. A rejected download must be cancelled by
    /// the caller, even when its URL equals that of a newer confirmed request.
    func finish(_ action: Action, binding current: Binding, selected: Bool) -> Bool {
        guard handoff?.id == action.id else { return false }
        handoff = nil
        return permits(action, binding: current, selected: selected)
    }
    private func permits(_ action: Action, binding current: Binding, selected: Bool) -> Bool {
        ready && selected && current == binding && action.context == context && now() < action.expiresAt
    }
}

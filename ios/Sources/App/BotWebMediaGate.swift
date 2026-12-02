import Foundation

enum BotWebMediaOrigin {
    static func matches(scheme: String, host: String, port: Int, allows: (URL) -> Bool) -> Bool {
        guard scheme.lowercased() == "https", !host.isEmpty, (0...65535).contains(port) else { return false }
        var parts = URLComponents()
        parts.scheme = "https"; parts.host = host
        if port != 0 { parts.port = port }
        return parts.url.map(allows) == true
    }
}

/// Synchronous admission state. WebKit owns its permission UI after `.prompt`;
/// this gate does not pretend to receive the user's answer.
@MainActor final class BotWebMediaGate {
    enum Scene { case unknown, active, inactive, background }
    private(set) var scene: Scene = .unknown
    private(set) var visible = false
    private(set) var document = UUID()
    private(set) var committed = false
    private(set) var ended = false
    private(set) var prompted = false
    private(set) var needsReload = false
    private var stops: [UUID: Set<Int>] = [:]

    var ready: Bool { !ended && visible && scene == .active && committed && stops.isEmpty }
    func setScene(_ value: Scene) { scene = value }
    func setVisible(_ value: Bool) { visible = value }
    func navigationStarted() { document = UUID(); committed = false }
    func navigationCommitted(_ generation: UUID) { if document == generation && !ended { committed = true } }
    func end() { ended = true; visible = false; navigationStarted() }
    func issuedPrompt() { prompted = true }
    func discardedDocument() { prompted = false; needsReload = true; navigationStarted() }
    /// A new explicit destination replaces the discarded document's recovery URL.
    /// It does not commit that destination or authorize capture.
    func explicitNavigation() { needsReload = false }
    func beginStop() -> UUID { let id = UUID(); stops[id] = [0, 1]; return id }
    func finishedStop(_ id: UUID, device: Int) {
        guard stops[id] != nil else { return }
        stops[id]?.remove(device)
        if stops[id]?.isEmpty == true { stops[id] = nil }
    }

    func permits(generation: UUID, selected: Bool, correctView: Bool, mainFrame: Bool,
                 validOrigins: Bool, knownType: Bool) -> Bool {
        ready && document == generation && selected && correctView && mainFrame && validOrigins && knownType
    }
}

/// Taking the callback before invoking it also makes synchronous re-entry safe.
@MainActor final class BotWebMediaAnswer<Value> {
    private var callback: ((Value) -> Void)?
    init(_ callback: @escaping (Value) -> Void) { self.callback = callback }
    func finish(_ value: Value) {
        let callback = callback
        self.callback = nil
        callback?(value)
    }
}

/// Holds at most one decision until admission is rechecked on the main actor.
/// A later completion, a duplicate callback, or a reentrant cancellation is inert.
@MainActor final class BotWebMediaRequests<Value> {
    private var pending: (id: UUID, generation: UUID, answer: BotWebMediaAnswer<Value>)?
    private let denied: Value
    init(denied: Value) { self.denied = denied }

    func begin(generation: UUID, callback: @escaping (Value) -> Void) -> UUID? {
        let answer = BotWebMediaAnswer(callback)
        guard pending == nil else { answer.finish(denied); return nil }
        let id = UUID()
        pending = (id, generation, answer)
        return id
    }

    func contains(_ id: UUID) -> Bool { pending?.id == id }

    func finish(_ id: UUID, generation: UUID, allowed: Bool, prompt: Value) {
        guard let item = pending, item.id == id else { return }
        pending = nil
        item.answer.finish(allowed && item.generation == generation ? prompt : denied)
    }

    func cancel() {
        guard let item = pending else { return }
        pending = nil
        item.answer.finish(denied)
    }
}

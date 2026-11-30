import Foundation

/// In-memory authorization state for a future host-controlled audio mix.
/// This registry does not open, retain on disk, or delete files; the host must
/// keep the registered source alive until its worker has stopped and must
/// coordinate cancellation and publication with authorization changes.
public actor AudioMixAuthorization<Source: Sendable> {
    public struct Context: Hashable, Sendable {
        public let conversation: UUID
        public let request: UUID
        public init(conversation: UUID, request: UUID) {
            self.conversation = conversation
            self.request = request
        }
    }

    /// Identities and revisions are assigned and checked by the trusted host.
    public struct SourceVersion: Equatable, Sendable {
        public let id: UUID
        public let revision: UUID
        public init(id: UUID, revision: UUID) {
            self.id = id
            self.revision = revision
        }
    }

    /// The model may receive this opaque value, never a path or source object.
    public struct Handle: Hashable, Sendable {
        private let id: UUID
        fileprivate init(id: UUID) { self.id = id }
        public init?(rawValue: String) {
            guard let id = UUID(uuidString: rawValue) else { return nil }
            self.id = id
        }
        public var rawValue: String { id.uuidString }
    }

    /// A successful claim keeps the source available to the worker. Holding a
    /// lease does not by itself authorize publishing: recheck it with the host's
    /// current source version and coordinate the final handoff with revocation.
    public struct Lease: Sendable {
        public let source: Source
        fileprivate let handle: Handle
        fileprivate let id: UUID
    }

    public enum Failure: Error, Equatable {
        case unavailable, capacity, invalidLifetime
    }

    private enum State {
        case available
        case leased(UUID, revoked: Bool)
    }
    private struct Entry {
        let context: Context
        let version: SourceVersion
        let source: Source
        let deadline: ContinuousClock.Instant
        var state: State
    }
    private var entries: [Handle: Entry] = [:]
    private let capacity: Int
    private let now: @Sendable () -> ContinuousClock.Instant
    public static var maximumLifetime: TimeInterval { 300 }

    public init(capacity: Int = 64) {
        self.capacity = min(max(capacity, 1), 128)
        self.now = { ContinuousClock.now }
    }

    // An injected monotonic clock makes expiry deterministic in tests.
    init(capacity: Int = 64, clock: @escaping @Sendable () -> ContinuousClock.Instant) {
        self.capacity = min(max(capacity, 1), 128)
        self.now = clock
    }

    /// Call only after the user explicitly authorizes this source for this
    /// request. Registration itself does not establish file access rights.
    public func issue(source: Source, version: SourceVersion, context: Context,
                      lifetime: TimeInterval = 300) throws -> Handle {
        guard lifetime.isFinite, lifetime > 0, lifetime <= Self.maximumLifetime else { throw Failure.invalidLifetime }
        let time = now()
        expire(at: time)
        guard entries.count < capacity else { throw Failure.capacity }
        var handle = Handle(id: UUID())
        while entries[handle] != nil { handle = Handle(id: UUID()) }
        entries[handle] = Entry(context: context, version: version, source: source,
                                deadline: time.advanced(by: .seconds(lifetime)), state: .available)
        return handle
    }

    /// A wrong context, stale version, expired grant or repeated claim gets no
    /// source. An unsuccessful cross-context attempt does not consume the grant.
    public func claim(_ handle: Handle, context: Context, currentVersion: SourceVersion) throws -> Lease {
        let time = now()
        expire(at: time)
        guard var entry = entries[handle], entry.context == context,
              entry.version == currentVersion, time < entry.deadline,
              case .available = entry.state else { throw Failure.unavailable }
        let id = UUID()
        entry.state = .leased(id, revoked: false)
        entries[handle] = entry
        return Lease(source: entry.source, handle: handle, id: id)
    }

    public func isValid(_ lease: Lease, context: Context, currentVersion: SourceVersion) -> Bool {
        let time = now()
        expire(at: time)
        guard let entry = entries[lease.handle], entry.context == context,
              entry.version == currentVersion, time < entry.deadline,
              case let .leased(id, revoked) = entry.state else { return false }
        return id == lease.id && !revoked
    }

    /// Atomically check and consume a lease before a short, synchronous host
    /// handoff. Revocations already processed by this actor cannot interleave
    /// between the check and handoff. A failed handoff also consumes the grant.
    ///
    /// The host must serialize request/source changes with revocation before
    /// calling this method and supply a current source version. The closure
    /// must perform a bounded synchronous handoff and roll back its own partial
    /// effects if it throws. Do not mix, await, or perform an unbounded file
    /// copy inside it. Task cancellation alone cannot make an external store or
    /// other actor atomic with this transaction.
    public func commit<Result: Sendable>(_ lease: Lease, context: Context,
                                         currentVersion: SourceVersion,
                                         handoff: @Sendable () throws -> Result) throws -> Result {
        guard isValid(lease, context: context, currentVersion: currentVersion) else { throw Failure.unavailable }
        try Task.checkCancellation()
        entries.removeValue(forKey: lease.handle)
        return try handoff()
    }

    /// Invalidate a specific grant without touching an unrelated request.
    public func revoke(_ handle: Handle, context: Context) {
        guard let entry = entries[handle], entry.context == context else { return }
        invalidate(handle, entry: entry)
    }

    public func revoke(context: Context) {
        for (handle, entry) in entries where entry.context == context { invalidate(handle, entry: entry) }
    }

    /// The host calls this when the source is removed or replaced, including
    /// grants issued to other requests that refer to the same source identity.
    public func revoke(sourceID: UUID) {
        for (handle, entry) in entries where entry.version.id == sourceID { invalidate(handle, entry: entry) }
    }

    /// Only after the worker has stopped using the source. Idempotent, and not
    /// permission to publish: revoked or expired leases must not be published.
    public func finish(_ lease: Lease, context: Context) {
        guard let entry = entries[lease.handle], entry.context == context,
              case let .leased(id, _) = entry.state, id == lease.id else { return }
        entries.removeValue(forKey: lease.handle)
    }

    private func expire(at time: ContinuousClock.Instant) {
        for (handle, entry) in entries where time >= entry.deadline { invalidate(handle, entry: entry) }
    }

    private func invalidate(_ handle: Handle, entry: Entry) {
        switch entry.state {
        case .available: entries.removeValue(forKey: handle)
        case .leased(let id, _):
            var invalid = entry
            invalid.state = .leased(id, revoked: true)
            entries[handle] = invalid
        }
    }
}

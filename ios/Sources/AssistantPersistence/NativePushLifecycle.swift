import Foundation

/// A disconnected model for one native service identity. It performs no I/O and holds no credentials or tokens.
/// The owner must serialize access and durably record `mayExistOnServer` before dispatching a register operation.
public struct NativePushLifecycle {
    public enum Authorization: Equatable { case unknown, denied, allowed }
    public enum Operation: Equatable {
        case register(id: UUID, tokenRevision: UUID)
        case revoke(id: UUID)
    }

    public private(set) var optedIn = false
    public private(set) var authorization: Authorization = .unknown
    /// Volatile transport gate. A future adapter must validate its own iOS contract for this identity;
    /// consent, an Android capability or a previous launch never opens it.
    public private(set) var transportAvailable = false
    public private(set) var tokenRevision: UUID?
    /// A conservative cleanup marker, including a PUT whose result was lost. Never proof of registration.
    public private(set) var mayExistOnServer: Bool
    public private(set) var confirmedRevision: UUID?
    public private(set) var inFlight: Operation?
    private var generation = UUID()
    private var operationGeneration: UUID?

    /// Restore only the durable cleanup marker for the same authenticated service identity.
    public init(mayExistOnServer: Bool = false) {
        self.mayExistOnServer = mayExistOnServer
    }

    public mutating func setOptedIn(_ enabled: Bool) {
        if optedIn != enabled { generation = UUID() }
        optedIn = enabled
        if !enabled { confirmedRevision = nil }
    }

    public mutating func setAuthorization(_ value: Authorization) {
        if authorization != value { generation = UUID() }
        authorization = value
        if value != .allowed { confirmedRevision = nil }
    }

    public mutating func setTransportAvailable(_ available: Bool) {
        if transportAvailable != available { generation = UUID() }
        transportAvailable = available
        if !available { confirmedRevision = nil }
    }

    /// A fresh random local revision identifies token changes; it is not the token or its digest.
    public mutating func setTokenRevision(_ revision: UUID?) {
        if tokenRevision != revision { generation = UUID(); confirmedRevision = nil }
        tokenRevision = revision
    }

    /// Returns at most one operation. Persist the cleanup marker before executing a returned register.
    /// A failed/ambiguous register must be reconciled by revoke before another register is attempted.
    public mutating func beginNextOperation() -> Operation? {
        guard transportAvailable, inFlight == nil else { return nil }
        let eligible = optedIn && authorization == .allowed && tokenRevision != nil
        if mayExistOnServer && (!eligible || confirmedRevision != tokenRevision) {
            let operation = Operation.revoke(id: UUID())
            inFlight = operation
            operationGeneration = generation
            return operation
        }
        guard eligible, let revision = tokenRevision, confirmedRevision != revision else { return nil }
        let operation = Operation.register(id: UUID(), tokenRevision: revision)
        mayExistOnServer = true
        inFlight = operation
        operationGeneration = generation
        return operation
    }

    /// `confirmed` requires a future contract's validated, identity-bound acknowledgement. A timeout,
    /// cancellation, pending response or unverifiable relay cleanup is false; stale callbacks are ignored.
    public mutating func finish(_ operation: Operation, confirmed: Bool) {
        guard inFlight == operation else { return }
        inFlight = nil
        let current = operationGeneration == generation
        operationGeneration = nil
        switch operation {
        case .register(_, let revision):
            if confirmed && current && transportAvailable && optedIn && authorization == .allowed && tokenRevision == revision {
                confirmedRevision = revision
            } else {
                confirmedRevision = nil
            }
        case .revoke:
            if confirmed { mayExistOnServer = false; confirmedRevision = nil }
        }
    }
}

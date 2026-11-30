import Foundation

private let nativePushLedgerMaximumBytes = 4096

/// Secret-free storage scoped to one immutable service profile. Implementations must replace each record atomically.
public protocol NativePushLedgerStorage {
    func read(profileID: UUID) throws -> Data?
    func write(_ data: Data, profileID: UUID) throws
}

/// A file ledger for an app-private directory. It stores no bearer credentials or device tokens.
/// Atomic replacement protects against partial writes; it does not promise power-loss durability.
public struct NativePushFileLedger: NativePushLedgerStorage {
    private let directory: URL
    public init(directory: URL) { self.directory = directory }

    private func url(_ profileID: UUID) -> URL {
        directory.appendingPathComponent(profileID.uuidString.lowercased() + ".json", isDirectory: false)
    }

    public func read(profileID: UUID) throws -> Data? {
        do {
            let file = try FileHandle(forReadingFrom: url(profileID))
            defer { try? file.close() }
            var result = Data()
            // Read at most one byte past the limit, including when a read
            // returns short. Never load an arbitrarily large damaged ledger.
            while result.count <= nativePushLedgerMaximumBytes {
                let remaining = nativePushLedgerMaximumBytes + 1 - result.count
                guard let chunk = try file.read(upToCount: remaining), !chunk.isEmpty else { return result }
                result.append(chunk)
            }
            throw NativePushRecoveryError.invalidLedger
        }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
    }

    public func write(_ data: Data, profileID: UUID) throws {
        guard data.count <= nativePushLedgerMaximumBytes else { throw NativePushRecoveryError.invalidLedger }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: url(profileID), options: .atomic)
    }
}

public enum NativePushRecoveryError: Error { case invalidLedger }

/// Disconnected recovery wrapper: creating or restoring it never registers, requests permission or sends a token.
/// The caller must serialize access and use a new profile ID whenever the authenticated identity changes.
public struct NativePushRecovery {
    private struct Record: Codable {
        let version: Int
        let profileID: UUID
        let optedIn: Bool
        let mayExistOnServer: Bool
    }

    private let profileID: UUID
    private let storage: any NativePushLedgerStorage
    public private(set) var lifecycle: NativePushLifecycle

    public init(profileID: UUID, storage: any NativePushLedgerStorage) throws {
        self.profileID = profileID
        self.storage = storage
        if let data = try storage.read(profileID: profileID) {
            guard data.count <= nativePushLedgerMaximumBytes,
                  let record = try? JSONDecoder().decode(Record.self, from: data),
                  record.version == 1, record.profileID == profileID else { throw NativePushRecoveryError.invalidLedger }
            var restored = NativePushLifecycle(mayExistOnServer: record.mayExistOnServer)
            restored.setOptedIn(record.optedIn)
            lifecycle = restored
        } else {
            lifecycle = NativePushLifecycle()
        }
    }

    private func save(_ state: NativePushLifecycle) throws {
        let record = Record(version: 1, profileID: profileID, optedIn: state.optedIn,
                            mayExistOnServer: state.mayExistOnServer)
        try storage.write(JSONEncoder().encode(record), profileID: profileID)
    }

    /// Opt-in commits only after a write. Opt-out takes effect in memory immediately even if the write fails;
    /// the caller must surface and retry that failure because it may not survive a restart.
    public mutating func setOptedIn(_ enabled: Bool) throws {
        var candidate = lifecycle
        candidate.setOptedIn(enabled)
        if !enabled { lifecycle = candidate }
        try save(candidate)
        lifecycle = candidate
    }

    /// OS permission and token revisions are deliberately refreshed in memory after each launch.
    public mutating func setAuthorization(_ value: NativePushLifecycle.Authorization) { lifecycle.setAuthorization(value) }
    public mutating func setTokenRevision(_ revision: UUID?) { lifecycle.setTokenRevision(revision) }

    /// Never persisted: the adapter must validate the native iOS contract again after each launch.
    public mutating func setTransportAvailable(_ available: Bool) { lifecycle.setTransportAvailable(available) }

    /// A register is returned only after the conservative cleanup marker has been written.
    public mutating func beginNextOperation() throws -> NativePushLifecycle.Operation? {
        var candidate = lifecycle
        guard let operation = candidate.beginNextOperation() else { return nil }
        try save(candidate)
        lifecycle = candidate
        return operation
    }

    /// Failed writes keep the old in-flight state, so the caller can retry the local commit.
    public mutating func finish(_ operation: NativePushLifecycle.Operation, confirmed: Bool) throws {
        var candidate = lifecycle
        candidate.finish(operation, confirmed: confirmed)
        try save(candidate)
        lifecycle = candidate
    }
}

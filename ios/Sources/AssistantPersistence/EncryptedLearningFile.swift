import CryptoKit
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public protocol LearningKeyStore {
    func read(id: String) throws -> Data?
    func insert(_ key: Data, id: String) throws
    func remove(id: String) throws
    /// Implementations must scope this to the learning vault's own service.
    func removeAll(except id: String) throws
}

public enum LearningFileError: Error, Equatable {
    case unavailable, invalidData, tooLarge, missingKey, notLoaded, conflict, busy
}

/// Single-owner, serialized use only. The App owns this on MainActor.
/// A failed load never authorizes replacing an unreadable vault with an empty one.
public final class EncryptedLearningFile {
    public static let maximumBytes = 8 * 1024 * 1024
    private struct Envelope: Codable {
        let version: Int
        let keyID: String
        let sealed: Data
    }
    private let url: URL
    private let keys: any LearningKeyStore
    /// Internal fault-injection boundary; callers outside this module use live IO.
    struct SaveIO {
        let write: (Data, URL) throws -> Void
        /// Nil means confirmed absence, never a failed read.
        let read: (URL) throws -> Data?

        static let live = SaveIO(write: { bytes, url in
            #if os(iOS)
            try bytes.write(to: url, options: [.atomic, .completeFileProtection])
            #else
            try bytes.write(to: url, options: .atomic)
            #endif
        }, read: { url in
            let attributes: [FileAttributeKey: Any]
            do { attributes = try FileManager.default.attributesOfItem(atPath: url.path) }
            catch {
                let failure = error as NSError
                if failure.domain == NSCocoaErrorDomain &&
                    (failure.code == NSFileNoSuchFileError || failure.code == NSFileReadNoSuchFileError) { return nil }
                throw LearningFileError.unavailable
            }
            guard attributes[.type] as? FileAttributeType == .typeRegular else { throw LearningFileError.invalidData }
            guard let size = attributes[.size] as? NSNumber, size.intValue <= EncryptedLearningFile.maximumBytes else {
                throw LearningFileError.tooLarge
            }
            let bytes = try Data(contentsOf: url)
            guard bytes.count <= EncryptedLearningFile.maximumBytes else { throw LearningFileError.tooLarge }
            return bytes
        })
    }
    private let saveIO: SaveIO
    private var loaded = false
    /// A failed save cannot be retried from stale memory, even via key rotation.
    private var reloadRequired = false
    private var currentKeyID: String?
    /// Fingerprint of the exact ciphertext last successfully loaded or saved.
    /// Nil also follows a failed load; callers must separately track success.
    public private(set) var loadedRevision: Data?

    public init(url: URL, keys: any LearningKeyStore) {
        self.url = url
        self.keys = keys
        self.saveIO = .live
    }

    init(url: URL, keys: any LearningKeyStore, saveIO: SaveIO) {
        self.url = url
        self.keys = keys
        self.saveIO = saveIO
    }

    /// The lease remains owned by the actual producer, including cancellation.
    public final class ExclusiveLease: @unchecked Sendable {
        private let mutex = NSLock()
        private var descriptor: Int32
        fileprivate init(descriptor: Int32) { self.descriptor = descriptor }
        public func release() {
            mutex.lock(); let fd = descriptor; descriptor = -1; mutex.unlock()
            if fd >= 0 { _ = flock(fd, LOCK_UN); close(fd) }
        }
        deinit { release() }
    }

    public func acquireExclusiveAccess(nonBlocking: Bool = false) throws -> ExclusiveLease {
        let directory = url.deletingLastPathComponent()
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        catch { throw LearningFileError.unavailable }
        let lockPath = url.path + ".lock"
        let descriptor = open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600))
        guard descriptor >= 0 else { throw LearningFileError.unavailable }
        while flock(descriptor, LOCK_EX | (nonBlocking ? LOCK_NB : 0)) != 0 {
            if errno == EINTR { continue }
            let busy = nonBlocking && (errno == EWOULDBLOCK || errno == EAGAIN)
            close(descriptor)
            throw busy ? LearningFileError.busy : LearningFileError.unavailable
        }
        return ExclusiveLease(descriptor: descriptor)
    }

    /// Cooperating writers must recheck their snapshot inside this lock.
    @discardableResult public func withExclusiveAccess<T>(nonBlocking: Bool = false, _ operation: () throws -> T) throws -> T {
        let lease = try acquireExclusiveAccess(nonBlocking: nonBlocking)
        defer { lease.release() }
        return try operation()
    }

    public func load<T: Decodable>(_ type: T.Type) throws -> T? {
        loaded = false
        loadedRevision = nil
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        } catch {
            let failure = error as NSError
            // fileExists(false) also covers access errors. Only a confirmed ENOENT
            // permits a fresh vault; locked/unreadable data must stay write-blocked.
            if failure.domain == NSCocoaErrorDomain &&
                (failure.code == NSFileNoSuchFileError || failure.code == NSFileReadNoSuchFileError) {
                currentKeyID = nil; loaded = true; reloadRequired = false
                return nil
            }
            throw LearningFileError.unavailable
        }
        do {
            guard attributes[.type] as? FileAttributeType == .typeRegular else { throw LearningFileError.invalidData }
            guard let size = attributes[.size] as? NSNumber, size.intValue <= Self.maximumBytes else {
                throw LearningFileError.tooLarge
            }
            let bytes = try Data(contentsOf: url)
            guard bytes.count <= Self.maximumBytes else { throw LearningFileError.tooLarge }
            let envelope = try JSONDecoder().decode(Envelope.self, from: bytes)
            guard envelope.version == 1, UUID(uuidString: envelope.keyID) != nil else { throw LearningFileError.invalidData }
            guard let key = try keys.read(id: envelope.keyID), key.count == 32 else { throw LearningFileError.missingKey }
            let plaintext = try AES.GCM.open(AES.GCM.SealedBox(combined: envelope.sealed),
                using: SymmetricKey(data: key), authenticating: Self.aad(envelope.keyID))
            let result = try JSONDecoder().decode(type, from: plaintext)
            currentKeyID = envelope.keyID
            loaded = true
            reloadRequired = false
            loadedRevision = Data(SHA256.hash(data: bytes))
            return result
        } catch let error as LearningFileError { throw error }
        catch { throw LearningFileError.unavailable }
    }

    /// Call while holding `withExclusiveAccess`. This opaque digest is over
    /// ciphertext, not a persisted schema revision or a hash of private text.
    /// Only confirmed absence yields nil; unreadable files fail closed.
    public func diskRevision() throws -> Data? {
        let attributes: [FileAttributeKey: Any]
        do { attributes = try FileManager.default.attributesOfItem(atPath: url.path) }
        catch {
            let failure = error as NSError
            if failure.domain == NSCocoaErrorDomain &&
                (failure.code == NSFileNoSuchFileError || failure.code == NSFileReadNoSuchFileError) { return nil }
            throw LearningFileError.unavailable
        }
        guard attributes[.type] as? FileAttributeType == .typeRegular else { throw LearningFileError.invalidData }
        guard let size = attributes[.size] as? NSNumber, size.intValue <= Self.maximumBytes else { throw LearningFileError.tooLarge }
        do {
            let bytes = try Data(contentsOf: url)
            guard bytes.count <= Self.maximumBytes else { throw LearningFileError.tooLarge }
            return Data(SHA256.hash(data: bytes))
        } catch let error as LearningFileError { throw error }
        catch { throw LearningFileError.unavailable }
    }

    /// Returns false only when saving succeeded but removal of retired keys failed.
    /// rotateKey is reserved for the user's twice-confirmed clear-all action.
    /// Hold the existing exclusive lease across load/save and failure inspection.
    /// Failed saves require a successful load before either kind of save is allowed.
    @discardableResult
    public func save<T: Encodable>(_ value: T, rotateKey: Bool = false) throws -> Bool {
        guard !reloadRequired, loaded || rotateKey else { throw LearningFileError.notLoaded }
        let plaintext = try JSONEncoder().encode(value)
        guard plaintext.count <= Self.maximumBytes / 2 else { throw LearningFileError.tooLarge }
        let previouslyLoaded = loaded
        let previousRevision = loadedRevision
        let isNewKey = rotateKey || currentKeyID == nil
        let id = isNewKey ? UUID().uuidString : currentKeyID!
        var insertedKey: Data?
        var observation: Result<Data?, Error>?
        do {
            let key: Data
            if isNewKey {
                key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
                try keys.insert(key, id: id)
                insertedKey = key
            } else {
                guard let existing = try keys.read(id: id), existing.count == 32 else { throw LearningFileError.missingKey }
                key = existing
            }
            let sealed = try AES.GCM.seal(plaintext, using: SymmetricKey(data: key), authenticating: Self.aad(id))
            guard let combined = sealed.combined else { throw LearningFileError.invalidData }
            let encoded = try JSONEncoder().encode(Envelope(version: 1, keyID: id, sealed: combined))
            guard encoded.count <= Self.maximumBytes else { throw LearningFileError.tooLarge }
            var directory = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // ThisDeviceOnly keys cannot decrypt a restored backup; keep both ciphertext
            // and its parent out of backup rather than creating an unrecoverable restore.
            var resources = URLResourceValues()
            resources.isExcludedFromBackup = true
            try directory.setResourceValues(resources)
            #if os(iOS)
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: directory.path)
            #endif
            try saveIO.write(encoded, url)
            let readback = Result { try saveIO.read(url) }
            observation = readback
            // Publication and the referenced key must both be readable before
            // reporting success or removing any old key during rotation.
            guard try readback.get() == encoded, try keys.read(id: id) == key else {
                throw LearningFileError.unavailable
            }
            loadedRevision = Data(SHA256.hash(data: encoded))
        } catch {
            loaded = false; currentKeyID = nil; loadedRevision = nil; reloadRequired = true
            if let insertedKey, previouslyLoaded {
                // An exception is not proof that the atomic replacement did not
                // happen. Only unchanged known ciphertext (or known absence)
                // permits retiring this save's own, still-matching new key.
                let observed = observation ?? Result { try saveIO.read(url) }
                if case .success(let bytes) = observed,
                   bytes.map({ Data(SHA256.hash(data: $0)) }) == previousRevision,
                   let stored = try? keys.read(id: id), stored == insertedKey {
                    try? keys.remove(id: id)
                }
            }
            throw LearningFileError.unavailable
        }
        currentKeyID = id
        loaded = true
        if rotateKey {
            do { try keys.removeAll(except: id) }
            catch { return false }
        }
        return true
    }

    private static func aad(_ id: String) -> Data {
        Data("io.woowtech.assistant.learning.v1:\(id)".utf8)
    }
}

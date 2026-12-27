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
    /// The last load read the file but could not open it: not a vault envelope, no key for it
    /// (the key is gone), failed authentication, or contents that do not decode. A file that
    /// could not be read, or a Keychain that refused (locked, busy), is not damage. The thrown
    /// error stays as it was; this only tells a caller that may set the file aside (Play's
    /// EncryptedMemoryFile.moveAside) which failures are worth retrying.
    public private(set) var lastLoadWasDamaged = false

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
        lastLoadWasDamaged = false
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
        // Marks the failures that are damage, not a passing refusal, before rethrowing them.
        func damaged(_ error: Error) -> Error { lastLoadWasDamaged = true; return error }
        do {
            guard attributes[.type] as? FileAttributeType == .typeRegular else { throw damaged(LearningFileError.invalidData) }
            guard let size = attributes[.size] as? NSNumber, size.intValue <= Self.maximumBytes else {
                throw damaged(LearningFileError.tooLarge)
            }
            let bytes = try Data(contentsOf: url)
            guard bytes.count <= Self.maximumBytes else { throw damaged(LearningFileError.tooLarge) }
            let envelope: Envelope
            do { envelope = try JSONDecoder().decode(Envelope.self, from: bytes) } catch { throw damaged(error) }
            guard envelope.version == 1, UUID(uuidString: envelope.keyID) != nil else { throw damaged(LearningFileError.invalidData) }
            // A Keychain that throws (locked, busy) is a passing refusal; no key at all is damage.
            guard let key = try keys.read(id: envelope.keyID), key.count == 32 else { throw damaged(LearningFileError.missingKey) }
            let plaintext: Data
            do {
                plaintext = try AES.GCM.open(AES.GCM.SealedBox(combined: envelope.sealed),
                    using: SymmetricKey(data: key), authenticating: Self.aad(envelope.keyID))
            } catch { throw damaged(error) }
            let result: T
            do { result = try JSONDecoder().decode(type, from: plaintext) } catch { throw damaged(error) }
            currentKeyID = envelope.keyID
            loaded = true
            reloadRequired = false
            loadedRevision = Data(SHA256.hash(data: bytes))
            return result
        } catch let error as LearningFileError { throw error }
        catch { throw LearningFileError.unavailable }
    }

    /// Play EncryptedMemoryFile.moveAside: a vault that is damaged (see `lastLoadWasDamaged`) is
    /// renamed beside itself, `<name>.broken-<yyyyMMddHHmmss>`, never overwritten, and the owner
    /// starts from empty as if the file were absent; the next save writes a new vault under a new
    /// key. Call while holding `withExclusiveAccess`. Returns the set-aside file's name.
    public func setAside(now: Date) throws -> String {
        let directory = url.deletingLastPathComponent()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMddHHmmss"
        let base = url.lastPathComponent + Self.setAsideMarker + formatter.string(from: now)
        var name = base
        var number = 1
        while FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path) {
            name = base + "-\(number)"
            number += 1
        }
        do { try FileManager.default.moveItem(at: url, to: directory.appendingPathComponent(name)) }
        catch { throw LearningFileError.unavailable }
        currentKeyID = nil; loadedRevision = nil
        loaded = true; reloadRequired = false; lastLoadWasDamaged = false
        return name
    }

    /// Play EncryptedMemoryFile.wipe deletes the set-aside copies with the memory on 全部清除.
    /// Best effort: a copy that cannot be deleted stays, and nothing reads it.
    public func removeSetAside() {
        let directory = url.deletingLastPathComponent()
        let prefix = url.lastPathComponent + Self.setAsideMarker
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasPrefix(prefix) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    private static let setAsideMarker = ".broken-"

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

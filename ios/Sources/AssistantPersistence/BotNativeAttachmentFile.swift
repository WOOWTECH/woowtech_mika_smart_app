import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The lease keeps an attachment alive during download, playback and sharing.
public final class BotNativeTemporaryFile {
    public let url: URL
    private let name: String
    private let store: BotNativeAudioTempStore

    fileprivate init(url: URL, name: String, store: BotNativeAudioTempStore) {
        self.url = url; self.name = name; self.store = store
    }
    deinit { store.release(name) }

    /// One bounded pass at startup. The task can be cancelled by its owner.
    @discardableResult public static func startAbandonedFileCleanup() -> Task<Void, Never> {
        Task.detached(priority: .utility) { _ = try? BotNativeAudioTempStore.shared.cleanup() }
    }
}

/// Only exact audio names in the private audio directory or its legacy location are considered.
/// A single lock serializes lease creation, release and each cleanup decision.
final class BotNativeAudioTempStore {
    static let shared = BotNativeAudioTempStore(root: FileManager.default.temporaryDirectory)
    static let prefix = "bot-audio-"
    static let directoryName = "bot-native-audio-v1"
    static let scanLimit = 4096
    private let root: URL
    private let lock = NSLock()
    private var active = Set<String>()
    private let unlink: (Int32, String, Int32) -> Int32

    init(root: URL, unlink: @escaping (Int32, String, Int32) -> Int32 = { unlinkat($0, $1, $2) }) {
        self.root = root; self.unlink = unlink
    }

    private func parentFD() throws -> Int32 {
        let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        return fd
    }

    private func audioDirectory(parent: Int32, create: Bool) throws -> Int32? {
        if create && mkdirat(parent, Self.directoryName, mode_t(0o700)) != 0 && errno != EEXIST {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        let fd = openat(parent, Self.directoryName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 {
            if !create && errno == ENOENT { return nil }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return fd
    }

    func create(extension ext: String) throws -> BotNativeTemporaryFile {
        guard ["wav", "mp3", "m4a"].contains(ext) else { throw BotNativeAttachmentError.invalid }
        lock.lock(); defer { lock.unlock() }
        let rootFD = try parentFD(); defer { close(rootFD) }
        guard let parent = try audioDirectory(parent: rootFD, create: true) else { throw BotNativeAttachmentError.unavailable }
        defer { close(parent) }
        let name = Self.prefix + UUID().uuidString
        guard mkdirat(parent, name, mode_t(0o700)) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        active.insert(name)
        let url = root.appendingPathComponent(Self.directoryName, isDirectory: true)
            .appendingPathComponent(name, isDirectory: true).appendingPathComponent("audio." + ext)
        return BotNativeTemporaryFile(url: url, name: name, store: self)
    }

    fileprivate func release(_ name: String) {
        lock.lock(); defer { lock.unlock() }
        if let rootFD = try? parentFD() {
            if let parent = try? audioDirectory(parent: rootFD, create: false) {
                removeKnownAudio(parent: parent, name: name)
                close(parent)
            }
            close(rootFD)
        }
        // Failed deletions remain on disk for a later startup pass.
        active.remove(name)
    }

    /// Each location gets an independent bounded scan; never follows symlinks or recursively deletes.
    /// Legacy entries remain in the shared tmp root: unrelated entries can exhaust its scan budget,
    /// so some old files may remain indefinitely. The dedicated directory has the same per-pass cap;
    /// excessive unknown entries there can also prevent progress. Neither scan deletes unknown entries.
    func cleanup(limit: Int = scanLimit, cancelled: () -> Bool = { Task<Never, Never>.isCancelled }) throws {
        guard limit > 0 else { return }
        if cancelled() { throw CancellationError() }
        let rootFD = try parentFD(); defer { close(rootFD) }
        if let parent = try audioDirectory(parent: rootFD, create: false) {
            defer { close(parent) }
            try scan(parent: parent, limit: limit, cancelled: cancelled)
        }
        try scan(parent: rootFD, limit: limit, cancelled: cancelled)
    }

    private func scan(parent: Int32, limit: Int, cancelled: () -> Bool) throws {
        let scanFD = dup(parent)
        guard scanFD >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        guard let directory = fdopendir(scanFD) else {
            close(scanFD); throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { closedir(directory) }
        var count = 0
        while count < min(limit, Self.scanLimit) {
            if cancelled() { throw CancellationError() }
            guard let entry = readdir(directory) else { break }
            count += 1
            var chars = entry.pointee.d_name
            let capacity = MemoryLayout.size(ofValue: chars)
            let name = withUnsafePointer(to: &chars) {
                $0.withMemoryRebound(to: CChar.self, capacity: capacity) { String(validatingUTF8: $0) }
            }
            guard let name, name.hasPrefix(Self.prefix) else { continue }
            let suffix = String(name.dropFirst(Self.prefix.count))
            guard let id = UUID(uuidString: suffix), id.uuidString == suffix else { continue }
            lock.lock()
            if !active.contains(name) { removeKnownAudio(parent: parent, name: name) }
            lock.unlock()
        }
    }

    private func removeKnownAudio(parent: Int32, name: String) {
        let directory = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { return }
        for file in ["audio.wav", "audio.mp3", "audio.m4a"] {
            var info = stat()
            guard fstatat(directory, file, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), info.st_nlink == 1 else { continue }
            _ = unlink(directory, file, 0)
        }
        close(directory)
        // AT_REMOVEDIR fails if there are unknown files; never recursively remove them.
        _ = unlink(parent, name, AT_REMOVEDIR)
    }
}

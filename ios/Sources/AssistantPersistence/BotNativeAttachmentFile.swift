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

/// Only the app's own temporary directory and exact legacy audio names are considered.
/// A single lock serializes lease creation, release and each cleanup decision.
final class BotNativeAudioTempStore {
    static let shared = BotNativeAudioTempStore(root: FileManager.default.temporaryDirectory)
    static let prefix = "bot-audio-"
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

    func create(extension ext: String) throws -> BotNativeTemporaryFile {
        guard ["wav", "mp3", "m4a"].contains(ext) else { throw BotNativeAttachmentError.invalid }
        lock.lock(); defer { lock.unlock() }
        let parent = try parentFD(); defer { close(parent) }
        let name = Self.prefix + UUID().uuidString
        guard mkdirat(parent, name, mode_t(0o700)) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        active.insert(name)
        let url = root.appendingPathComponent(name, isDirectory: true).appendingPathComponent("audio." + ext)
        return BotNativeTemporaryFile(url: url, name: name, store: self)
    }

    fileprivate func release(_ name: String) {
        lock.lock(); defer { lock.unlock() }
        if let parent = try? parentFD() {
            removeKnownAudio(parent: parent, name: name)
            close(parent)
        }
        // Failed deletions remain on disk for a later startup pass.
        active.remove(name)
    }

    /// A bounded, cooperatively cancellable scan; never follows symlinks or recursively deletes.
    func cleanup(limit: Int = scanLimit, cancelled: () -> Bool = { Task<Never, Never>.isCancelled }) throws {
        guard limit > 0 else { return }
        let parent = try parentFD(); defer { close(parent) }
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

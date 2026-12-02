import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Native-only staging. A context belongs to one workspace view; only a handle's
/// opaque value and chunk bytes may be passed across a future message bridge.
public actor NativeWorkspaceTransferStore {
    public static let chunkLimit = 64 * 1024
    public static let defaultLimit = 64 * 1024 * 1024
    public static let maximumLimit = 100 * 1024 * 1024
    public static let idleSeconds: TimeInterval = 60

    public struct Context: Hashable, Sendable {
        fileprivate let id: UUID
        fileprivate init() { id = UUID() }
    }
    public struct Handle: Hashable, Sendable {
        private let id: UUID
        fileprivate init() { id = UUID() }
        public init?(opaque: String) {
            guard let value = UUID(uuidString: opaque), value.uuidString.lowercased() == opaque.lowercased() else { return nil }
            id = value
        }
        public var opaque: String { id.uuidString }
    }
    public struct Chunk: Sendable {
        public let data: Data
        public let eof: Bool
    }
    public enum Failure: Error, Equatable {
        case invalidConfiguration, unknownContext, unknownHandle, capacity, invalidSize
        case chunkTooLarge, emptyChunk, wrongSequence, wrongState, sizeMismatch
        case unavailable
    }
    private struct Transfer {
        let file: WorkspaceTransferFile
        let expectedBytes: Int?
        var bytes = 0
        var nextWrite: UInt64 = 0
        var nextRead: UInt64 = 0
        var readOffset = 0
        var completed = false
        var readFinished = false
        var touched: TimeInterval
        var generation: UInt64 = 0
        var timeout: Task<Void, Never>?
        var cancelProducer: (@Sendable () -> Void)?
    }
    private let directory: WorkspaceTransferDirectory
    private let limit: Int
    private let clock: () -> TimeInterval
    private var contexts: [Context: [Handle: Transfer]] = [:]

    public init(root: URL = FileManager.default.temporaryDirectory,
                limit: Int = NativeWorkspaceTransferStore.defaultLimit) throws {
        guard limit > 0, limit <= Self.maximumLimit else { throw Failure.invalidConfiguration }
        self.limit = limit
        self.clock = { ProcessInfo.processInfo.systemUptime }
        self.directory = try WorkspaceTransferDirectory(root: root)
    }

    #if DEBUG && targetEnvironment(simulator)
    /// Synthetic fixture bytes only. This does not establish iOS Data Protection.
    /// Production, device and default simulator initialization remain strict.
    init(simulatedDataProtectionFixtureRoot root: URL,
         limit: Int = NativeWorkspaceTransferStore.defaultLimit,
         clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) throws {
        guard limit > 0, limit <= Self.maximumLimit else { throw Failure.invalidConfiguration }
        self.limit = limit
        self.clock = clock
        self.directory = try WorkspaceTransferDirectory(root: root, protection: .simulatedDataProtectionFixture)
    }
    #endif

    // Deterministic expiry tests use the same public expiry logic without sleeping.
    init(root: URL, limit: Int = NativeWorkspaceTransferStore.defaultLimit,
         clock: @escaping () -> TimeInterval) throws {
        guard limit > 0, limit <= Self.maximumLimit else { throw Failure.invalidConfiguration }
        self.limit = limit; self.clock = clock
        self.directory = try WorkspaceTransferDirectory(root: root)
    }

    public func openContext() -> Context {
        let context = Context(); contexts[context] = [:]; return context
    }

    public func begin(in context: Context, expectedBytes: Int? = nil) throws -> Handle {
        try begin(in: context, expectedBytes: expectedBytes, cancelProducer: nil)
    }

    /// Reserve producer cancellation with the file, before any network start.
    /// The callback must be prompt, thread-safe and must not synchronously reenter
    /// the store. Context closure, expiry and cancellation detach ownership first.
    func begin(in context: Context, expectedBytes: Int? = nil,
               cancelProducer: (@Sendable () -> Void)?) throws -> Handle {
        _ = expireIdle()
        guard let transfers = contexts[context] else { throw Failure.unknownContext }
        guard transfers.count < 2 else { throw Failure.capacity }
        if let expectedBytes, expectedBytes < 0 || expectedBytes > limit { throw Failure.invalidSize }
        let handle = Handle()
        let file = try WorkspaceTransferFile(directory: directory)
        contexts[context]?[handle] = Transfer(file: file, expectedBytes: expectedBytes, touched: clock(),
                                            cancelProducer: cancelProducer)
        touch(context, handle)
        return handle
    }

    public func append(_ data: Data, sequence: UInt64, to handle: Handle, in context: Context) throws {
        var transfer = try get(context, handle)
        guard !transfer.completed else { throw Failure.wrongState }
        guard sequence == transfer.nextWrite, sequence < UInt64.max else { throw Failure.wrongSequence }
        guard !data.isEmpty else { throw Failure.emptyChunk }
        guard data.count <= Self.chunkLimit else { throw Failure.chunkTooLarge }
        guard data.count <= limit - transfer.bytes else { throw Failure.invalidSize }
        if let expected = transfer.expectedBytes, data.count > expected - transfer.bytes { throw Failure.invalidSize }
        do {
            try transfer.file.verify(size: transfer.bytes)
            try transfer.file.append(data)
        } catch {
            // A partial write must never be retried at a different file offset.
            try? cancel(handle, in: context)
            throw Failure.unavailable
        }
        transfer.bytes += data.count; transfer.nextWrite += 1
        contexts[context]?[handle] = transfer
        touch(context, handle)
    }

    /// EOF commits the staged bytes; if a size was declared it must match exactly.
    public func finish(_ handle: Handle, in context: Context) throws {
        var transfer = try get(context, handle)
        guard !transfer.completed else { throw Failure.wrongState }
        if let expected = transfer.expectedBytes, expected != transfer.bytes { throw Failure.sizeMismatch }
        try transfer.file.verify(size: transfer.bytes)
        transfer.completed = true
        // EOF hands the completed file to the consumer; the producer owns its
        // normal transport teardown and must not be retained by a staged handle.
        transfer.cancelProducer = nil
        contexts[context]?[handle] = transfer
        touch(context, handle)
    }

    public func read(_ handle: Handle, in context: Context, sequence: UInt64) throws -> Chunk {
        var transfer = try get(context, handle)
        guard transfer.completed, !transfer.readFinished else { throw Failure.wrongState }
        guard sequence == transfer.nextRead, sequence < UInt64.max else { throw Failure.wrongSequence }
        let count = min(Self.chunkLimit, transfer.bytes - transfer.readOffset)
        try transfer.file.verify(size: transfer.bytes)
        let data = try transfer.file.read(offset: transfer.readOffset, count: count)
        transfer.readOffset += data.count; transfer.nextRead += 1
        transfer.readFinished = transfer.readOffset == transfer.bytes
        contexts[context]?[handle] = transfer
        touch(context, handle)
        return Chunk(data: data, eof: transfer.readFinished)
    }

    /// URL is native-only. Never serialize it to a web view; retain the lease
    /// until the native activity has finished reading its item.
    public func lease(_ handle: Handle, in context: Context) throws -> NativeWorkspaceTransferLease {
        let transfer = try get(context, handle)
        guard transfer.completed else { throw Failure.wrongState }
        try transfer.file.verify(size: transfer.bytes)
        touch(context, handle)
        return NativeWorkspaceTransferLease(file: transfer.file)
    }

    public func cancel(_ handle: Handle, in context: Context) throws {
        _ = try get(context, handle)
        remove(context, handle)
    }

    public func closeContext(_ context: Context) throws {
        guard let transfers = contexts.removeValue(forKey: context) else { throw Failure.unknownContext }
        for transfer in transfers.values {
            transfer.timeout?.cancel()
            transfer.cancelProducer?()
        }
    }

    /// Also callable by the owner on foregrounding; never scans other directories.
    @discardableResult public func expireIdle() -> Int {
        let now = clock()
        var expired: [(Context, Handle)] = []
        for (context, transfers) in contexts {
            for (handle, transfer) in transfers where now - transfer.touched >= Self.idleSeconds {
                expired.append((context, handle))
            }
        }
        for (context, handle) in expired { remove(context, handle) }
        return expired.count
    }

    private func get(_ context: Context, _ handle: Handle) throws -> Transfer {
        guard let transfers = contexts[context] else { throw Failure.unknownContext }
        guard let transfer = transfers[handle] else { throw Failure.unknownHandle }
        if clock() - transfer.touched >= Self.idleSeconds {
            remove(context, handle)
            throw Failure.unknownHandle
        }
        return transfer
    }

    private func remove(_ context: Context, _ handle: Handle) {
        guard let transfer = contexts[context]?.removeValue(forKey: handle) else { return }
        transfer.timeout?.cancel()
        transfer.cancelProducer?()
    }

    private func touch(_ context: Context, _ handle: Handle) {
        guard var transfer = contexts[context]?[handle] else { return }
        transfer.timeout?.cancel()
        transfer.touched = clock()
        transfer.generation &+= 1
        let generation = transfer.generation
        transfer.timeout = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 60_000_000_000) } catch { return }
            await self?.expire(context, handle, generation: generation)
        }
        contexts[context]?[handle] = transfer
    }
    private func expire(_ context: Context, _ handle: Handle, generation: UInt64) {
        guard let transfer = contexts[context]?[handle], transfer.generation == generation else { return }
        if clock() - transfer.touched >= Self.idleSeconds { remove(context, handle) }
        else { touch(context, handle) }
    }

    deinit {
        for transfers in contexts.values {
            for transfer in transfers.values {
                transfer.timeout?.cancel()
                transfer.cancelProducer?()
            }
        }
    }
}

/// Holding this native-only object keeps the file alive after context closure.
public final class NativeWorkspaceTransferLease {
    private let file: WorkspaceTransferFile
    fileprivate init(file: WorkspaceTransferFile) { self.file = file }
    public var url: URL { file.url }
}

/// Per-instance policy; the synthetic case does not exist in release or on devices.
private enum WorkspaceTransferProtection {
    case required
    #if DEBUG && targetEnvironment(simulator)
    case simulatedDataProtectionFixture
    #endif

    var requiresProtection: Bool {
        #if DEBUG && targetEnvironment(simulator)
        switch self {
        case .required: return true
        case .simulatedDataProtectionFixture: return false
        }
        #else
        return true
        #endif
    }
}

private final class WorkspaceTransferDirectory {
    let rootFD: Int32
    let fd: Int32
    let name: String
    let url: URL
    let protection: WorkspaceTransferProtection
    init(root: URL, protection: WorkspaceTransferProtection = .required) throws {
        let parent = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { throw NativeWorkspaceTransferStore.Failure.unavailable }
        let child = "workspace-transfer-" + UUID().uuidString
        guard mkdirat(parent, child, mode_t(0o700)) == 0 else {
            close(parent); throw NativeWorkspaceTransferStore.Failure.unavailable
        }
        let result = openat(parent, child, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard result >= 0 else {
            _ = unlinkat(parent, child, AT_REMOVEDIR); close(parent)
            throw NativeWorkspaceTransferStore.Failure.unavailable
        }
        guard fchmod(result, mode_t(0o700)) == 0 else {
            close(result); _ = unlinkat(parent, child, AT_REMOVEDIR); close(parent)
            throw NativeWorkspaceTransferStore.Failure.unavailable
        }
        #if os(iOS)
        if protection.requiresProtection {
            let folderURL = root.appendingPathComponent(child, isDirectory: true)
            do {
                try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: folderURL.path)
                let attributes = try FileManager.default.attributesOfItem(atPath: folderURL.path)
                guard (attributes[.protectionKey] as? FileProtectionType)?.rawValue == FileProtectionType.complete.rawValue ||
                      (attributes[.protectionKey] as? String) == FileProtectionType.complete.rawValue else {
                    throw NativeWorkspaceTransferStore.Failure.unavailable
                }
            } catch {
                close(result); _ = unlinkat(parent, child, AT_REMOVEDIR); close(parent)
                throw NativeWorkspaceTransferStore.Failure.unavailable
            }
        }
        #endif
        self.protection = protection
        rootFD = parent; fd = result; name = child
        url = root.appendingPathComponent(child, isDirectory: true)
    }
    func verify() throws {
        var opened = stat(), path = stat()
        guard fstat(fd, &opened) == 0, fstatat(rootFD, name, &path, AT_SYMLINK_NOFOLLOW) == 0,
              (opened.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
              (path.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
              opened.st_dev == path.st_dev, opened.st_ino == path.st_ino else {
            throw NativeWorkspaceTransferStore.Failure.unavailable
        }
    }
    deinit {
        if (try? verify()) != nil { _ = unlinkat(rootFD, name, AT_REMOVEDIR) }
        close(fd); close(rootFD)
    }
}

private final class WorkspaceTransferFile {
    let directory: WorkspaceTransferDirectory
    let name: String
    let fd: Int32
    let url: URL
    init(directory: WorkspaceTransferDirectory) throws {
        self.directory = directory
        name = "item-" + UUID().uuidString
        url = directory.url.appendingPathComponent(name)
        fd = openat(directory.fd, name, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else { throw NativeWorkspaceTransferStore.Failure.unavailable }
        do {
            guard fchmod(fd, mode_t(0o600)) == 0 else { throw NativeWorkspaceTransferStore.Failure.unavailable }
            #if os(iOS)
            if directory.protection.requiresProtection {
                try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
                let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
                guard (attrs[.protectionKey] as? FileProtectionType)?.rawValue == FileProtectionType.complete.rawValue ||
                      (attrs[.protectionKey] as? String) == FileProtectionType.complete.rawValue else {
                    throw NativeWorkspaceTransferStore.Failure.unavailable
                }
            }
            #endif
            try verify()
        } catch {
            close(fd); _ = unlinkat(directory.fd, name, 0); throw error
        }
    }
    func verify(size: Int? = nil) throws {
        try directory.verify()
        var opened = stat(), path = stat()
        guard fstat(fd, &opened) == 0,
              fstatat(directory.fd, name, &path, AT_SYMLINK_NOFOLLOW) == 0,
              (opened.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), opened.st_nlink == 1,
              (path.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), path.st_nlink == 1,
              opened.st_dev == path.st_dev, opened.st_ino == path.st_ino,
              size == nil || opened.st_size == off_t(size!) else {
            throw NativeWorkspaceTransferStore.Failure.unavailable
        }
    }
    func append(_ data: Data) throws {
        try verify()
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let amount = write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if amount < 0 && errno == EINTR { continue }
                guard amount > 0 else { throw NativeWorkspaceTransferStore.Failure.unavailable }
                offset += amount
            }
        }
    }
    func read(offset: Int, count: Int) throws -> Data {
        try verify()
        var result = Data(count: count)
        try result.withUnsafeMutableBytes { bytes in
            var done = 0
            while done < count {
                let amount = pread(fd, bytes.baseAddress!.advanced(by: done), count - done, off_t(offset + done))
                if amount < 0 && errno == EINTR { continue }
                guard amount > 0 else { throw NativeWorkspaceTransferStore.Failure.unavailable }
                done += amount
            }
        }
        return result
    }
    deinit {
        // Never delete an unexpected replacement, symlink, or another owner's file.
        if (try? verify()) != nil { _ = unlinkat(directory.fd, name, 0) }
        close(fd)
    }
}

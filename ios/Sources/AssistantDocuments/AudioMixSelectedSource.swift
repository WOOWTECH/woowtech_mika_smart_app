import AVFoundation
import Darwin
import Foundation

/// A private, single-request source for a future local mixing host. This is
/// not a picker, a user approval screen, a model tool, or an output store.
public actor AudioMixSelectedSource {
    public typealias Context = AudioMixAuthorization<URL>.Context

    public struct Selection: Sendable {
        fileprivate let id: UUID
        public let bytes: Int64
        public let duration: TimeInterval
    }
    public struct CleanupStatus: Sendable {
        public let importsInFlight: Int
        public let workersInFlight: Int
        public let failedRemovals: Int
    }
    public struct Handle: Hashable, Sendable {
        fileprivate let id: UUID
        public init?(rawValue: String) {
            guard let value = UUID(uuidString: rawValue) else { return nil }
            id = value
        }
        fileprivate init(id: UUID) { self.id = id }
        public var rawValue: String { id.uuidString }
    }
    /// Only a host's direct user selection may supply a source. A picker URL
    /// must have an active security scope; an app-owned URL must already be
    /// private and readable by the app. Neither case constitutes approval.
    public enum Access: Sendable { case picker, appOwned }
    public enum Failure: Error, Equatable {
        case unavailable, invalidSource, invalidLifetime, tooLarge, tooLong, unsupported, insufficientSpace, cleanupFailed, operationFailed
    }
    private struct CleanupFailure: Error { let url: URL }
    private struct Staged: Sendable {
        let url: URL
        let bytes: Int64
        let duration: TimeInterval
    }
    private struct Entry: Sendable {
        let context: Context
        let generation: UUID
        let staged: Staged
        let deadline: ContinuousClock.Instant
        var handle: Handle?
        var running = false
        var revoked = false
        var cancel: (@Sendable () -> Void)?
    }

    private let root: URL
    private let appOwnedSourceDirectory: URL?
    private let lifetime: TimeInterval
    private var context: Context?
    private var generation = UUID()
    private var entries: [UUID: Entry] = [:]
    private var imports: [UUID: Task<Staged, Error>] = [:]
    private var expiration: Task<Void, Never>?
    private var expirationID: UUID?
    private var cleanupFailures: Set<URL> = []
    private let maximumRetained = 4

    /// `root` is a feature-owned private directory, never a general attachment
    /// or user document directory. A host must call cancel on teardown.
    public init(root: URL, appOwnedSourceDirectory: URL? = nil, lifetime: TimeInterval = 300) throws {
        guard lifetime.isFinite, lifetime > 0, lifetime <= 300 else { throw Failure.invalidLifetime }
        guard root.isFileURL, appOwnedSourceDirectory?.isFileURL != false else { throw Failure.invalidSource }
        self.root = root
        self.appOwnedSourceDirectory = appOwnedSourceDirectory
        self.lifetime = lifetime
    }

    deinit {
        for task in imports.values { task.cancel() }
        expiration?.cancel()
        for entry in entries.values {
            entry.cancel?()
            // A running worker owns its source until it actually returns.
            if !entry.running { try? FileManager.default.removeItem(at: entry.staged.url) }
        }
        for url in cleanupFailures { try? FileManager.default.removeItem(at: url) }
    }

    /// Begin a particular conversation/request. Replacing even an identical
    /// context invalidates previous selections, approvals and in-flight work.
    public func begin(_ context: Context) throws {
        invalidate()
        guard cleanupFailures.isEmpty else { self.context = nil; throw Failure.cleanupFailed }
        self.context = context
    }

    /// Call after a deliberate user selection. This stages only a private copy;
    /// it does not grant a model or a mixer access. Replacing the selection
    /// invalidates the old one. Coordinates provider access and checks limits.
    public func select(_ url: URL, access: Access, context: Context) async throws -> Selection {
        guard self.context == context else { throw Failure.unavailable }
        try Task.checkCancellation()
        invalidate()
        guard cleanupFailures.isEmpty else { self.context = nil; throw Failure.cleanupFailed }
        guard entries.count + imports.count < maximumRetained else { throw Failure.unavailable }
        let current = generation
        let importID = UUID()
        let root = self.root
        let sourceDirectory = appOwnedSourceDirectory
        let task = Task.detached(priority: .userInitiated) {
            try Self.stage(url, access: access, root: root, appOwnedDirectory: sourceDirectory)
        }
        imports[importID] = task
        let result: Staged
        do {
            result = try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
        } catch {
            imports.removeValue(forKey: importID)
            if let cleanup = error as? CleanupFailure {
                cleanupFailures.insert(cleanup.url)
                throw Failure.cleanupFailed
            }
            if error is CancellationError { throw CancellationError() }
            if let failure = error as? Failure { throw failure }
            throw Failure.invalidSource
        }
        imports.removeValue(forKey: importID)
        guard generation == current, self.context == context, !Task.isCancelled else {
            retire(result.url)
            if !cleanupFailures.isEmpty { throw Failure.cleanupFailed }
            throw CancellationError()
        }
        let id = UUID()
        entries[id] = Entry(context: context, generation: current, staged: result,
                            deadline: ContinuousClock.now.advanced(by: .seconds(lifetime)))
        let delay = lifetime
        expirationID = id
        expiration = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            await self?.expire(id)
        }
        return Selection(id: id, bytes: result.bytes, duration: result.duration)
    }

    /// Only call after the person explicitly approves this selected source for
    /// local mixing in this exact request. A selection cannot be approved twice.
    public func approve(_ selection: Selection, context: Context) throws -> Handle {
        try Task.checkCancellation()
        guard cleanupFailures.isEmpty else { throw Failure.cleanupFailed }
        guard self.context == context, var entry = entries[selection.id], entry.context == context,
              entry.generation == generation, !entry.revoked, !entry.running, entry.handle == nil,
              ContinuousClock.now < entry.deadline else { throw Failure.unavailable }
        let handle = Handle(id: UUID())
        entry.handle = handle
        entries[selection.id] = entry
        return handle
    }

    /// Runs a trusted local consumer once. The consumer receives the staged
    /// app-owned URL, never a picker URL. It must cooperate with cancellation,
    /// not retain or disclose it, and must not publish results itself. A caller
    /// still needs a separate request-bound atomic output handoff.
    public func use<Result: Sendable>(_ handle: Handle, context: Context,
                                     operation: @escaping @Sendable (URL) async throws -> Result) async throws -> Result {
        try Task.checkCancellation()
        guard cleanupFailures.isEmpty else { throw Failure.cleanupFailed }
        guard self.context == context,
              let pair = entries.first(where: { $0.value.handle == handle }),
              var entry = entries[pair.key], entry.context == context, entry.generation == generation,
              !entry.running, !entry.revoked, ContinuousClock.now < entry.deadline else { throw Failure.unavailable }
        let id = pair.key
        let sourceURL = entry.staged.url
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try await operation(sourceURL)
        }
        entry.running = true
        entry.cancel = { task.cancel() }
        entries[id] = entry
        let result = await withTaskCancellationHandler(operation: { await task.result }, onCancel: { task.cancel() })
        let valid = self.context == context && generation == entry.generation &&
            entries[id]?.revoked == false && ContinuousClock.now < entry.deadline && !Task.isCancelled
        entries.removeValue(forKey: id)
        if expirationID == id { expiration?.cancel(); expiration = nil; expirationID = nil }
        retire(entry.staged.url)
        guard cleanupFailures.isEmpty else { throw Failure.cleanupFailed }
        guard valid else { throw CancellationError() }
        switch result {
        case .success(let value): return value
        case .failure(let error):
            if error is CancellationError { throw CancellationError() }
            throw Failure.operationFailed
        }
    }

    /// Revoke this selection or its in-flight use; another request cannot do so.
    /// A new selection still requires a new approval.
    public func revoke(_ selection: Selection, context: Context) throws {
        guard self.context == context, let entry = entries[selection.id], entry.context == context,
              entry.generation == generation, !entry.revoked else { throw Failure.unavailable }
        invalidate()
        guard cleanupFailures.isEmpty else { throw Failure.cleanupFailed }
    }

    /// Cancel request/selection, or call before leaving the current conversation.
    /// Running consumers retain their source until they return, even if they
    /// ignore cancellation. No later result is returned as successful.
    public func cancel() throws {
        invalidate()
        context = nil
        guard cleanupFailures.isEmpty else { throw Failure.cleanupFailed }
    }

    /// Cancellation revokes immediately, but a provider or worker may take
    /// time to stop. Callers can observe draining without seeing any paths.
    public func cleanupStatus() -> CleanupStatus {
        CleanupStatus(importsInFlight: imports.count,
                      workersInFlight: entries.values.filter(\.running).count,
                      failedRemovals: cleanupFailures.count)
    }

    /// Retry only files created by this host whose earlier removal failed.
    public func retryCleanup() throws {
        for url in cleanupFailures { retire(url) }
        guard cleanupFailures.isEmpty else { throw Failure.cleanupFailed }
    }

    private func expire(_ id: UUID) {
        guard let entry = entries[id], !entry.revoked, ContinuousClock.now >= entry.deadline else { return }
        invalidate()
    }

    private func invalidate() {
        generation = UUID()
        for task in imports.values { task.cancel() }
        expiration?.cancel(); expiration = nil; expirationID = nil
        for (id, var entry) in entries {
            entry.revoked = true
            if entry.running {
                entry.cancel?()
                entries[id] = entry
            } else {
                entries.removeValue(forKey: id)
                retire(entry.staged.url)
            }
        }
    }

    private func retire(_ url: URL) {
        do {
            try FileManager.default.removeItem(at: url)
            cleanupFailures.remove(url)
        } catch {
            let error = error as NSError
            if (error.domain == NSCocoaErrorDomain && (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError)) ||
                (error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT)) {
                cleanupFailures.remove(url)
            } else { cleanupFailures.insert(url) }
        }
    }

    private static func isOwned(_ source: URL, in directory: URL?) -> Bool {
        guard let directory, directory.isFileURL else { return false }
        let base = directory.resolvingSymlinksInPath().standardizedFileURL.path
        let path = source.resolvingSymlinksInPath().standardizedFileURL.path
        return base != "/" && path.hasPrefix(base + "/")
    }

    private static func stage(_ source: URL, access: Access, root: URL, appOwnedDirectory: URL?) throws -> Staged {
        guard source.isFileURL, root.isFileURL else { throw Failure.invalidSource }
        if case .appOwned = access, !isOwned(source, in: appOwnedDirectory) { throw Failure.invalidSource }
        try Task.checkCancellation()
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        if case .picker = access, !scoped { throw Failure.invalidSource }
        // Reject placeholders before coordination, which can otherwise initiate a download.
        let before = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
                                                          .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        guard before.isRegularFile == true, before.isSymbolicLink != true,
              let size = before.fileSize, size > 0 else { throw Failure.invalidSource }
        guard size <= AudioSpeechMixer.maximumInputBytes else { throw Failure.tooLarge }
        var selectedFile = stat()
        guard lstat(source.path, &selectedFile) == 0, (selectedFile.st_mode & S_IFMT) == S_IFREG,
              selectedFile.st_size == Int64(size) else { throw Failure.invalidSource }
        let selectedDevice = selectedFile.st_dev
        let selectedInode = selectedFile.st_ino
        if before.isUbiquitousItem == true && before.ubiquitousItemDownloadingStatus != .current { throw Failure.invalidSource }
        try Task.checkCancellation()
        let coordinator = NSFileCoordinator()
        var error: NSError?
        var outcome: Result<Staged, Error>?
        coordinator.coordinate(readingItemAt: source, options: [], error: &error) { readable in
            outcome = Result {
                if case .appOwned = access, !isOwned(readable, in: appOwnedDirectory) { throw Failure.invalidSource }
                return try copyAndInspect(readable, root: root, device: selectedDevice, inode: selectedInode)
            }
        }
        if let error {
            switch outcome {
            case let .success(staged)?:
                do { try FileManager.default.removeItem(at: staged.url) }
                catch { throw CleanupFailure(url: staged.url) }
            case let .failure(cleanup as CleanupFailure)?: throw cleanup
            default: break
            }
            throw error
        }
        guard let outcome else { throw Failure.invalidSource }
        return try outcome.get()
    }

    private static func copyAndInspect(_ source: URL, root: URL, device: dev_t, inode: ino_t) throws -> Staged {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
                                          .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        let values = try source.resourceValues(forKeys: keys)
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size > 0 else { throw Failure.invalidSource }
        guard size <= AudioSpeechMixer.maximumInputBytes else { throw Failure.tooLarge }
        if values.isUbiquitousItem == true && values.ubiquitousItemDownloadingStatus != .current { throw Failure.invalidSource }
        try Task.checkCancellation()
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let rootValues = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .volumeAvailableCapacityKey])
        guard rootValues.isDirectory == true, rootValues.isSymbolicLink != true else { throw Failure.invalidSource }
        var rootStat = stat()
        guard lstat(root.path, &rootStat) == 0, (rootStat.st_mode & S_IFMT) == S_IFDIR,
              rootStat.st_uid == geteuid(), rootStat.st_mode & 0o077 == 0 else { throw Failure.invalidSource }
        #if os(iOS)
        try manager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: root.path)
        var privateRoot = root
        var backup = URLResourceValues()
        backup.isExcludedFromBackup = true
        try privateRoot.setResourceValues(backup)
        #endif
        guard let free = rootValues.volumeAvailableCapacity, Int64(free) >= Int64(size) + 16 * 1_048_576 else { throw Failure.insufficientSpace }
        let ext = source.pathExtension.lowercased()
        let safeExtension = !ext.isEmpty && ext.utf8.count <= 10 && ext.utf8.allSatisfy { (48...57).contains($0) || (97...122).contains($0) } ? "." + ext : ""
        let destination = root.appendingPathComponent("audio-mix-source-\(UUID().uuidString)" + safeExtension)
        let fd = open(destination.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw Failure.invalidSource }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            #if os(iOS)
            try manager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: destination.path)
            #endif
            let inputFD = open(source.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
            guard inputFD >= 0 else { throw Failure.invalidSource }
            let input = FileHandle(fileDescriptor: inputFD, closeOnDealloc: true)
            defer { try? input.close() }
            var before = stat()
            guard fstat(inputFD, &before) == 0, (before.st_mode & S_IFMT) == S_IFREG,
                  before.st_dev == device, before.st_ino == inode,
                  before.st_size == Int64(size) else { throw Failure.invalidSource }
            var count = 0
            while true {
                try Task.checkCancellation()
                let bytes = try input.read(upToCount: 65_536) ?? Data()
                if bytes.isEmpty { break }
                count += bytes.count
                guard count <= AudioSpeechMixer.maximumInputBytes else { throw Failure.tooLarge }
                try output.write(contentsOf: bytes)
            }
            try output.close()
            try Task.checkCancellation()
            var after = stat()
            guard fstat(inputFD, &after) == 0, count == size, before.st_dev == after.st_dev,
                  before.st_ino == after.st_ino, before.st_size == after.st_size,
                  before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
                  before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
                  before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
                  before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else { throw Failure.invalidSource }
            let audio = try AVAudioFile(forReading: destination, commonFormat: .pcmFormatFloat32, interleaved: false)
            let format = audio.processingFormat
            guard format.sampleRate.isFinite, (8_000...192_000).contains(format.sampleRate),
                  (1...2).contains(format.channelCount), audio.length > 0 else { throw Failure.unsupported }
            let duration = Double(audio.length) / format.sampleRate
            guard duration.isFinite, duration <= AudioSpeechMixer.maximumSeconds else { throw Failure.tooLong }
            try Task.checkCancellation()
            return Staged(url: destination, bytes: Int64(count), duration: duration)
        } catch {
            try? output.close()
            do { try manager.removeItem(at: destination) }
            catch { throw CleanupFailure(url: destination) }
            throw error
        }
    }
}

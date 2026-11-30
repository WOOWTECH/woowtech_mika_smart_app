import Darwin
import Foundation

/// A request-bound local render stage. It does not publish to chat or a model.
/// Its owner must retain it until cleanup has drained, including on dismissal.
public actor AudioMixRenderSession {
    public typealias Context = AudioMixSelectedSource.Context
    public struct ResultHandle: Hashable, Sendable {
        fileprivate let id: UUID
    }
    public enum Failure: Error, Equatable { case unavailable, invalidDestination, insufficientSpace, cleanupFailed }
    public struct CleanupStatus: Sendable {
        public let rendering: Bool
        public let cancelling: Bool
        public let failedRemovals: Int
    }
    public struct Handoff<Result: Sendable>: Sendable {
        public let value: Result
        public let cleanupPending: Bool
    }

    private let host: AudioMixSelectedSource
    private let root: URL
    private let render: @Sendable (URL, URL, Int) async throws -> Void
    private var context: Context?
    private var generation = UUID()
    private var running: Task<Void, Error>?
    private var cancelling = false
    private var prepared: (handle: ResultHandle, url: URL)?
    private var failedRemovals: Set<URL> = []

    public init(host: AudioMixSelectedSource, root: URL) throws {
        guard root.isFileURL else { throw Failure.invalidDestination }
        self.host = host
        self.root = root
        self.render = { source, destination, bpm in
            try AudioSpeechMixer.mix(source: source, destination: destination, bpm: bpm)
        }
    }

    // Injection is internal and used only for cancellation and cleanup tests.
    init(host: AudioMixSelectedSource, root: URL,
         render: @escaping @Sendable (URL, URL, Int) async throws -> Void) throws {
        guard root.isFileURL else { throw Failure.invalidDestination }
        self.host = host; self.root = root; self.render = render
    }

    deinit {
        running?.cancel()
        if let output = prepared { try? FileManager.default.removeItem(at: output.url) }
        for url in failedRemovals { try? FileManager.default.removeItem(at: url) }
    }

    /// The same actual request must own the selected source and this session.
    public func begin(_ context: Context) throws {
        guard !cancelling, running == nil, prepared == nil, failedRemovals.isEmpty else { throw Failure.unavailable }
        generation = UUID()
        self.context = context
    }

    /// Consumes the explicitly approved source. Only a private result handle is
    /// returned; the source and output URLs must never go to the model.
    public func mix(_ handle: AudioMixSelectedSource.Handle, context: Context, bpm: Int = 100) async throws -> ResultHandle {
        try Task.checkCancellation()
        guard self.context == context, running == nil, prepared == nil, failedRemovals.isEmpty,
              (60...180).contains(bpm) else { throw Failure.unavailable }
        let destination = try outputURL()
        let current = generation
        let work = render
        let sourceHost = host
        let task = Task.detached(priority: .userInitiated) {
            try await sourceHost.use(handle, context: context) { source in
                try await work(source, destination, bpm)
            }
        }
        running = task
        let outcome = await withTaskCancellationHandler(operation: { await task.result }, onCancel: { task.cancel() })
        running = nil
        guard self.context == context, generation == current, !Task.isCancelled else {
            try retire(destination)
            throw CancellationError()
        }
        switch outcome {
        case .failure(let error):
            try retire(destination)
            throw error
        case .success:
            let result = ResultHandle(id: UUID())
            prepared = (result, destination)
            return result
        }
    }

    /// Synchronous trusted handoff only. The caller is responsible for quota,
    /// atomic adoption, rollback and request/card persistence. No async copy or
    /// model response may occur inside this closure.
    public func handoff<Result: Sendable>(_ handle: ResultHandle, context: Context,
                                           commit: @Sendable (URL) throws -> Result) throws -> Handoff<Result> {
        try Task.checkCancellation()
        guard self.context == context, let output = prepared, output.handle == handle,
              failedRemovals.isEmpty else { throw Failure.unavailable }
        prepared = nil
        let result: Result
        do { result = try commit(output.url) }
        catch {
            try retire(output.url)
            throw error
        }
        // Publication may already have happened, so report cleanup separately
        // instead of throwing an ambiguous failure that invites a retry.
        do { try retire(output.url) } catch { }
        return Handoff(value: result, cleanupPending: !failedRemovals.isEmpty)
    }

    /// Cancels in-flight work and invalidates prepared output immediately;
    /// files used by a worker remain until it actually stops.
    public func cancel() async throws {
        guard !cancelling else { throw Failure.unavailable }
        cancelling = true
        defer { cancelling = false }
        generation = UUID(); context = nil
        running?.cancel()
        var cleanupError: Error?
        if let output = prepared {
            prepared = nil
            do { try retire(output.url) } catch { cleanupError = error }
        }
        do { try await host.cancel() } catch { cleanupError = error }
        if let cleanupError { throw cleanupError }
    }

    public func cleanupStatus() -> CleanupStatus {
        CleanupStatus(rendering: running != nil, cancelling: cancelling, failedRemovals: failedRemovals.count)
    }
    public func retryCleanup() throws {
        for url in failedRemovals { try? retire(url) }
        guard failedRemovals.isEmpty else { throw Failure.cleanupFailed }
    }

    private func outputURL() throws -> URL {
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(root.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { throw Failure.invalidDestination }
        #if os(iOS)
        try manager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: root.path)
        var privateRoot = root
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try privateRoot.setResourceValues(values)
        #endif
        let capacity = try root.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        guard let capacity, Int64(capacity) >= 32 * 1_048_576 else { throw Failure.insufficientSpace }
        return root.appendingPathComponent("audio-mix-output-\(UUID().uuidString).caf")
    }

    private func retire(_ url: URL) throws {
        do { try FileManager.default.removeItem(at: url); failedRemovals.remove(url) }
        catch {
            let error = error as NSError
            if (error.domain == NSCocoaErrorDomain && (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError)) ||
                (error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT)) { failedRemovals.remove(url) }
            else { failedRemovals.insert(url); throw Failure.cleanupFailed }
        }
    }
}

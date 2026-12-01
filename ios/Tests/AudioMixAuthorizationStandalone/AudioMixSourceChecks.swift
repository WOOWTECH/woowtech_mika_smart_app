import AVFoundation
import Foundation

private actor Gate {
    private var started = false
    private var startWaiter: CheckedContinuation<Void, Never>?
    private var resumeWorker: CheckedContinuation<Void, Never>?
    func hold() async {
        started = true; startWaiter?.resume(); startWaiter = nil
        await withCheckedContinuation { resumeWorker = $0 }
    }
    func waitForStart() async {
        if started { return }
        await withCheckedContinuation { startWaiter = $0 }
    }
    func release() { resumeWorker?.resume(); resumeWorker = nil }
}

@main
struct AudioMixSourceChecks {
    typealias Host = AudioMixSelectedSource
    enum Problem: Error { case failure(String) }
    static func check(_ yes: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !yes() { throw Problem.failure(message) }
    }
    static func unavailable(_ action: () async throws -> Void) async throws {
        do { try await action(); throw Problem.failure("expected unavailable") }
        catch Host.Failure.unavailable { }
    }
    static func context() -> Host.Context { .init(conversation: UUID(), request: UUID()) }
    static func count(_ root: URL) throws -> Int {
        guard FileManager.default.fileExists(atPath: root.path) else { return 0 }
        return try FileManager.default.contentsOfDirectory(atPath: root.path).count
    }
    static func makeAudio(_ url: URL, seconds: Double) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_096)!
        var remaining = Int((8_000 * seconds).rounded())
        while remaining > 0 {
            let count = min(remaining, 4_096)
            buffer.frameLength = AVAudioFrameCount(count)
            for index in 0..<count { buffer.floatChannelData![0][index] = 0.1 }
            try file.write(from: buffer)
            remaining -= count
        }
    }
    static func main() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("audio-source-test-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: base) }
        let input = base.appendingPathComponent("selected.caf")
        let root = base.appendingPathComponent("private", isDirectory: true)
        try makeAudio(input, seconds: 1)
        let firstContext = context(), otherContext = context()
        let noOwnedRoot = try Host(root: root)
        try await noOwnedRoot.begin(firstContext)
        do { _ = try await noOwnedRoot.select(input, access: .appOwned, context: firstContext); throw Problem.failure("unconfigured app-owned source accepted") }
        catch Host.Failure.invalidSource { }
        try await noOwnedRoot.cancel()
        let host = try Host(root: root, appOwnedSourceDirectory: base)
        try await host.begin(firstContext)
        let selected = try await host.select(input, access: .appOwned, context: firstContext)
        try check(selected.bytes > 0 && abs(selected.duration - 1) < 0.001, "source metadata")
        try check(try count(root) == 1, "staged copy")
        try await unavailable { _ = try await host.approve(selected, context: otherContext) }
        let handle = try await host.approve(selected, context: firstContext)
        try await unavailable { _ = try await host.approve(selected, context: firstContext) }
        try await unavailable { _ = try await host.use(handle, context: otherContext) { _ in true } }
        let consumed = try await host.use(handle, context: firstContext) { url in
            FileManager.default.fileExists(atPath: url.path) && url != input
        }
        try check(consumed, "worker receives app-owned copy")
        try check(try count(root) == 0, "consumed source removed")
        try await unavailable { _ = try await host.use(handle, context: firstContext) { _ in true } }
        try check(fm.fileExists(atPath: input.path), "original must remain")

        // The real offline mixer can consume the approved private copy; this
        // does not publish the output or connect it to a chat or model.
        let mixSelection = try await host.select(input, access: .appOwned, context: firstContext)
        let mixHandle = try await host.approve(mixSelection, context: firstContext)
        let output = base.appendingPathComponent("mix.caf")
        let mixed = try await host.use(mixHandle, context: firstContext) { staged in
            try AudioSpeechMixer.mix(source: staged, destination: output)
            return FileManager.default.fileExists(atPath: output.path)
        }
        try check(mixed && (try count(root)) == 0, "real offline mixer consumed and retired source")
        try fm.removeItem(at: output)

        let cancelledSelection = try await host.select(input, access: .appOwned, context: firstContext)
        let cancelledHandle = try await host.approve(cancelledSelection, context: firstContext)
        let cancelled = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            do { _ = try await host.use(cancelledHandle, context: firstContext) { _ in true }; return false }
            catch is CancellationError { return true } catch { return false }
        }.value
        try check(cancelled, "already cancelled use must not run")
        let afterCancel = try await host.use(cancelledHandle, context: firstContext) { _ in true }
        try check(afterCancel, "cancelled preflight must not consume grant")

        let toRevoke = try await host.select(input, access: .appOwned, context: firstContext)
        let revokedHandle = try await host.approve(toRevoke, context: firstContext)
        try await unavailable { try await host.revoke(toRevoke, context: otherContext) }
        try await host.revoke(toRevoke, context: firstContext)
        try await unavailable { _ = try await host.use(revokedHandle, context: firstContext) { _ in true } }
        let pending = try await host.select(input, access: .appOwned, context: firstContext)
        try await host.cancel()
        try check(try count(root) == 0, "pending selection removed on cancel")
        try await unavailable { _ = try await host.approve(pending, context: firstContext) }

        try await host.begin(firstContext)
        let running = try await host.select(input, access: .appOwned, context: firstContext)
        let runningHandle = try await host.approve(running, context: firstContext)
        let gate = Gate()
        let worker = Task {
            try await host.use(runningHandle, context: firstContext) { url in
                await gate.hold() // deliberately ignores cancellation
                return FileManager.default.fileExists(atPath: url.path)
            }
        }
        await gate.waitForStart()
        try await host.begin(otherContext)
        try check(try count(root) == 1, "running source retained until worker stops")
        let draining = await host.cleanupStatus()
        try check(draining.workersInFlight == 1, "running worker reported as draining")
        await gate.release()
        do { _ = try await worker.value; throw Problem.failure("stale result published") }
        catch is CancellationError { }
        try check(try count(root) == 0, "revoked worker source removed after return")
        let drained = await host.cleanupStatus()
        try check(drained.workersInFlight == 0 && drained.importsInFlight == 0, "cleanup drained")

        // An old worker finishing after a new selection must not cancel the new
        // selection's expiry timer.
        let timed = try Host(root: root, appOwnedSourceDirectory: base, lifetime: 0.4)
        try await timed.begin(firstContext)
        let old = try await timed.select(input, access: .appOwned, context: firstContext)
        let oldHandle = try await timed.approve(old, context: firstContext)
        let oldGate = Gate()
        let oldWorker = Task { try await timed.use(oldHandle, context: firstContext) { _ in
            await oldGate.hold(); return true
        } }
        await oldGate.waitForStart()
        try await timed.begin(otherContext)
        let new = try await timed.select(input, access: .appOwned, context: otherContext)
        let newHandle = try await timed.approve(new, context: otherContext)
        await oldGate.release()
        do { _ = try await oldWorker.value; throw Problem.failure("stale worker returned") }
        catch is CancellationError { }
        try await Task.sleep(for: .milliseconds(600))
        try await unavailable { _ = try await timed.use(newHandle, context: otherContext) { _ in true } }
        try check(try count(root) == 0, "expired selection cleaned after old worker")
        try await timed.cancel()

        let linked = base.appendingPathComponent("link.caf")
        try fm.createSymbolicLink(at: linked, withDestinationURL: input)
        do { _ = try await host.select(linked, access: .appOwned, context: otherContext); throw Problem.failure("symlink accepted") }
        catch Host.Failure.invalidSource { }

        let exact = base.appendingPathComponent("exact.caf")
        try makeAudio(exact, seconds: 120)
        let boundary = try await host.select(exact, access: .appOwned, context: otherContext)
        try check(abs(boundary.duration - 120) < 0.001, "120 second boundary")
        try await host.cancel()
        try await host.begin(otherContext)
        let long = base.appendingPathComponent("long.caf")
        try makeAudio(long, seconds: 120.01)
        do { _ = try await host.select(long, access: .appOwned, context: otherContext); throw Problem.failure("long source accepted") }
        catch Host.Failure.tooLong { }
        try check(try count(root) == 0, "long source partial cleaned")
        let large = base.appendingPathComponent("large.caf")
        _ = fm.createFile(atPath: large.path, contents: nil)
        let file = try FileHandle(forWritingTo: large)
        try file.truncate(atOffset: UInt64(AudioSpeechMixer.maximumInputBytes + 1))
        try file.close()
        do { _ = try await host.select(large, access: .appOwned, context: otherContext); throw Problem.failure("oversized source accepted") }
        catch Host.Failure.tooLarge { }
        try check(try count(root) == 0, "oversized source not staged")
        _ = try await host.select(input, access: .appOwned, context: otherContext)
        try fm.setAttributes([.posixPermissions: 0o400], ofItemAtPath: root.path)
        var cleanupFailed = false
        do { try await host.cancel() } catch Host.Failure.cleanupFailed { cleanupFailed = true }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        try check(cleanupFailed, "cleanup failure must be reported")
        try await host.retryCleanup()
        try check(try count(root) == 0, "failed cleanup retried")
        try await host.cancel()
        do { _ = try Host(root: root, appOwnedSourceDirectory: base, lifetime: 301); throw Problem.failure("invalid lifetime accepted") }
        catch Host.Failure.invalidLifetime { }
        print("AudioMixSelectedSource checks passed")
    }
}

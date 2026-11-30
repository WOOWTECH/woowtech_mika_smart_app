import AVFoundation
import Foundation

private actor Gate {
    private var started = false
    private var waiting: CheckedContinuation<Void, Never>?
    private var stopped: CheckedContinuation<Void, Never>?
    func hold() async {
        started = true; waiting?.resume(); waiting = nil
        await withCheckedContinuation { stopped = $0 }
    }
    func wait() async {
        if !started { await withCheckedContinuation { waiting = $0 } }
    }
    func release() { stopped?.resume(); stopped = nil }
}

@main
struct AudioMixRenderChecks {
    typealias Host = AudioMixSelectedSource
    enum Problem: Error { case failed(String), rejected }
    static func check(_ value: @autoclosure () throws -> Bool, _ reason: String) throws {
        if try !value() { throw Problem.failed(reason) }
    }
    static func count(_ root: URL) throws -> Int {
        guard FileManager.default.fileExists(atPath: root.path) else { return 0 }
        return try FileManager.default.contentsOfDirectory(atPath: root.path).count
    }
    static func main() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("mix-render-check-" + UUID().uuidString)
        try fm.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: base) }
        let source = base.appendingPathComponent("input.caf")
        let inputFormat = AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1)!
        do {
            let input = try AVAudioFile(forWriting: source, settings: inputFormat.settings)
            let buffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: 8_000)!
            buffer.frameLength = 8_000
            for i in 0..<8_000 { buffer.floatChannelData![0][i] = 0.1 }
            try input.write(from: buffer)
        }
        let inputRoot = base.appendingPathComponent("sources")
        let outputRoot = base.appendingPathComponent("outputs")
        let host = try Host(root: inputRoot, appOwnedSourceDirectory: base)
        let session = try AudioMixRenderSession(host: host, root: outputRoot)
        let context = Host.Context(conversation: UUID(), request: UUID())
        let other = Host.Context(conversation: UUID(), request: UUID())
        func grant() async throws -> Host.Handle {
            try await host.begin(context)
            let selection = try await host.select(source, access: .appOwned, context: context)
            return try await host.approve(selection, context: context)
        }
        try await session.begin(context)
        let approved = try await grant()
        do { _ = try await session.mix(approved, context: other); throw Problem.failed("wrong context accepted") }
        catch AudioMixRenderSession.Failure.unavailable { }
        let guessed = Host.Handle(rawValue: UUID().uuidString)!
        do { _ = try await session.mix(guessed, context: context); throw Problem.failed("unapproved source accepted") }
        catch Host.Failure.unavailable { }
        let output = try await session.mix(approved, context: context)
        try check(try count(inputRoot) == 0, "source retained after render")
        do { _ = try await session.handoff(output, context: other) { _ in true }; throw Problem.failed("wrong handoff context accepted") }
        catch AudioMixRenderSession.Failure.unavailable { }
        let destination = base.appendingPathComponent("adopted.caf")
        let receipt = try await session.handoff(output, context: context) { url in
            try FileManager.default.moveItem(at: url, to: destination)
            return true
        }
        try check(receipt.value && !receipt.cleanupPending && fm.fileExists(atPath: destination.path), "atomic handoff")
        let audio = try AVAudioFile(forReading: destination)
        try check(audio.length == 32_000, "render output duration")
        do { _ = try await session.handoff(output, context: context) { _ in true }; throw Problem.failed("handoff repeated") }
        catch AudioMixRenderSession.Failure.unavailable { }
        try check(try count(outputRoot) == 0, "adopted output left in staging")

        let rejected = try await session.mix(try await grant(), context: context)
        do { _ = try await session.handoff(rejected, context: context) { _ -> Bool in throw Problem.rejected }; throw Problem.failed("handoff failure lost") }
        catch Problem.rejected { }
        try check(try count(outputRoot) == 0, "failed handoff left output")

        let cleanup = try await session.mix(try await grant(), context: context)
        let cleanupReceipt = try await session.handoff(cleanup, context: context) { _ in
            try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: outputRoot.path)
            return true
        }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: outputRoot.path)
        try check(cleanupReceipt.value && cleanupReceipt.cleanupPending, "published result must report cleanup separately")
        try await session.retryCleanup()
        try check(try count(outputRoot) == 0, "cleanup retry")
        try await session.cancel()

        let gate = Gate()
        let slow = try AudioMixRenderSession(host: host, root: outputRoot) { _, destination, _ in
            await gate.hold() // Deliberately ignores cancellation and writes late.
            try Data([1, 2, 3]).write(to: destination)
        }
        try await slow.begin(context)
        let delayed = try await grant()
        let worker = Task { try await slow.mix(delayed, context: context) }
        await gate.wait()
        try await slow.cancel()
        let pending = await slow.cleanupStatus()
        try check(pending.rendering, "worker was reported stopped too early")
        await gate.release()
        do { _ = try await worker.value; throw Problem.failed("cancelled output published") }
        catch is CancellationError { }
        let finished = await slow.cleanupStatus()
        try check(!finished.rendering && finished.failedRemovals == 0, "worker cleanup incomplete")
        try check(try count(outputRoot) == 0 && count(inputRoot) == 0, "cancel left private files")
        print("AudioMixRenderSession checks passed")
    }
}

import AssistantDocuments
import AVFoundation
import Foundation

@main
@MainActor
struct ChatAudioMixFlowChecks {
    enum Problem: Error { case failed(String) }
    final class RemovalProbe {
        var attempts = 0
        var failuresRemaining = 0
        var scheduled: [() -> Void] = []
        func remove(_ url: URL) throws {
            attempts += 1
            if failuresRemaining > 0 {
                failuresRemaining -= 1
                throw CocoaError(.fileWriteNoPermission)
            }
            try FileManager.default.removeItem(at: url)
        }
    }
    static func check(_ value: @autoclosure () -> Bool, _ reason: String) throws {
        if !value() { throw Problem.failed(reason) }
    }
    static func wait(_ predicate: @MainActor () -> Bool) async throws {
        for _ in 0..<500 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw Problem.failed("state timed out")
    }

    enum Invalidation { case cancel, switchConversation, release }
    static func checkStaleHandoff(_ kind: Invalidation, source: URL, base: URL) async throws {
        let probe = RemovalProbe()
        probe.failuresRemaining = 1
        let directory = base.appendingPathComponent("stale-" + UUID().uuidString)
        let files = AudioSpeechTemporaryFiles(directory: directory,
            schedule: { _, work in probe.scheduled.append(work) }, removeItem: probe.remove)
        let conversation = UUID().uuidString
        var current = conversation
        var flow: ChatAudioMix?
        flow = ChatAudioMix(workRoot: base.appendingPathComponent("work-" + UUID().uuidString),
            files: files, appOwnedSourceDirectory: base, afterHandoff: {
                switch kind {
                case .cancel: flow?.cancel()
                case .switchConversation: current = UUID().uuidString
                case .release: flow = nil
                }
            })
        flow?.open(conversationID: conversation, isCurrent: { $0.uuidString == current })
        guard let approval = flow?.sheet?.controller else { throw Problem.failed("missing stale sheet") }
        approval.start()
        try await wait { approval.phase == .ready }
        approval.picked(source, access: .appOwned)
        try await wait { if case .review = approval.phase { return true }; return false }
        approval.approve()
        try await wait { !probe.scheduled.isEmpty }
        try check(probe.attempts == 1 && files.pendingRetiredCount() == 1, "failed handoff cleanup not tracked")
        try check(flow?.result == nil, "stale handoff was published")
        if case .release = kind { try check(flow == nil, "controller was retained") }
        probe.scheduled.removeFirst()()
        try check(probe.attempts == 2 && files.pendingRetiredCount() == 0, "handoff retry did not remove file")
        let remaining = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        try check(remaining.isEmpty, "retired handoff still exists")
        flow = nil
    }

    static func checkBoundedRetirement(base: URL) throws {
        let probe = RemovalProbe()
        probe.failuresRemaining = 10
        let files = AudioSpeechTemporaryFiles(directory: base.appendingPathComponent("bounded"),
            schedule: { _, work in probe.scheduled.append(work) }, removeItem: probe.remove)
        let url = try files.reserve()
        try Data("fake".utf8).write(to: url)
        try check(!files.retireWithRetry(url), "injected removal failure was ignored")
        for _ in 0..<3 {
            try check(probe.scheduled.count == 1, "retry was not bounded or duplicated")
            probe.scheduled.removeFirst()()
        }
        try check(probe.scheduled.isEmpty && probe.attempts == 4 && files.pendingRetiredCount() == 1,
                  "exhausted cleanup was not retained")
        probe.failuresRemaining = 0
        files.clean()
        try check(files.pendingRetiredCount() == 0 && !FileManager.default.fileExists(atPath: url.path),
                  "later cleanup did not remove the retained file")
    }
    static func main() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("chat-audio-flow-" + UUID().uuidString)
        try fm.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: base) }
        let source = base.appendingPathComponent("fake.caf")
        let format = AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1)!
        do {
            let file = try AVAudioFile(forWriting: source, settings: format.settings)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_000)!
            buffer.frameLength = 8_000
            for index in 0..<8_000 { buffer.floatChannelData![0][index] = 0.1 }
            try file.write(from: buffer)
        }
        let files = AudioSpeechTemporaryFiles(directory: base.appendingPathComponent("results"), schedule: { _, _ in })
        let flow = ChatAudioMix(workRoot: base.appendingPathComponent("work"), files: files, appOwnedSourceDirectory: base)
        let conversation = UUID().uuidString
        var activeConversation = conversation
        let isCurrent: @MainActor (UUID) -> Bool = { $0.uuidString == activeConversation }
        flow.open(conversationID: conversation, isCurrent: isCurrent)
        guard let first = flow.sheet?.controller else { throw Problem.failed("missing selection sheet") }
        first.start()
        try await wait { first.phase == .ready }
        first.picked(source, access: .appOwned)
        try await wait { if case .review = first.phase { return true }; return false }
        try check(flow.state == .choosing && flow.result == nil, "selection produced output without consent")
        // SwiftUI may clear the binding before calling onDismiss.
        flow.sheet = nil
        flow.sheetDismissed()
        first.approve()
        try await Task.sleep(for: .milliseconds(100))
        try check(flow.state == .idle && flow.result == nil, "cancelled selection produced output")

        flow.open(conversationID: conversation, isCurrent: isCurrent)
        guard let switched = flow.sheet?.controller else { throw Problem.failed("missing switch sheet") }
        switched.start()
        try await wait { switched.phase == .ready }
        switched.picked(source, access: .appOwned)
        try await wait { if case .review = switched.phase { return true }; return false }
        activeConversation = UUID().uuidString // Before SwiftUI delivers its onChange callback.
        switched.approve()
        try await Task.sleep(for: .milliseconds(100))
        try check(flow.result == nil, "switched conversation produced output")
        flow.cancel()

        activeConversation = conversation
        flow.open(conversationID: conversation, isCurrent: isCurrent)
        guard let second = flow.sheet?.controller else { throw Problem.failed("missing second sheet") }
        second.start()
        try await wait { second.phase == .ready }
        second.picked(source, access: .appOwned)
        try await wait { if case .review = second.phase { return true }; return false }
        second.approve(); second.approve()
        try await wait { flow.state == .ready || flow.state == .failed }
        try check(flow.state == .ready, "approved render failed")
        flow.sheetDismissed()
        guard let result = flow.result else { throw Problem.failed("missing result card") }
        let audio = try AVAudioFile(forReading: result)
        try check(audio.length == 32_000, "rendered output length")
        guard let share = flow.beginShare() else { throw Problem.failed("missing share") }
        try check(share.url == result && flow.beginShare() == nil, "duplicate share admitted")
        flow.cancel()
        try check(fm.fileExists(atPath: result.path), "active share lost its file")
        flow.endShare()
        files.clean(now: Date().addingTimeInterval(AudioSpeechTemporaryFiles.shareGrace + 1))
        try check(!fm.fileExists(atPath: result.path), "shared file not retired after grace")
        try check(fm.fileExists(atPath: source.path), "original source was removed")
        for kind in [Invalidation.cancel, .switchConversation, .release] {
            try await checkStaleHandoff(kind, source: source, base: base)
        }
        try checkBoundedRetirement(base: base)
        print("ChatAudioMix flow checks passed (8 scenarios)")
    }
}

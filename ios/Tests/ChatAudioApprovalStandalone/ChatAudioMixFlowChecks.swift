import AssistantDocuments
import AVFoundation
import Foundation

@main
@MainActor
struct ChatAudioMixFlowChecks {
    enum Problem: Error { case failed(String) }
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
        print("ChatAudioMix flow checks passed (4 scenarios)")
    }
}

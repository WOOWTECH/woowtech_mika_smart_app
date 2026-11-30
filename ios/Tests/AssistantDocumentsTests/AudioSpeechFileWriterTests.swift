import AVFoundation
import XCTest
@testable import AssistantDocuments

final class AudioSpeechFileWriterTests: XCTestCase {
    private func buffer(frames: AVAudioFrameCount, rate: Double = 8_000) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: max(1, frames))!
        pcm.frameLength = frames
        if frames > 0 { for i in 0..<Int(frames) { pcm.floatChannelData![0][i] = 0.25 } }
        return pcm
    }
    private func destination() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("audio-speech-test-\(UUID()).caf")
    }
    func testWritesReadableAudioAndCompletesOnce() throws {
        let url = destination(); defer { try? FileManager.default.removeItem(at: url) }
        var outcomes: [Result<URL, Error>] = []
        let writer = AudioSpeechFileWriter(url: url) { outcomes.append($0) }
        writer.append(buffer(frames: 800))
        writer.append(buffer(frames: 0))
        writer.append(buffer(frames: 800))
        XCTAssertEqual(outcomes.count, 1)
        XCTAssertEqual(try outcomes[0].get(), url)
        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(file.length, 800)
        let output = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 800)!
        try file.read(into: output)
        XCTAssertEqual(output.floatChannelData![0][400], 0.25, accuracy: 0.001)
    }
    func testLimitAndCancelRemovePartialFilesAndIgnoreLateBuffers() {
        for cancel in [false, true] {
            let url = destination(); defer { try? FileManager.default.removeItem(at: url) }
            var outcomes: [Result<URL, Error>] = []
            let writer = AudioSpeechFileWriter(url: url, maximumSeconds: 0.1) { outcomes.append($0) }
            writer.append(buffer(frames: 400))
            if cancel { writer.cancel() } else { writer.append(buffer(frames: 401)) }
            writer.append(buffer(frames: 0))
            XCTAssertEqual(outcomes.count, 1)
            XCTAssertThrowsError(try outcomes[0].get())
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        }
    }
    func testEmptySpeechDoesNotCreateAFile() {
        let url = destination()
        var failed = false
        let writer = AudioSpeechFileWriter(url: url) { if case .failure = $0 { failed = true } }
        writer.append(buffer(frames: 0))
        XCTAssertTrue(failed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
}

extension AudioSpeechFileWriterTests {
    func testSystemChineseVoiceProducesAudioWhenAvailable() throws {
        guard let voice = AVSpeechSynthesisVoice(language: "zh-TW") else {
            throw XCTSkip("No zh-TW system voice is installed on this host")
        }
        let url = destination(); defer { try? FileManager.default.removeItem(at: url) }
        let done = expectation(description: "Chinese speech written")
        var outcome: Result<URL, Error>?
        let sink = AudioSpeechFileWriter(url: url) { result in outcome = result; done.fulfill() }
        let synth = AVSpeechSynthesizer()
        let utterance = AVSpeechUtterance(string: "你好，這是中文語音測試。")
        utterance.voice = voice
        synth.write(utterance) { sink.append($0) }
        wait(for: [done], timeout: 25)
        synth.stopSpeaking(at: .immediate)
        sink.cancel()
        XCTAssertNotNil(outcome)
        if let outcome {
            _ = try outcome.get()
            let file = try AVAudioFile(forReading: url)
            XCTAssertGreaterThan(file.length, 0)
            let pcm = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8_192)!
            var peak: Float = 0
            while file.framePosition < file.length {
                try file.read(into: pcm)
                guard pcm.frameLength > 0, let channels = pcm.floatChannelData else { break }
                for channel in 0..<Int(pcm.format.channelCount) {
                    for frame in 0..<Int(pcm.frameLength) { peak = max(peak, abs(channels[channel][frame])) }
                }
            }
            XCTAssertGreaterThan(peak, 0.0001, "Rendered speech must contain non-silent samples")
        }
    }
}

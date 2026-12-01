import AVFoundation
import XCTest
@testable import AssistantDocuments

final class AudioSpeechMixerTests: XCTestCase {
    private func fixture(_ body: (URL, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("speech-mix-test-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root.appendingPathComponent("input.caf"), root.appendingPathComponent("output.caf"))
    }

    private func input(_ url: URL, seconds: Int = 1, rate: Double = 48_000,
                       channels: AVAudioChannelCount = 2, amplitude: Float = 0.5) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings,
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_096)!
        var remaining = Int(rate) * seconds
        var offset = 0
        while remaining > 0 {
            let frames = min(remaining, Int(buffer.frameCapacity))
            buffer.frameLength = AVAudioFrameCount(frames)
            for channel in 0..<Int(channels) {
                for frame in 0..<frames {
                    buffer.floatChannelData![channel][frame] = amplitude * Float(sin(Double(offset + frame) * 0.05))
                }
            }
            try file.write(from: buffer)
            remaining -= frames; offset += frames
        }
    }

    func testConvertsStereoRecordingAndKeepsDurationAndSource() throws {
        try fixture { source, destination in
            try input(source)
            try AudioSpeechMixer.mix(source: source, destination: destination)
            XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
            let output = try AVAudioFile(forReading: destination)
            XCTAssertEqual(output.processingFormat.channelCount, 1)
            XCTAssertEqual(output.processingFormat.sampleRate, 32_000, accuracy: 0.01)
            XCTAssertEqual(Double(output.length), 32_000, accuracy: 3)
            let buffer = AVAudioPCMBuffer(pcmFormat: output.processingFormat, frameCapacity: 4_096)!
            try output.read(into: buffer)
            let samples = (0..<Int(buffer.frameLength)).map { buffer.floatChannelData![0][$0] }
            XCTAssertGreaterThan(samples.map { abs($0) }.max() ?? 0, 0.05)
            XCTAssertLessThanOrEqual(samples.map { abs($0) }.max() ?? 1, 0.981)
        }
    }

    func testTwoMinuteRecordingIsAcceptedWithBoundedOutput() throws {
        try fixture { source, destination in
            try input(source, seconds: 120, rate: 8_000, channels: 1)
            let bytes = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize!
            XCTAssertLessThanOrEqual(bytes, AudioSpeechMixer.maximumInputBytes)
            // Also exercises coordinated reads without requiring a provider account.
            let coordinator = NSFileCoordinator(filePresenter: nil)
            try AudioSpeechMixer.mix(source: source, destination: destination, coordinator: coordinator)
            let output = try AVAudioFile(forReading: destination)
            XCTAssertGreaterThanOrEqual(output.length, 120 * 32_000 - 3)
            XCTAssertLessThanOrEqual(output.length, 120 * 32_000)
            XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        }
    }

    func testTwoMinuteAccentsOccurEveryTwentySeconds() {
        let rate = AVAudioFramePosition(AudioSpeechMixer.sampleRate)
        for second in [0, 20, 40, 60, 80, 100] {
            let onset = AVAudioFramePosition(second) * rate
            XCTAssertGreaterThan(AudioSpeechDucker.accent(at: onset + 80), 0.1)
            XCTAssertLessThan(abs(AudioSpeechDucker.accent(at: onset + 10 * rate + 80)), 0.0001)
        }
        func energy(at second: Int) -> Double {
            var duck = AudioSpeechDucker(bpm: 100, totalFrames: 120 * rate)
            return (0..<2_560).reduce(0.0) { sum, offset in
                let frame = AVAudioFramePosition(second) * rate + AVAudioFramePosition(offset)
                let value = Double(duck.next(voice: 0, frame: frame))
                return sum + value * value
            }
        }
        for second in [20, 40, 60, 80, 100] {
            XCTAssertGreaterThan(energy(at: second), energy(at: second + 3) * 1.5)
        }
    }

    func testDuckingRespondsToVoiceAndRecoversAfterSilence() {
        var duck = AudioSpeechDucker(bpm: 100)
        for frame in 0..<32_000 { _ = duck.next(voice: 0.5, frame: AVAudioFramePosition(frame)) }
        let duringVoice = duck.backingGain
        for frame in 32_000..<96_000 { _ = duck.next(voice: 0, frame: AVAudioFramePosition(frame)) }
        XCTAssertLessThan(duringVoice, 0.08)
        XCTAssertGreaterThan(duck.backingGain, 0.21)
    }

    func testCancellationAndSilentInputRemovePartialOutput() throws {
        enum Cancel: Error { case requested }
        try fixture { source, destination in
            try input(source)
            var checks = 0
            XCTAssertThrowsError(try AudioSpeechMixer.mix(source: source, destination: destination, checkCancellation: {
                checks += 1
                if checks >= 5 {
                    XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
                    throw Cancel.requested
                }
            }))
            XCTAssertGreaterThanOrEqual(checks, 5)
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
            try FileManager.default.removeItem(at: source)
            try input(source, amplitude: 0)
            XCTAssertThrowsError(try AudioSpeechMixer.mix(source: source, destination: destination))
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        }
    }

    func testCancellationDuringCoordinatedReadRemovesPartialOutput() throws {
        enum Cancel: Error { case requested }
        try fixture { source, destination in
            try input(source)
            let coordinator = NSFileCoordinator(filePresenter: nil)
            var checks = 0
            XCTAssertThrowsError(try AudioSpeechMixer.mix(source: source, destination: destination,
                                                           coordinator: coordinator, checkCancellation: {
                checks += 1
                if checks >= 5 {
                    XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
                    throw Cancel.requested
                }
            }))
            XCTAssertGreaterThanOrEqual(checks, 5)
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        }
    }

    func testRejectsTooLongAndDoesNotOverwriteDestination() throws {
        try fixture { source, destination in
            try input(source, seconds: 121, rate: 8_000, channels: 1)
            XCTAssertThrowsError(try AudioSpeechMixer.mix(source: source, destination: destination))
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
            let existing = Data("do not overwrite".utf8)
            try existing.write(to: destination)
            XCTAssertThrowsError(try AudioSpeechMixer.mix(source: source, destination: destination))
            XCTAssertEqual(try Data(contentsOf: destination), existing)
        }
    }

    func testOversizeInputIsRejectedBeforeAudioDecoding() throws {
        try fixture { source, destination in
            XCTAssertTrue(FileManager.default.createFile(atPath: source.path, contents: nil))
            let handle = try FileHandle(forWritingTo: source)
            try handle.truncate(atOffset: UInt64(AudioSpeechMixer.maximumInputBytes + 1))
            try handle.close()
            XCTAssertThrowsError(try AudioSpeechMixer.mix(source: source, destination: destination)) { error in
                guard let failure = error as? AudioSpeechMixer.Failure,
                      case .invalidInput = failure else {
                    return XCTFail("Expected input-size rejection, got \(error)")
                }
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        }
    }

    func testInvalidAudioAndTempoLeaveNoOutput() throws {
        try fixture { source, destination in
            let garbage = Data("not an audio file".utf8)
            try garbage.write(to: source)
            XCTAssertThrowsError(try AudioSpeechMixer.mix(source: source, destination: destination))
            XCTAssertThrowsError(try AudioSpeechMixer.mix(source: source, destination: destination, bpm: 181))
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
            XCTAssertEqual(try Data(contentsOf: source), garbage)
        }
    }

}

import AVFoundation
import Foundation

/// Offline spoken audio plus a quiet synthesized pulse. Not music generation.
public enum AudioSpeechMixer {
    public enum Failure: Error { case invalidInput, unsupportedFormat, tooLong, conversion, outputExists }
    public static let maximumSeconds: Double = 90
    public static let maximumInputBytes = 32 * 1_048_576
    public static let sampleRate: Double = 32_000

    /// Streams a local recording or rendered system speech to a new mono CAF.
    /// The caller owns the destination. Partial output is removed on failure.
    public static func mix(source: URL, destination: URL, bpm: Int = 100,
                           checkCancellation: () throws -> Void = { try Task.checkCancellation() }) throws {
        guard (60...180).contains(bpm), source.isFileURL, destination.isFileURL,
              source.standardizedFileURL != destination.standardizedFileURL else { throw Failure.invalidInput }
        guard !FileManager.default.fileExists(atPath: destination.path) else { throw Failure.outputExists }
        try checkCancellation()
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey,
                                                            .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        if values.isUbiquitousItem == true && values.ubiquitousItemDownloadingStatus != .current {
            throw Failure.invalidInput
        }
        guard values.isRegularFile == true, let size = values.fileSize,
              size > 0, size <= maximumInputBytes else { throw Failure.invalidInput }
        let input = try AVAudioFile(forReading: source, commonFormat: .pcmFormatFloat32, interleaved: false)
        let sourceFormat = input.processingFormat
        guard sourceFormat.sampleRate.isFinite, (8_000...192_000).contains(sourceFormat.sampleRate),
              (1...2).contains(sourceFormat.channelCount), input.length > 0 else { throw Failure.unsupportedFormat }
        guard Double(input.length) / sourceFormat.sampleRate <= maximumSeconds else { throw Failure.tooLong }
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let converter = AVAudioConverter(from: sourceFormat, to: format),
              let sourceBuffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: 4_096),
              let outputBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_096) else { throw Failure.unsupportedFormat }

        var output: AVAudioFile?
        var succeeded = false
        defer {
            output = nil
            if !succeeded { try? FileManager.default.removeItem(at: destination) }
        }
        output = try AVAudioFile(forWriting: destination, settings: format.settings,
                                 commonFormat: .pcmFormatFloat32, interleaved: false)
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                               ofItemAtPath: destination.path)
        #endif
        var total: AVAudioFramePosition = 0
        let expectedFrames = AVAudioFramePosition((Double(input.length) * sampleRate / sourceFormat.sampleRate).rounded(.up))
        var detector = AudioSpeechDucker(bpm: bpm, totalFrames: expectedFrames)
        var stalled = 0
        var peak: Float = 0
        while true {
            try checkCancellation()
            var readError: Error?
            var conversionError: NSError?
            outputBuffer.frameLength = 0
            let status = converter.convert(to: outputBuffer, error: &conversionError) { requested, state in
                if input.framePosition >= input.length {
                    state.pointee = .endOfStream
                    return nil
                }
                do {
                    let count = min(requested, sourceBuffer.frameCapacity)
                    guard count > 0 else { state.pointee = .noDataNow; return nil }
                    try input.read(into: sourceBuffer, frameCount: count)
                    guard sourceBuffer.frameLength > 0 else { readError = Failure.invalidInput; state.pointee = .endOfStream; return nil }
                    state.pointee = .haveData
                    return sourceBuffer
                } catch {
                    readError = error
                    state.pointee = .endOfStream
                    return nil
                }
            }
            try checkCancellation()
            if let readError { throw readError }
            if let conversionError { throw conversionError }
            guard status != .error, let samples = outputBuffer.floatChannelData?[0] else { throw Failure.conversion }
            let count = Int(outputBuffer.frameLength)
            guard total + AVAudioFramePosition(count) <= AVAudioFramePosition(sampleRate * maximumSeconds) else {
                throw Failure.tooLong
            }
            for i in 0..<count {
                guard samples[i].isFinite else { throw Failure.invalidInput }
                peak = max(peak, abs(samples[i]))
                samples[i] = detector.next(voice: samples[i], frame: total + AVAudioFramePosition(i))
            }
            if count > 0 {
                try output?.write(from: outputBuffer)
                total += AVAudioFramePosition(count)
                stalled = 0
            } else { stalled += 1 }
            if status == .endOfStream { break }
            guard stalled < 8 else { throw Failure.conversion }
        }
        guard total > 0, peak > 0.0001 else { throw Failure.invalidInput }
        try checkCancellation()
        output = nil
        succeeded = true
    }
}

/// Simple envelope follower with fast ducking and slower recovery. This is not
/// voice isolation: loud noise can also lower the backing pulse.
struct AudioSpeechDucker {
    let bpm: Int
    let totalFrames: AVAudioFramePosition?
    private(set) var envelope: Float = 0
    private(set) var backingGain: Float = 0.22

    init(bpm: Int, totalFrames: AVAudioFramePosition? = nil) { self.bpm = bpm; self.totalFrames = totalFrames }

    mutating func next(voice: Float, frame: AVAudioFramePosition) -> Float {
        let value = max(-1, min(1, voice))
        envelope = max(abs(value), envelope * 0.9995)
        let target: Float = envelope > 0.025 ? 0.06 : 0.22
        let smoothing: Float = target < backingGain ? 0.003 : 0.000125
        backingGain += (target - backingGain) * smoothing
        let time = Double(frame) / AudioSpeechMixer.sampleRate
        let phase = time.truncatingRemainder(dividingBy: 60.0 / Double(bpm))
        let kick = sin(2 * .pi * 65 * phase) * exp(-phase * 20) * 0.32
        let pulse = sin(2 * .pi * 220 * time) * exp(-phase * 7) * 0.08
        let remaining = totalFrames.map { max(0, Double($0 - frame) / AudioSpeechMixer.sampleRate) } ?? 1
        let fade = Float(min(1, time * 100, remaining * 100))
        let mixed = value * 0.75 + Float(kick + pulse) * backingGain * fade
        return max(-0.98, min(0.98, mixed))
    }
}

import AVFoundation
import Foundation

/// Collects the buffers from AVSpeechSynthesizer.write into one bounded CAF file.
/// The synthesizer owns its callback queue, so cancellation and writes share a lock.
public final class AudioSpeechFileWriter {
    public enum Failure: Error { case invalidBuffer, tooLong, empty, cancelled }
    private let lock = NSLock()
    private let url: URL
    private let maximumSeconds: Double
    private let completion: (Result<URL, Error>) -> Void
    private var file: AVAudioFile?
    private var frames: AVAudioFramePosition = 0
    private var finished = false

    public init(url: URL, maximumSeconds: Double = 90, completion: @escaping (Result<URL, Error>) -> Void) {
        self.url = url
        self.maximumSeconds = maximumSeconds
        self.completion = completion
    }

    public func append(_ buffer: AVAudioBuffer) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        do {
            guard let pcm = buffer as? AVAudioPCMBuffer else { throw Failure.invalidBuffer }
            if pcm.frameLength == 0 {
                guard frames > 0 else { throw Failure.empty }
                finished = true
                file = nil // close before handing the URL to the caller
                lock.unlock()
                completion(.success(url))
                return
            }
            let format = pcm.format
            guard format.sampleRate.isFinite, format.sampleRate > 0, format.sampleRate <= 192_000,
                  format.channelCount > 0, format.channelCount <= 2,
                  [.pcmFormatFloat32, .pcmFormatInt16, .pcmFormatInt32].contains(format.commonFormat),
                  maximumSeconds > 0, maximumSeconds <= 90 else { throw Failure.invalidBuffer }
            if let existing = file, existing.processingFormat != format { throw Failure.invalidBuffer }
            let next = frames + AVAudioFramePosition(pcm.frameLength)
            guard Double(next) <= format.sampleRate * maximumSeconds,
                  Double(next) * Double(format.channelCount) * 4 <= 32 * 1_048_576 else { throw Failure.tooLong }
            if file == nil {
                file = try AVAudioFile(forWriting: url, settings: format.settings,
                                       commonFormat: format.commonFormat, interleaved: format.isInterleaved)
            }
            try file?.write(from: pcm)
            frames = next
            lock.unlock()
        } catch {
            finished = true
            file = nil
            try? FileManager.default.removeItem(at: url)
            lock.unlock()
            completion(.failure(error))
        }
    }

    public func cancel() {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        file = nil
        try? FileManager.default.removeItem(at: url)
        lock.unlock()
        completion(.failure(Failure.cancelled))
    }
}

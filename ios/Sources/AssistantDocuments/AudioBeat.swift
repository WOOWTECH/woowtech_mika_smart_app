import Foundation

/// A deterministic synthesized rhythm, not a text-to-music model or voice.
public struct AudioBeat: Equatable, Sendable {
    public let seconds: Int
    public let bpm: Int
    public let accentEvery: Int
    public init(seconds: Int, bpm: Int, accentEvery: Int) throws {
        guard (1...180).contains(seconds), (60...180).contains(bpm), (1...60).contains(accentEvery) else {
            throw DocumentCreationError.invalidCommand
        }
        self.seconds = seconds; self.bpm = bpm; self.accentEvery = accentEvery
    }

    /// Mono PCM WAV. Bounded to 180 seconds and checked for cancellation.
    public func wav() throws -> Data {
        let sampleRate = 32_000
        let frames = seconds * sampleRate
        let byteCount = frames * 2
        var data = Data(); data.reserveCapacity(44 + byteCount)
        func le16(_ x: UInt16) { data.append(UInt8(x & 255)); data.append(UInt8((x >> 8) & 255)) }
        func le32(_ x: UInt32) { le16(UInt16(x & 65535)); le16(UInt16(x >> 16)) }
        data.append(contentsOf: Array("RIFF".utf8)); le32(UInt32(36 + byteCount))
        data.append(contentsOf: Array("WAVEfmt ".utf8)); le32(16); le16(1); le16(1)
        le32(UInt32(sampleRate)); le32(UInt32(sampleRate * 2)); le16(2); le16(16)
        data.append(contentsOf: Array("data".utf8)); le32(UInt32(byteCount))
        let beatSeconds = 60.0 / Double(bpm)
        for frame in 0..<frames {
            if frame % 8192 == 0 { try Task.checkCancellation() }
            let time = Double(frame) / Double(sampleRate)
            let beatPhase = time.truncatingRemainder(dividingBy: beatSeconds)
            let accentPhase = time.truncatingRemainder(dividingBy: Double(accentEvery))
            // Short decaying kick and a quieter two-note pulse. The fixed
            // accent is independent of tempo and occurs at 0, 20, 40… etc.
            let kick = sin(2 * .pi * 65 * beatPhase) * exp(-beatPhase * 20) * 0.32
            let pulse = sin(2 * .pi * (Int(time / beatSeconds) % 2 == 0 ? 220 : 277.18) * time)
                * exp(-beatPhase * 7) * 0.08
            let accent = sin(2 * .pi * 88 * accentPhase) * exp(-accentPhase * 11) * 0.28
            let fade = min(1, time * 10, max(0, (Double(seconds) - time) * 10))
            let sample = Int16((max(-1, min(1, (kick + pulse + accent) * fade)) * 32767).rounded())
            le16(UInt16(bitPattern: sample))
        }
        return data
    }
}

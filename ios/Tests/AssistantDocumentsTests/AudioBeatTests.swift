import XCTest
@testable import AssistantDocuments

final class AudioBeatTests: XCTestCase {
    func testTwoMinuteBeatIsAPlayableLengthPCMFileWithRegularAccents() throws {
        let raw = #"{"action":"file_create","arguments":{"format":"wav","file_name":"workout","beat":{"seconds":120,"bpm":120,"accent_every_seconds":20}}}"#
        let command = try DocumentCreationCommand.parse(raw)
        XCTAssertEqual(command.fileName, "workout.wav")
        let wav = try DocumentCreation.make(command, language: "zh-TW", pdf: { _ in Data() }, file: { _ in nil })
        XCTAssertEqual(String(decoding: wav.prefix(4), as: UTF8.self), "RIFF")
        XCTAssertEqual(String(decoding: wav[8..<12], as: UTF8.self), "WAVE")
        XCTAssertEqual(wav.count, 44 + 120 * 32_000 * 2)
        func sample(_ second: Double) -> Int16 {
            let offset = 44 + Int(second * 32_000) * 2
            return Int16(bitPattern: UInt16(wav[offset]) | UInt16(wav[offset + 1]) << 8)
        }
        // Each 20-second accent adds audible energy over the same beat phase
        // five seconds later, away from the start and end fades.
        func energy(_ start: Double) -> Double {
            (0..<2400).reduce(0.0) { result, frame in
                let x = Double(sample(start + Double(frame) / 32_000)) / 32768
                return result + x * x
            }
        }
        XCTAssertGreaterThan(energy(20), energy(25) * 1.15)
        XCTAssertGreaterThan(energy(40), energy(45) * 1.15)
    }

    func testBeatArgumentsAreStrictAndBounded() throws {
        for args in [#"{"seconds":0,"bpm":120,"accent_every_seconds":20}"#,
                     #"{"seconds":181,"bpm":120,"accent_every_seconds":20}"#,
                     #"{"seconds":120,"bpm":true,"accent_every_seconds":20}"#,
                     #"{"seconds":120,"bpm":120,"accent_every_seconds":20,"voice":"fake"}"#] {
            let command = "{\"action\":\"file_create\",\"arguments\":{\"format\":\"wav\",\"file_name\":\"x\",\"beat\":\(args)}}"
            XCTAssertThrowsError(try DocumentCreationCommand.parse(command))
        }
    }
}

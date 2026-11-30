import Foundation
import XCTest
@testable import AssistantDocuments

final class AudioSpeechTemporaryFilesTests: XCTestCase {
    private func fixture(_ body: (URL, URL, AudioSpeechTemporaryFiles) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("audio-lifecycle-test-\(UUID())")
        let directory = root.appendingPathComponent("owned")
        let legacy = root.appendingPathComponent("legacy")
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = AudioSpeechTemporaryFiles(directory: directory, legacyDirectory: legacy,
                                             maximumFiles: 2, schedule: { _, _ in })
        try body(directory, legacy, files)
    }

    func testReplacingResultRemovesOldFileAndCancelReleasesReservation() throws {
        try fixture { _, _, files in
            let old = try files.reserve()
            try Data("private audio".utf8).write(to: old)
            // A reservation and its enumerated file count as one even if
            // Foundation spells their ancestor paths differently.
            let second = try files.reserve()
            XCTAssertThrowsError(try files.reserve())
            XCTAssertTrue(files.retire(second))
            XCTAssertTrue(files.retire(old))
            XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
            let cancelled = try files.reserve()
            XCTAssertTrue(files.retire(cancelled))
            _ = try files.reserve()
            _ = try files.reserve()
            XCTAssertThrowsError(try files.reserve())
        }
    }

    func testShareLeaseKeepsRetiredSourceUntilCompletionAndGrace() throws {
        try fixture { _, _, files in
            let start = Date(timeIntervalSince1970: 1_000)
            let url = try files.reserve(now: start)
            try Data("voice".utf8).write(to: url)
            files.beginShare(url)
            XCTAssertTrue(files.retire(url, now: start))
            files.clean(now: start.addingTimeInterval(100_000))
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
            let finished = start.addingTimeInterval(100_000)
            files.endShare(url, now: finished)
            files.endShare(url, now: finished.addingTimeInterval(2))
            files.clean(now: finished.addingTimeInterval(29))
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
            files.clean(now: finished.addingTimeInterval(30))
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        }
    }

    func testShareCompletionBeforeReplacementStillHonorsGrace() throws {
        try fixture { _, _, files in
            let start = Date(timeIntervalSince1970: 1_000)
            let url = try files.reserve(now: start)
            try Data("voice".utf8).write(to: url)
            files.beginShare(url)
            files.endShare(url, now: start)
            files.retire(url, now: start.addingTimeInterval(1))
            files.clean(now: start.addingTimeInterval(29))
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
            files.clean(now: start.addingTimeInterval(30))
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        }
    }

    func testPurgeOnlyOldOwnedNamesAndPreservesActiveFiles() throws {
        try fixture { directory, legacy, files in
            let now = Date()
            let active = try files.reserve(now: now)
            try Data("active".utf8).write(to: active)
            let old = legacy.appendingPathComponent("speech-\(UUID().uuidString).caf")
            let unrelated = legacy.appendingPathComponent("notes.caf")
            let recent = directory.appendingPathComponent("speech-\(UUID().uuidString).caf")
            let link = legacy.appendingPathComponent("speech-\(UUID().uuidString).caf")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: unrelated)
            for url in [old, unrelated, recent] { try Data("data".utf8).write(to: url) }
            let past = now.addingTimeInterval(-AudioSpeechTemporaryFiles.retention - 1)
            for url in [old, unrelated, active] {
                try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: url.path)
            }
            files.clean(now: now)
            XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
            XCTAssertNoThrow(try FileManager.default.destinationOfSymbolicLink(atPath: link.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path), "Unrelated file must remain")
            XCTAssertTrue(FileManager.default.fileExists(atPath: recent.path), "Recent speech file must remain")
            XCTAssertTrue(FileManager.default.fileExists(atPath: active.path), "Reserved speech file must remain")
        }
    }
}

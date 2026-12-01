import Foundation
import XCTest
@testable import AssistantPersistence
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

final class BotNativeAttachmentFileTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("audio-cleanup-test-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }
    override func tearDownWithError() throws { try fm.removeItem(at: root) }
    private func makeDirectory() throws -> URL {
        let url = root.appendingPathComponent("bot-audio-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }
    private func put(_ name: String, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try Data("synthetic".utf8).write(to: url)
        return url
    }

    func testRestartRemovesOnlyKnownAudioAndLeavesUnrelatedFiles() throws {
        let stale = try makeDirectory()
        let staleFile = try put("audio.wav", in: stale)
        let mixed = try makeDirectory()
        let known = try put("audio.mp3", in: mixed)
        let unknown = try put("notes.txt", in: mixed)
        let other = root.appendingPathComponent("another-app-data", isDirectory: true)
        try fm.createDirectory(at: other, withIntermediateDirectories: false)
        let otherFile = try put("audio.wav", in: other)
        try BotNativeAudioTempStore(root: root).cleanup()
        XCTAssertFalse(fm.fileExists(atPath: staleFile.path))
        XCTAssertFalse(fm.fileExists(atPath: stale.path))
        XCTAssertFalse(fm.fileExists(atPath: known.path))
        XCTAssertTrue(fm.fileExists(atPath: unknown.path))
        XCTAssertTrue(fm.fileExists(atPath: otherFile.path))
    }

    func testActiveLeaseSurvivesCleanupAndReleaseRemovesItsFile() throws {
        let store = BotNativeAudioTempStore(root: root)
        var lease: BotNativeTemporaryFile? = try store.create(extension: "wav")
        let file = try XCTUnwrap(lease?.url)
        try Data("in use".utf8).write(to: file)
        try store.cleanup()
        XCTAssertTrue(fm.fileExists(atPath: file.path))
        lease = nil
        XCTAssertFalse(fm.fileExists(atPath: file.path))
    }

    func testFailedDeletionIsRetriedAfterRestart() throws {
        var failDeletion = true
        let store = BotNativeAudioTempStore(root: root) { fd, name, flags in
            if failDeletion { return -1 }
            return unlinkat(fd, name, flags)
        }
        var lease: BotNativeTemporaryFile? = try store.create(extension: "wav")
        let file = try XCTUnwrap(lease?.url)
        try Data("in use".utf8).write(to: file)
        lease = nil
        XCTAssertTrue(fm.fileExists(atPath: file.path))
        failDeletion = false
        try BotNativeAudioTempStore(root: root).cleanup()
        XCTAssertFalse(fm.fileExists(atPath: file.path))
    }

    func testDedicatedCleanupIsNotStarvedByUnrelatedLegacyEntries() throws {
        for index in 0..<(BotNativeAudioTempStore.scanLimit + 1) {
            let unrelated = root.appendingPathComponent("unrelated-\(index)")
            XCTAssertTrue(fm.createFile(atPath: unrelated.path, contents: nil))
        }
        let failedStore = BotNativeAudioTempStore(root: root) { _, _, _ in -1 }
        var stale: BotNativeTemporaryFile? = try failedStore.create(extension: "wav")
        let staleFile = try XCTUnwrap(stale?.url)
        try Data("abandoned".utf8).write(to: staleFile)
        stale = nil

        let store = BotNativeAudioTempStore(root: root)
        var active: BotNativeTemporaryFile? = try store.create(extension: "mp3")
        let activeFile = try XCTUnwrap(active?.url)
        try Data("in use".utf8).write(to: activeFile)
        try store.cleanup()
        XCTAssertFalse(fm.fileExists(atPath: staleFile.path))
        XCTAssertTrue(fm.fileExists(atPath: activeFile.path))
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("unrelated-0").path))
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("unrelated-\(BotNativeAudioTempStore.scanLimit)").path))
        active = nil
        XCTAssertFalse(fm.fileExists(atPath: activeFile.path))
    }

    func testDedicatedDirectorySymlinkIsRejected() throws {
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: false)
        let target = try put("audio.wav", in: outside)
        let link = root.appendingPathComponent(BotNativeAudioTempStore.directoryName)
        try fm.createSymbolicLink(at: link, withDestinationURL: outside)
        let store = BotNativeAudioTempStore(root: root)
        XCTAssertThrowsError(try store.create(extension: "wav"))
        XCTAssertThrowsError(try store.cleanup())
        XCTAssertTrue(fm.fileExists(atPath: target.path))
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: link.path), outside.path)
    }

    func testDirectoryAndFileSymlinksNeverTouchTargets() throws {
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: false)
        let target = try put("audio.wav", in: outside)
        let linkedDirectory = root.appendingPathComponent("bot-audio-" + UUID().uuidString)
        try fm.createSymbolicLink(at: linkedDirectory, withDestinationURL: outside)
        let container = try makeDirectory()
        let linkedFile = container.appendingPathComponent("audio.wav")
        try fm.createSymbolicLink(at: linkedFile, withDestinationURL: target)
        try BotNativeAudioTempStore(root: root).cleanup()
        XCTAssertTrue(fm.fileExists(atPath: target.path))
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: linkedDirectory.path), outside.path)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: linkedFile.path), target.path)
    }

    func testSymlinkRootIsRejected() throws {
        let link = root.appendingPathComponent("root-link")
        try fm.createSymbolicLink(at: link, withDestinationURL: root)
        let store = BotNativeAudioTempStore(root: link)
        XCTAssertThrowsError(try store.create(extension: "wav"))
        XCTAssertThrowsError(try store.cleanup())
    }

    func testCancellationLeavesRemainingFilesForRetry() throws {
        let stale = try makeDirectory()
        let file = try put("audio.m4a", in: stale)
        let store = BotNativeAudioTempStore(root: root)
        XCTAssertThrowsError(try store.cleanup(cancelled: { true })) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertTrue(fm.fileExists(atPath: file.path))
        try store.cleanup()
        XCTAssertFalse(fm.fileExists(atPath: file.path))
    }

    func testCancelledTaskDoesNotRemoveFilesAndLaterPassRetries() async throws {
        let stale = try makeDirectory()
        let file = try put("audio.wav", in: stale)
        let store = BotNativeAudioTempStore(root: root)
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        let task = Task.detached {
            for await _ in stream { break }
            try store.cleanup()
        }
        task.cancel(); continuation.yield(); continuation.finish()
        do { try await task.value; XCTFail("cancelled cleanup unexpectedly succeeded") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertTrue(fm.fileExists(atPath: file.path))
        try store.cleanup()
        XCTAssertFalse(fm.fileExists(atPath: file.path))
    }

    func testLimitedPassLeavesRemainingFilesForLaterPass() throws {
        let first = try put("audio.wav", in: makeDirectory())
        let second = try put("audio.wav", in: makeDirectory())
        let store = BotNativeAudioTempStore(root: root)
        try store.cleanup(limit: 1)
        let deleted = [first, second].filter { !fm.fileExists(atPath: $0.path) }.count
        XCTAssertLessThanOrEqual(deleted, 1)
        try store.cleanup()
        XCTAssertFalse(fm.fileExists(atPath: first.path))
        XCTAssertFalse(fm.fileExists(atPath: second.path))
    }

    func testUnknownNamesAndInvalidExtensionAreIgnored() throws {
        let unrelated = root.appendingPathComponent("bot-audio-not-a-uuid", isDirectory: true)
        try fm.createDirectory(at: unrelated, withIntermediateDirectories: false)
        let file = try put("audio.wav", in: unrelated)
        let store = BotNativeAudioTempStore(root: root)
        XCTAssertThrowsError(try store.create(extension: "../wav"))
        try store.cleanup()
        XCTAssertTrue(fm.fileExists(atPath: file.path))
    }
}

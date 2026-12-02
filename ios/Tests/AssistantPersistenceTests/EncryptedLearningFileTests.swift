import XCTest
@testable import AssistantPersistence

final class EncryptedLearningFileTests: XCTestCase {
    final class Keys: LearningKeyStore {
        var values: [String: Data] = [:]
        var rejectWrites = false
        var rejectReads = false
        var insertedIDs: [String] = []
        var removedIDs: [String] = []
        var removeAllCalls = 0
        func read(id: String) throws -> Data? {
            if rejectReads { throw LearningFileError.unavailable }
            return values[id]
        }
        func insert(_ key: Data, id: String) throws {
            if rejectWrites { throw LearningFileError.unavailable }
            values[id] = key
            insertedIDs.append(id)
        }
        func remove(id: String) throws {
            removedIDs.append(id)
            values.removeValue(forKey: id)
        }
        func removeAll(except id: String) throws {
            removeAllCalls += 1
            values = values.filter { $0.key == id }
        }
    }

    private final class SaveFaults {
        enum WriteFailure: Equatable { case none, beforeWrite, afterWrite, malformedReadback }
        var writeFailure = WriteFailure.none
        var rejectReadback = false
        var afterWrite: (() throws -> Void)?
        var writes = 0, reads = 0
        var io: EncryptedLearningFile.SaveIO {
            EncryptedLearningFile.SaveIO(write: { [self] bytes, url in
                writes += 1
                if writeFailure == .beforeWrite { throw LearningFileError.unavailable }
                // These tests write only encrypted synthetic data in their own temp directory.
                try EncryptedLearningFile.SaveIO.live.write(bytes, url)
                try afterWrite?()
                if writeFailure == .afterWrite { throw LearningFileError.unavailable }
                if writeFailure == .malformedReadback {
                    try Data("synthetic-corrupt-envelope".utf8).write(to: url, options: .atomic)
                }
            }, read: { [self] url in
                reads += 1
                if rejectReadback { throw LearningFileError.unavailable }
                return try EncryptedLearningFile.SaveIO.live.read(url)
            })
        }
    }

    private final class SaveFixture {
        let directory: URL
        let file: URL
        let keys = Keys()
        let faults = SaveFaults()
        let vault: EncryptedLearningFile
        init() {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            file = directory.appendingPathComponent("learning.vault")
            vault = EncryptedLearningFile(url: file, keys: keys, saveIO: faults.io)
        }
        func seed() throws {
            XCTAssertNil(try vault.load([String].self))
            try vault.save(["synthetic-old"])
        }
        func cleanup() {
            do { try FileManager.default.removeItem(at: directory) }
            catch { XCTFail("Could not remove synthetic vault fixture") }
        }
    }

    private func assertReloadRequired(_ f: SaveFixture, file: StaticString = #filePath, line: UInt = #line) {
        let writes = f.faults.writes, inserted = f.keys.insertedIDs
        let removed = f.keys.removedIDs, prunes = f.keys.removeAllCalls
        XCTAssertNil(f.vault.loadedRevision, file: file, line: line)
        for rotate in [false, true] {
            XCTAssertThrowsError(try f.vault.save(["must-not-write"], rotateKey: rotate), file: file, line: line) {
                XCTAssertEqual($0 as? LearningFileError, .notLoaded, file: file, line: line)
            }
        }
        XCTAssertEqual(f.faults.writes, writes, file: file, line: line)
        XCTAssertEqual(f.keys.insertedIDs, inserted, file: file, line: line)
        XCTAssertEqual(f.keys.removedIDs, removed, file: file, line: line)
        XCTAssertEqual(f.keys.removeAllCalls, prunes, file: file, line: line)
    }

    func testEncryptedRoundTripAndKeyRotation() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("learning.vault")
        let keys = Keys()
        let vault = EncryptedLearningFile(url: file, keys: keys)
        XCTAssertNil(try vault.load([String].self))
        try vault.save(["private-memory-marker"])
        let oldKeys = keys.values
        XCTAssertFalse(String(decoding: try Data(contentsOf: file), as: UTF8.self).contains("private-memory-marker"))
        let reopened = EncryptedLearningFile(url: file, keys: keys)
        XCTAssertEqual(try reopened.load([String].self), ["private-memory-marker"])
        XCTAssertTrue(try reopened.save([String](), rotateKey: true))
        XCTAssertEqual(keys.values.count, 1)
        XCTAssertNotEqual(Set(keys.values.keys), Set(oldKeys.keys))
        XCTAssertEqual(try reopened.load([String].self), [])
    }

    func testUnreadableVaultCannotBeOverwrittenUntilExplicitClear() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("learning.vault")
        let keys = Keys()
        let vault = EncryptedLearningFile(url: file, keys: keys)
        _ = try vault.load([String].self)
        try vault.save(["preserve-me"])
        let original = try Data(contentsOf: file)
        keys.values.removeAll()
        XCTAssertThrowsError(try vault.load([String].self))
        XCTAssertThrowsError(try vault.save([String]()))
        XCTAssertEqual(try Data(contentsOf: file), original)
        XCTAssertTrue(try vault.save([String](), rotateKey: true))
        XCTAssertEqual(try vault.load([String].self), [])
    }

    func testFailedKeyWriteKeepsOriginalBytesAndData() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("learning.vault")
        let keys = Keys()
        let vault = EncryptedLearningFile(url: file, keys: keys)
        _ = try vault.load([String].self)
        try vault.save(["original"])
        let original = try Data(contentsOf: file)
        keys.rejectWrites = true
        XCTAssertThrowsError(try vault.save([String](), rotateKey: true))
        XCTAssertEqual(try Data(contentsOf: file), original)
        XCTAssertEqual(try vault.load([String].self), ["original"])
    }

    func testTamperAndSchemaFailuresNeverPublishEmptyData() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("learning.vault")
        let keys = Keys()
        let vault = EncryptedLearningFile(url: file, keys: keys)
        _ = try vault.load([String].self)
        try vault.save(["original"])
        XCTAssertThrowsError(try vault.load([Int].self))
        XCTAssertThrowsError(try vault.save([String]()))
        _ = try vault.load([String].self)
        var envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        envelope["keyID"] = UUID().uuidString
        try JSONSerialization.data(withJSONObject: envelope).write(to: file)
        XCTAssertThrowsError(try vault.load([String].self))
        XCTAssertThrowsError(try vault.save([String]()))
    }

    func testFailureBeforeFirstWriteRemovesOnlyProvenUnpublishedKey() throws {
        let f = SaveFixture(); defer { f.cleanup() }
        try f.vault.withExclusiveAccess {
            XCTAssertNil(try f.vault.load([String].self))
            f.faults.writeFailure = .beforeWrite
            XCTAssertThrowsError(try f.vault.save(["synthetic-new"]))
            XCTAssertNil(try EncryptedLearningFile.SaveIO.live.read(f.file))
            XCTAssertTrue(f.keys.values.isEmpty)
            XCTAssertEqual(f.keys.removedIDs, f.keys.insertedIDs)
            XCTAssertEqual(f.keys.removedIDs.count, 1)
            XCTAssertEqual(f.keys.removeAllCalls, 0)
            assertReloadRequired(f)
            XCTAssertNil(try f.vault.load([String].self))
            f.faults.writeFailure = .none
            XCTAssertTrue(try f.vault.save(["explicit-fresh-save"]))
            XCTAssertEqual(try f.vault.load([String].self), ["explicit-fresh-save"])
        }
    }

    func testThrowAfterFirstWriteKeepsPublishedKeyAndRequiresReload() throws {
        let f = SaveFixture(); defer { f.cleanup() }
        try f.vault.withExclusiveAccess {
            XCTAssertNil(try f.vault.load([String].self))
            f.faults.writeFailure = .afterWrite
            XCTAssertThrowsError(try f.vault.save(["synthetic-new"]))
            XCTAssertEqual(f.keys.values.count, 1)
            XCTAssertTrue(f.keys.removedIDs.isEmpty)
            XCTAssertEqual(f.keys.removeAllCalls, 0)
            let ciphertext = try Data(contentsOf: f.file)
            assertReloadRequired(f)
            XCTAssertEqual(try Data(contentsOf: f.file), ciphertext)
            let reopened = EncryptedLearningFile(url: f.file, keys: f.keys)
            XCTAssertEqual(try reopened.load([String].self), ["synthetic-new"])
            XCTAssertEqual(try f.vault.load([String].self), ["synthetic-new"])
            f.faults.writeFailure = .none
            XCTAssertTrue(try f.vault.save(["explicit-next-save"]))
            XCTAssertEqual(f.keys.values.count, 1)
        }
    }

    func testUnreadableReadbackPreservesKeysUntilSuccessfulLoad() throws {
        for rotating in [false, true] {
            let f = SaveFixture(); defer { f.cleanup() }
            try f.vault.withExclusiveAccess {
                if rotating { try f.seed() } else { XCTAssertNil(try f.vault.load([String].self)) }
                let oldKeys = f.keys.values, reads = f.faults.reads
                f.faults.rejectReadback = true
                XCTAssertThrowsError(try f.vault.save(["synthetic-new"], rotateKey: rotating))
                XCTAssertEqual(f.keys.values.count, oldKeys.count + 1)
                for (id, bytes) in oldKeys { XCTAssertEqual(f.keys.values[id], bytes) }
                XCTAssertEqual(f.faults.reads, reads + 1, "Do not turn a failed observation into a guessed success")
                XCTAssertTrue(f.keys.removedIDs.isEmpty)
                XCTAssertEqual(f.keys.removeAllCalls, 0)
                assertReloadRequired(f)
                f.keys.rejectReads = true
                XCTAssertThrowsError(try f.vault.load([String].self))
                assertReloadRequired(f)
                f.keys.rejectReads = false
                XCTAssertEqual(try f.vault.load([String].self), ["synthetic-new"])
                f.faults.rejectReadback = false
                XCTAssertTrue(try f.vault.save(["explicit-next-save"]))
                XCTAssertEqual(f.keys.values.count, oldKeys.count + 1)
                XCTAssertEqual(f.keys.removeAllCalls, 0)
            }
        }
    }

    func testUnreadableInspectionCannotDiscardApparentlyUnpublishedKey() throws {
        let f = SaveFixture(); defer { f.cleanup() }
        try f.vault.withExclusiveAccess {
            XCTAssertNil(try f.vault.load([String].self))
            f.faults.writeFailure = .beforeWrite
            f.faults.rejectReadback = true
            XCTAssertThrowsError(try f.vault.save(["synthetic-new"]))
            XCTAssertNil(try EncryptedLearningFile.SaveIO.live.read(f.file))
            XCTAssertEqual(f.keys.values.count, 1, "The save's own failed inspection cannot prove absence")
            XCTAssertTrue(f.keys.removedIDs.isEmpty)
            assertReloadRequired(f)
        }
    }

    func testRotationBeforeWriteRemovesOnlyNewKeyWhenOriginalIsUnchanged() throws {
        let f = SaveFixture(); defer { f.cleanup() }
        try f.vault.withExclusiveAccess {
            try f.seed()
            let oldKeys = f.keys.values, ciphertext = try Data(contentsOf: f.file)
            f.faults.writeFailure = .beforeWrite
            XCTAssertThrowsError(try f.vault.save(["synthetic-new"], rotateKey: true))
            XCTAssertEqual(f.keys.values, oldKeys)
            XCTAssertEqual(try Data(contentsOf: f.file), ciphertext)
            XCTAssertEqual(f.keys.removedIDs.count, 1)
            XCTAssertFalse(oldKeys.keys.contains(try XCTUnwrap(f.keys.removedIDs.first)))
            XCTAssertEqual(f.keys.removeAllCalls, 0)
            assertReloadRequired(f)
            XCTAssertEqual(try f.vault.load([String].self), ["synthetic-old"])
        }
    }

    func testRotationAfterPublishThrowRetainsOldAndNewKeysAndReloadsNewData() throws {
        let f = SaveFixture(); defer { f.cleanup() }
        try f.vault.withExclusiveAccess {
            try f.seed()
            let oldKeys = f.keys.values
            f.faults.writeFailure = .afterWrite
            XCTAssertThrowsError(try f.vault.save(["synthetic-new"], rotateKey: true))
            XCTAssertEqual(f.keys.values.count, 2)
            for (id, bytes) in oldKeys { XCTAssertEqual(f.keys.values[id], bytes) }
            XCTAssertTrue(f.keys.removedIDs.isEmpty)
            XCTAssertEqual(f.keys.removeAllCalls, 0)
            assertReloadRequired(f)
            let reopened = EncryptedLearningFile(url: f.file, keys: f.keys)
            XCTAssertEqual(try reopened.load([String].self), ["synthetic-new"])
            XCTAssertEqual(try f.vault.load([String].self), ["synthetic-new"])
            f.faults.writeFailure = .none
            XCTAssertTrue(try f.vault.save(["explicit-next-save"]))
            for (id, bytes) in oldKeys { XCTAssertEqual(f.keys.values[id], bytes) }
            XCTAssertEqual(f.keys.removeAllCalls, 0)
        }
    }

    func testRotationKeyReadbackFailureCannotReportSuccessOrPruneKeys() throws {
        let f = SaveFixture(); defer { f.cleanup() }
        try f.vault.withExclusiveAccess {
            try f.seed()
            let keys = f.keys, oldKeys = keys.values
            f.faults.afterWrite = { keys.rejectReads = true }
            XCTAssertThrowsError(try f.vault.save(["synthetic-new"], rotateKey: true))
            XCTAssertEqual(keys.values.count, 2)
            for (id, bytes) in oldKeys { XCTAssertEqual(keys.values[id], bytes) }
            XCTAssertTrue(keys.removedIDs.isEmpty)
            XCTAssertEqual(keys.removeAllCalls, 0)
            assertReloadRequired(f)
            XCTAssertThrowsError(try f.vault.load([String].self))
            assertReloadRequired(f)
            keys.rejectReads = false
            XCTAssertEqual(try f.vault.load([String].self), ["synthetic-new"])
        }
    }

    func testRotationKeyReadbackMismatchCannotReportSuccessOrPruneKeys() throws {
        let f = SaveFixture(); defer { f.cleanup() }
        try f.vault.withExclusiveAccess {
            try f.seed()
            let keys = f.keys, oldKeys = keys.values
            var publishedKey: (id: String, bytes: Data)?
            f.faults.afterWrite = {
                let id = try XCTUnwrap(keys.insertedIDs.last)
                let original = try XCTUnwrap(keys.values[id])
                publishedKey = (id, original)
                var changed = original; changed[changed.startIndex] ^= 0xff
                keys.values[id] = changed
            }
            XCTAssertThrowsError(try f.vault.save(["synthetic-new"], rotateKey: true))
            XCTAssertEqual(keys.values.count, 2)
            for (id, bytes) in oldKeys { XCTAssertEqual(keys.values[id], bytes) }
            XCTAssertTrue(keys.removedIDs.isEmpty)
            XCTAssertEqual(keys.removeAllCalls, 0)
            assertReloadRequired(f)
            XCTAssertThrowsError(try f.vault.load([String].self))
            assertReloadRequired(f)
            // Repair only the injected synthetic key mismatch, not production data.
            let restore = try XCTUnwrap(publishedKey)
            keys.values[restore.id] = restore.bytes
            XCTAssertEqual(try f.vault.load([String].self), ["synthetic-new"])
        }
    }

    func testUnknownRotationBaselineCannotAuthorizeNewKeyRemoval() throws {
        let f = SaveFixture(); defer { f.cleanup() }
        try f.vault.withExclusiveAccess {
            try f.seed()
            let oldKeys = f.keys.values, ciphertext = try Data(contentsOf: f.file)
            f.keys.rejectReads = true
            XCTAssertThrowsError(try f.vault.load([String].self))
            f.keys.rejectReads = false
            f.faults.writeFailure = .beforeWrite
            // Explicit clear may start without a readable baseline; a failure
            // must not invent proof that the observed file is the prior state.
            XCTAssertThrowsError(try f.vault.save(["synthetic-new"], rotateKey: true))
            XCTAssertEqual(try Data(contentsOf: f.file), ciphertext)
            XCTAssertEqual(f.keys.values.count, 2)
            for (id, bytes) in oldKeys { XCTAssertEqual(f.keys.values[id], bytes) }
            XCTAssertTrue(f.keys.removedIDs.isEmpty)
            XCTAssertEqual(f.keys.removeAllCalls, 0)
            assertReloadRequired(f)
            XCTAssertEqual(try f.vault.load([String].self), ["synthetic-old"])
        }
    }

    func testMalformedReadbackPreservesKeysAndBlocksRotationAfterFailedReload() throws {
        let f = SaveFixture(); defer { f.cleanup() }
        try f.vault.withExclusiveAccess {
            try f.seed()
            let oldKeys = f.keys.values
            f.faults.writeFailure = .malformedReadback
            XCTAssertThrowsError(try f.vault.save(["synthetic-new"], rotateKey: true))
            XCTAssertEqual(f.keys.values.count, 2)
            for (id, bytes) in oldKeys { XCTAssertEqual(f.keys.values[id], bytes) }
            XCTAssertTrue(f.keys.removedIDs.isEmpty)
            XCTAssertEqual(f.keys.removeAllCalls, 0)
            let malformed = try Data(contentsOf: f.file)
            assertReloadRequired(f)
            XCTAssertThrowsError(try f.vault.load([String].self))
            assertReloadRequired(f)
            XCTAssertEqual(try Data(contentsOf: f.file), malformed)
        }
    }
}

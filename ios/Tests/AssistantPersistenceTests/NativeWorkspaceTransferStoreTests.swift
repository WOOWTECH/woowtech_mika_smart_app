import Foundation
import XCTest
@testable import AssistantPersistence
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

final class NativeWorkspaceTransferStoreTests: XCTestCase {
    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("transfer-test-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func expect(_ expected: NativeWorkspaceTransferStore.Failure,
                        _ body: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line) async {
        do { try await body(); XCTFail("expected \(expected)", file: file, line: line) }
        catch { XCTAssertEqual(error as? NativeWorkspaceTransferStore.Failure, expected, file: file, line: line) }
    }
    /// Only these synthetic transfer tests opt into the existing per-instance
    /// simulator model. Device/Release/macOS retain the original initializer.
    private func syntheticStore(root: URL, limit: Int = NativeWorkspaceTransferStore.defaultLimit,
                                clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) throws -> NativeWorkspaceTransferStore {
        #if DEBUG && targetEnvironment(simulator)
        return try NativeWorkspaceTransferStore(simulatedDataProtectionFixtureRoot: root, limit: limit, clock: clock)
        #else
        return try NativeWorkspaceTransferStore(root: root, limit: limit, clock: clock)
        #endif
    }

    #if DEBUG && targetEnvironment(simulator)
    func testSimulatorFixtureDoesNotChangeDefaultProtectionRequirement() async throws {
        let probe = root.appendingPathComponent("protection-observation", isDirectory: true)
        try FileManager.default.createDirectory(at: probe, withIntermediateDirectories: false)
        var reportsComplete = false
        do {
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: probe.path)
            let attributes = try FileManager.default.attributesOfItem(atPath: probe.path)
            reportsComplete = (attributes[.protectionKey] as? FileProtectionType)?.rawValue == FileProtectionType.complete.rawValue
                || (attributes[.protectionKey] as? String) == FileProtectionType.complete.rawValue
        } catch {
            // Failure to apply protection cannot make the production default permissive.
            reportsComplete = false
        }
        try FileManager.default.removeItem(at: probe)
        for _ in 0..<2 {
            if reportsComplete {
                let strict = try NativeWorkspaceTransferStore(root: root)
                let context = await strict.openContext()
                try await strict.closeContext(context)
            } else {
                XCTAssertThrowsError(try NativeWorkspaceTransferStore(root: root)) {
                    XCTAssertEqual($0 as? NativeWorkspaceTransferStore.Failure, .unavailable)
                }
            }
            let modeled = try syntheticStore(root: root)
            let context = await modeled.openContext()
            let handle = try await modeled.begin(in: context, expectedBytes: 1)
            try await modeled.append(Data([7]), sequence: 0, to: handle, in: context)
            try await modeled.finish(handle, in: context)
            let chunk = try await modeled.read(handle, in: context, sequence: 0)
            XCTAssertEqual(chunk.data, Data([7])); XCTAssertTrue(chunk.eof)
            try await modeled.closeContext(context)
        }
        XCTAssertTrue(try files().isEmpty)
        XCTContext.runActivity(named: "Simulator per-instance model; default strict; no device Data Protection evidence") { _ in }
    }
    #endif

    private func files() throws -> [URL] {
        let directories = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        return try directories.flatMap { try FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) }
    }

    func testChunksAreOrderedAndEOFIsExplicit() async throws {
        let store = try syntheticStore(root: root)
        let context = await store.openContext()
        let original = Data(repeating: 0x42, count: 65_536) + Data([1, 2, 3])
        let handle = try await store.begin(in: context, expectedBytes: original.count)
        try await store.append(Data(original.prefix(65_536)), sequence: 0, to: handle, in: context)
        await expect(.wrongSequence) { try await store.append(Data([1]), sequence: 0, to: handle, in: context) }
        await expect(.wrongSequence) { try await store.append(Data([1]), sequence: 2, to: handle, in: context) }
        try await store.append(Data([1, 2, 3]), sequence: 1, to: handle, in: context)
        try await store.finish(handle, in: context)
        let first = try await store.read(handle, in: context, sequence: 0)
        XCTAssertEqual(first.data.count, 65_536); XCTAssertFalse(first.eof)
        await expect(.wrongSequence) { _ = try await store.read(handle, in: context, sequence: 0) }
        let second = try await store.read(handle, in: context, sequence: 1)
        XCTAssertTrue(second.eof); XCTAssertEqual(first.data + second.data, original)
        await expect(.wrongState) { _ = try await store.read(handle, in: context, sequence: 2) }
        try await store.closeContext(context)
        XCTAssertTrue(try files().isEmpty)
    }

    func testEmptyFileEOFAndExpectedSize() async throws {
        let store = try syntheticStore(root: root)
        let context = await store.openContext()
        let empty = try await store.begin(in: context, expectedBytes: 0)
        await expect(.emptyChunk) { try await store.append(Data(), sequence: 0, to: empty, in: context) }
        try await store.finish(empty, in: context)
        let result = try await store.read(empty, in: context, sequence: 0)
        XCTAssertTrue(result.eof); XCTAssertTrue(result.data.isEmpty)
        let partial = try await store.begin(in: context, expectedBytes: 2)
        try await store.append(Data([1]), sequence: 0, to: partial, in: context)
        await expect(.sizeMismatch) { try await store.finish(partial, in: context) }
        try await store.append(Data([2]), sequence: 1, to: partial, in: context)
        try await store.finish(partial, in: context)
        try await store.closeContext(context)
    }

    func testContextsUseOpaqueHandlesAndTwoTransferLimit() async throws {
        let store = try syntheticStore(root: root)
        let a = await store.openContext(), b = await store.openContext()
        let a1 = try await store.begin(in: a), a2 = try await store.begin(in: a)
        let b1 = try await store.begin(in: b)
        XCTAssertNotEqual(a1.opaque, a2.opaque); XCTAssertNotEqual(a1.opaque, b1.opaque)
        XCTAssertFalse(a1.opaque.contains("/"))
        XCTAssertEqual(NativeWorkspaceTransferStore.Handle(opaque: a1.opaque), a1)
        XCTAssertNil(NativeWorkspaceTransferStore.Handle(opaque: "../private"))
        await expect(.capacity) { _ = try await store.begin(in: a) }
        await expect(.unknownHandle) { try await store.append(Data([1]), sequence: 0, to: a1, in: b) }
        try await store.cancel(a1, in: a)
        _ = try await store.begin(in: a)
        try await store.closeContext(a)
        try await store.append(Data([7]), sequence: 0, to: b1, in: b)
        try await store.finish(b1, in: b)
        let remaining = try await store.read(b1, in: b, sequence: 0)
        XCTAssertEqual(remaining.data, Data([7]))
        await expect(.unknownContext) { _ = try await store.begin(in: a) }
        try await store.closeContext(b)
        XCTAssertTrue(try files().isEmpty)
    }

    func testByteAndChunkLimitsAndProposedSize() async throws {
        XCTAssertThrowsError(try syntheticStore(root: root, limit: 0))
        XCTAssertThrowsError(try syntheticStore(root: root, limit: 100 * 1024 * 1024 + 1))
        let store = try syntheticStore(root: root, limit: 65_536 + 1)
        let context = await store.openContext()
        await expect(.invalidSize) { _ = try await store.begin(in: context, expectedBytes: 65_538) }
        let h = try await store.begin(in: context, expectedBytes: 65_537)
        await expect(.chunkTooLarge) { try await store.append(Data(repeating: 0, count: 65_537), sequence: 0, to: h, in: context) }
        try await store.append(Data(repeating: 1, count: 65_536), sequence: 0, to: h, in: context)
        await expect(.invalidSize) { try await store.append(Data([1, 2]), sequence: 1, to: h, in: context) }
        try await store.append(Data([2]), sequence: 1, to: h, in: context)
        try await store.finish(h, in: context)
        await expect(.wrongState) { try await store.append(Data([3]), sequence: 2, to: h, in: context) }
        try await store.closeContext(context)
    }

    func testDefaultLimitAndConfigurableMaximumNeedNoLargeAllocation() async throws {
        let defaultStore = try syntheticStore(root: root)
        let context = await defaultStore.openContext()
        await expect(.invalidSize) {
            _ = try await defaultStore.begin(in: context, expectedBytes: NativeWorkspaceTransferStore.defaultLimit + 1)
        }
        let configurable = try syntheticStore(root: root, limit: NativeWorkspaceTransferStore.maximumLimit)
        let other = await configurable.openContext()
        let handle = try await configurable.begin(in: other, expectedBytes: NativeWorkspaceTransferStore.maximumLimit)
        try await configurable.cancel(handle, in: other)
        try await configurable.closeContext(other)
        try await defaultStore.closeContext(context)
    }

    func testCancelPartialAndUnknownNonceCannotAffectOtherContext() async throws {
        let store = try syntheticStore(root: root)
        let a = await store.openContext(), b = await store.openContext()
        let first = try await store.begin(in: a), other = try await store.begin(in: b)
        try await store.append(Data([1, 2]), sequence: 0, to: first, in: a)
        let nonce = try XCTUnwrap(NativeWorkspaceTransferStore.Handle(opaque: UUID().uuidString))
        await expect(.unknownHandle) { try await store.cancel(nonce, in: a) }
        await expect(.unknownHandle) { try await store.cancel(first, in: b) }
        try await store.cancel(first, in: a)
        XCTAssertEqual(try files().count, 1)
        await expect(.unknownHandle) { try await store.finish(first, in: a) }
        try await store.append(Data([3]), sequence: 0, to: other, in: b)
        try await store.finish(other, in: b)
        let chunk = try await store.read(other, in: b, sequence: 0)
        XCTAssertEqual(chunk.data, Data([3]))
        try await store.closeContext(a); try await store.closeContext(b)
        XCTAssertTrue(try files().isEmpty)
    }

    func testTruncatedFileIsNotDelivered() async throws {
        let store = try syntheticStore(root: root)
        let context = await store.openContext()
        let handle = try await store.begin(in: context)
        try await store.append(Data([1, 2, 3]), sequence: 0, to: handle, in: context)
        try await store.finish(handle, in: context)
        let path = try XCTUnwrap(files().first)
        let writer = try FileHandle(forWritingTo: path)
        try writer.truncate(atOffset: 1)
        try writer.close()
        await expect(.unavailable) { _ = try await store.read(handle, in: context, sequence: 0) }
        await expect(.unavailable) { _ = try await store.lease(handle, in: context) }
        try await store.closeContext(context)
        XCTAssertTrue(try files().isEmpty)
    }

    func testPrivateModesAndLeaseRetainsUntilNativeShareFinishes() async throws {
        let store = try syntheticStore(root: root)
        let context = await store.openContext()
        let handle = try await store.begin(in: context)
        try await store.append(Data("fixture".utf8), sequence: 0, to: handle, in: context)
        try await store.finish(handle, in: context)
        var lease: NativeWorkspaceTransferLease? = try await store.lease(handle, in: context)
        let file = try XCTUnwrap(lease?.url)
        let folder = file.deletingLastPathComponent()
        let fileAttrs = try FileManager.default.attributesOfItem(atPath: file.path)
        let dirAttrs = try FileManager.default.attributesOfItem(atPath: folder.path)
        XCTAssertEqual((fileAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertEqual((dirAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        #if DEBUG && targetEnvironment(simulator)
        XCTContext.runActivity(named: "POSIX modes and lease tested; simulated Data Protection is not OS encryption") { _ in }
        #elseif os(iOS)
        let fileProtection = (fileAttrs[.protectionKey] as? FileProtectionType)?.rawValue ?? fileAttrs[.protectionKey] as? String
        let dirProtection = (dirAttrs[.protectionKey] as? FileProtectionType)?.rawValue ?? dirAttrs[.protectionKey] as? String
        XCTAssertEqual(fileProtection, FileProtectionType.complete.rawValue)
        XCTAssertEqual(dirProtection, FileProtectionType.complete.rawValue)
        #endif
        try await store.closeContext(context)
        XCTAssertEqual(try Data(contentsOf: file), Data("fixture".utf8))
        lease = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testIdleExpiryAndCancellationOnlyRemoveOwnedTransfer() async throws {
        final class Clock { var value: TimeInterval = 0 }
        let clock = Clock()
        let store = try syntheticStore(root: root, clock: { clock.value })
        let a = await store.openContext(), b = await store.openContext()
        let first = try await store.begin(in: a), second = try await store.begin(in: b)
        clock.value = 30
        try await store.append(Data([4]), sequence: 0, to: second, in: b)
        clock.value = 60
        let expired = await store.expireIdle()
        XCTAssertEqual(expired, 1)
        await expect(.unknownHandle) { try await store.finish(first, in: a) }
        try await store.finish(second, in: b)
        let lease = try await store.lease(second, in: b)
        try await store.cancel(second, in: b)
        XCTAssertEqual(try Data(contentsOf: lease.url), Data([4]))
        try await store.closeContext(a); try await store.closeContext(b)
    }

    func testContextRetirementCancelsOnlyItsProducersExactlyOnce() async throws {
        let store = try syntheticStore(root: root)
        let old = await store.openContext(), replacement = await store.openContext()
        let first = TransferProducerProbe(), second = TransferProducerProbe(), current = TransferProducerProbe()
        let cancelled = try await store.begin(in: old, cancelProducer: { first.cancel() })
        _ = try await store.begin(in: old, cancelProducer: { second.cancel() })
        let live = try await store.begin(in: replacement, cancelProducer: { current.cancel() })
        try await store.cancel(cancelled, in: old)
        XCTAssertEqual(first.cancellations, 1)
        try await store.closeContext(old)
        XCTAssertEqual(first.cancellations, 1)
        XCTAssertEqual(second.cancellations, 1)
        XCTAssertEqual(current.cancellations, 0)
        await expect(.unknownContext) { try await store.cancel(cancelled, in: old) }
        await expect(.unknownContext) { try await store.closeContext(old) }
        try await store.append(Data([7]), sequence: 0, to: live, in: replacement)
        XCTAssertEqual(try files().count, 1)
        try await store.closeContext(replacement)
        XCTAssertEqual(current.cancellations, 1)
        XCTAssertTrue(try files().isEmpty)
    }

    func testEOFReleasesProducerButKeepsCompletedFileUntilConsumerCloses() async throws {
        let store = try syntheticStore(root: root)
        let context = await store.openContext()
        var producer: TransferProducerProbe? = TransferProducerProbe()
        weak var retainedProducer = producer
        let file = try await store.begin(in: context, cancelProducer: { [producer = producer!] in producer.cancel() })
        producer = nil
        XCTAssertNotNil(retainedProducer, "reservation retains producer cleanup until EOF")
        try await store.append(Data([8]), sequence: 0, to: file, in: context)
        try await store.finish(file, in: context)
        XCTAssertNil(retainedProducer, "a completed handle must release producer resources")
        let chunk = try await store.read(file, in: context, sequence: 0)
        XCTAssertEqual(chunk.data, Data([8]))
        XCTAssertTrue(chunk.eof)
        XCTAssertEqual(try files().count, 1)
        try await store.closeContext(context)
        XCTAssertTrue(try files().isEmpty)
    }

    func testStoreDeinitCancelsProducersAndReleasesFilesWithoutWaitingForIdleTimer() async throws {
        var store: NativeWorkspaceTransferStore? = try syntheticStore(root: root)
        weak var weakStore = store
        let producer = TransferProducerProbe()
        let context = await store!.openContext()
        _ = try await store!.begin(in: context, cancelProducer: { producer.cancel() })
        XCTAssertEqual(try files().count, 1)
        store = nil
        XCTAssertNil(weakStore)
        XCTAssertEqual(producer.cancellations, 1)
        XCTAssertTrue(try files().isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    func testSymlinkRootAndReplacedFileAreRejectedWithoutDeletingTarget() async throws {
        let victim = root.appendingPathComponent("outside")
        try Data("keep".utf8).write(to: victim)
        let link = root.deletingLastPathComponent().appendingPathComponent("transfer-link-" + UUID().uuidString)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
        defer { try? FileManager.default.removeItem(at: link) }
        XCTAssertThrowsError(try syntheticStore(root: link))
        // Use a separate parent so the victim is not an owned transfer directory.
        let parent = root.appendingPathComponent("private", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        let store = try syntheticStore(root: parent)
        let context = await store.openContext()
        let handle = try await store.begin(in: context)
        let directory = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil).first)
        let item = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
        try FileManager.default.removeItem(at: item)
        try FileManager.default.createSymbolicLink(at: item, withDestinationURL: victim)
        await expect(.unavailable) { try await store.append(Data([0]), sequence: 0, to: handle, in: context) }
        try await store.closeContext(context)
        XCTAssertEqual(try Data(contentsOf: victim), Data("keep".utf8))
        XCTAssertTrue(try FileManager.default.destinationOfSymbolicLink(atPath: item.path).contains("outside"))
    }
}

private final class TransferProducerProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var cancellations: Int { lock.lock(); defer { lock.unlock() }; return count }
    func cancel() { lock.lock(); count += 1; lock.unlock() }
}

import AVFoundation
import Foundation
import XCTest
@testable import AssistantDocuments

private actor AudioSourceTestGate {
    private var started = false
    private var startWaiter: CheckedContinuation<Void, Never>?
    private var worker: CheckedContinuation<Void, Never>?
    func hold() async {
        started = true; startWaiter?.resume(); startWaiter = nil
        await withCheckedContinuation { worker = $0 }
    }
    func waitForStart() async {
        if started { return }
        await withCheckedContinuation { startWaiter = $0 }
    }
    func release() { worker?.resume(); worker = nil }
}

final class AudioMixSelectedSourceTests: XCTestCase {
    private typealias Host = AudioMixSelectedSource

    private func fixture() throws -> (URL, URL, URL) {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("audio-source-xctest-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
        let source = base.appendingPathComponent("selected.caf")
        let format = AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1)!
        let file = try AVAudioFile(forWriting: source, settings: format.settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_000)!
        buffer.frameLength = 8_000
        for i in 0..<8_000 { buffer.floatChannelData![0][i] = 0.1 }
        try file.write(from: buffer)
        return (base, source, base.appendingPathComponent("private"))
    }

    private func count(_ root: URL) throws -> Int {
        guard FileManager.default.fileExists(atPath: root.path) else { return 0 }
        return try FileManager.default.contentsOfDirectory(atPath: root.path).count
    }

    func testSelectionNeedsApprovalAndIsBoundToConversationAndRequest() async throws {
        let (base, source, root) = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        let host = try Host(root: root, appOwnedSourceDirectory: base)
        let ctx = Host.Context(conversation: UUID(), request: UUID())
        let otherRequest = Host.Context(conversation: ctx.conversation, request: UUID())
        let otherConversation = Host.Context(conversation: UUID(), request: ctx.request)
        try await host.begin(ctx)
        let selection = try await host.select(source, access: .appOwned, context: ctx)
        XCTAssertEqual(selection.duration, 1, accuracy: 0.001)
        XCTAssertEqual(try count(root), 1)
        for other in [otherRequest, otherConversation] {
            do { _ = try await host.approve(selection, context: other); XCTFail("wrong context") }
            catch { XCTAssertEqual(error as? Host.Failure, .unavailable) }
        }
        let handle = try await host.approve(selection, context: ctx)
        do { _ = try await host.approve(selection, context: ctx); XCTFail("duplicate approval") }
        catch { XCTAssertEqual(error as? Host.Failure, .unavailable) }
        do { _ = try await host.use(handle, context: otherRequest) { _ in true }; XCTFail("wrong request") }
        catch { XCTAssertEqual(error as? Host.Failure, .unavailable) }
        let read = try await host.use(handle, context: ctx) { url in
            FileManager.default.fileExists(atPath: url.path) && url != source
        }
        XCTAssertTrue(read)
        XCTAssertEqual(try count(root), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        do { _ = try await host.use(handle, context: ctx) { _ in true }; XCTFail("reused grant") }
        catch { XCTAssertEqual(error as? Host.Failure, .unavailable) }
        try await host.cancel()
    }

    func testRevokeAndSelectionReplacementRemovePrivateCopy() async throws {
        let (base, source, root) = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        let host = try Host(root: root, appOwnedSourceDirectory: base), ctx = Host.Context(conversation: UUID(), request: UUID())
        try await host.begin(ctx)
        let old = try await host.select(source, access: .appOwned, context: ctx)
        let handle = try await host.approve(old, context: ctx)
        let new = try await host.select(source, access: .appOwned, context: ctx)
        XCTAssertEqual(try count(root), 1)
        do { _ = try await host.use(handle, context: ctx) { _ in true }; XCTFail("old grant") }
        catch { XCTAssertEqual(error as? Host.Failure, .unavailable) }
        let newHandle = try await host.approve(new, context: ctx)
        try await host.revoke(new, context: ctx)
        XCTAssertEqual(try count(root), 0)
        do { _ = try await host.use(newHandle, context: ctx) { _ in true }; XCTFail("revoked grant") }
        catch { XCTAssertEqual(error as? Host.Failure, .unavailable) }
        try await host.cancel()
    }

    func testSwitchRevokesWorkerButRetainsSourceUntilWorkerStops() async throws {
        let (base, source, root) = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        let host = try Host(root: root, appOwnedSourceDirectory: base), ctx = Host.Context(conversation: UUID(), request: UUID())
        try await host.begin(ctx)
        let selected = try await host.select(source, access: .appOwned, context: ctx)
        let handle = try await host.approve(selected, context: ctx)
        let gate = AudioSourceTestGate()
        let worker = Task { try await host.use(handle, context: ctx) { url in
            await gate.hold() // The host must retain the file even if this worker ignores cancellation.
            return FileManager.default.fileExists(atPath: url.path)
        } }
        await gate.waitForStart()
        try await host.begin(Host.Context(conversation: UUID(), request: UUID()))
        XCTAssertEqual(try count(root), 1)
        await gate.release()
        do { _ = try await worker.value; XCTFail("stale result returned") }
        catch is CancellationError { } catch { XCTFail("unexpected error") }
        XCTAssertEqual(try count(root), 0)
        try await host.cancel()
    }

    func testExpiryAndInputRestrictions() async throws {
        let (base, source, root) = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        XCTAssertThrowsError(try Host(root: root, appOwnedSourceDirectory: base, lifetime: 301))
        let host = try Host(root: root, appOwnedSourceDirectory: base, lifetime: 0.05)
        let ctx = Host.Context(conversation: UUID(), request: UUID())
        try await host.begin(ctx)
        let selected = try await host.select(source, access: .appOwned, context: ctx)
        let handle = try await host.approve(selected, context: ctx)
        try await Task.sleep(for: .milliseconds(150))
        do { _ = try await host.use(handle, context: ctx) { _ in true }; XCTFail("expired") }
        catch { XCTAssertEqual(error as? Host.Failure, .unavailable) }
        XCTAssertEqual(try count(root), 0)
        let link = base.appendingPathComponent("link.caf")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        do { _ = try await host.select(link, access: .appOwned, context: ctx); XCTFail("symbolic link") }
        catch { XCTAssertEqual(error as? Host.Failure, .invalidSource) }
        try await host.cancel()
    }

    func testUnconfiguredSourceDirectoryAndWorkerErrorsFailClosed() async throws {
        struct PrivateWorkerError: Error { let path: String }
        let (base, source, root) = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        let ctx = Host.Context(conversation: UUID(), request: UUID())
        let denied = try Host(root: root)
        try await denied.begin(ctx)
        do { _ = try await denied.select(source, access: .appOwned, context: ctx); XCTFail("unconfigured source root") }
        catch { XCTAssertEqual(error as? Host.Failure, .invalidSource) }
        XCTAssertEqual(try count(root), 0)
        try await denied.cancel()

        let host = try Host(root: root, appOwnedSourceDirectory: base)
        try await host.begin(ctx)
        let selected = try await host.select(source, access: .appOwned, context: ctx)
        let handle = try await host.approve(selected, context: ctx)
        do {
            let _: Bool = try await host.use(handle, context: ctx) { url in
                throw PrivateWorkerError(path: url.path)
            }
            XCTFail("worker failed")
        } catch { XCTAssertEqual(error as? Host.Failure, .operationFailed) }
        XCTAssertEqual(try count(root), 0)
        try await host.cancel()
    }
}

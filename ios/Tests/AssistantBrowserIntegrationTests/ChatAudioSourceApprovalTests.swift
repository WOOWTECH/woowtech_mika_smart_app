import AssistantDocuments
import AVFoundation
import Foundation
import XCTest
@testable import WoowAssistant

@MainActor
private final class AudioApprovalOwner {
    var current = true
    var accepted = 0
    var retained = 0
    var accepts = true
    var handle: AudioMixSelectedSource.Handle?
}

@MainActor
final class ChatAudioSourceApprovalTests: XCTestCase {
    private typealias Host = AudioMixSelectedSource

    private func fixture() throws -> (URL, URL, URL) {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("audio-approval-xctest-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
        let source = base.appendingPathComponent("voice\u{202E}.caf")
        let format = AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1)!
        let file = try AVAudioFile(forWriting: source, settings: format.settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_000)!
        buffer.frameLength = 8_000
        for i in 0..<8_000 { buffer.floatChannelData![0][i] = 0.1 }
        try file.write(from: buffer)
        return (base, source, base.appendingPathComponent("private"))
    }

    private func make(_ root: URL, base: URL, owner: AudioApprovalOwner, context: Host.Context) throws -> (ChatAudioSourceApproval, Host) {
        let host = try Host(root: root, appOwnedSourceDirectory: base)
        return (ChatAudioSourceApproval(host: host, context: context, isCurrent: { _ in owner.current },
            accept: { _, _, handle in owner.accepted += 1; owner.handle = handle; return owner.accepts },
            retainForCleanup: { _ in owner.retained += 1 }), host)
    }

    private func wait(_ predicate: @MainActor () async -> Bool) async throws {
        for _ in 0..<300 {
            if await predicate() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for audio approval state")
        throw CancellationError()
    }

    private func review(_ controller: ChatAudioSourceApproval, source: URL) async throws {
        controller.start(); controller.start()
        try await wait { controller.phase == .ready }
        controller.picked(source, access: .appOwned)
        try await wait { if case .review = controller.phase { return true }; return false }
    }

    func testSelectionRequiresSeparateConfirmationAndTransfersOnlyOnce() async throws {
        let (base, source, root) = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        let owner = AudioApprovalOwner(), context = Host.Context(conversation: UUID(), request: UUID())
        let (controller, host) = try make(root, base: base, owner: owner, context: context)
        try await review(controller, source: source)
        XCTAssertEqual(owner.accepted, 0)
        guard case .review(let details) = controller.phase else { return XCTFail("Missing review") }
        XCTAssertEqual(details.name, "voice.caf")
        XCTAssertEqual(details.duration, 1, accuracy: 0.001)
        controller.approve()
        try await wait { controller.phase == .transferred }
        controller.approve(); controller.end()
        XCTAssertEqual(owner.accepted, 1)
        XCTAssertEqual(owner.retained, 0)
        let handle = try XCTUnwrap(owner.handle)
        let consumed = try await host.use(handle, context: context) { _ in true }
        XCTAssertTrue(consumed)
    }

    func testSwitchDuringApprovalNeverTransfers() async throws {
        let (base, source, root) = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        let owner = AudioApprovalOwner(), context = Host.Context(conversation: UUID(), request: UUID())
        let (controller, host) = try make(root, base: base, owner: owner, context: context)
        try await review(controller, source: source)
        controller.approve()
        owner.current = false
        controller.contextChanged()
        XCTAssertEqual(controller.phase, .closed)
        try await wait {
            let status = await host.cleanupStatus()
            return owner.retained == 1 && status.importsInFlight == 0 && status.workersInFlight == 0
        }
        XCTAssertEqual(owner.accepted, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).count, 0)
    }

    func testDeclinedHandoffAndPickerFailureRevokeSelection() async throws {
        let (base, source, root) = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        let owner = AudioApprovalOwner(), context = Host.Context(conversation: UUID(), request: UUID())
        owner.accepts = false
        let (controller, host) = try make(root, base: base, owner: owner, context: context)
        try await review(controller, source: source)
        controller.approve()
        try await wait { controller.phase == .failed(.unavailable) }
        let refused = try XCTUnwrap(owner.handle)
        do { _ = try await host.use(refused, context: context) { _ in true }; XCTFail("Declined handle survived") }
        catch { XCTAssertEqual(error as? Host.Failure, .unavailable) }
        controller.start()
        try await wait { controller.phase == .ready }
        controller.picked(source, access: .appOwned)
        try await wait { if case .review = controller.phase { return true }; return false }
        controller.pickerFailed()
        try await wait { controller.phase == .failed(.unavailable) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).count, 0)
        controller.end()
        try await wait { owner.retained == 1 }
    }
}

import Combine
import Foundation
import XCTest
@testable import WoowAssistant
import AssistantPersistence

@MainActor private final class FakeNativeAudio: NativeAudioEngine {
    var playCalls = 0
    var stopCalls = 0
    var accepted = true
    var throwOnPlay = false
    var completion: (@MainActor (Bool) -> Void)?
    func play(_ payload: NativeAttachmentPayload, finished: @escaping @MainActor (Bool) -> Void) throws -> Bool {
        playCalls += 1; completion = finished
        if throwOnPlay { throw CocoaError(.fileReadCorruptFile) }
        return accepted
    }
    func stop() { stopCalls += 1 }
}

@MainActor private final class DeferredNativeAudioFetch {
    var continuation: CheckedContinuation<NativeAttachmentPayload, Error>?
    var started: (() -> Void)?
    var returned: (() -> Void)?
    func fetch() async throws -> NativeAttachmentPayload {
        let value = try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation; started?()
        }
        returned?()
        return value
    }
}

@MainActor final class BotNativeAudioPlaybackTests: XCTestCase {
    private let first = NativeAttachmentKey(messageID: "message1", index: 0)
    private let second = NativeAttachmentKey(messageID: "message2", index: 1)
    private var audio: NativeAttachmentPayload { .init(data: Data("ID3".utf8), typeIdentifier: "public.mp3") }

    private func observe(_ coordinator: NativeAttachmentCoordinator, _ expected: NativeAttachmentCoordinator.State)
        -> (XCTestExpectation, AnyCancellable) {
        let reached = expectation(description: "expected attachment state")
        let observation = coordinator.$state.dropFirst().filter { $0 == expected }.prefix(1).sink { _ in reached.fulfill() }
        return (reached, observation)
    }

    func testOnlyExplicitPlayStartsEngineAndCompletionResets() async {
        let engine = FakeNativeAudio()
        var created = 0
        let coordinator = NativeAttachmentCoordinator { created += 1; return engine }
        XCTAssertEqual(coordinator.state, .idle)
        XCTAssertEqual(created, 0)
        let (playing, observation) = observe(coordinator, .playing(first))
        coordinator.start(first, intent: .play) { self.audio }
        await fulfillment(of: [playing], timeout: 3)
        XCTAssertEqual(created, 1)
        XCTAssertEqual(engine.playCalls, 1)
        engine.completion?(true)
        XCTAssertEqual(coordinator.state, .idle)
        withExtendedLifetime(observation) { }
    }

    func testCancelledFetchCannotStartLatePlayback() async {
        let engine = FakeNativeAudio(), gate = DeferredNativeAudioFetch()
        let coordinator = NativeAttachmentCoordinator { engine }
        let started = expectation(description: "fetch started")
        let returned = expectation(description: "fake ignored cancellation and returned")
        gate.started = { started.fulfill() }; gate.returned = { returned.fulfill() }
        coordinator.start(first, intent: .play) { try await gate.fetch() }
        await fulfillment(of: [started], timeout: 3)
        coordinator.stopAndDismiss()
        gate.continuation?.resume(returning: audio)
        await fulfillment(of: [returned], timeout: 3)
        await Task.yield()
        XCTAssertEqual(coordinator.state, .idle)
        XCTAssertEqual(engine.playCalls, 0)
    }

    func testAnotherAttachmentStopsOldPlayerAndStaleCallbacksAreIgnored() async {
        let old = FakeNativeAudio(), next = FakeNativeAudio()
        var engines: [FakeNativeAudio] = [old, next]
        let coordinator = NativeAttachmentCoordinator { engines.removeFirst() }
        let (firstPlaying, firstObserver) = observe(coordinator, .playing(first))
        coordinator.start(first, intent: .play) { self.audio }
        await fulfillment(of: [firstPlaying], timeout: 3)
        let oldCompletion = old.completion
        let (secondPlaying, secondObserver) = observe(coordinator, .playing(second))
        coordinator.start(second, intent: .play) { self.audio }
        await fulfillment(of: [secondPlaying], timeout: 3)
        XCTAssertEqual(old.stopCalls, 1)
        oldCompletion?(true)
        XCTAssertEqual(coordinator.state, .playing(second))
        next.completion?(false)
        XCTAssertEqual(coordinator.state, .failed(second, .playback))
        withExtendedLifetime((firstObserver, secondObserver)) { }
    }

    func testBackgroundStopsPlaybackWithoutAutomaticResume() async {
        let engine = FakeNativeAudio()
        let coordinator = NativeAttachmentCoordinator { engine }
        let (playing, observation) = observe(coordinator, .playing(first))
        coordinator.start(first, intent: .play) { self.audio }
        await fulfillment(of: [playing], timeout: 3)
        let oldCompletion = engine.completion
        coordinator.enteredBackground()
        XCTAssertEqual(engine.stopCalls, 1)
        XCTAssertEqual(coordinator.state, .idle)
        oldCompletion?(true)
        XCTAssertEqual(coordinator.state, .idle)
        XCTAssertEqual(engine.playCalls, 1)
        withExtendedLifetime(observation) { }
    }

    func testSharingStopsAudioAndKeepsDataUntilDismissal() async throws {
        let engine = FakeNativeAudio()
        let coordinator = NativeAttachmentCoordinator { engine }
        let (playing, playObserver) = observe(coordinator, .playing(first))
        coordinator.start(first, intent: .play) { self.audio }
        await fulfillment(of: [playing], timeout: 3)
        let (sharing, shareObserver) = observe(coordinator, .sharing(second))
        coordinator.start(second, intent: .share) { self.audio }
        await fulfillment(of: [sharing], timeout: 3)
        XCTAssertEqual(engine.stopCalls, 1)
        let item = try XCTUnwrap(coordinator.shared)
        coordinator.sharePresented(item.id)
        coordinator.enteredBackground()
        XCTAssertEqual(coordinator.shared?.id, item.id)
        coordinator.stopAndDismiss() // screen/service change closes the sheet
        XCTAssertNil(coordinator.shared)
        coordinator.start(first, intent: .play) { self.audio }
        XCTAssertEqual(coordinator.state, .idle, "wait for the old sheet dismissal")
        coordinator.shareDismissed()
        let (again, afterObserver) = observe(coordinator, .playing(first))
        coordinator.start(first, intent: .play) { self.audio }
        await fulfillment(of: [again], timeout: 3)
        coordinator.stopAndDismiss()
        XCTAssertEqual(engine.stopCalls, 2)
        withExtendedLifetime((playObserver, shareObserver, afterObserver)) { }
    }

    func testDownloadUnsupportedAndPlayerFailuresRemainDistinct() async {
        let engine = FakeNativeAudio()
        let coordinator = NativeAttachmentCoordinator { engine }
        let (failedDownload, o1) = observe(coordinator, .failed(first, .download))
        coordinator.start(first, intent: .play) { throw URLError(.notConnectedToInternet) }
        await fulfillment(of: [failedDownload], timeout: 3)
        let (unsupported, o2) = observe(coordinator, .failed(first, .unsupported))
        coordinator.start(first, intent: .play) { .init(data: Data("abc".utf8), typeIdentifier: "public.plain-text") }
        await fulfillment(of: [unsupported], timeout: 3)
        XCTAssertEqual(engine.playCalls, 0)
        let (tooLarge, o3) = observe(coordinator, .failed(first, .tooLarge))
        coordinator.start(first, intent: .play) { .init(data: Data(count: 8 * 1024 * 1024 + 1), typeIdentifier: "public.mp3") }
        await fulfillment(of: [tooLarge], timeout: 3)
        engine.accepted = false
        let (failedPlayer, o4) = observe(coordinator, .failed(first, .playback))
        coordinator.start(first, intent: .play) { self.audio }
        await fulfillment(of: [failedPlayer], timeout: 3)
        XCTAssertEqual(engine.stopCalls, 1)
        withExtendedLifetime((o1, o2, o3, o4)) { }
    }
}

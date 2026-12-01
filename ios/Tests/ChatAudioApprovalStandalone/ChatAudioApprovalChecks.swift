import AssistantDocuments
import AVFoundation
import Foundation

@MainActor
private final class Owner {
    var current = true
    var accepted = 0
    var retained = 0
    var acceptGrant = true
    var handle: AudioMixSelectedSource.Handle?
    var onAccept: (() -> Void)?
}

@main
@MainActor
struct ChatAudioApprovalChecks {
    typealias Host = AudioMixSelectedSource
    enum Problem: Error { case failed(String) }
    static func check(_ condition: @autoclosure () -> Bool, _ reason: String) throws {
        if !condition() { throw Problem.failed(reason) }
    }
    static func wait(_ condition: @MainActor () async -> Bool) async throws {
        for _ in 0..<300 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw Problem.failed("timed out waiting for state")
    }
    static func audio(_ url: URL) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_000)!
        buffer.frameLength = 8_000
        for i in 0..<8_000 { buffer.floatChannelData![0][i] = 0.1 }
        try file.write(from: buffer)
    }
    private static func make(_ base: URL, _ owner: Owner, _ context: Host.Context) throws -> (ChatAudioSourceApproval, Host, URL) {
        let root = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let host = try Host(root: root, appOwnedSourceDirectory: base)
        let controller = ChatAudioSourceApproval(host: host, context: context,
            isCurrent: { _ in owner.current },
            accept: { _, _, handle in owner.accepted += 1; owner.handle = handle; owner.onAccept?(); return owner.acceptGrant },
            retainForCleanup: { _ in owner.retained += 1 })
        return (controller, host, root)
    }
    static func select(_ controller: ChatAudioSourceApproval, _ source: URL) async throws {
        controller.start()
        controller.start() // Multiple appearances must not reset an active request.
        try await wait { controller.phase == .ready }
        controller.picked(source, access: .appOwned)
        try await wait { if case .review = controller.phase { return true }; return false }
    }
    static func noFiles(_ root: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: root.path) else { return true }
        return (try? FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty) == true
    }
    static func main() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("audio-approval-test-" + UUID().uuidString)
        try fm.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: base) }
        let source = base.appendingPathComponent("my\u{202E}file.caf")
        try audio(source)
        let context = Host.Context(conversation: UUID(), request: UUID())

        let owner = Owner()
        let (first, firstHost, firstRoot) = try make(base, owner, context)
        try await select(first, source)
        try check(owner.accepted == 0, "selection must not approve")
        if case let .review(details) = first.phase {
            try check(details.name == "myfile.caf", "display name must not include bidi override")
            try check(details.bytes > 0 && abs(details.duration - 1) < 0.001, "review displays inspected metadata")
        } else { throw Problem.failed("missing review") }
        first.approve()
        try await wait { first.phase == .transferred }
        try check(owner.accepted == 1 && owner.retained == 0, "explicit approval transfers once")
        first.approve(); first.end()
        try check(owner.accepted == 1, "repeated confirmation or closing must not repeat handoff")
        guard let handle = owner.handle else { throw Problem.failed("missing handle") }
        let consumed = try await firstHost.use(handle, context: context) { _ in true }
        try check(consumed && noFiles(firstRoot), "owner can use the transferred source once")

        let deniedOwner = Owner(); deniedOwner.acceptGrant = false
        let (denied, deniedHost, deniedRoot) = try make(base, deniedOwner, context)
        try await select(denied, source)
        denied.approve()
        try await wait { denied.phase == .failed(.unavailable) }
        try check(noFiles(deniedRoot), "declined handoff retires source")
        if let refused = deniedOwner.handle {
            do { _ = try await deniedHost.use(refused, context: context) { _ in true }; throw Problem.failed("declined grant survived") }
            catch Host.Failure.unavailable { }
        } else { throw Problem.failed("handoff callback did not run") }
        denied.end()
        try await wait { deniedOwner.retained == 1 }
        try check(deniedOwner.retained == 1, "owner retains host for cleanup")

        let deniedCleanupOwner = Owner(); deniedCleanupOwner.acceptGrant = false
        let (deniedCleanup, deniedCleanupHost, deniedCleanupRoot) = try make(base, deniedCleanupOwner, context)
        try await select(deniedCleanup, source)
        deniedCleanupOwner.onAccept = {
            try? fm.setAttributes([.posixPermissions: 0o400], ofItemAtPath: deniedCleanupRoot.path)
        }
        deniedCleanup.approve()
        try await wait { deniedCleanup.phase == .failed(.cleanup) }
        let deniedCleanupStatus = await deniedCleanupHost.cleanupStatus()
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: deniedCleanupRoot.path)
        try check(deniedCleanupStatus.failedRemovals == 1, "declined handoff reports failed cleanup")
        deniedCleanup.start()
        try await wait { deniedCleanup.phase == .ready }
        try check(noFiles(deniedCleanupRoot), "retry cleans rejected handoff copy")
        deniedCleanup.end()
        try await wait { deniedCleanupOwner.retained == 1 }

        let replacedOwner = Owner()
        let (replaced, replacedHost, replacedRoot) = try make(base, replacedOwner, context)
        try await select(replaced, source)
        replacedOwner.current = false
        replaced.contextChanged()
        try check(replaced.phase == .closed, "context change closes without approval")
        try await wait { replacedOwner.retained == 1 }
        try await wait {
            let state = await replacedHost.cleanupStatus()
            return state.importsInFlight == 0 && state.workersInFlight == 0 && noFiles(replacedRoot)
        }
        replaced.approve()
        try check(replacedOwner.accepted == 0, "stale request cannot approve")

        let failureOwner = Owner()
        let (failure, failureHost, failureRoot) = try make(base, failureOwner, context)
        try await select(failure, source)
        failure.pickerFailed()
        try await wait { failure.phase == .failed(.unavailable) }
        try check(noFiles(failureRoot), "picker error revokes old selection")
        failure.start()
        try await wait { failure.phase == .ready }
        failure.end()
        try await wait {
            let state = await failureHost.cleanupStatus()
            return state.importsInFlight == 0 && noFiles(failureRoot)
        }
        try await wait { failureOwner.retained == 1 }
        try check(failureOwner.accepted == 0, "error and dismissal never approve")

        let cleanupOwner = Owner()
        let (cleanup, cleanupHost, cleanupRoot) = try make(base, cleanupOwner, context)
        try await select(cleanup, source)
        try fm.setAttributes([.posixPermissions: 0o400], ofItemAtPath: cleanupRoot.path)
        cleanup.pickerFailed()
        try await wait { cleanup.phase == .failed(.cleanup) }
        let failedCleanup = await cleanupHost.cleanupStatus()
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cleanupRoot.path)
        try check(failedCleanup.failedRemovals == 1, "cleanup failure is surfaced")
        cleanup.start()
        try await wait { cleanup.phase == .ready }
        try check(noFiles(cleanupRoot), "retry removes the failed private copy")
        cleanup.end()
        try await wait { cleanupOwner.retained == 1 }

        let raceOwner = Owner()
        let (race, raceHost, raceRoot) = try make(base, raceOwner, context)
        try await select(race, source)
        race.approve()
        raceOwner.current = false
        race.contextChanged()
        try await wait {
            let state = await raceHost.cleanupStatus()
            return state.importsInFlight == 0 && noFiles(raceRoot)
        }
        try check(race.phase == .closed && raceOwner.accepted == 0, "switch during approval must not hand off")
        print("ChatAudioSourceApproval checks passed")
    }
}

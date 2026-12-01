import Foundation

@main
struct AudioMixCommitChecks {
    typealias Registry = AudioMixAuthorization<String>
    enum CheckFailure: Error { case failed(String), handoff }
    final class Marker: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func hit() { lock.lock(); defer { lock.unlock() }; count += 1 }
        func read() -> Int { lock.lock(); defer { lock.unlock() }; return count }
    }
    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var instant = ContinuousClock.now
        func read() -> ContinuousClock.Instant { lock.lock(); defer { lock.unlock() }; return instant }
        func advance(_ seconds: Double) { lock.lock(); defer { lock.unlock() }; instant = instant.advanced(by: .seconds(seconds)) }
    }
    static func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw CheckFailure.failed(message) }
    }
    static func unavailable(_ body: () async throws -> Void) async throws {
        do { try await body(); throw CheckFailure.failed("expected unavailable") }
        catch Registry.Failure.unavailable { }
    }
    static func main() async throws {
        let registry = Registry(), context = Registry.Context(conversation: UUID(), request: UUID())
        let version = Registry.SourceVersion(id: UUID(), revision: UUID())
        let other = Registry.Context(conversation: context.conversation, request: UUID())
        let replacement = Registry.SourceVersion(id: version.id, revision: UUID())

        let marker = Marker()
        let first = try await registry.issue(source: "private", version: version, context: context)
        let lease = try await registry.claim(first, context: context, currentVersion: version)
        try await unavailable { _ = try await registry.commit(lease, context: other, currentVersion: version) { marker.hit(); return "wrong" } }
        try await unavailable { _ = try await registry.commit(lease, context: context, currentVersion: replacement) { marker.hit(); return "wrong" } }
        let result = try await registry.commit(lease, context: context, currentVersion: version) { "ok" }
        try check(result == "ok", "matching handoff")
        try await unavailable { _ = try await registry.commit(lease, context: context, currentVersion: version) { "again" } }

        let second = try await registry.issue(source: "private", version: version, context: context)
        let revoked = try await registry.claim(second, context: context, currentVersion: version)
        await registry.revoke(sourceID: version.id)
        try await unavailable { _ = try await registry.commit(revoked, context: context, currentVersion: version) { marker.hit(); return "revoked" } }
        await registry.finish(revoked, context: context)
        try check(marker.read() == 0, "invalid handoffs ran callbacks")

        let clock = Clock(), expiring = Registry(clock: { clock.read() })
        let expiringHandle = try await expiring.issue(source: "private", version: version, context: context, lifetime: 1)
        let expiringLease = try await expiring.claim(expiringHandle, context: context, currentVersion: version)
        clock.advance(1)
        try await unavailable { _ = try await expiring.commit(expiringLease, context: context, currentVersion: version) { marker.hit(); return "expired" } }
        try check(marker.read() == 0, "expired handoff ran callback")
        await expiring.finish(expiringLease, context: context)

        let third = try await registry.issue(source: "private", version: version, context: context)
        let failed = try await registry.claim(third, context: context, currentVersion: version)
        do {
            let _: String = try await registry.commit(failed, context: context, currentVersion: version) { throw CheckFailure.handoff }
            throw CheckFailure.failed("failed handoff returned success")
        } catch CheckFailure.handoff { }
        try await unavailable { _ = try await registry.commit(failed, context: context, currentVersion: version) { "retry" } }

        let fourth = try await registry.issue(source: "private", version: version, context: context)
        let concurrent = try await registry.claim(fourth, context: context, currentVersion: version)
        let concurrentMarker = Marker()
        let wins = await withTaskGroup(of: Bool.self, returning: Int.self) { group in
            for _ in 0..<32 {
                group.addTask { (try? await registry.commit(concurrent, context: context, currentVersion: version) { concurrentMarker.hit(); return true }) == true }
            }
            var count = 0
            for await won in group { if won { count += 1 } }
            return count
        }
        try check(wins == 1 && concurrentMarker.read() == 1, "concurrent commits: \(wins)")

        let fifth = try await registry.issue(source: "private", version: version, context: context)
        let cancelledLease = try await registry.claim(fifth, context: context, currentVersion: version)
        let cancelled = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                _ = try await registry.commit(cancelledLease, context: context, currentVersion: version) { marker.hit(); return "cancelled" }
                return false
            } catch is CancellationError { return true } catch { return false }
        }.value
        try check(cancelled && marker.read() == 0, "already cancelled task must not hand off")
        await registry.finish(cancelledLease, context: context)
        print("AudioMixAuthorization commit checks passed")
    }
}

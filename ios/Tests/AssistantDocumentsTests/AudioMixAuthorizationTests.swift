import Foundation
import XCTest
@testable import AssistantDocuments

final class AudioMixAuthorizationTests: XCTestCase {
    private typealias Registry = AudioMixAuthorization<String>

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value = ContinuousClock.now
        func read() -> ContinuousClock.Instant { lock.lock(); defer { lock.unlock() }; return value }
        func advance(_ amount: TimeInterval) {
            lock.lock(); defer { lock.unlock() }; value = value.advanced(by: .seconds(amount))
        }
    }

    private func context() -> Registry.Context { .init(conversation: UUID(), request: UUID()) }
    private func version() -> Registry.SourceVersion { .init(id: UUID(), revision: UUID()) }

    private func failure(_ registry: Registry, _ handle: Registry.Handle, _ context: Registry.Context,
                         _ version: Registry.SourceVersion) async -> Registry.Failure? {
        do { _ = try await registry.claim(handle, context: context, currentVersion: version); return nil }
        catch { return error as? Registry.Failure }
    }

    func testClaimIsSingleUseAndFinishInvalidatesLease() async throws {
        let registry = Registry(), ctx = context(), source = version()
        let handle = try await registry.issue(source: "recording", version: source, context: ctx)
        let lease = try await registry.claim(handle, context: ctx, currentVersion: source)
        XCTAssertEqual(lease.source, "recording")
        let valid = await registry.isValid(lease, context: ctx, currentVersion: source)
        XCTAssertTrue(valid)
        let repeated = await failure(registry, handle, ctx, source)
        XCTAssertEqual(repeated, .unavailable)
        await registry.finish(lease, context: ctx)
        await registry.finish(lease, context: ctx)
        let finished = await registry.isValid(lease, context: ctx, currentVersion: source)
        XCTAssertFalse(finished)
        let reused = await failure(registry, handle, ctx, source)
        XCTAssertEqual(reused, .unavailable)
    }

    func testWrongContextAndForgedHandlesCannotAccessSource() async throws {
        let registry = Registry(), ctx = context(), source = version()
        let handle = try await registry.issue(source: "private", version: source, context: ctx)
        let otherRequest = Registry.Context(conversation: ctx.conversation, request: UUID())
        let otherConversation = Registry.Context(conversation: UUID(), request: ctx.request)
        let requestFailure = await failure(registry, handle, otherRequest, source)
        let conversationFailure = await failure(registry, handle, otherConversation, source)
        XCTAssertEqual(requestFailure, .unavailable)
        XCTAssertEqual(conversationFailure, .unavailable)
        XCTAssertNil(Registry.Handle(rawValue: "/private/recording.caf"))
        let guessed = Registry.Handle(rawValue: UUID().uuidString)!
        let guessedFailure = await failure(registry, guessed, ctx, source)
        XCTAssertEqual(guessedFailure, .unavailable)
        let decoded = try XCTUnwrap(Registry.Handle(rawValue: handle.rawValue))
        let lease = try await registry.claim(decoded, context: ctx, currentVersion: source)
        XCTAssertEqual(lease.source, "private")
        let wrongScope = await registry.isValid(lease, context: otherRequest, currentVersion: source)
        XCTAssertFalse(wrongScope)
        await registry.finish(lease, context: otherRequest)
        let stillValid = await registry.isValid(lease, context: ctx, currentVersion: source)
        XCTAssertTrue(stillValid)
    }

    func testSourceVersionMustMatchBeforeAndAfterClaim() async throws {
        let registry = Registry(), ctx = context(), source = version()
        let replacement = Registry.SourceVersion(id: source.id, revision: UUID())
        let another = version()
        let handle = try await registry.issue(source: "old", version: source, context: ctx)
        let replaced = await failure(registry, handle, ctx, replacement)
        let wrongSource = await failure(registry, handle, ctx, another)
        XCTAssertEqual(replaced, .unavailable)
        XCTAssertEqual(wrongSource, .unavailable)
        let lease = try await registry.claim(handle, context: ctx, currentVersion: source)
        let stale = await registry.isValid(lease, context: ctx, currentVersion: replacement)
        XCTAssertFalse(stale)
        await registry.revoke(sourceID: source.id)
        let invalidated = await registry.isValid(lease, context: ctx, currentVersion: source)
        XCTAssertFalse(invalidated)
    }

    func testRevocationBeforeAndDuringWorkAndContextIsolation() async throws {
        let registry = Registry(), ctx = context(), other = context(), source = version()
        let pending = try await registry.issue(source: "pending", version: source, context: ctx)
        let running = try await registry.issue(source: "running", version: source, context: ctx)
        let unrelated = try await registry.issue(source: "other", version: source, context: other)
        let lease = try await registry.claim(running, context: ctx, currentVersion: source)
        await registry.revoke(running, context: other)
        let notRevoked = await registry.isValid(lease, context: ctx, currentVersion: source)
        XCTAssertTrue(notRevoked)
        await registry.revoke(context: ctx)
        let revoked = await registry.isValid(lease, context: ctx, currentVersion: source)
        let pendingFailure = await failure(registry, pending, ctx, source)
        XCTAssertFalse(revoked)
        XCTAssertEqual(pendingFailure, .unavailable)
        let otherLease = try await registry.claim(unrelated, context: other, currentVersion: source)
        XCTAssertEqual(otherLease.source, "other")
        await registry.finish(lease, context: ctx)
    }

    func testSourceRevocationAcrossRequestsDoesNotAffectOtherSources() async throws {
        let registry = Registry(), ctx = context(), other = context(), source = version(), different = version()
        let first = try await registry.issue(source: "one", version: source, context: ctx)
        let second = try await registry.issue(source: "two", version: source, context: other)
        let third = try await registry.issue(source: "different", version: different, context: other)
        let lease = try await registry.claim(first, context: ctx, currentVersion: source)
        await registry.revoke(sourceID: source.id)
        let valid = await registry.isValid(lease, context: ctx, currentVersion: source)
        let rejected = await failure(registry, second, other, source)
        XCTAssertFalse(valid)
        XCTAssertEqual(rejected, .unavailable)
        let otherLease = try await registry.claim(third, context: other, currentVersion: different)
        XCTAssertEqual(otherLease.source, "different")
    }

    func testExpiryBeforeClaimAndWhileLeased() async throws {
        let clock = Clock(), registry = Registry(clock: { clock.read() }), ctx = context(), source = version()
        let pending = try await registry.issue(source: "pending", version: source, context: ctx, lifetime: 10)
        let running = try await registry.issue(source: "running", version: source, context: ctx, lifetime: 10)
        let lease = try await registry.claim(running, context: ctx, currentVersion: source)
        clock.advance(9)
        let before = await registry.isValid(lease, context: ctx, currentVersion: source)
        XCTAssertTrue(before)
        clock.advance(1)
        let expired = await registry.isValid(lease, context: ctx, currentVersion: source)
        let expiredPending = await failure(registry, pending, ctx, source)
        XCTAssertFalse(expired)
        XCTAssertEqual(expiredPending, .unavailable)
        await registry.finish(lease, context: ctx)
    }

    func testCapacityKeepsRevokedWorkerLeaseUntilFinished() async throws {
        let registry = Registry(capacity: 1), ctx = context(), source = version()
        let handle = try await registry.issue(source: "held", version: source, context: ctx)
        let lease = try await registry.claim(handle, context: ctx, currentVersion: source)
        await registry.revoke(handle, context: ctx)
        do {
            _ = try await registry.issue(source: "new", version: source, context: ctx)
            XCTFail("a running worker must keep its slot")
        } catch { XCTAssertEqual(error as? Registry.Failure, .capacity) }
        await registry.finish(lease, context: ctx)
        let replacement = try await registry.issue(source: "new", version: source, context: ctx)
        let replacementLease = try await registry.claim(replacement, context: ctx, currentVersion: source)
        XCTAssertEqual(replacementLease.source, "new")
    }

    func testExpiredPendingGrantsFreeCapacityAndLifetimeIsBounded() async throws {
        let clock = Clock(), registry = Registry(capacity: 1, clock: { clock.read() }), ctx = context(), source = version()
        for lifetime in [0.0, -1, 301, .infinity, .nan] {
            do {
                _ = try await registry.issue(source: "bad", version: source, context: ctx, lifetime: lifetime)
                XCTFail("invalid lifetime accepted")
            } catch { XCTAssertEqual(error as? Registry.Failure, .invalidLifetime) }
        }
        _ = try await registry.issue(source: "expired", version: source, context: ctx, lifetime: 1)
        clock.advance(1)
        let handle = try await registry.issue(source: "new", version: source, context: ctx)
        let lease = try await registry.claim(handle, context: ctx, currentVersion: source)
        XCTAssertEqual(lease.source, "new")
    }

    func testConcurrentClaimsHaveExactlyOneWinner() async throws {
        let registry = Registry(), ctx = context(), source = version()
        let handle = try await registry.issue(source: "one", version: source, context: ctx)
        let wins = await withTaskGroup(of: Bool.self, returning: Int.self) { group in
            for _ in 0..<32 {
                group.addTask { (try? await registry.claim(handle, context: ctx, currentVersion: source)) != nil }
            }
            var result = 0
            for await won in group { if won { result += 1 } }
            return result
        }
        XCTAssertEqual(wins, 1)
    }

    func testCommitConsumesLeaseAndRejectsRepeatedHandoff() async throws {
        let registry = Registry(), ctx = context(), source = version()
        let handle = try await registry.issue(source: "source", version: source, context: ctx)
        let lease = try await registry.claim(handle, context: ctx, currentVersion: source)
        let result = try await registry.commit(lease, context: ctx, currentVersion: source) { "adopted" }
        XCTAssertEqual(result, "adopted")
        do {
            _ = try await registry.commit(lease, context: ctx, currentVersion: source) { "second" }
            XCTFail("a consumed lease must not publish again")
        } catch { XCTAssertEqual(error as? Registry.Failure, .unavailable) }
        let stillValid = await registry.isValid(lease, context: ctx, currentVersion: source)
        XCTAssertFalse(stillValid)
    }

    func testCommitRejectsRevocationExpiryAndWrongContextOrVersion() async throws {
        let clock = Clock(), registry = Registry(clock: { clock.read() }), ctx = context(), source = version()
        let handle = try await registry.issue(source: "source", version: source, context: ctx, lifetime: 10)
        let lease = try await registry.claim(handle, context: ctx, currentVersion: source)
        let other = Registry.Context(conversation: ctx.conversation, request: UUID())
        let replacement = Registry.SourceVersion(id: source.id, revision: UUID())
        for (attemptContext, attemptVersion) in [(other, source), (ctx, replacement)] {
            do {
                _ = try await registry.commit(lease, context: attemptContext, currentVersion: attemptVersion) { "unsafe" }
                XCTFail("a mismatched lease must not publish")
            } catch { XCTAssertEqual(error as? Registry.Failure, .unavailable) }
        }
        clock.advance(10)
        do {
            _ = try await registry.commit(lease, context: ctx, currentVersion: source) { "expired" }
            XCTFail("an expired lease must not publish")
        } catch { XCTAssertEqual(error as? Registry.Failure, .unavailable) }
        await registry.finish(lease, context: ctx)

        let next = try await registry.issue(source: "next", version: source, context: ctx)
        let nextLease = try await registry.claim(next, context: ctx, currentVersion: source)
        await registry.revoke(context: ctx)
        do {
            _ = try await registry.commit(nextLease, context: ctx, currentVersion: source) { "revoked" }
            XCTFail("a revoked lease must not publish")
        } catch { XCTAssertEqual(error as? Registry.Failure, .unavailable) }
        await registry.finish(nextLease, context: ctx)
    }

    func testFailedHandoffConsumesGrant() async throws {
        enum HandoffFailure: Error { case failed }
        let registry = Registry(), ctx = context(), source = version()
        let handle = try await registry.issue(source: "source", version: source, context: ctx)
        let lease = try await registry.claim(handle, context: ctx, currentVersion: source)
        do {
            let _: String = try await registry.commit(lease, context: ctx, currentVersion: source) { throw HandoffFailure.failed }
            XCTFail("handoff error must propagate")
        } catch HandoffFailure.failed {} catch { XCTFail("unexpected error: \(error)") }
        let stillValid = await registry.isValid(lease, context: ctx, currentVersion: source)
        XCTAssertFalse(stillValid)
    }

    func testConcurrentCommitHasOneWinner() async throws {
        let registry = Registry(), ctx = context(), source = version()
        let handle = try await registry.issue(source: "source", version: source, context: ctx)
        let lease = try await registry.claim(handle, context: ctx, currentVersion: source)
        let wins = await withTaskGroup(of: Bool.self, returning: Int.self) { group in
            for _ in 0..<32 {
                group.addTask { (try? await registry.commit(lease, context: ctx, currentVersion: source) { true }) == true }
            }
            var count = 0
            for await won in group { if won { count += 1 } }
            return count
        }
        XCTAssertEqual(wins, 1)
    }

    func testCancelledTaskDoesNotHandoffAndRetainsLeaseUntilFinished() async throws {
        let registry = Registry(capacity: 1), ctx = context(), source = version()
        let handle = try await registry.issue(source: "source", version: source, context: ctx)
        let lease = try await registry.claim(handle, context: ctx, currentVersion: source)
        let cancelled = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                _ = try await registry.commit(lease, context: ctx, currentVersion: source) { "unsafe" }
                return false
            } catch is CancellationError { return true } catch { return false }
        }.value
        XCTAssertTrue(cancelled)
        do {
            _ = try await registry.issue(source: "new", version: source, context: ctx)
            XCTFail("a cancelled worker must retain the lease until it stops")
        } catch { XCTAssertEqual(error as? Registry.Failure, .capacity) }
        await registry.finish(lease, context: ctx)
        _ = try await registry.issue(source: "new", version: source, context: ctx)
    }
}

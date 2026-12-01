package com.wangzan101.mika.woowbot

import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import org.junit.Assert.*
import org.junit.Test

/** Controlled host model, not WebView, the product gate, or the actual HTTP dispatcher. */
class LifecycleCandidateHarnessTest {
    private class Operation(private val cancelAction: () -> Unit = {}) : BotNativeWorkspaceLifecycleCandidate.Prepared {
        val starts = AtomicInteger()
        val cancels = AtomicInteger()
        override fun start() { starts.incrementAndGet() }
        override fun cancel() { cancels.incrementAndGet(); cancelAction() }
    }
    private val source = BotNativeWorkspaceLifecycleCandidate.Identity(Any(), "https://fixture.example", true, 1)
    private fun ticket(result: BotNativeWorkspaceLifecycleCandidate.Admission) =
        (result as BotNativeWorkspaceLifecycleCandidate.Admission.Accepted).ticket

    @Test fun overflowReproductionAndAtomicRetirementBlocksStartBeforeSlowCleanup() {
        // The old split contract: admission failure is observed before retirement is marked.
        var oldStopped = false; var oldStarts = 0
        val admissionFailed = true
        if (admissionFailed && !oldStopped) oldStarts++
        oldStopped = true
        assertTrue(oldStopped); assertEquals("legacy window reproduces a start", 1, oldStarts)

        val clock = AtomicLong(0); val lifecycle = BotNativeWorkspaceLifecycleCandidate(source, { clock.get() }, 1)
        val cancelling = CountDownLatch(1); val release = CountDownLatch(1)
        val first = Operation { cancelling.countDown(); check(release.await(5, TimeUnit.SECONDS)) }
        val firstTicket = ticket(lifecycle.admit(source, 100, first))
        val overflowResult = AtomicReference<BotNativeWorkspaceLifecycleCandidate.Admission>()
        val thread = Thread { overflowResult.set(lifecycle.admit(source, 100, Operation())) }
        thread.start()
        try {
            assertTrue(cancelling.await(5, TimeUnit.SECONDS))
            // Cancellation is deliberately stalled outside the lock; start must still fail promptly.
            val startResult = AtomicReference<BotNativeWorkspaceLifecycleCandidate.Start>()
            val contender = Thread { startResult.set(lifecycle.start(source, firstTicket)) }
            contender.start(); contender.join(2000)
            assertFalse("cleanup must not hold the lifecycle lock", contender.isAlive)
            assertEquals(BotNativeWorkspaceLifecycleCandidate.Start.REJECTED, startResult.get())
        } finally { release.countDown(); thread.join(5000) }
        assertFalse(thread.isAlive); assertSame(BotNativeWorkspaceLifecycleCandidate.Admission.Overflow, overflowResult.get())
        assertEquals(0, first.starts.get()); assertEquals(1, first.cancels.get())
        assertFalse(lifecycle.complete(firstTicket))
    }

    @Test fun timeoutReproductionAndAtomicStopBlocksPreviouslyEligibleStart() {
        // The old split contract: token check can precede cancellation, initiation can follow it.
        var oldCancelled = false; var oldStarts = 0
        val oldCheck = !oldCancelled
        oldCancelled = true
        if (oldCheck) oldStarts++
        assertTrue(oldCancelled); assertEquals("legacy token window reproduces a start", 1, oldStarts)

        val clock = AtomicLong(0); val lifecycle = BotNativeWorkspaceLifecycleCandidate(source, { clock.get() })
        val cancelling = CountDownLatch(1); val release = CountDownLatch(1)
        val timed = Operation { cancelling.countDown(); check(release.await(5, TimeUnit.SECONDS)) }
        val target = Operation()
        val timedTicket = ticket(lifecycle.admit(source, 10, timed))
        val targetTicket = ticket(lifecycle.admit(source, 100, target)); clock.set(10)
        val stopped = AtomicReference<Boolean>()
        val timeout = Thread { stopped.set(lifecycle.timeout(source, timedTicket)) }
        timeout.start()
        try {
            assertTrue(cancelling.await(5, TimeUnit.SECONDS))
            val result = AtomicReference<BotNativeWorkspaceLifecycleCandidate.Start>()
            val contender = Thread { result.set(lifecycle.start(source, targetTicket)) }
            contender.start(); contender.join(2000)
            assertFalse("cleanup must not hold the lifecycle lock", contender.isAlive)
            assertEquals(BotNativeWorkspaceLifecycleCandidate.Start.REJECTED, result.get())
        } finally { release.countDown(); timeout.join(5000) }
        assertFalse(timeout.isAlive); assertEquals(true, stopped.get())
        assertEquals(0, target.starts.get()); assertEquals(1, timed.cancels.get()); assertEquals(1, target.cancels.get())
    }

    @Test fun startWinningThenTimeoutCancelsWithoutClaimingRollback() {
        val clock = AtomicLong(9); val lifecycle = BotNativeWorkspaceLifecycleCandidate(source, { clock.get() })
        val op = Operation(); val t = ticket(lifecycle.admit(source, 10, op))
        assertEquals(BotNativeWorkspaceLifecycleCandidate.Start.STARTED, lifecycle.start(source, t))
        assertEquals(BotNativeWorkspaceLifecycleCandidate.Start.REJECTED, lifecycle.start(source, t))
        clock.set(10); assertTrue(lifecycle.timeout(source, t)); assertFalse(lifecycle.timeout(source, t))
        assertEquals(1, op.starts.get()); assertEquals(1, op.cancels.get())
    }

    @Test fun deadlineIdentityAndTicketChecksShareBoundary() {
        val clock = AtomicLong(10); val lifecycle = BotNativeWorkspaceLifecycleCandidate(source, { clock.get() }, 2)
        val op = Operation(); val t = ticket(lifecycle.admit(source, 10, op))
        val wrong = source.copy(generation = 2)
        assertSame(BotNativeWorkspaceLifecycleCandidate.Admission.Unauthorized, lifecycle.admit(wrong, 20, Operation()))
        assertFalse(lifecycle.timeout(wrong, t)); assertEquals(BotNativeWorkspaceLifecycleCandidate.Start.REJECTED, lifecycle.start(wrong, t))
        assertEquals(BotNativeWorkspaceLifecycleCandidate.Start.EXPIRED, lifecycle.start(source, t))
        assertEquals(0, op.starts.get()); assertEquals(1, op.cancels.get())
        assertFalse(lifecycle.complete(t))

        val other = BotNativeWorkspaceLifecycleCandidate(source, { clock.get() }, 1)
        val first = ticket(other.admit(source, 20, Operation())); assertTrue(other.complete(first))
        val replacement = ticket(other.admit(source, 20, Operation()))
        assertFalse(other.complete(first)); assertFalse(lifecycle.complete(replacement))
        assertEquals(BotNativeWorkspaceLifecycleCandidate.Start.STARTED, other.start(source, replacement))
        assertTrue(other.complete(replacement))
    }

    @Test fun cancellationFailureIsSurfacedAfterOtherHandlesAndStopMarker() {
        val clock = AtomicLong(0); val lifecycle = BotNativeWorkspaceLifecycleCandidate(source, { clock.get() }, 2)
        val bad = Operation { throw IllegalStateException("cancel failed") }; val good = Operation()
        val first = ticket(lifecycle.admit(source, 10, bad)); val second = ticket(lifecycle.admit(source, 10, good))
        assertTrue(lifecycle.invalidate(source))
        assertTrue(lifecycle.retirementCompletion().toCompletableFuture().isCompletedExceptionally)
        assertEquals(1, bad.cancels.get()); assertEquals(1, good.cancels.get())
        assertEquals(BotNativeWorkspaceLifecycleCandidate.Start.REJECTED, lifecycle.start(source, first))
        assertEquals(BotNativeWorkspaceLifecycleCandidate.Start.REJECTED, lifecycle.start(source, second))
        assertFalse(lifecycle.invalidate(source))
    }

    @Test fun singleCancelRetainsTicketUntilTerminalAndRetirementDoesNotCancelTwice() {
        val lifecycle = BotNativeWorkspaceLifecycleCandidate(source, { 0L }, 2)
        val cancelled = Operation(); val other = Operation()
        val a = ticket(lifecycle.admit(source, 10, cancelled))
        val b = ticket(lifecycle.admit(source, 10, other))
        assertTrue(lifecycle.cancel(a)); assertFalse(lifecycle.cancel(a))
        assertEquals(BotNativeWorkspaceLifecycleCandidate.Start.REJECTED, lifecycle.start(source, a))
        assertEquals(BotNativeWorkspaceLifecycleCandidate.Start.STARTED, lifecycle.start(source, b))
        assertEquals(1, cancelled.cancels.get()); assertEquals(0, other.cancels.get())
        assertTrue(lifecycle.complete(a)); assertFalse(lifecycle.complete(a))
        assertTrue(lifecycle.invalidate(source))
        assertEquals(1, cancelled.cancels.get()); assertEquals(1, other.cancels.get())
    }

    @Test fun retirementCompletionWaitsForInProgressCancelEvenAfterTicketCompletion() {
        val entered = CountDownLatch(1); val release = CountDownLatch(1); val cancelled = AtomicInteger()
        val lifecycle = BotNativeWorkspaceLifecycleCandidate(source, { 0L })
        val operation = Operation { entered.countDown(); check(release.await(5, TimeUnit.SECONDS)); cancelled.incrementAndGet() }
        val t = ticket(lifecycle.admit(source, 100, operation))
        val cancelThread = Thread { lifecycle.cancel(t) }; cancelThread.start()
        assertTrue(entered.await(5, TimeUnit.SECONDS))
        try {
            // Terminal delivery may release the ticket while the native cancel is still running.
            assertTrue(lifecycle.complete(t)); assertTrue(lifecycle.invalidate(source))
            assertFalse("stop marker is not cancellation completion", lifecycle.retirementCompletion().toCompletableFuture().isDone)
            assertEquals(1, operation.cancels.get()); assertEquals(0, cancelled.get())
        } finally { release.countDown(); cancelThread.join(5000) }
        assertFalse(cancelThread.isAlive)
        lifecycle.retirementCompletion().toCompletableFuture().get(5, TimeUnit.SECONDS)
        assertEquals(1, operation.cancels.get()); assertEquals(1, cancelled.get())
    }
}

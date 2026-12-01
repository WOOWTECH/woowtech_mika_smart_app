package com.wangzan101.mika.woowbot

import org.junit.Assert.*
import org.junit.Test
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit

class BotNativeWorkspaceGateTest {
    private val binding = BotNativeWorkspaceGate.Binding("service", "profile", "https://bot.example", "env", "session", true)

    @Test fun multipleReplacementsPreserveEachExactPendingCleanupAndFailure() {
        val gate = BotNativeWorkspaceGate(); val viewA = Any(); val viewB = Any(); val viewC = Any()
        val bindingB = binding.copy(sessionId = "session-b")
        val pendingA = CompletableFuture<Void>(); val pendingB = CompletableFuture<Void>()
        val a = gate.open(viewA, binding)
        assertTrue(gate.attachAsyncResource(viewA, binding, a, { true }) { pendingA })
        val b = gate.open(viewB, bindingB)
        assertTrue(gate.attachAsyncResource(viewB, bindingB, b, { true }) { pendingB })
        val c = gate.open(viewC, binding)
        val oldA = gate.invalidateIfCurrent(viewA, binding, a).toCompletableFuture()
        val oldB = gate.invalidateIfCurrent(viewB, bindingB, b).toCompletableFuture()
        assertFalse("A must still wait after A→B→C", oldA.isDone)
        assertFalse("B must still wait", oldB.isDone)
        assertSame(oldA, gate.invalidateIfCurrent(viewA, binding, a).toCompletableFuture())
        assertTrue("wrong view must not join A", gate.invalidateIfCurrent(viewB, binding, a).toCompletableFuture().isDone)
        assertTrue("wrong binding must not join A", gate.invalidateIfCurrent(viewA, bindingB, a).toCompletableFuture().isDone)
        assertTrue(gate.isTrusted(viewC, binding.origin, true, binding, c))
        pendingA.completeExceptionally(IllegalStateException("synthetic A failure"))
        try { oldA.get(1, TimeUnit.SECONDS); fail("A failure was hidden") }
        catch (expected: java.util.concurrent.ExecutionException) { assertNotNull(expected.cause) }
        val all = gate.invalidate().toCompletableFuture()
        assertFalse("aggregate retirement waits for B even after A failed", all.isDone)
        pendingB.complete(null)
        try { all.get(1, TimeUnit.SECONDS); fail("aggregate retirement hid A failure") }
        catch (expected: java.util.concurrent.ExecutionException) { assertNotNull(expected.cause) }
        assertTrue(gate.invalidateIfCurrent(viewA, binding, a).toCompletableFuture().isCompletedExceptionally)
        assertTrue(gate.invalidate().toCompletableFuture().isCompletedExceptionally)
    }

    @Test fun pendingReplacementCapacityIsBoundedAndRecoversAfterActualCleanup() {
        val gate = BotNativeWorkspaceGate(); val view = Any()
        val pending = mutableListOf<CompletableFuture<Void>>()
        var active = gate.open(view, binding)
        repeat(BotNativeWorkspaceGate.MAX_TRACKED_DOCUMENTS - 1) {
            val cleanup = CompletableFuture<Void>(); pending.add(cleanup)
            assertTrue(gate.attachAsyncResource(view, binding, active, { true }) { cleanup })
            active = gate.open(view, binding)
        }
        try { gate.open(view, binding); fail("must reject before losing an old cleanup") }
        catch (expected: IllegalStateException) { assertTrue(expected.message!!.contains("capacity")) }
        assertTrue("rejected replacement must keep the current document", gate.isTrusted(view, binding.origin, true, binding, active))
        pending.first().complete(null)
        active = gate.open(view, binding)
        // Successfully retired empty documents do not consume permanent history.
        repeat(50) { active = gate.open(view, binding) }
        assertTrue(gate.isTrusted(view, binding.origin, true, binding, active))
        val all = gate.invalidate().toCompletableFuture()
        assertFalse(all.isDone)
        pending.forEach { it.complete(null) }
        all.get(1, TimeUnit.SECONDS)
        gate.invalidate().toCompletableFuture().get(1, TimeUnit.SECONDS)
    }

    @Test fun sessionBarrierDoesNotJoinDifferentNativeBindings() {
        val gate = BotNativeWorkspaceGate(); val viewA = Any(); val viewB = Any()
        val other = binding.copy(sessionId = "different-session")
        val pendingA = CompletableFuture<Void>(); val pendingB = CompletableFuture<Void>()
        val a = gate.open(viewA, binding)
        assertTrue(gate.attachAsyncResource(viewA, binding, a, { true }) { pendingA })
        val b = gate.open(viewB, other)
        assertTrue(gate.attachAsyncResource(viewB, other, b, { true }) { pendingB })
        val current = gate.open(viewA, binding)
        val own = gate.retirementsForBinding(binding).toCompletableFuture()
        val otherStage = gate.retirementsForBinding(other).toCompletableFuture()
        assertFalse(own.isDone); assertFalse(otherStage.isDone)
        pendingA.complete(null)
        own.get(1, TimeUnit.SECONDS)
        assertFalse("other session cleanup stays independent", otherStage.isDone)
        assertTrue(gate.isTrusted(viewA, binding.origin, true, binding, current))
        pendingB.completeExceptionally(IllegalStateException("other session failure"))
        assertTrue(otherStage.isCompletedExceptionally)
        gate.retirementsForBinding(binding).toCompletableFuture().get(1, TimeUnit.SECONDS)
    }

    @Test fun failedRetirementsRemainVisibleAndExhaustCapacityWithoutEviction() {
        val gate = BotNativeWorkspaceGate(); val view = Any()
        val contexts = mutableListOf<String>()
        var active = gate.open(view, binding)
        repeat(BotNativeWorkspaceGate.MAX_TRACKED_DOCUMENTS) { index ->
            contexts.add(active)
            assertTrue(gate.attachAsyncResource(view, binding, active, { true }) {
                CompletableFuture<Void>().also { it.completeExceptionally(IllegalStateException("failure-$index")) }
            })
            if (index + 1 < BotNativeWorkspaceGate.MAX_TRACKED_DOCUMENTS) active = gate.open(view, binding)
            else {
                val all = gate.invalidate().toCompletableFuture()
                assertTrue(all.isCompletedExceptionally)
            }
        }
        for (context in contexts) {
            val old = gate.invalidateIfCurrent(view, binding, context).toCompletableFuture()
            assertTrue("each failure remains visible", old.isCompletedExceptionally)
        }
        assertTrue(gate.invalidate().toCompletableFuture().isCompletedExceptionally)
        try { gate.open(view, binding); fail("failed records must not be evicted") }
        catch (expected: IllegalStateException) { assertTrue(expected.message!!.contains("capacity")) }
    }

    @Test fun repeatedConcurrentInvalidationJoinsOneOldCleanupWithoutTouchingReplacement() {
        val gate = BotNativeWorkspaceGate(); val view = Any()
        val pending = CompletableFuture<Void>(); val calls = java.util.concurrent.atomic.AtomicInteger()
        val a = gate.open(view, binding)
        assertTrue(gate.attachAsyncResource(view, binding, a, { true }) { calls.incrementAndGet(); pending })
        gate.open(view, binding)
        val c = gate.open(view, binding)
        val start = java.util.concurrent.CountDownLatch(1)
        val pool = java.util.concurrent.Executors.newFixedThreadPool(4)
        try {
            val observed = List(16) { pool.submit<java.util.concurrent.CompletableFuture<Void>> {
                check(start.await(2, TimeUnit.SECONDS))
                gate.invalidateIfCurrent(view, binding, a).toCompletableFuture()
            } }
            start.countDown()
            val stages = observed.map { it.get(2, TimeUnit.SECONDS) }
            assertTrue(stages.all { it === stages.first() && !it.isDone })
            assertEquals(1, calls.get())
            assertTrue(gate.isTrusted(view, binding.origin, true, binding, c))
            pending.complete(null)
            stages.forEach { it.get(1, TimeUnit.SECONDS) }
            gate.invalidateIfCurrent(view, binding, a).toCompletableFuture().get(1, TimeUnit.SECONDS)
            assertTrue(gate.isTrusted(view, binding.origin, true, binding, c))
        } finally { pending.complete(null); pool.shutdownNow(); gate.invalidate() }
    }

    @Test fun authenticatesNativeSourceAndRetiresOnNavigation() {
        val gate = BotNativeWorkspaceGate(); val view = Any(); val context = gate.open(view, binding)
        assertFalse(context.contains(binding.sessionId)); assertFalse(binding.toString().contains(binding.sessionId))
        assertTrue(gate.isTrusted(view, binding.origin, true, binding, context))
        assertFalse(gate.isTrusted(view, binding.origin, false, binding, context))
        assertFalse(gate.isTrusted(Any(), binding.origin, true, binding, context))
        assertFalse(gate.isTrusted(view, "https://other.example", true, binding, context))
        assertFalse(gate.isTrusted(view, binding.origin, true, binding.copy(serviceId = "other"), context))
        assertFalse(gate.isTrusted(view, binding.origin, true, binding.copy(environmentId = "other"), context))
        assertFalse(gate.isTrusted(view, binding.origin, true, binding.copy(sessionId = "other"), context))
        assertNull(gate.register(view, binding.origin, true, binding.copy(enabled = false), context, "id") {})
        var cancelled = 0
        val ticket = gate.register(view, "https://bot.example:443", true, binding, context, "id") { cancelled++ }!!
        val next = gate.open(view, binding)
        assertNotEquals(context, next); assertEquals(1, cancelled)
        assertFalse(gate.deliver(view, binding.origin, true, binding, context, ticket) { fail("stale") })
    }

    @Test fun separateBoundedControlsCanCancelWhenEightRequestsArePending() {
        val gate = BotNativeWorkspaceGate(); val view = Any(); val ctx = gate.open(view, binding); var cancelled = 0
        val requests = (0..7).map { gate.register(view, binding.origin, true, binding, ctx, "id_$it", cancellable = true) { cancelled++ }!! }
        assertNull(gate.register(view, binding.origin, true, binding, ctx, "ninth") {})
        val controls = (0..3).map { gate.register(view, binding.origin, true, binding, ctx, "control_$it", true) {}!! }
        assertNull(gate.register(view, binding.origin, true, binding, ctx, "control_4", true) {})
        assertFalse(gate.cancel(view, binding.origin, false, binding, ctx, "id_0"))
        assertTrue(gate.cancel(view, binding.origin, true, binding, ctx, "id_0"))
        assertEquals(1, cancelled)
        assertNull(gate.register(view, binding.origin, true, binding, ctx, "replacement") {})
        assertTrue(gate.deliverCancellation(view, binding.origin, true, binding, ctx, requests[0]) {})
        assertNotNull(gate.register(view, binding.origin, true, binding, ctx, "ninth") {})
        assertTrue(gate.deliver(view, binding.origin, true, binding, ctx, controls[0]) {})
        assertNotNull(gate.register(view, binding.origin, true, binding, ctx, "control_5", true) {})
    }

    @Test fun completedIdCanBeReusedWithoutOldTicketAffectingIt() {
        val gate = BotNativeWorkspaceGate(); val view = Any(); val ctx = gate.open(view, binding)
        val old = gate.register(view, binding.origin, true, binding, ctx, "id") {}!!
        assertTrue(gate.deliver(view, binding.origin, true, binding, ctx, old) {})
        val fresh = gate.register(view, binding.origin, true, binding, ctx, "id") {}!!
        assertFalse(gate.deliver(view, binding.origin, true, binding, ctx, old) { fail("old reply") })
        assertTrue(gate.deliver(view, binding.origin, true, binding, ctx, fresh) {})
        assertFalse(gate.deliver(view, binding.origin, true, binding, ctx, fresh) { fail("second reply") })
    }

    @Test fun longLivedContextDoesNotExhaustIds() {
        val gate = BotNativeWorkspaceGate(); val view = Any(); val ctx = gate.open(view, binding)
        repeat(65537) { n ->
            val ticket = gate.register(view, binding.origin, true, binding, ctx, "id_$n") {}!!
            assertTrue(gate.deliver(view, binding.origin, true, binding, ctx, ticket) {})
        }
        assertTrue(gate.isTrusted(view, binding.origin, true, binding, ctx))
    }

    @Test fun eachTicketStartsAtMostOnceAndOldTicketCannotStartAfterReuse() {
        val gate = BotNativeWorkspaceGate(); val view = Any(); val ctx = gate.open(view, binding); var starts = 0
        val first = gate.register(view, binding.origin, true, binding, ctx, "id") {}!!
        assertTrue(gate.startIfActive(view, binding.origin, true, binding, ctx, first) { starts++ })
        assertFalse(gate.startIfActive(view, binding.origin, true, binding, ctx, first) { starts++ })
        assertTrue(gate.deliver(view, binding.origin, true, binding, ctx, first) {})
        val second = gate.register(view, binding.origin, true, binding, ctx, "id") {}!!
        assertFalse(gate.startIfActive(view, binding.origin, true, binding, ctx, first) { starts++ })
        assertTrue(gate.startIfActive(view, binding.origin, true, binding, ctx, second) { starts++ })
        assertEquals(2, starts)
    }

    @Test fun oldSessionEndedNoticeCannotReachAReplacementContext() {
        val gate = BotNativeWorkspaceGate(); val view = Any(); val ctx = gate.open(view, binding)
        val ticket = gate.register(view, binding.origin, true, binding, ctx, "id", cancellable = true) {}!!
        assertTrue(gate.startIfActive(view, binding.origin, true, binding, ctx, ticket) {})
        var marked = 0
        assertTrue(gate.retireOnSessionEnded(view, binding.origin, true, binding, ctx, ticket) { marked++ })
        assertEquals(1, marked)
        val next = gate.open(view, binding)
        assertFalse(gate.deliverSessionEnded(view, binding.origin, true, binding, ctx, ticket) { fail("old 401") })
        assertTrue(gate.isTrusted(view, binding.origin, true, binding, next))
        assertFalse(gate.retireOnSessionEnded(view, binding.origin, true, binding, ctx, ticket) { fail("old mark") })
    }

    @Test fun deferredClaimRejectsRetiredAndReplacedTickets() {
        val gate = BotNativeWorkspaceGate(); val view = Any(); val context = gate.open(view, binding)
        val ticket = gate.register(view, binding.origin, true, binding, context, "id", cancellable = true) {}!!
        assertTrue(gate.startIfActive(view, binding.origin, true, binding, context, ticket) {})
        var claims = 0
        assertTrue(gate.claimStartedIfActive(view, binding.origin, true, binding, context, ticket) { claims++ })
        assertFalse(gate.claimStartedIfActive(view, binding.origin, true, binding, context, ticket) { claims++ })
        gate.invalidate().toCompletableFuture().get()
        val replacement = gate.open(view, binding)
        assertFalse(gate.claimStartedIfActive(view, binding.origin, true, binding, context, ticket) { claims++ })
        assertTrue(gate.isTrusted(view, binding.origin, true, binding, replacement))
        assertEquals(1, claims)
    }

    @Test fun failedNativeRetirementClosesContextWithoutClaimingSessionEnded() {
        val gate = BotNativeWorkspaceGate(); val view = Any(); val ctx = gate.open(view, binding)
        val ticket = gate.register(view, binding.origin, true, binding, ctx, "id", cancellable = true) {}!!
        assertTrue(gate.startIfActive(view, binding.origin, true, binding, ctx, ticket) {})
        assertTrue(gate.retireOnSessionEnded(view, binding.origin, true, binding, ctx, ticket) { error("native retirement failed") })
        assertFalse(gate.isTrusted(view, binding.origin, true, binding, ctx))
        assertFalse(gate.deliverSessionEnded(view, binding.origin, true, binding, ctx, ticket) { fail("unconfirmed retirement") })
    }

    @Test fun contextResourcesRetireOnceAndCannotAttachToAReplacement() {
        val gate = BotNativeWorkspaceGate(); val view = Any(); val old = gate.open(view, binding)
        var oldClosed = 0; var newClosed = 0
        assertTrue(gate.attachResource(view, binding, old, { true }) { oldClosed++ })
        assertFalse(gate.attachResource(view, binding, old, { true }) { fail("duplicate resource") })
        val next = gate.open(view, binding)
        assertEquals(1, oldClosed)
        assertFalse(gate.attachResource(view, binding, old, { true }) { fail("stale attachment") })
        assertTrue(gate.attachResource(view, binding, next, { true }) { newClosed++ })
        gate.invalidateIfCurrent(view, binding, old).toCompletableFuture().get()
        assertEquals(0, newClosed)
        gate.invalidate().toCompletableFuture().get(); gate.invalidate().toCompletableFuture().get()
        assertEquals(1, oldClosed); assertEquals(1, newClosed)
    }

    @Test fun ticketCleanupFailureIsTrackedAndDoesNotSkipContextResource() {
        val gate = BotNativeWorkspaceGate(); val view = Any(); val context = gate.open(view, binding)
        var closed = 0
        assertNotNull(gate.register(view, binding.origin, true, binding, context, "pending", cancellable = true) { error("synthetic cleanup failure") })
        assertTrue(gate.attachResource(view, binding, context, { true }) { closed++ })
        val stage = gate.invalidate().toCompletableFuture()
        assertTrue(stage.isCompletedExceptionally); assertEquals(1, closed)
        assertTrue(gate.invalidate().toCompletableFuture().isCompletedExceptionally)
    }

}

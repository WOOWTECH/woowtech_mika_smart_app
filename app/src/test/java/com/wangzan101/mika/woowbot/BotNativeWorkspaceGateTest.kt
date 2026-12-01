package com.wangzan101.mika.woowbot

import org.junit.Assert.*
import org.junit.Test

class BotNativeWorkspaceGateTest {
    private val binding = BotNativeWorkspaceGate.Binding("service", "profile", "https://bot.example", "env", "session", true)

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

package com.wangzan101.mika.woowbot

import org.junit.Assert.*
import org.junit.Test

class BotNativeWorkspaceGateTest {
    private val binding = BotNativeWorkspaceGate.Binding("service", "profile", "https://bot.example", "env", "session", true)

    @Test fun authorizesOnlyTheSelectedMainFrameAndCurrentDocument() {
        val gate = BotNativeWorkspaceGate()
        val view = Any()
        val context = gate.open(view, binding)
        assertFalse(context.contains(binding.sessionId))
        assertFalse(binding.toString().contains(binding.sessionId))
        assertTrue(gate.isTrusted(view, binding.origin, true, binding, context))
        assertFalse(gate.isTrusted(view, binding.origin, false, binding, context))
        assertFalse(gate.isTrusted(Any(), binding.origin, true, binding, context))
        assertFalse(gate.isTrusted(view, "https://other.example", true, binding, context))
        assertFalse(gate.isTrusted(view, binding.origin, true, binding.copy(serviceId = "other"), context))
        assertFalse(gate.register(view, binding.origin, false, binding, context, "a") {})
        assertFalse(gate.register(Any(), binding.origin, true, binding, context, "a") {})
        assertFalse(gate.register(view, "https://other.example", true, binding, context, "a") {})
        assertFalse(gate.register(view, binding.origin, true, binding.copy(enabled = false), context, "a") {})
        assertFalse(gate.register(view, binding.origin, true, binding.copy(environmentId = "other"), context, "a") {})
        assertFalse(gate.register(view, binding.origin, true, binding.copy(sessionId = "other"), context, "a") {})
        assertTrue(gate.register(view, "https://bot.example:443", true, binding, context, "a") {})
        var replies = 0
        assertTrue(gate.deliver(view, binding.origin, true, binding, context, "a") { replies++ })
        assertFalse(gate.deliver(view, binding.origin, true, binding, context, "a") { replies++ })
        assertEquals(1, replies)
    }

    @Test fun navigationOrLogoutCancelsWorkAndDropsStaleReplies() {
        val gate = BotNativeWorkspaceGate()
        val view = Any()
        val old = gate.open(view, binding)
        var cancelled = 0
        assertTrue(gate.register(view, binding.origin, true, binding, old, "a") { cancelled++ })
        val next = gate.open(view, binding)
        assertNotEquals(old, next)
        assertEquals(1, cancelled)
        assertFalse(gate.deliver(view, binding.origin, true, binding, old, "a") { fail("stale reply") })
        assertTrue(gate.register(view, binding.origin, true, binding, next, "b") { cancelled++ })
        gate.invalidate()
        assertEquals(2, cancelled)
        assertFalse(gate.deliver(view, binding.origin, true, binding, next, "b") { fail("retired reply") })
    }

    @Test fun boundsRequestsAndRejectsAmbiguousIds() {
        val gate = BotNativeWorkspaceGate()
        val view = Any()
        val context = gate.open(view, binding)
        assertFalse(gate.register(view, binding.origin, true, binding, context, "invalid id") {})
        repeat(8) { assertTrue(gate.register(view, binding.origin, true, binding, context, "id_$it") {}) }
        assertFalse(gate.register(view, binding.origin, true, binding, context, "id_0") {})
        assertFalse(gate.register(view, binding.origin, true, binding, context, "ninth") {})
        assertTrue(gate.deliver(view, binding.origin, true, binding, context, "id_0") {})
        assertTrue(gate.register(view, binding.origin, true, binding, context, "ninth") {})
    }

    @Test fun cancellationIsBoundToTheCurrentFrameAndCannotDeliverAgain() {
        val gate = BotNativeWorkspaceGate()
        val view = Any()
        val context = gate.open(view, binding)
        var cancelled = 0
        assertTrue(gate.register(view, binding.origin, true, binding, context, "call") { cancelled++ })
        assertFalse(gate.cancel(view, binding.origin, false, binding, context, "call"))
        assertTrue(gate.cancel(view, binding.origin, true, binding, context, "call"))
        assertFalse(gate.cancel(view, binding.origin, true, binding, context, "call"))
        assertFalse(gate.deliver(view, binding.origin, true, binding, context, "call") { fail("cancelled reply") })
        assertEquals(1, cancelled)
    }
}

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
        repeat(8) { assertNotNull(gate.register(view, binding.origin, true, binding, ctx, "id_$it", cancellable = true) { cancelled++ }) }
        assertNull(gate.register(view, binding.origin, true, binding, ctx, "ninth") {})
        assertTrue(gate.registerResult(view, binding.origin, true, binding, ctx, "ninth") {} is BotNativeWorkspaceGate.Registration.Duplicate)
        val controls = (0..3).map { gate.register(view, binding.origin, true, binding, ctx, "control_$it", true) {}!! }
        assertNull(gate.register(view, binding.origin, true, binding, ctx, "control_4", true) {})
        assertFalse(gate.cancel(view, binding.origin, false, binding, ctx, "id_0"))
        assertTrue(gate.cancel(view, binding.origin, true, binding, ctx, "id_0"))
        assertEquals(1, cancelled)
        assertNotNull(gate.register(view, binding.origin, true, binding, ctx, "replacement") {})
        assertTrue(gate.deliver(view, binding.origin, true, binding, ctx, controls[0]) {})
        assertNotNull(gate.register(view, binding.origin, true, binding, ctx, "control_5", true) {})
    }

    @Test fun idsCannotBeReusedUntilANewContext() {
        val gate = BotNativeWorkspaceGate(); val view = Any(); val ctx = gate.open(view, binding)
        val old = gate.register(view, binding.origin, true, binding, ctx, "id") {}!!
        assertTrue(gate.deliver(view, binding.origin, true, binding, ctx, old) {})
        assertNull(gate.register(view, binding.origin, true, binding, ctx, "id") {})
        val next = gate.open(view, binding)
        val fresh = gate.register(view, binding.origin, true, binding, next, "id") {}!!
        assertFalse(gate.deliver(view, binding.origin, true, binding, ctx, old) { fail("old reply") })
        assertTrue(gate.deliver(view, binding.origin, true, binding, next, fresh) {})
        assertFalse(gate.deliver(view, binding.origin, true, binding, next, fresh) { fail("second reply") })
    }

    @Test fun idBudgetAndBusyIdsAreBoundedAndNeverReused() {
        val gate = BotNativeWorkspaceGate(2); val view = Any(); val ctx = gate.open(view, binding)
        assertNotNull(gate.register(view, binding.origin, true, binding, ctx, "one") {})
        assertNotNull(gate.register(view, binding.origin, true, binding, ctx, "two") {})
        assertTrue(gate.registerResult(view, binding.origin, true, binding, ctx, "one") {} is BotNativeWorkspaceGate.Registration.Duplicate)
        assertTrue(gate.registerResult(view, binding.origin, true, binding, ctx, "three") {} is BotNativeWorkspaceGate.Registration.Exhausted)
        val next = gate.open(view, binding)
        assertNotNull(gate.register(view, binding.origin, true, binding, next, "one") {})
        gate.invalidateIfCurrent(view, binding.origin, true, binding, ctx)
        assertTrue(gate.isTrusted(view, binding.origin, true, binding, next))
    }
}

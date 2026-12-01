package com.wangzan101.mika.woowbot

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import java.util.concurrent.CountDownLatch
import java.util.concurrent.atomic.AtomicInteger
import org.junit.Assert.*
import org.junit.Test

class BotNativeWorkspaceCancelTest {
    private val binding = BotNativeWorkspaceGate.Binding("service", "profile", "https://bot.example", "env", "session", true)
    private fun args(json: String) = Json.parseToJsonElement(json) as JsonObject

    @Test fun cancelsOnlyTargetAndRetiresItsTicket() {
        val gate = BotNativeWorkspaceGate(); val view = Any(); val context = gate.open(view, binding)
        var first = 0; var second = 0
        val old = gate.register(view, binding.origin, true, binding, context, "first", cancellable = true) { first++ }!!
        val other = gate.register(view, binding.origin, true, binding, context, "second") { second++ }!!
        val input = args("""{"requestId":"first"}""")
        assertEquals(true, BotNativeWorkspaceCancel.apply(gate, view, binding.origin, true, binding, context, input))
        assertEquals(false, BotNativeWorkspaceCancel.apply(gate, view, binding.origin, true, binding, context, input))
        assertEquals(1, first); assertEquals(0, second)
        assertNull(gate.register(view, binding.origin, true, binding, context, "first") {})
        assertFalse(gate.deliver(view, binding.origin, true, binding, context, old) { fail("late completion") })
        assertTrue(gate.deliverCancellation(view, binding.origin, true, binding, context, old) {
            assertNull("terminal post has not returned", gate.register(view, binding.origin, true, binding, context, "first") {})
        })
        val fresh = gate.register(view, binding.origin, true, binding, context, "first") {}!!
        assertFalse(gate.deliverCancellation(view, binding.origin, true, binding, context, old) { fail("late cancellation") })
        assertTrue(gate.deliver(view, binding.origin, true, binding, context, other) {})
        assertTrue(gate.deliver(view, binding.origin, true, binding, context, fresh) {})
    }

    @Test fun rejectsMalformedAndUntrustedWithoutCancelling() {
        val gate = BotNativeWorkspaceGate(); val view = Any(); val context = gate.open(view, binding)
        var cancelled = 0
        gate.register(view, binding.origin, true, binding, context, "target", cancellable = true) { cancelled++ }!!
        for (input in listOf(null, args("{}"), args("""{"requestId":1}"""), args("""{"requestId":""}"""), args("""{"requestId":"bad/id"}"""), args("""{"requestId":"${"x".repeat(65)}"}"""))) {
            assertNull(BotNativeWorkspaceCancel.apply(gate, view, binding.origin, true, binding, context, input))
        }
        val input = args("""{"requestId":"target"}""")
        assertEquals(false, BotNativeWorkspaceCancel.apply(gate, view, binding.origin, false, binding, context, input))
        assertEquals(false, BotNativeWorkspaceCancel.apply(gate, Any(), binding.origin, true, binding, context, input))
        assertEquals(false, BotNativeWorkspaceCancel.apply(gate, view, "https://other.example", true, binding, context, input))
        assertEquals(false, BotNativeWorkspaceCancel.apply(gate, view, binding.origin, true, binding.copy(sessionId = "changed"), context, input))
        assertEquals(false, BotNativeWorkspaceCancel.apply(gate, view, binding.origin, true, binding, "stale", input))
        assertEquals(0, cancelled)
        gate.invalidate(); assertEquals(1, cancelled)
        assertEquals(false, BotNativeWorkspaceCancel.apply(gate, view, binding.origin, true, binding, context, input))
    }

    @Test fun cannotCancelControlOrHello() {
        val gate = BotNativeWorkspaceGate(); val view = Any(); val context = gate.open(view, binding)
        var cancelled = 0
        gate.register(view, binding.origin, true, binding, context, "control", true, true) { cancelled++ }!!
        gate.register(view, binding.origin, true, binding, context, "hello") { cancelled++ }!!
        for (id in listOf("control", "hello", "missing")) {
            assertEquals(false, BotNativeWorkspaceCancel.apply(gate, view, binding.origin, true, binding, context, args("""{"requestId":"$id"}""")))
        }
        assertEquals(0, cancelled)
        gate.invalidate(); assertEquals(2, cancelled)
    }

    @Test fun completionAndCancellationHaveOneWinner() {
        repeat(100) {
            val gate = BotNativeWorkspaceGate(); val view = Any(); val context = gate.open(view, binding)
            val winners = AtomicInteger(); val start = CountDownLatch(1)
            val ticket = gate.register(view, binding.origin, true, binding, context, "request", cancellable = true) { winners.incrementAndGet() }!!
            val cancel = Thread {
                start.await()
                BotNativeWorkspaceCancel.apply(gate, view, binding.origin, true, binding, context, args("""{"requestId":"request"}"""))
            }
            cancel.start(); start.countDown()
            gate.deliver(view, binding.origin, true, binding, context, ticket) { winners.incrementAndGet() }
            cancel.join(); assertEquals(1, winners.get())
        }
    }

    @Test fun invalidationDoesNotCancelAnAlreadyCancellingTicketTwice() {
        val gate = BotNativeWorkspaceGate(); val view = Any(); val context = gate.open(view, binding)
        var cancelled = 0
        val ticket = gate.register(view, binding.origin, true, binding, context, "id", cancellable = true) { cancelled++ }!!
        assertTrue(gate.cancel(view, binding.origin, true, binding, context, "id"))
        gate.invalidate()
        assertEquals(1, cancelled)
        assertFalse(gate.deliverCancellation(view, binding.origin, true, binding, context, ticket) { fail("retired") })
    }

    @Test fun failedTerminalPostKeepsIdReservedUntilInvalidation() {
        val gate = BotNativeWorkspaceGate(); val view = Any(); val context = gate.open(view, binding)
        val ticket = gate.register(view, binding.origin, true, binding, context, "id", cancellable = true) {}!!
        assertTrue(gate.cancel(view, binding.origin, true, binding, context, "id"))
        assertFalse(gate.deliverCancellation(view, binding.origin, true, binding, context, ticket) { throw IllegalStateException("failed post") })
        assertNull(gate.register(view, binding.origin, true, binding, context, "id") {})
        gate.invalidate()
        val next = gate.open(view, binding)
        assertNotNull(gate.register(view, binding.origin, true, binding, next, "id") {})
    }
}

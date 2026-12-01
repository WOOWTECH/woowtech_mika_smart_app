package com.wangzan101.mika.woowbot

import android.net.Uri
import android.os.Handler
import android.webkit.WebView
import androidx.webkit.JavaScriptReplyProxy
import androidx.webkit.WebMessageCompat
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Test

/** JVM callback harness: queues main-thread posts; never registers a product WebView. */
class CallbackHarnessTest {
    private val view = WebView()
    private val gate = BotNativeWorkspaceGate()
    private val binding = BotNativeWorkspaceGate.Binding("service", "profile", "https://bot.example", "env", "session", true)
    private val context = gate.open(view, binding)
    private var generation = 1L
    private val pending = ConcurrentHashMap<String, (String) -> Unit>()
    private val stops = ConcurrentHashMap<String, AtomicInteger>()
    private val dispatches = CopyOnWriteArrayList<String>()
    private val replies = CopyOnWriteArrayList<JsonObject>()
    private val reply = object : JavaScriptReplyProxy() {
        override fun postMessage(message: String) { replies += Json.parseToJsonElement(message).jsonObject }
    }
    private fun callback(dispatch: (JsonObject, (String) -> Unit) -> (() -> Unit) = { envelope, complete ->
        val id = envelope["id"]!!.jsonPrimitive.content
        dispatches += id; pending[id] = complete
        { stops.computeIfAbsent(id) { AtomicInteger() }.incrementAndGet(); Unit }
    }) = BotNativeWorkspaceWebMessageCallback(view, gate, context, 1, { generation }, { binding }, dispatch)
    private fun send(callback: BotNativeWorkspaceWebMessageCallback, id: String, op: String, args: String = "{}",
        main: Boolean = true, origin: String = binding.origin) {
        val ctx = if (op == "hello") "" else ",\"context\":\"$context\""
        callback.onPostMessage(view, WebMessageCompat("""{"v":1,"id":"$id","op":"$op"$ctx,"args":$args}"""), Uri(origin), main, reply)
    }
    private fun count(id: String) = stops[id]?.get() ?: 0
    private fun response(id: String) = replies.single { it["id"]!!.jsonPrimitive.content == id }
    private fun cancel(callback: BotNativeWorkspaceWebMessageCallback, id: String, target: String) =
        send(callback, id, "cancel", """{"requestId":"$target"}""")

    @Test fun nonControlOperationsAreIndividuallyCancelledAndHelloAndControlsAreProtected() {
        val cb = callback()
        send(cb, "hello", "hello")
        val ops = listOf("request", "events.read", "download.open", "upload.finish", "events.open", "upload.write", "download.read")
        ops.forEachIndexed { i, op -> send(cb, "p$i", op) }
        send(cb, "close", "events.close")
        cancel(cb, "helloCancel", "hello"); cancel(cb, "controlCancel", "close")
        Handler.drain()
        assertFalse(response("helloCancel")["result"]!!.jsonObject["cancelled"]!!.jsonPrimitive.boolean)
        assertFalse(response("controlCancel")["result"]!!.jsonObject["cancelled"]!!.jsonPrimitive.boolean)
        // All cleanup controls arrive before any posted main-thread work is drained.
        ops.forEachIndexed { i, _ -> cancel(cb, "c$i", "p$i") }
        Handler.drain()
        assertEquals(0, count("hello")); assertEquals(0, count("close"))
        ops.forEachIndexed { i, _ ->
            assertEquals(1, count("p$i"))
            assertEquals("CANCELLED", response("p$i")["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
            assertTrue(response("c$i")["result"]!!.jsonObject["cancelled"]!!.jsonPrimitive.boolean)
        }
        assertEquals(setOf("hello", "close") + ops.indices.map { "p$it" }, dispatches.toSet())
        pending["p0"]!!("""{"v":1,"id":"p0","ok":true,"result":{}}""")
        Handler.drain(); assertEquals(1, replies.count { it["id"]!!.jsonPrimitive.content == "p0" })
        gate.invalidate(); Handler.drain()
        assertEquals(1, count("hello")); assertEquals(1, count("close"))
    }

    @Test fun cancelBeforeDispatchReturnsDeliversOneStopAndNoLateResult() {
        val entered = CountDownLatch(1); val release = CountDownLatch(1); val calls = AtomicInteger()
        val cb = callback { _, complete ->
            pending["target"] = complete; entered.countDown()
            assertTrue(release.await(5, TimeUnit.SECONDS))
            val stop: () -> Unit = { calls.incrementAndGet(); Unit }
            stop
        }
        val worker = Thread { send(cb, "target", "download.open") }
        worker.start(); assertTrue(entered.await(5, TimeUnit.SECONDS))
        cancel(cb, "cancel", "target"); Handler.drain()
        release.countDown(); worker.join(5000); assertFalse(worker.isAlive)
        assertEquals(1, calls.get())
        pending["target"]!!("""{"v":1,"id":"target","ok":true,"result":{}}""")
        Handler.drain()
        assertEquals("CANCELLED", response("target")["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
        assertTrue(response("cancel")["result"]!!.jsonObject["cancelled"]!!.jsonPrimitive.boolean)
        gate.invalidate(); Handler.drain(); assertEquals(1, calls.get())
    }

    @Test fun invalidationDuringDispatcherStartupDoesNotPreventItFromStartingWork() {
        val startedAfterInvalidation = AtomicInteger(); val stopped = AtomicInteger()
        val cb = callback { _, complete ->
            gate.invalidate()
            // This models the existing dispatcher starting work after lifecycle retirement.
            startedAfterInvalidation.incrementAndGet()
            complete("""{"v":1,"id":"target","ok":true,"result":{}}""")
            val stop: () -> Unit = { stopped.incrementAndGet(); Unit }
            stop
        }
        send(cb, "target", "upload.finish"); Handler.drain()
        assertEquals(1, startedAfterInvalidation.get())
        assertEquals(1, stopped.get())
        assertTrue(replies.isEmpty())
    }

    @Test fun completionQueuedBeforeCancelAndInvalidationBeforeDeliveryAreSafe() {
        val cb = callback()
        send(cb, "a", "events.read")
        pending["a"]!!("""{"v":1,"id":"a","ok":true,"result":{}}""")
        cancel(cb, "cancel", "a")
        Handler.drain()
        assertEquals(1, count("a"))
        assertEquals("CANCELLED", response("a")["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
        send(cb, "b", "upload.finish")
        pending["b"]!!("""{"v":1,"id":"b","ok":true,"result":{}}""")
        gate.invalidate(); Handler.drain()
        assertEquals(1, count("b")); assertFalse(replies.any { it["id"]!!.jsonPrimitive.content == "b" })
    }

    @Test fun queuedCancellationCannotBeConfusedWithReusedWireId() {
        val cb = callback()
        send(cb, "a", "events.read")
        cancel(cb, "cancel", "a")
        send(cb, "a", "download.open")
        Handler.drain()
        assertEquals(listOf("a"), dispatches.toList())
        assertEquals(1, count("a"))
        assertEquals("CANCELLED", response("a")["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
        assertEquals(1, replies.count { it["id"]!!.jsonPrimitive.content == "a" })
        gate.invalidate(); Handler.drain()
    }

    @Test fun cleanupHasReservedCapacityWhenOtherControlsAreFull() {
        val cb = callback()
        repeat(8) { send(cb, "p$it", "events.read") }
        repeat(4) { send(cb, "control$it", "events.close") }
        repeat(8) { cancel(cb, "cancel$it", "p$it") }
        Handler.drain()
        repeat(8) {
            assertEquals(1, count("p$it"))
            assertTrue(response("cancel$it")["result"]!!.jsonObject["cancelled"]!!.jsonPrimitive.boolean)
        }
        repeat(4) { assertEquals(0, count("control$it")) }
        gate.invalidate(); Handler.drain()
    }

    @Test fun exhaustingIdBudgetRetiresOnlyThatContextAndCancelsWork() {
        val small = BotNativeWorkspaceGate(2); val ctx = small.open(view, binding); val stopped = AtomicInteger()
        val cb = BotNativeWorkspaceWebMessageCallback(view, small, ctx, 1, { 1 }, { binding }) { _, _ ->
            { stopped.incrementAndGet(); Unit }
        }
        fun call(id: String) = cb.onPostMessage(view,
            WebMessageCompat("""{"v":1,"id":"$id","op":"request","context":"$ctx","args":{}}"""),
            Uri(binding.origin), true, reply)
        call("one"); call("two"); call("three"); Handler.drain()
        assertEquals(2, stopped.get())
        assertFalse(small.isTrusted(view, binding.origin, true, binding, ctx))
        assertTrue(replies.isEmpty())
    }

    @Test fun untrustedAndStaleMessagesCannotCancel() {
        val cb = callback()
        send(cb, "a", "download.open")
        send(cb, "frame", "cancel", """{"requestId":"a"}""", main = false)
        send(cb, "origin", "cancel", """{"requestId":"a"}""", origin = "https://evil.example")
        generation = 2
        cancel(cb, "stale", "a"); Handler.drain()
        assertEquals(0, count("a")); assertTrue(replies.isEmpty())
        gate.invalidate(); assertEquals(1, count("a")); Handler.drain()
    }
}

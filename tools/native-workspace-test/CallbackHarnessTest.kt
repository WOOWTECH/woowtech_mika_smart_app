package com.wangzan101.mika.woowbot

import android.net.Uri
import android.os.Handler
import android.webkit.WebView
import androidx.webkit.JavaScriptReplyProxy
import androidx.webkit.WebMessageCompat
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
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
    }) = BotNativeWorkspaceWebMessageCallback(view, gate, context, 1, { generation }, { binding }, Executor { it.run() }) { envelope ->
        object : BotNativeWorkspacePreparedOperation {
            private var stop: (() -> Unit)? = null
            override fun start(complete: (String) -> Unit, onUpstreamUnauthorized: () -> Unit) { stop = dispatch(envelope, complete) }
            override fun cancel() { stop?.invoke() }
        }
    }
    private fun send(callback: BotNativeWorkspaceWebMessageCallback, id: String, op: String, args: String = "{}",
        main: Boolean = true, origin: String = binding.origin) {
        val ctx = if (op == "hello") "" else ",\"context\":\"$context\""
        callback.onPostMessage(view, WebMessageCompat("""{"v":1,"id":"$id","op":"$op"$ctx,"args":$args}"""), Uri(origin), main, reply)
    }
    private fun count(id: String) = stops[id]?.get() ?: 0
    private fun response(id: String) = replies.single { it["id"]!!.jsonPrimitive.content == id }
    private fun cancel(callback: BotNativeWorkspaceWebMessageCallback, id: String, target: String) =
        send(callback, id, "cancel", """{"requestId":"$target"}""")

    @Test fun nonHttpSessionEndedDoesNotGainAnHttpStatus() {
        val cb = callback()
        send(cb, "ended", "request")
        pending["ended"]!!("""{"v":1,"id":"ended","context":"$context","ok":false,"error":{"code":"SESSION_ENDED","retryable":false}}""")
        Handler.drain()
        val error = response("ended")["error"]!!.jsonObject
        assertEquals("SESSION_ENDED", error["code"]!!.jsonPrimitive.content)
        assertNull(error["httpStatus"])
        gate.invalidate(); Handler.drain()
    }

    private class ManualExecutor : Executor {
        private val tasks = LinkedBlockingQueue<Runnable>()
        override fun execute(task: Runnable) { tasks.add(task) }
        fun runNext() { (tasks.poll() ?: error("missing scheduled task")).run() }
    }
    private fun scheduledCallback(executor: Executor, start: (String, (String) -> Unit) -> Unit,
        stop: (String) -> Unit) = BotNativeWorkspaceWebMessageCallback(view, gate, context, 1, { generation }, { binding }, executor) { envelope ->
        val id = envelope["id"]!!.jsonPrimitive.content
        object : BotNativeWorkspacePreparedOperation {
            override fun start(complete: (String) -> Unit, onUpstreamUnauthorized: () -> Unit) = start(id, complete)
            override fun cancel() = stop(id)
        }
    }

    @Test fun retirementBeforeQueuedPreparationPreventsHandleCreationAndInitiation() {
        val executor = ManualExecutor(); val started = AtomicInteger(); val stopped = AtomicInteger()
        val cb = scheduledCallback(executor, { _, _ -> started.incrementAndGet() }, { stopped.incrementAndGet() })
        send(cb, "target", "upload.finish")
        gate.invalidate()
        assertEquals(0, stopped.get())
        executor.runNext(); Handler.drain()
        assertEquals(0, started.get()); assertEquals(0, stopped.get()); assertTrue(replies.isEmpty())
    }

    @Test fun retirementBetweenRegistrationAndEnqueuePreventsPreparation() {
        val entered = CountDownLatch(1); val release = CountDownLatch(1); val queue = ManualExecutor()
        val started = AtomicInteger(); val stopped = AtomicInteger()
        val cb = scheduledCallback(Executor { task ->
            entered.countDown(); check(release.await(5, TimeUnit.SECONDS)); queue.execute(task)
        }, { _, _ -> started.incrementAndGet() }, { stopped.incrementAndGet() })
        val sender = Thread { send(cb, "target", "request") }; sender.start()
        assertTrue(entered.await(5, TimeUnit.SECONDS))
        try { gate.invalidate(); assertEquals(0, stopped.get()) }
        finally { release.countDown(); sender.join(5000) }
        assertFalse(sender.isAlive); queue.runNext(); Handler.drain()
        assertEquals(0, started.get()); assertEquals(0, stopped.get()); assertTrue(replies.isEmpty())
    }

    @Test fun retirementWhilePreparingCancelsProducedHandleExactlyOnce() {
        val entered = CountDownLatch(1); val release = CountDownLatch(1); val queue = ManualExecutor()
        val started = AtomicInteger(); val stopped = AtomicInteger()
        val cb = BotNativeWorkspaceWebMessageCallback(view, gate, context, 1, { generation }, { binding }, queue) { _ ->
            // Deliberate blocking is used only to control the preparation race.
            entered.countDown(); check(release.await(5, TimeUnit.SECONDS))
            object : BotNativeWorkspacePreparedOperation {
                override fun start(complete: (String) -> Unit, onUpstreamUnauthorized: () -> Unit) { started.incrementAndGet() }
                override fun cancel() { stopped.incrementAndGet() }
            }
        }
        send(cb, "target", "request")
        val sender = Thread { queue.runNext() }; sender.start()
        assertTrue(entered.await(5, TimeUnit.SECONDS))
        lateinit var replacement: String
        try { gate.invalidate(); generation = 2; replacement = gate.open(view, binding) }
        finally { release.countDown(); sender.join(5000) }
        assertFalse(sender.isAlive); Handler.drain()
        assertEquals(0, started.get()); assertEquals(1, stopped.get()); assertTrue(replies.isEmpty())
        assertTrue(gate.isTrusted(view, binding.origin, true, binding, replacement))
        gate.invalidate()
    }

    @Test fun gateRetirementWaitsForAlreadyRunningSingleCancel() {
        val entered = CountDownLatch(1); val release = CountDownLatch(1); val stopped = AtomicInteger()
        val cb = callback { _, _ ->
            val stop: () -> Unit = { entered.countDown(); check(release.await(5, TimeUnit.SECONDS)); stopped.incrementAndGet() }
            stop
        }
        send(cb, "target", "request")
        val cancelling = Thread { cancel(cb, "cancel", "target") }; cancelling.start()
        assertTrue(entered.await(5, TimeUnit.SECONDS))
        try {
            val completion = gate.invalidate().toCompletableFuture()
            assertFalse("gate stop must not claim an in-progress cancel finished", completion.isDone)
            assertFalse("repeated retirement must expose the same pending cleanup", gate.invalidate().toCompletableFuture().isDone)
            assertFalse("identity-scoped retirement must also observe it", gate.invalidateIfCurrent(view, binding, context).toCompletableFuture().isDone)
            assertEquals(0, stopped.get())
            release.countDown(); cancelling.join(5000)
            completion.get(5, TimeUnit.SECONDS)
        } finally { release.countDown(); cancelling.join(5000) }
        assertFalse(cancelling.isAlive); assertEquals(1, stopped.get()); Handler.drain()
    }

    @Test fun gateRetirementWaitsForCancelledPreparationAndLateHandle() {
        val entered = CountDownLatch(1); val release = CountDownLatch(1); val stopped = AtomicInteger()
        val queue = ManualExecutor()
        val cb = BotNativeWorkspaceWebMessageCallback(view, gate, context, 1, { generation }, { binding }, queue) { _ ->
            entered.countDown(); check(release.await(5, TimeUnit.SECONDS))
            object : BotNativeWorkspacePreparedOperation {
                override fun start(complete: (String) -> Unit, onUpstreamUnauthorized: () -> Unit) { fail("stale start") }
                override fun cancel() { stopped.incrementAndGet() }
            }
        }
        send(cb, "target", "request")
        val preparing = Thread { queue.runNext() }; preparing.start()
        assertTrue(entered.await(5, TimeUnit.SECONDS))
        try {
            val completion = gate.invalidate().toCompletableFuture()
            assertFalse("in-flight preparation has not returned its handle", completion.isDone)
            release.countDown(); preparing.join(5000); completion.get(5, TimeUnit.SECONDS)
        } finally { release.countDown(); preparing.join(5000) }
        assertFalse(preparing.isAlive); assertEquals(1, stopped.get()); Handler.drain(); assertTrue(replies.isEmpty())
    }

    @Test fun gateRetirementReportsCancellationFailureAfterStopping() {
        val attempts = AtomicInteger()
        val cb = BotNativeWorkspaceWebMessageCallback(view, gate, context, 1, { generation }, { binding }, Executor { it.run() }) { _ ->
            object : BotNativeWorkspacePreparedOperation {
                override fun start(complete: (String) -> Unit, onUpstreamUnauthorized: () -> Unit) {}
                override fun cancel() { attempts.incrementAndGet(); throw IllegalStateException("synthetic failure") }
            }
        }
        send(cb, "target", "request")
        val completion = gate.invalidate().toCompletableFuture()
        assertTrue(completion.isCompletedExceptionally); assertEquals(1, attempts.get())
        assertFalse(gate.isTrusted(view, binding.origin, true, binding, context)); Handler.drain()
    }

    @Test fun cancelBeforeQueuedStartPreventsInitiationEvenAfterIdReuse() {
        val executor = ManualExecutor(); val started = AtomicInteger(); val stopped = AtomicInteger()
        val cb = scheduledCallback(executor, { _, _ -> started.incrementAndGet() }, { stopped.incrementAndGet() })
        send(cb, "target", "download.open")
        cancel(cb, "cancel", "target"); Handler.drain()
        assertEquals(0, stopped.get())
        send(cb, "target", "download.open")
        executor.runNext(); assertEquals(0, started.get())
        executor.runNext(); assertEquals(1, started.get())
        gate.invalidate(); Handler.drain(); assertEquals(1, stopped.get())
    }

    @Test fun startBeforeRetirementCancelsTheStartedHandleAndSuppressesLateReply() {
        val executor = ManualExecutor(); val started = AtomicInteger(); val stopped = AtomicInteger()
        lateinit var complete: (String) -> Unit
        val cb = scheduledCallback(executor, { _, done -> started.incrementAndGet(); complete = done }, { stopped.incrementAndGet() })
        send(cb, "target", "request"); executor.runNext()
        assertEquals(1, started.get()); assertEquals(0, stopped.get())
        gate.invalidate(); assertEquals(1, stopped.get())
        complete("""{"v":1,"id":"target","ok":true,"result":{}}""")
        Handler.drain(); assertTrue(replies.isEmpty())
    }

    @Test fun cancellingOneStartedOperationLeavesTheOtherRunning() {
        val executor = ManualExecutor(); val stopped = ConcurrentHashMap<String, AtomicInteger>()
        val completed = ConcurrentHashMap<String, (String) -> Unit>()
        val cb = scheduledCallback(executor, { id, done -> completed[id] = done },
            { id -> stopped.computeIfAbsent(id) { AtomicInteger() }.incrementAndGet() })
        send(cb, "a", "request"); send(cb, "b", "request")
        executor.runNext(); executor.runNext()
        cancel(cb, "cancel-a", "a"); Handler.drain()
        assertEquals(1, stopped["a"]!!.get()); assertNull(stopped["b"])
        completed["a"]!!("""{"v":1,"id":"a","ok":true,"result":{"marker":"late"}}""")
        completed["b"]!!("""{"v":1,"id":"b","ok":true,"result":{"marker":"unaffected"}}""")
        Handler.drain()
        assertEquals("CANCELLED", response("a")["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
        assertEquals("unaffected", response("b")["result"]!!.jsonObject["marker"]!!.jsonPrimitive.content)
        gate.invalidate(); Handler.drain(); assertNull(stopped["b"])
    }

    @Test fun startAndRetirementAreSerializedAtTheActualInitiationPoint() {
        val executor = ManualExecutor(); val entered = CountDownLatch(1); val release = CountDownLatch(1)
        val retired = CountDownLatch(1); val stopped = AtomicInteger()
        val cb = scheduledCallback(executor, { _, _ ->
            // Deliberately block the test start to show retirement cannot pass its linearization point.
            entered.countDown(); check(release.await(5, TimeUnit.SECONDS))
        }, { stopped.incrementAndGet() })
        send(cb, "target", "request")
        val worker = Thread { executor.runNext() }; worker.start()
        assertTrue(entered.await(5, TimeUnit.SECONDS))
        val retire = Thread { gate.invalidate(); retired.countDown() }; retire.start()
        try { assertFalse(retired.await(100, TimeUnit.MILLISECONDS)); assertEquals(0, stopped.get()) }
        finally { release.countDown(); worker.join(5000); retire.join(5000) }
        assertFalse(worker.isAlive); assertFalse(retire.isAlive)
        assertEquals(1, stopped.get()); Handler.drain(); assertTrue(replies.isEmpty())
    }

    @Test fun executorRejectionTerminatesTicketWithoutCreatingHandle() {
        val stopped = AtomicInteger(); val started = AtomicInteger()
        val cb = scheduledCallback(Executor { throw RejectedExecutionException() },
            { _, _ -> started.incrementAndGet() }, { stopped.incrementAndGet() })
        send(cb, "target", "request"); Handler.drain()
        assertEquals(0, started.get()); assertEquals(0, stopped.get())
        assertEquals("NETWORK_FAILURE", response("target")["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
        gate.invalidate(); assertEquals(0, stopped.get()); Handler.drain()
    }

    @Test fun repeatedExecutorRejectionReleasesTicketAndWorkerPermits() {
        val prepared = AtomicInteger()
        val cb = BotNativeWorkspaceWebMessageCallback(view, gate, context, 1, { generation }, { binding },
            Executor { throw RejectedExecutionException() }) { _ ->
            prepared.incrementAndGet(); error("must not prepare")
        }
        repeat(70) { send(cb, "reused", "request"); Handler.drain() }
        assertEquals(0, prepared.get()); assertEquals(70, replies.size)
        assertTrue(replies.all { it["error"]!!.jsonObject["code"]!!.jsonPrimitive.content == "NETWORK_FAILURE" })
        gate.invalidate(); Handler.drain()
    }

    @Test fun prepareFailureTerminatesTicketAndAllowsIdReuse() {
        val queue = ManualExecutor(); val attempts = AtomicInteger()
        val cb = BotNativeWorkspaceWebMessageCallback(view, gate, context, 1, { generation }, { binding }, queue) { _ ->
            if (attempts.getAndIncrement() == 0) throw IllegalArgumentException("synthetic preparation failure")
            object : BotNativeWorkspacePreparedOperation {
                override fun start(complete: (String) -> Unit, onUpstreamUnauthorized: () -> Unit) {
                    complete("""{"v":1,"id":"target","context":"$context","ok":true,"result":{}}""")
                }
                override fun cancel() {}
            }
        }
        send(cb, "target", "request"); queue.runNext(); Handler.drain()
        assertEquals("NETWORK_FAILURE", response("target")["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
        send(cb, "target", "request"); queue.runNext(); Handler.drain()
        assertEquals(2, replies.size); assertTrue(replies.last()["ok"]!!.jsonPrimitive.boolean)
        gate.invalidate(); Handler.drain()
    }

    @Test fun admissionPrecedesPreparationAndQueuedCancellationStaysBounded() {
        val queue = ManualExecutor(); val prepared = AtomicInteger(); val started = AtomicInteger(); val stopped = AtomicInteger()
        val cb = BotNativeWorkspaceWebMessageCallback(view, gate, context, 1, { generation }, { binding }, queue) { _ ->
            prepared.incrementAndGet()
            object : BotNativeWorkspacePreparedOperation {
                override fun start(complete: (String) -> Unit, onUpstreamUnauthorized: () -> Unit) { started.incrementAndGet() }
                override fun cancel() { stopped.incrementAndGet() }
            }
        }
        repeat(8) { send(cb, "p$it", "request") }
        send(cb, "p0", "request") // Duplicate cannot prepare or acquire another worker permit.
        repeat(8) { cancel(cb, "cancel$it", "p$it") }
        Handler.drain(); assertEquals(0, prepared.get())
        send(cb, "fresh", "request"); Handler.drain()
        assertEquals("BUSY", response("fresh")["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
        repeat(8) { queue.runNext() }
        assertEquals(0, prepared.get()); assertEquals(0, started.get()); assertEquals(0, stopped.get())
        send(cb, "fresh", "request"); queue.runNext()
        assertEquals(1, prepared.get()); assertEquals(1, started.get())
        gate.invalidate(); Handler.drain(); assertEquals(1, stopped.get())
    }

    @Test fun preparationRunsOnWorkerOnlyAfterAdmitted() {
        val queue = ManualExecutor(); val preparationThread = AtomicReference<Thread>()
        val cb = BotNativeWorkspaceWebMessageCallback(view, gate, context, 1, { generation }, { binding }, queue) { _ ->
            preparationThread.set(Thread.currentThread())
            object : BotNativeWorkspacePreparedOperation {
                override fun start(complete: (String) -> Unit, onUpstreamUnauthorized: () -> Unit) {}
                override fun cancel() {}
            }
        }
        send(cb, "target", "request"); assertNull(preparationThread.get())
        val worker = Thread { queue.runNext() }; worker.start(); worker.join(5000)
        assertFalse(worker.isAlive); assertSame(worker, preparationThread.get())
        gate.invalidate(); Handler.drain()
    }

    @Test fun processPreparationBudgetRemainsBoundedAcrossRetiredContexts() {
        val queue = ManualExecutor(); val created = AtomicInteger(); val gates = mutableListOf<BotNativeWorkspaceGate>()
        fun newContext(): Pair<BotNativeWorkspaceWebMessageCallback, String> {
            val gate = BotNativeWorkspaceGate(); gates.add(gate)
            val context = gate.open(view, binding)
            val cb = BotNativeWorkspaceWebMessageCallback(view, gate, context, 1, { 1 }, { binding }, queue) { _ ->
                created.incrementAndGet()
                object : BotNativeWorkspacePreparedOperation {
                    override fun start(complete: (String) -> Unit, onUpstreamUnauthorized: () -> Unit) {}
                    override fun cancel() {}
                }
            }
            return cb to context
        }
        fun sendTo(cb: BotNativeWorkspaceWebMessageCallback, ctx: String, id: String) = cb.onPostMessage(view,
            WebMessageCompat("""{"v":1,"id":"$id","context":"$ctx","op":"request","args":{}}"""), Uri(binding.origin), true, reply)
        repeat(8) { n ->
            val (cb, ctx) = newContext()
            repeat(8) { sendTo(cb, ctx, "p${n}_$it") }
            gates.last().invalidate() // Queued tasks still occupy the global budget.
        }
        val (fresh, ctx) = newContext()
        sendTo(fresh, ctx, "fresh"); Handler.drain()
        assertEquals("BUSY", response("fresh")["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
        repeat(64) { queue.runNext() }
        assertEquals(0, created.get())
        sendTo(fresh, ctx, "fresh"); queue.runNext(); assertEquals(1, created.get())
        gates.forEach { it.invalidate() }; Handler.drain()
    }

    @Test fun cancelDuringPreparationCancelsOnlyOldHandleAfterIdReuse() {
        val queue = ManualExecutor(); val entered = CountDownLatch(1); val release = CountDownLatch(1)
        val prepared = AtomicInteger(); val started = AtomicInteger(); val stopped = AtomicInteger()
        val cb = BotNativeWorkspaceWebMessageCallback(view, gate, context, 1, { generation }, { binding }, queue) { _ ->
            val number = prepared.incrementAndGet()
            if (number == 1) { entered.countDown(); check(release.await(5, TimeUnit.SECONDS)) }
            object : BotNativeWorkspacePreparedOperation {
                override fun start(complete: (String) -> Unit, onUpstreamUnauthorized: () -> Unit) { started.incrementAndGet() }
                override fun cancel() { stopped.incrementAndGet() }
            }
        }
        send(cb, "target", "request")
        val worker = Thread { queue.runNext() }; worker.start(); assertTrue(entered.await(5, TimeUnit.SECONDS))
        try {
            cancel(cb, "cancel", "target"); Handler.drain()
            assertTrue(replies.isEmpty())
            send(cb, "target", "request")
        } finally { release.countDown(); worker.join(5000) }
        assertFalse(worker.isAlive); assertEquals(1, stopped.get()); assertEquals(0, started.get())
        Handler.drain(); assertEquals("CANCELLED", response("target")["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
        send(cb, "target", "request")
        queue.runNext(); assertEquals(1, started.get()); assertEquals(1, stopped.get())
        gate.invalidate(); Handler.drain(); assertEquals(2, stopped.get())
    }

    @Test fun cancelAfterPreparationBeforeStartCancelsHandleAndCannotStartReusedTicket() {
        val queue = ManualExecutor(); val entered = CountDownLatch(1); val release = CountDownLatch(1)
        val produced = AtomicBoolean(); val started = AtomicInteger(); val stopped = AtomicInteger()
        val cb = BotNativeWorkspaceWebMessageCallback(view, gate, context, 1, { generation }, {
            if (Thread.currentThread().name == "workspace-preparation-test" && produced.get()) {
                entered.countDown(); check(release.await(5, TimeUnit.SECONDS))
            }
            binding
        }, queue) { _ ->
            produced.set(true)
            object : BotNativeWorkspacePreparedOperation {
                override fun start(complete: (String) -> Unit, onUpstreamUnauthorized: () -> Unit) { started.incrementAndGet() }
                override fun cancel() { stopped.incrementAndGet() }
            }
        }
        send(cb, "target", "request")
        val worker = Thread({ queue.runNext() }, "workspace-preparation-test"); worker.start()
        assertTrue(entered.await(5, TimeUnit.SECONDS))
        try {
            cancel(cb, "cancel", "target"); Handler.drain(); assertEquals(1, stopped.get())
            send(cb, "target", "request")
        } finally { release.countDown(); worker.join(5000) }
        assertFalse(worker.isAlive); assertEquals(0, started.get()); assertEquals(1, stopped.get())
        Handler.drain(); assertEquals("CANCELLED", response("target")["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
        send(cb, "target", "request")
        queue.runNext(); assertEquals(1, started.get())
        gate.invalidate(); Handler.drain(); assertEquals(2, stopped.get())
    }

    @Test fun startFailureCancelsHandleOnceAndReturnsError() {
        val executor = ManualExecutor(); val stopped = AtomicInteger()
        val cb = scheduledCallback(executor, { _, _ -> throw IllegalStateException("synthetic start failure") },
            { stopped.incrementAndGet() })
        send(cb, "target", "request"); executor.runNext(); Handler.drain()
        assertEquals(1, stopped.get())
        assertEquals("NETWORK_FAILURE", response("target")["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
        gate.invalidate(); Handler.drain(); assertEquals(1, stopped.get())
    }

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
        val old = pending["a"]!!
        cancel(cb, "cancel", "a")
        send(cb, "a", "download.open")
        Handler.drain()
        assertEquals(listOf("a"), dispatches.toList())
        assertEquals(1, count("a"))
        assertEquals("CANCELLED", response("a")["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
        assertEquals(1, replies.count { it["id"]!!.jsonPrimitive.content == "a" })
        send(cb, "a", "download.open")
        assertEquals(listOf("a", "a"), dispatches.toList())
        old("""{"v":1,"id":"a","ok":true,"result":{"marker":"old"}}""")
        pending["a"]!!("""{"v":1,"id":"a","ok":true,"result":{"marker":"fresh"}}""")
        Handler.drain()
        val values = replies.filter { it["id"]!!.jsonPrimitive.content == "a" }
        assertEquals(2, values.size)
        assertEquals("fresh", values.last()["result"]!!.jsonObject["marker"]!!.jsonPrimitive.content)
        gate.invalidate(); Handler.drain()
    }

    @Test fun invalidatingContextDiscardsQueuedCancellationBeforeNewContextReusesId() {
        val cb = callback()
        send(cb, "a", "request"); cancel(cb, "cancel", "a")
        gate.invalidate()
        val next = gate.open(view, binding)
        lateinit var finish: (String) -> Unit
        val nextCallback = BotNativeWorkspaceWebMessageCallback(view, gate, next, 1, { 1 }, { binding }, Executor { it.run() }) { _ ->
            object : BotNativeWorkspacePreparedOperation {
                override fun start(complete: (String) -> Unit, onUpstreamUnauthorized: () -> Unit) { finish = complete }
                override fun cancel() {}
            }
        }
        nextCallback.onPostMessage(view,
            WebMessageCompat("""{"v":1,"id":"a","op":"request","context":"$next","args":{}}"""),
            Uri(binding.origin), true, reply)
        Handler.drain()
        assertFalse(replies.any { it["id"]!!.jsonPrimitive.content == "a" })
        finish("""{"v":1,"id":"a","context":"$next","ok":true,"result":{"marker":"new-context"}}""")
        Handler.drain()
        assertEquals("new-context", response("a")["result"]!!.jsonObject["marker"]!!.jsonPrimitive.content)
        gate.invalidate(); Handler.drain()
    }

    @Test fun completedIdCanBeReusedAndOldCompletionCannotSettleNewTicket() {
        val cb = callback()
        send(cb, "a", "request")
        val old = pending["a"]!!
        old("""{"v":1,"id":"a","ok":true,"result":{"marker":"first"}}""")
        Handler.drain()
        send(cb, "a", "download.open")
        assertEquals(listOf("a", "a"), dispatches.toList())
        old("""{"v":1,"id":"a","ok":true,"result":{"marker":"old-duplicate"}}""")
        pending["a"]!!("""{"v":1,"id":"a","ok":true,"result":{"marker":"second"}}""")
        Handler.drain()
        val values = replies.filter { it["id"]!!.jsonPrimitive.content == "a" }
        assertEquals(2, values.size)
        assertEquals("first", values[0]["result"]!!.jsonObject["marker"]!!.jsonPrimitive.content)
        assertEquals("second", values[1]["result"]!!.jsonObject["marker"]!!.jsonPrimitive.content)
        gate.invalidate(); Handler.drain()
    }

    @Test fun oldSessionEndedSignalCannotRetireReusedIdOrNewContext() {
        lateinit var oldUnauthorized: () -> Unit
        val pendingFinishes = CopyOnWriteArrayList<(String) -> Unit>()
        val ended = AtomicInteger()
        val retirement = object : BotNativeWorkspaceSessionRetirement {
            override fun markEnded() { ended.incrementAndGet() }
            override fun invalidateBoundContexts() {}
            override fun onCancellationFailure(failure: Throwable) { throw AssertionError("unexpected cancellation failure", failure) }
            override fun onTerminalScheduleFailure() { throw AssertionError("unexpected terminal scheduling failure") }
            override fun runIfActive(block: () -> Unit): Boolean { block(); return true }
        }
        val cb = BotNativeWorkspaceWebMessageCallback(view, gate, context, 1, { 1 }, { binding }, Executor { it.run() }, retirement) { _ ->
            object : BotNativeWorkspacePreparedOperation {
                override fun start(complete: (String) -> Unit, onUpstreamUnauthorized: () -> Unit) {
                    if (pendingFinishes.isEmpty()) oldUnauthorized = onUpstreamUnauthorized
                    pendingFinishes.add(complete)
                }
                override fun cancel() {}
            }
        }
        send(cb, "a", "request"); cancel(cb, "cancel", "a"); Handler.drain()
        send(cb, "a", "request")
        oldUnauthorized(); Handler.drain()
        assertEquals(0, ended.get()); assertTrue(gate.isTrusted(view, binding.origin, true, binding, context))
        pendingFinishes.last()("""{"v":1,"id":"a","ok":true,"result":{"marker":"fresh"}}""")
        Handler.drain()
        assertTrue(replies.any { it["result"]?.jsonObject?.get("marker")?.jsonPrimitive?.content == "fresh" })
        val next = gate.open(view, binding)
        oldUnauthorized(); Handler.drain()
        assertEquals(0, ended.get()); assertTrue(gate.isTrusted(view, binding.origin, true, binding, next))
        gate.invalidate(); Handler.drain()
    }

    @Test fun synchronousGenericUnauthorizedCancelsOtherTicketOnlyAfterGateUnlocks() {
        val lockField = BotNativeWorkspaceGate::class.java.getDeclaredField("lock").apply { isAccessible = true }
        val gateLock = lockField.get(gate)
        val cancelUnderGate = AtomicReference<Boolean>(); val cancelled = AtomicInteger(); val ended = AtomicInteger()
        val retirement = object : BotNativeWorkspaceSessionRetirement {
            override fun markEnded() { ended.incrementAndGet() }
            override fun invalidateBoundContexts() {}
            override fun onCancellationFailure(failure: Throwable) { throw AssertionError("unexpected cancellation failure", failure) }
            override fun onTerminalScheduleFailure() { throw AssertionError("unexpected terminal scheduling failure") }
            override fun runIfActive(block: () -> Unit): Boolean { block(); return true }
        }
        val cb = BotNativeWorkspaceWebMessageCallback(view, gate, context, 1, { 1 }, { binding }, Executor { it.run() }, retirement) { envelope ->
            val id = envelope["id"]!!.jsonPrimitive.content
            object : BotNativeWorkspacePreparedOperation {
                override fun start(complete: (String) -> Unit, onUpstreamUnauthorized: () -> Unit) {
                    if (id == "unauthorized") onUpstreamUnauthorized()
                }
                override fun cancel() {
                    if (id == "other") { cancelUnderGate.set(Thread.holdsLock(gateLock)); cancelled.incrementAndGet() }
                }
            }
        }
        send(cb, "other", "request"); send(cb, "unauthorized", "request"); Handler.drain()
        assertEquals(1, ended.get()); assertEquals(1, cancelled.get()); assertEquals(false, cancelUnderGate.get())
        val error = response("unauthorized")["error"]!!.jsonObject
        assertEquals("SESSION_ENDED", error["code"]!!.jsonPrimitive.content)
        assertEquals(401, error["httpStatus"]!!.jsonPrimitive.int)
        gate.invalidate(); Handler.drain()
    }

    @Test fun synchronousUnauthorizedWaitsForEarlierSingleCancelBeforeTerminalReply() {
        val entered = CountDownLatch(1); val release = CountDownLatch(1); val stopped = AtomicInteger()
        val retirement = object : BotNativeWorkspaceSessionRetirement {
            override fun markEnded() {}
            override fun invalidateBoundContexts() {}
            override fun onCancellationFailure(failure: Throwable) { throw AssertionError("unexpected cancellation failure", failure) }
            override fun onTerminalScheduleFailure() { throw AssertionError("unexpected terminal scheduling failure") }
            override fun runIfActive(block: () -> Unit): Boolean { block(); return true }
        }
        val cb = BotNativeWorkspaceWebMessageCallback(view, gate, context, 1, { 1 }, { binding }, Executor { it.run() }, retirement) { envelope ->
            val id = envelope["id"]!!.jsonPrimitive.content
            object : BotNativeWorkspacePreparedOperation {
                override fun start(complete: (String) -> Unit, onUpstreamUnauthorized: () -> Unit) {
                    if (id == "unauthorized") onUpstreamUnauthorized()
                }
                override fun cancel() {
                    if (id == "other") { entered.countDown(); check(release.await(5, TimeUnit.SECONDS)); stopped.incrementAndGet() }
                }
            }
        }
        send(cb, "other", "request")
        val cancelling = Thread { cancel(cb, "cancel", "other") }; cancelling.start()
        assertTrue(entered.await(5, TimeUnit.SECONDS))
        try {
            send(cb, "unauthorized", "request"); Handler.drain()
            assertFalse(replies.any { it["id"]!!.jsonPrimitive.content == "unauthorized" })
            release.countDown(); cancelling.join(5000); Handler.drain()
            val error = response("unauthorized")["error"]!!.jsonObject
            assertEquals("SESSION_ENDED", error["code"]!!.jsonPrimitive.content); assertEquals(401, error["httpStatus"]!!.jsonPrimitive.int)
        } finally { release.countDown(); cancelling.join(5000); gate.invalidate(); Handler.drain() }
        assertFalse(cancelling.isAlive); assertEquals(1, stopped.get())
    }

    @Test fun failedCompletionPostCanStillBeCancelled() {
        var failNext = true
        val flaky = object : JavaScriptReplyProxy() {
            override fun postMessage(message: String) {
                if (failNext) { failNext = false; throw IllegalStateException("synthetic post failure") }
                replies += Json.parseToJsonElement(message).jsonObject
            }
        }
        lateinit var finish: (String) -> Unit
        val cb = callback { _, complete ->
            finish = complete
            val stop: () -> Unit = {}
            stop
        }
        fun call(id: String, op: String, args: String) = cb.onPostMessage(view,
            WebMessageCompat("""{"v":1,"id":"$id","op":"$op","context":"$context","args":$args}"""),
            Uri(binding.origin), true, flaky)
        call("a", "request", "{}")
        finish("""{"v":1,"id":"a","ok":true,"result":{}}""")
        Handler.drain()
        call("cancel", "cancel", """{"requestId":"a"}""")
        Handler.drain()
        assertTrue(response("cancel")["result"]!!.jsonObject["cancelled"]!!.jsonPrimitive.boolean)
        assertEquals("CANCELLED", response("a")["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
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

    @Test fun busyIsDeliveredBeforeIdCanBeRetried() {
        val cb = callback()
        repeat(8) { send(cb, "p$it", "request") }
        send(cb, "retry", "request")
        assertEquals("BUSY", response("retry")["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
        pending["p0"]!!("""{"v":1,"id":"p0","ok":true,"result":{}}""")
        Handler.drain()
        send(cb, "retry", "request")
        assertTrue(dispatches.contains("retry"))
        pending["retry"]!!("""{"v":1,"id":"retry","ok":true,"result":{"marker":"fresh"}}""")
        Handler.drain()
        val values = replies.filter { it["id"]!!.jsonPrimitive.content == "retry" }
        assertEquals(2, values.size)
        assertEquals("fresh", values.last()["result"]!!.jsonObject["marker"]!!.jsonPrimitive.content)
        gate.invalidate(); Handler.drain()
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

    @Test fun reorderedEscapedEnvelopesCanCancelAtFullRequestAndControlCapacity() {
        val cb = callback()
        // Characterizes the current callback, not an independently negotiated canonical JSON format.
        // The nested decoy occurs before the actual id and op, and the actual keys use escapes.
        val large = """{"args":{"pad":"${"a".repeat(128 * 1024)}","nested":{"id":"decoy","op":"cancel"}},"v":1,"\u0063ontext":"$context","\u0069d":"target","\u006fp":"request"}"""
        cb.onPostMessage(view, WebMessageCompat(large), Uri(binding.origin), true, reply)
        repeat(7) { send(cb, "request$it", "request") }
        repeat(4) { send(cb, "control$it", "events.close") }
        assertEquals(12, dispatches.size)
        val cancel = """{"args":{"request\u0049d":"target"},"context":"$context","op":"cancel","id":"cancel-target","v":1}"""
        cb.onPostMessage(view, WebMessageCompat(cancel), Uri(binding.origin), false, reply)
        cb.onPostMessage(view, WebMessageCompat(cancel), Uri("https://evil.example"), true, reply)
        assertEquals(0, count("target"))
        cb.onPostMessage(view, WebMessageCompat(cancel), Uri(binding.origin), true, reply)
        Handler.drain()
        assertEquals(1, count("target"))
        assertEquals("CANCELLED", response("target")["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
        assertTrue(response("cancel-target")["result"]!!.jsonObject["cancelled"]!!.jsonPrimitive.boolean)
        pending["target"]!!("""{"v":1,"id":"target","ok":true,"result":{"marker":"late"}}""")
        Handler.drain()
        assertEquals(1, replies.count { it["id"]!!.jsonPrimitive.content == "target" })
        assertFalse(replies.toString().contains("late"))
        gate.invalidate(); Handler.drain()
    }
}

package com.wangzan101.mika.woowbot

import java.util.ArrayDeque
import java.security.MessageDigest
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CompletionStage
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.*
import org.junit.Test

/** Deterministic JVM model; no Android WebView or real clock is exercised. */
class IngressCandidateHarnessTest {
    private class ManualExecutor : Executor {
        private val queue = ArrayDeque<Runnable>()
        override fun execute(command: Runnable) { queue.addLast(command) }
        fun runNext() { (queue.pollFirst() ?: error("missing worker task")).run() }
        fun count() = queue.size
    }
    private class FakeTime : BotNativeWorkspaceIngressCandidate.Clock, BotNativeWorkspaceIngressCandidate.Watchdog {
        private class Event(val deadline: Long, val action: () -> Unit) { var active = true }
        var now = 0L
        private val events = mutableListOf<Event>()
        var reject = false
        override fun nowNanos() = now
        override fun schedule(deadlineNanos: Long, timeout: () -> Unit): BotNativeWorkspaceIngressCandidate.Timer {
            if (reject) throw RejectedExecutionException()
            val event = Event(deadlineNanos, timeout); events.add(event)
            return BotNativeWorkspaceIngressCandidate.Timer { event.active = false }
        }
        fun advance(delta: Long) {
            now += delta
            while (true) {
                val event = events.firstOrNull { it.active && now - it.deadline >= 0 } ?: break
                event.active = false; event.action()
            }
        }
        fun outstanding() = events.count { it.active }
        fun fireEvenCancelled() { events.toList().forEach { it.action() } }
    }
    private class Host : BotNativeWorkspaceIngressCandidate.Host {
        val view = Any()
        val binding = BotNativeWorkspaceGate.Binding("svc", "profile", "https://fixture.example", "env", "session", true)
        val gate = BotNativeWorkspaceGate()
        var generation = 1L
        var context = gate.open(view, binding)
        val events = mutableListOf<String>()
        val consumed = mutableListOf<String>()
        val envelopes = mutableListOf<JsonObject>()
        val ui = ArrayDeque<() -> Unit>()
        var cancelled = 0
        var freezeRejected = false
        var holdHandoffs = false
        val handoffs = ArrayDeque<() -> Unit>()
        private val lock = Any()
        fun source() = BotNativeWorkspaceIngressCandidate.Source(view, binding.origin, true, generation)
        fun addActiveResource() {
            gate.register(view, binding.origin, true, binding, context, "resource", cancellable = true) { cancelled++ }!!
        }
        private fun same(source: BotNativeWorkspaceIngressCandidate.Source) =
            source.view === view && source.origin == binding.origin && source.mainFrame && source.generation == generation
        override fun admitIfAuthorized(source: BotNativeWorkspaceIngressCandidate.Source, action: () -> Unit) = synchronized(lock) {
            if (!same(source) || !gate.isTrusted(view, source.origin, source.mainFrame, binding, context)) false
            else { action(); true }
        }
        override fun retireAndCancelIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source): CompletionStage<Boolean> = synchronized(lock) {
            if (!same(source) || !gate.isTrusted(view, source.origin, source.mainFrame, binding, context)) CompletableFuture.completedFuture(false)
            else { val done = gate.invalidate(); events.add("retire"); done.thenApply { true } }
        }
        override fun postToDocumentThread(action: () -> Unit) {
            if (freezeRejected) throw RejectedExecutionException()
            ui.addLast(action)
        }
        override fun freezeIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source) { synchronized(lock) {
            if (same(source)) events.add("freeze:${source.generation}")
        } }
        override fun startCandidate(source: BotNativeWorkspaceIngressCandidate.Source, envelope: JsonObject) {
            // Test-only primitive: no host/gate lock or asynchronous unchecked start.
            envelopes.add(envelope)
            consumed.add(envelope["id"]!!.jsonPrimitive.content)
        }
        override fun afterStartCandidate(source: BotNativeWorkspaceIngressCandidate.Source, envelope: JsonObject, finished: () -> Unit) {
            if (holdHandoffs) handoffs.addLast(finished) else finished()
        }
        override fun onFreezeScheduleFailure(source: BotNativeWorkspaceIngressCandidate.Source) { events.add("freeze-post-failed") }
        override fun onCancellationFailure(source: BotNativeWorkspaceIngressCandidate.Source, failure: Throwable) { events.add("cancel-failed") }
        fun replace() { synchronized(lock) { gate.invalidate(); generation++; context = gate.open(view, binding) } }
        fun drainUi() { while (true) (ui.pollFirst() ?: return).invoke() }
    }
    private fun msg(id: String) = """{"v":1,"id":"$id","op":"request","args":{}}"""
    private fun ingress(host: Host, worker: Executor, time: FakeTime,
        decoder: (String) -> JsonObject = { kotlinx.serialization.json.Json.parseToJsonElement(it) as JsonObject }) =
        BotNativeWorkspaceIngressCandidate(host.source(), host, worker, time, time, decoder = decoder)

    private fun vectorBytes() = javaClass.getResourceAsStream("/ingress-retirement-vectors.json")!!.use { it.readBytes() }
    private fun vectors() = Json.parseToJsonElement(vectorBytes().toString(Charsets.UTF_8)).jsonObject["cases"]!!.jsonArray
        .associate { element -> element.jsonObject.let { it["name"]!!.jsonPrimitive.content to it } }
    private fun vector(name: String) = vectors().getValue(name)

    @Test fun sharedFixtureIsPinnedAndAllSeventeenCasesHaveAnExplicitScope() {
        val bytes = vectorBytes()
        assertEquals("a2dee5518c37c1600b20b6fe97c5ee128e12a699666d0d0da2bdba6146ea5f74",
            MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it.toInt() and 255) })
        val root = Json.parseToJsonElement(bytes.toString(Charsets.UTF_8)).jsonObject
        assertEquals("20261201-ingress-retirement-1", root["revision"]!!.jsonPrimitive.content)
        assertEquals(17, root["cases"]!!.jsonArray.size)
        val supported = setOf("reordered cancel", "escaped keys and operation", "nested decoy",
            "unauthorized overflow cannot retire main document", "oversized string", "FIFO does not decode cancel ahead of target",
            "arrival deadline does not reset at worker start", "decoder failure retires without guessed ID",
            "real worker parses escaped cancel away from parent thread")
        val deferred = setOf("unsupported payload type", "retained UTF16 budget",
            "overflow retains active worker reservation and drops queued text", "native binding changes during decode",
            "fixed IIFE overflow rejects pending original, queued cancel and late reply",
            "fixed IIFE deadline rejects pending original, queued cancel and late reply",
            "hello pending overload freezes once without context or HTTP401", "old document freeze cannot affect replacement adapter")
        assertEquals(17, vectors().size); assertEquals(supported + deferred, vectors().keys)
    }

    @Test fun sharedReorderedEscapedAndNestedCasesVerifyOnlyJsonProjection() {
        for (name in listOf("reordered cancel", "escaped keys and operation", "nested decoy")) {
            val item = vector(name); val expected = item["expected"]!!.jsonObject
            val host = Host(); val worker = ManualExecutor(); val time = FakeTime(); val ingress = ingress(host, worker, time)
            val raw = item["input"]!!.jsonObject["raw"]!!.jsonPrimitive.content
            assertEquals(BotNativeWorkspaceIngressCandidate.Result.ACCEPTED, ingress.accept(host.source()) { raw })
            worker.runNext()
            val decoded = host.envelopes.single()
            assertEquals(expected["operation"]!!.jsonPrimitive.content, decoded["op"]!!.jsonPrimitive.content)
            assertEquals(expected["id"]!!.jsonPrimitive.content, decoded["id"]!!.jsonPrimitive.content)
            assertEquals(expected["requestId"]!!.jsonPrimitive.content, decoded["args"]!!.jsonObject["requestId"]!!.jsonPrimitive.content)
            ingress.invalidate(); host.gate.invalidate()
        }
    }

    @Test fun sharedUnauthorizedOverflowDoesNotReadOrRetainAnything() {
        val item = vector("unauthorized overflow cannot retire main document"); val input = item["input"]!!.jsonObject
        val expected = item["expected"]!!.jsonObject
        assertEquals("iframe", input["binding"]!!.jsonPrimitive.content)
        assertEquals(BotNativeWorkspaceIngressCandidate.MAX_MESSAGE_CODE_UNITS + 1, input["rawCodeUnits"]!!.jsonPrimitive.content.toInt())
        val host = Host(); val worker = ManualExecutor(); val time = FakeTime(); val ingress = ingress(host, worker, time)
        assertEquals(BotNativeWorkspaceIngressCandidate.Result.UNAUTHORIZED,
            ingress.accept(host.source().copy(mainFrame = false)) { fail("unauthorized payload read"); null })
        assertEquals(expected["retired"]!!.jsonPrimitive.content.toBoolean(), host.events.contains("retire"))
        assertEquals(expected["retained"]!!.jsonPrimitive.content.toInt(), time.outstanding())
        repeat(12) { assertEquals(BotNativeWorkspaceIngressCandidate.Result.ACCEPTED, ingress.accept(host.source()) { msg("p$it") }) }
        ingress.invalidate(); worker.runNext(); host.gate.invalidate()
    }

    @Test fun sharedOversizedAndMalformedCasesRetireWithoutDispatch() {
        for (name in listOf("oversized string", "decoder failure retires without guessed ID")) {
            val item = vector(name); val input = item["input"]!!.jsonObject; val expected = item["expected"]!!.jsonObject
            val host = Host(); val worker = ManualExecutor(); val time = FakeTime(); val parsed = AtomicInteger()
            val ingress = ingress(host, worker, time) { raw -> parsed.incrementAndGet(); Json.parseToJsonElement(raw).jsonObject }
            val text = input["raw"]?.jsonPrimitive?.content ?: "x".repeat(input["rawCodeUnits"]!!.jsonPrimitive.content.toInt())
            val result = ingress.accept(host.source()) { text }
            if (name == "decoder failure retires without guessed ID") {
                assertEquals(BotNativeWorkspaceIngressCandidate.Result.ACCEPTED, result); worker.runNext()
            } else assertEquals(BotNativeWorkspaceIngressCandidate.Result.RETIRED, result)
            host.drainUi()
            assertEquals(expected["retired"]!!.jsonPrimitive.content.toBoolean(), host.events.contains("retire"))
            assertEquals(expected["freeze"]!!.jsonPrimitive.content.toInt(), host.events.count { it.startsWith("freeze:") })
            assertTrue(host.consumed.isEmpty())
            expected["parsed"]?.let { assertEquals(it.jsonPrimitive.content.toInt(), parsed.get()) }
            expected["admitted"]?.let { assertEquals(it.jsonPrimitive.content.toInt(), host.consumed.size) }
            assertEquals(0, time.outstanding())
        }
    }

    @Test fun sharedFifoAndExactArrivalDeadlineUseVectorInputs() {
        run {
            val item = vector("FIFO does not decode cancel ahead of target"); val host = Host(); val worker = ManualExecutor()
            val time = FakeTime(); val ingress = ingress(host, worker, time)
            item["input"]!!.jsonObject["inputs"]!!.jsonArray.forEach { ingress.accept(host.source()) { it.jsonPrimitive.content } }
            worker.runNext()
            assertEquals(item["expected"]!!.jsonObject["order"]!!.jsonArray.map { it.jsonPrimitive.content }, host.consumed)
            ingress.invalidate(); host.gate.invalidate()
        }
        run {
            val item = vector("arrival deadline does not reset at worker start"); val input = item["input"]!!.jsonObject
            val host = Host(); val worker = ManualExecutor(); val time = FakeTime()
            time.now = input["arrival"]!!.jsonPrimitive.content.toLong() * 1_000_000
            val ingress = ingress(host, worker, time) { raw ->
                val value = Json.parseToJsonElement(raw).jsonObject
                time.now = input["completion"]!!.jsonPrimitive.content.toLong() * 1_000_000
                value
            }
            assertEquals(BotNativeWorkspaceIngressCandidate.TIMEOUT_NANOS, input["deadline"]!!.jsonPrimitive.content.toLong() * 1_000_000)
            ingress.accept(host.source()) { msg("at-deadline") }; worker.runNext(); host.drainUi()
            assertEquals(item["expected"]!!.jsonObject["retired"]!!.jsonPrimitive.content.toBoolean(), host.events.contains("retire"))
            assertEquals(item["expected"]!!.jsonObject["admitted"]!!.jsonPrimitive.content.toInt(), host.consumed.size)
            assertEquals(0, time.outstanding())
        }
    }

    @Test fun sharedEscapedCancelIsParsedOnRealWorkerThread() {
        val item = vector("real worker parses escaped cancel away from parent thread")
        val host = Host(); val worker = ManualExecutor(); val time = FakeTime(); val parsedThread = AtomicReference<Thread>()
        val ingress = ingress(host, worker, time) { raw -> parsedThread.set(Thread.currentThread()); Json.parseToJsonElement(raw).jsonObject }
        val parent = Thread.currentThread()
        ingress.accept(host.source()) { item["input"]!!.jsonObject["raw"]!!.jsonPrimitive.content }
        assertNull(parsedThread.get())
        val thread = Thread { worker.runNext() }; thread.start(); thread.join(5000)
        assertFalse(thread.isAlive)
        assertEquals(item["expected"]!!.jsonObject["workerThread"]!!.jsonPrimitive.content.toBoolean(), parsedThread.get() !== parent)
        assertEquals(item["expected"]!!.jsonObject["op"]!!.jsonPrimitive.content, host.envelopes.single()["op"]!!.jsonPrimitive.content)
        ingress.invalidate(); host.gate.invalidate()
    }

    @Test fun fifoUsesOneWorkerAndCleansAllWatchdogs() {
        val host = Host(); val worker = ManualExecutor(); val time = FakeTime(); val ingress = ingress(host, worker, time)
        repeat(4) { n -> assertEquals(BotNativeWorkspaceIngressCandidate.Result.ACCEPTED, ingress.accept(host.source()) { msg("p$n") }) }
        assertEquals(1, worker.count()); assertEquals(4, time.outstanding())
        worker.runNext()
        assertEquals(listOf("p0", "p1", "p2", "p3"), host.consumed); assertEquals(0, time.outstanding())
        ingress.invalidate(); host.gate.invalidate()
    }

    @Test fun pendingDocumentHandoffsKeepGlobalSlotsAndWatchdogsUntilTheyExit() {
        val host = Host(); host.holdHandoffs = true
        val worker = ManualExecutor(); val time = FakeTime(); val ingress = ingress(host, worker, time)
        repeat(12) { assertEquals(BotNativeWorkspaceIngressCandidate.Result.ACCEPTED, ingress.accept(host.source()) { msg("p$it") }) }
        worker.runNext(); assertEquals(12, host.handoffs.size); assertEquals(12, time.outstanding())
        assertEquals(BotNativeWorkspaceIngressCandidate.Result.RETIRED, ingress.accept(host.source()) { msg("overflow") })
        assertEquals(12, time.outstanding()); host.drainUi(); assertEquals(listOf("retire", "freeze:1"), host.events)
        while (host.handoffs.isNotEmpty()) host.handoffs.removeFirst().invoke()
        assertEquals(0, time.outstanding())
        val fresh = Host(); val freshIngress = ingress(fresh, worker, time)
        assertEquals(BotNativeWorkspaceIngressCandidate.Result.ACCEPTED, freshIngress.accept(fresh.source()) { msg("fresh") })
        worker.runNext(); assertEquals(listOf("fresh"), fresh.consumed); freshIngress.invalidate(); fresh.gate.invalidate()
    }

    @Test fun repeatedRetiredDocumentsCannotAccumulateExecutorRunnables() {
        val worker = ManualExecutor(); val time = FakeTime()
        repeat(200) { n ->
            val host = Host(); val ingress = ingress(host, worker, time)
            assertEquals(BotNativeWorkspaceIngressCandidate.Result.ACCEPTED, ingress.accept(host.source()) { msg("p$n") })
            ingress.invalidate(); host.gate.invalidate()
            assertEquals("retired documents must not add stale worker tasks", 1, worker.count())
        }
        assertEquals(0, time.outstanding())
        val freshHost = Host(); val fresh = ingress(freshHost, worker, time)
        assertEquals(BotNativeWorkspaceIngressCandidate.Result.ACCEPTED, fresh.accept(freshHost.source()) { msg("fresh") })
        assertEquals(1, worker.count()); worker.runNext()
        assertEquals(listOf("fresh"), freshHost.consumed); assertEquals(0, worker.count())
        fresh.invalidate(); freshHost.gate.invalidate()
    }

    @Test fun decoderAssertionErrorRetiresOnlyItsContextAndUnblocksFollowingWork() {
        val first = Host(); first.addActiveResource(); val second = Host()
        val worker = ManualExecutor(); val time = FakeTime()
        val broken = ingress(first, worker, time) { throw AssertionError("synthetic decoder error") }
        val next = ingress(second, worker, time)
        broken.accept(first.source()) { msg("broken") }; next.accept(second.source()) { msg("next") }
        var escaped: Throwable? = null
        try { worker.runNext() } catch (error: Throwable) { escaped = error }
        assertNull("decoder assertion should retire the affected ingress", escaped)
        first.drainUi(); assertEquals(1, first.cancelled); assertEquals(listOf("retire", "freeze:1"), first.events)
        assertEquals(listOf("next"), second.consumed); assertEquals(0, time.outstanding())
        next.invalidate(); second.gate.invalidate()
    }

    @Test fun fatalDecoderErrorIsRethrownAfterReleasingAndReschedulingWorker() {
        val first = Host(); first.addActiveResource(); val second = Host()
        val worker = ManualExecutor(); val time = FakeTime()
        val broken = ingress(first, worker, time) { throw OutOfMemoryError("synthetic fatal error") }
        val next = ingress(second, worker, time)
        broken.accept(first.source()) { msg("broken") }; next.accept(second.source()) { msg("next") }
        var escaped: OutOfMemoryError? = null
        try { worker.runNext() } catch (error: OutOfMemoryError) { escaped = error }
        assertNotNull("fatal VM error must propagate", escaped)
        first.drainUi(); assertEquals(1, first.cancelled); assertEquals(listOf("retire", "freeze:1"), first.events)
        assertEquals(1, worker.count()); worker.runNext()
        assertEquals(listOf("next"), second.consumed); assertEquals(0, time.outstanding())
        next.invalidate(); second.gate.invalidate()
    }

    @Test fun separateContextsShareOneOrderedDecoder() {
        val first = Host(); val second = Host(); val firstWorker = ManualExecutor(); val secondWorker = ManualExecutor(); val time = FakeTime()
        val order = mutableListOf<String>()
        val decoder: (String) -> JsonObject = { text ->
            (kotlinx.serialization.json.Json.parseToJsonElement(text) as JsonObject).also { order.add(it["id"]!!.jsonPrimitive.content) }
        }
        val ingress1 = ingress(first, firstWorker, time, decoder); val ingress2 = ingress(second, secondWorker, time, decoder)
        ingress1.accept(first.source()) { msg("a") }; ingress2.accept(second.source()) { msg("b") }
        assertEquals(1, firstWorker.count()); assertEquals(0, secondWorker.count())
        firstWorker.runNext(); assertEquals(listOf("a", "b"), order)
        assertEquals(listOf("a"), first.consumed); assertEquals(listOf("b"), second.consumed)
        ingress1.invalidate(); ingress2.invalidate(); first.gate.invalidate(); second.gate.invalidate()
    }

    @Test fun unauthorizedFramesCannotReadDataConsumeBudgetOrRetire() {
        val host = Host(); val worker = ManualExecutor(); val time = FakeTime(); val ingress = ingress(host, worker, time)
        repeat(30) {
            assertEquals(BotNativeWorkspaceIngressCandidate.Result.UNAUTHORIZED,
                ingress.accept(host.source().copy(mainFrame = false)) { fail("untrusted data read"); null })
            assertEquals(BotNativeWorkspaceIngressCandidate.Result.UNAUTHORIZED,
                ingress.accept(host.source().copy(origin = "https://evil.example")) { fail("untrusted data read"); null })
        }
        assertEquals(0, worker.count()); assertEquals(0, time.outstanding()); assertTrue(host.events.isEmpty())
        assertEquals(BotNativeWorkspaceIngressCandidate.Result.ACCEPTED, ingress.accept(host.source()) { msg("ok") })
        worker.runNext(); assertEquals(listOf("ok"), host.consumed)
        ingress.invalidate(); host.gate.invalidate()
    }

    @Test fun overflowRetiresGateAndCancelsBeforeBoundFreeze() {
        val host = Host(); host.addActiveResource()
        val worker = ManualExecutor(); val time = FakeTime(); val ingress = ingress(host, worker, time)
        repeat(12) { ingress.accept(host.source()) { msg("p$it") } }
        assertEquals(BotNativeWorkspaceIngressCandidate.Result.RETIRED, ingress.accept(host.source()) { msg("overflow") })
        assertEquals(1, host.cancelled); assertEquals(listOf("retire"), host.events)
        assertEquals(0, time.outstanding()); host.drainUi()
        assertEquals(listOf("retire", "freeze:1"), host.events)
        worker.runNext(); assertTrue(host.consumed.isEmpty())
    }

    @Test fun oldFreezeClosureDoesNotTouchReplacementDocument() {
        val host = Host(); val worker = ManualExecutor(); val time = FakeTime(); val ingress = ingress(host, worker, time)
        ingress.accept(host.source()) { "x".repeat(BotNativeWorkspaceIngressCandidate.MAX_MESSAGE_CODE_UNITS + 1) }
        assertEquals(listOf("retire"), host.events)
        host.replace(); host.drainUi()
        assertEquals(listOf("retire"), host.events)
        assertTrue(host.gate.isTrusted(host.view, host.binding.origin, true, host.binding, host.context))
        host.gate.invalidate()
    }

    @Test fun oldIngressCannotAcceptEitherOldOrNewDocumentAfterReplacement() {
        val host = Host(); val worker = ManualExecutor(); val time = FakeTime(); val old = ingress(host, worker, time)
        val oldSource = host.source(); old.invalidate(); host.replace()
        assertEquals(BotNativeWorkspaceIngressCandidate.Result.UNAUTHORIZED, old.accept(oldSource) { fail("stale data read"); null })
        assertEquals(BotNativeWorkspaceIngressCandidate.Result.UNAUTHORIZED, old.accept(host.source()) { fail("new data read by old ingress"); null })
        assertEquals(0, worker.count()); assertEquals(0, time.outstanding()); assertTrue(host.events.isEmpty())
        val fresh = ingress(host, worker, time)
        assertEquals(BotNativeWorkspaceIngressCandidate.Result.ACCEPTED, fresh.accept(host.source()) { msg("fresh") })
        worker.runNext(); assertEquals(listOf("fresh"), host.consumed)
        old.invalidate(); fresh.invalidate(); host.gate.invalidate()
    }

    @Test fun malformedJsonAndWorkerRejectionRetireAndFreeze() {
        run {
            val host = Host(); val worker = ManualExecutor(); val time = FakeTime(); val ingress = ingress(host, worker, time)
            ingress.accept(host.source()) { "{" }; worker.runNext(); host.drainUi()
            assertEquals(listOf("retire", "freeze:1"), host.events); assertEquals(0, time.outstanding())
        }
        run {
            val host = Host(); val time = FakeTime()
            val ingress = ingress(host, Executor { throw RejectedExecutionException() }, time)
            assertEquals(BotNativeWorkspaceIngressCandidate.Result.RETIRED, ingress.accept(host.source()) { msg("x") })
            host.drainUi(); assertEquals(listOf("retire", "freeze:1"), host.events); assertEquals(0, time.outstanding())
        }
    }

    @Test fun rejectedSharedWorkerRetiresEveryQueuedContextBeforeRetry() {
        val first = Host(); val second = Host(); val time = FakeTime()
        val entered = CountDownLatch(1); val release = CountDownLatch(1); val attempts = AtomicInteger()
        val rejected = Executor {
            attempts.incrementAndGet(); entered.countDown(); check(release.await(5, TimeUnit.SECONDS))
            throw RejectedExecutionException()
        }
        val fallback = ManualExecutor()
        val ingress1 = ingress(first, rejected, time); val ingress2 = ingress(second, fallback, time)
        val result = AtomicReference<BotNativeWorkspaceIngressCandidate.Result>()
        val thread = Thread { result.set(ingress1.accept(first.source()) { msg("first") }) }
        thread.start(); assertTrue(entered.await(5, TimeUnit.SECONDS))
        try { assertEquals(BotNativeWorkspaceIngressCandidate.Result.ACCEPTED, ingress2.accept(second.source()) { msg("second") }) }
        finally { release.countDown(); thread.join(5000) }
        assertFalse(thread.isAlive); assertEquals(BotNativeWorkspaceIngressCandidate.Result.RETIRED, result.get())
        first.drainUi(); second.drainUi()
        assertEquals(listOf("retire", "freeze:1"), first.events); assertEquals(listOf("retire", "freeze:1"), second.events)
        assertEquals(1, attempts.get()); assertEquals(0, fallback.count()); assertEquals(0, time.outstanding())
    }

    @Test fun delayedWorkerRejectionCannotRetireReplacement() {
        val host = Host(); val time = FakeTime(); val entered = CountDownLatch(1); val release = CountDownLatch(1)
        val rejecting = Executor {
            entered.countDown(); check(release.await(5, TimeUnit.SECONDS)); throw RejectedExecutionException()
        }
        val ingress = ingress(host, rejecting, time)
        val thread = Thread { ingress.accept(host.source()) { msg("old") } }
        thread.start(); assertTrue(entered.await(5, TimeUnit.SECONDS))
        try { ingress.invalidate(); host.replace() } finally { release.countDown(); thread.join(5000) }
        assertFalse(thread.isAlive); host.drainUi(); assertTrue(host.events.isEmpty())
        assertTrue(host.gate.isTrusted(host.view, host.binding.origin, true, host.binding, host.context))
        assertEquals(0, time.outstanding()); host.gate.invalidate()
    }

    @Test fun timeoutFromArrivalCoversQueuedWorkAndReleasesSlots() {
        val host = Host(); val worker = ManualExecutor(); val time = FakeTime(); val ingress = ingress(host, worker, time)
        ingress.accept(host.source()) { msg("queued") }
        time.advance(BotNativeWorkspaceIngressCandidate.TIMEOUT_NANOS - 1)
        assertTrue(host.events.isEmpty())
        time.advance(1); host.drainUi()
        assertEquals(listOf("retire", "freeze:1"), host.events); assertEquals(0, time.outstanding())
        val replacement = Host(); val fresh = ingress(replacement, worker, time)
        assertEquals(BotNativeWorkspaceIngressCandidate.Result.ACCEPTED, fresh.accept(replacement.source()) { msg("new") })
        assertEquals(1, worker.count()) // the already-submitted global drain handles the new entry
        worker.runNext(); assertEquals(listOf("new"), replacement.consumed)
        fresh.invalidate(); replacement.gate.invalidate()
    }

    @Test fun lateCancelledWatchdogCannotRetireCompletedOrReplacementContext() {
        val host = Host(); val worker = ManualExecutor(); val time = FakeTime(); val ingress = ingress(host, worker, time)
        ingress.accept(host.source()) { msg("done") }; worker.runNext()
        assertEquals(listOf("done"), host.consumed)
        ingress.invalidate(); host.replace(); time.now = BotNativeWorkspaceIngressCandidate.TIMEOUT_NANOS; time.fireEvenCancelled(); host.drainUi()
        assertTrue(host.events.isEmpty())
        assertTrue(host.gate.isTrusted(host.view, host.binding.origin, true, host.binding, host.context))
        ingress.invalidate(); host.gate.invalidate()
    }

    @Test fun watchdogDeadlineWorksAcrossMonotonicClockWrap() {
        val host = Host(); val worker = ManualExecutor(); val time = FakeTime()
        time.now = Long.MAX_VALUE - 10_000_000_000L
        val ingress = ingress(host, worker, time); ingress.accept(host.source()) { msg("queued") }
        time.advance(BotNativeWorkspaceIngressCandidate.TIMEOUT_NANOS - 1); assertTrue(host.events.isEmpty())
        time.advance(1); host.drainUi()
        assertEquals(listOf("retire", "freeze:1"), host.events)
        worker.runNext(); assertTrue(host.consumed.isEmpty())
    }

    @Test fun timerInstallationCannotReorderFifo() {
        val host = Host(); val worker = ManualExecutor(); val time = FakeTime()
        val firstEntered = CountDownLatch(1); val release = CountDownLatch(1); val calls = AtomicInteger()
        val scheduler = BotNativeWorkspaceIngressCandidate.Watchdog { deadline, callback ->
            if (calls.getAndIncrement() == 0) { firstEntered.countDown(); check(release.await(5, TimeUnit.SECONDS)) }
            time.schedule(deadline, callback)
        }
        val ingress = BotNativeWorkspaceIngressCandidate(host.source(), host, worker, scheduler, time)
        val result = AtomicReference<BotNativeWorkspaceIngressCandidate.Result>()
        val thread = Thread { result.set(ingress.accept(host.source()) { msg("first") }) }
        thread.start(); assertTrue(firstEntered.await(5, TimeUnit.SECONDS))
        try {
            assertEquals(BotNativeWorkspaceIngressCandidate.Result.ACCEPTED, ingress.accept(host.source()) { msg("second") })
            assertEquals(0, worker.count())
        } finally { release.countDown(); thread.join(5000) }
        assertFalse(thread.isAlive); assertEquals(BotNativeWorkspaceIngressCandidate.Result.ACCEPTED, result.get())
        assertEquals(1, worker.count()); worker.runNext(); assertEquals(listOf("first", "second"), host.consumed)
        ingress.invalidate(); host.gate.invalidate()
    }

    @Test fun exactTwoMiCodeUnitEntriesAreChargedAtFullUtf16Size() {
        val host = Host(); val worker = ManualExecutor(); val time = FakeTime(); val ingress = ingress(host, worker, time)
        val prefix = msg("p")
        val text = prefix + " ".repeat(BotNativeWorkspaceIngressCandidate.MAX_MESSAGE_CODE_UNITS - prefix.length)
        assertEquals(2 * 1024 * 1024, text.length)
        repeat(12) { assertEquals(BotNativeWorkspaceIngressCandidate.Result.ACCEPTED, ingress.accept(host.source()) { text }) }
        assertEquals(BotNativeWorkspaceIngressCandidate.Result.RETIRED, ingress.accept(host.source()) { msg("over") })
        assertEquals(0, time.outstanding()); host.drainUi(); assertEquals(listOf("retire", "freeze:1"), host.events)
        worker.runNext(); assertTrue(host.consumed.isEmpty())
    }

    private fun exactUtf8Envelope(symbol: String, symbolBytes: Int): String {
        val prefix = "{\"id\":\"exact\",\"value\":\""
        val suffix = "\"}"
        val remaining = BotNativeWorkspaceIngressCandidate.MAX_MESSAGE_UTF8_BYTES - prefix.length - suffix.length
        return prefix + symbol.repeat(remaining / symbolBytes) + "a".repeat(remaining % symbolBytes) + suffix
    }

    @Test fun exactUtf8LimitAllowsCjkAndSupplementaryPairsOnWorker() {
        for ((symbol, width) in listOf("a" to 1, "\u07ff" to 2, "中" to 3, "😀" to 4)) {
            val text = exactUtf8Envelope(symbol, width)
            assertEquals(BotNativeWorkspaceIngressCandidate.MAX_MESSAGE_UTF8_BYTES, text.toByteArray(Charsets.UTF_8).size)
            assertTrue(text.length <= BotNativeWorkspaceIngressCandidate.MAX_MESSAGE_CODE_UNITS)
            val host = Host(); val worker = ManualExecutor(); val time = FakeTime(); val decodedOn = AtomicReference<Thread>()
            val ingress = ingress(host, worker, time) { raw -> decodedOn.set(Thread.currentThread()); Json.parseToJsonElement(raw).jsonObject }
            val parent = Thread.currentThread()
            assertEquals(BotNativeWorkspaceIngressCandidate.Result.ACCEPTED, ingress.accept(host.source()) { text })
            assertNull(decodedOn.get()); assertTrue(host.events.isEmpty())
            val thread = Thread { worker.runNext() }; thread.start(); thread.join(10000)
            assertFalse(thread.isAlive); assertSame(thread, decodedOn.get()); assertNotSame(parent, decodedOn.get())
            assertEquals(listOf("exact"), host.consumed); assertTrue(host.events.isEmpty())
            ingress.invalidate(); host.gate.invalidate()
        }
    }

    @Test fun oneUtf8ByteOverLimitRetiresBeforeJsonDecoderOnWorker() {
        for ((symbol, width) in listOf("\u07ff" to 2, "中" to 3, "😀" to 4)) {
            val exact = exactUtf8Envelope(symbol, width)
            val text = exact.dropLast(2) + "a\"}"
            assertEquals(BotNativeWorkspaceIngressCandidate.MAX_MESSAGE_UTF8_BYTES + 1, text.toByteArray(Charsets.UTF_8).size)
            assertTrue(text.length < BotNativeWorkspaceIngressCandidate.MAX_MESSAGE_CODE_UNITS)
            val host = Host(); host.addActiveResource(); val worker = ManualExecutor(); val time = FakeTime(); val parsed = AtomicInteger()
            val ingress = ingress(host, worker, time) { raw -> parsed.incrementAndGet(); Json.parseToJsonElement(raw).jsonObject }
            assertEquals(BotNativeWorkspaceIngressCandidate.Result.ACCEPTED, ingress.accept(host.source()) { text })
            assertTrue(host.events.isEmpty()); assertEquals(0, parsed.get())
            worker.runNext(); assertEquals(0, parsed.get()); assertEquals(1, host.cancelled)
            assertEquals(listOf("retire"), host.events); host.drainUi()
            assertEquals(listOf("retire", "freeze:1"), host.events); assertTrue(host.consumed.isEmpty())
            assertEquals(0, time.outstanding())
        }
    }

    @Test fun literalAndEscapedUnpairedSurrogatesFailClosedBeforeJsonDecoder() {
        val high = 0xD800.toChar(); val low = 0xDC00.toChar()
        val invalid = listOf(
            "{\"id\":\"x\",\"value\":\"$high\"}",
            "{\"id\":\"x\",\"value\":\"$low\"}",
            "{\"id\":\"x\",\"value\":\"${high}a\"}",
            """{"id":"x","value":"\uD800"}""",
            """{"id":"x","value":"\uDC00"}""",
            """{"id":"x","value":"\uD800\u0041"}""",
            """{"id":"x","\uD800":1}""",
            """{"id":"x","value":"\uD800","value":"overwritten"}""",
        )
        for (text in invalid) {
            val host = Host(); host.addActiveResource(); val worker = ManualExecutor(); val time = FakeTime(); val parsed = AtomicInteger()
            val ingress = ingress(host, worker, time) { raw -> parsed.incrementAndGet(); Json.parseToJsonElement(raw).jsonObject }
            assertEquals(BotNativeWorkspaceIngressCandidate.Result.ACCEPTED, ingress.accept(host.source()) { text })
            assertEquals(0, parsed.get()); worker.runNext()
            assertEquals(0, parsed.get()); assertEquals(1, host.cancelled); assertEquals(listOf("retire"), host.events)
            host.drainUi(); assertEquals(listOf("retire", "freeze:1"), host.events)
            assertTrue(host.consumed.isEmpty()); assertEquals(0, time.outstanding())
        }
    }

    @Test fun escapedSurrogatePairsAndEscapedBackslashesRemainValid() {
        val valid = listOf(
            """{"id":"x","value":"\uD83D\uDE00"}""",
            """{"id":"x","value":"\\uD800"}""",
            """{"id":"x","\uD83D\uDE00":"ok"}""",
        )
        val host = Host(); val worker = ManualExecutor(); val time = FakeTime(); val ingress = ingress(host, worker, time)
        valid.forEach { text -> assertEquals(BotNativeWorkspaceIngressCandidate.Result.ACCEPTED, ingress.accept(host.source()) { text }) }
        worker.runNext(); assertEquals(3, host.envelopes.size); assertTrue(host.events.isEmpty())
        assertEquals("😀", host.envelopes[0]["value"]!!.jsonPrimitive.content)
        assertEquals("\\uD800", host.envelopes[1]["value"]!!.jsonPrimitive.content)
        assertEquals("ok", host.envelopes[2]["😀"]!!.jsonPrimitive.content)
        ingress.invalidate(); host.gate.invalidate()
    }

    @Test fun activeDecodeKeepsGlobalSlotUntilActuallyFinishedAcrossRebuilds() {
        val entered = CountDownLatch(1); val release = CountDownLatch(1)
        val host = Host(); val worker = ManualExecutor(); val time = FakeTime()
        val ingress = ingress(host, worker, time) { text ->
            entered.countDown(); check(release.await(5, TimeUnit.SECONDS))
            kotlinx.serialization.json.Json.parseToJsonElement(text) as JsonObject
        }
        ingress.accept(host.source()) { msg("old") }
        val thread = Thread { worker.runNext() }; thread.start(); assertTrue(entered.await(5, TimeUnit.SECONDS))
        val replacement = Host(); val next = ingress(replacement, worker, time)
        try {
            time.advance(BotNativeWorkspaceIngressCandidate.TIMEOUT_NANOS)
            host.drainUi(); assertEquals(listOf("retire", "freeze:1"), host.events)
            repeat(11) { assertEquals(BotNativeWorkspaceIngressCandidate.Result.ACCEPTED, next.accept(replacement.source()) { msg("n$it") }) }
            assertEquals(BotNativeWorkspaceIngressCandidate.Result.RETIRED, next.accept(replacement.source()) { msg("overflow") })
            replacement.drainUi(); assertEquals(listOf("retire", "freeze:1"), replacement.events)
        } finally { release.countDown(); thread.join(5000) }
        assertFalse(thread.isAlive); assertTrue(host.consumed.isEmpty()); assertTrue(replacement.consumed.isEmpty())
        assertEquals(0, time.outstanding())
    }

    @Test fun invalidationDuringDecodeSuppressesOldAndPreservesNewDocument() {
        val entered = CountDownLatch(1); val release = CountDownLatch(1)
        val host = Host(); val worker = ManualExecutor(); val time = FakeTime()
        val old = ingress(host, worker, time) { text ->
            entered.countDown(); check(release.await(5, TimeUnit.SECONDS))
            kotlinx.serialization.json.Json.parseToJsonElement(text) as JsonObject
        }
        old.accept(host.source()) { msg("old") }
        val thread = Thread { worker.runNext() }; thread.start(); assertTrue(entered.await(5, TimeUnit.SECONDS))
        lateinit var fresh: BotNativeWorkspaceIngressCandidate
        try {
            old.invalidate(); host.replace(); fresh = ingress(host, worker, time)
            assertEquals(BotNativeWorkspaceIngressCandidate.Result.ACCEPTED, fresh.accept(host.source()) { msg("new") })
            assertEquals(0, worker.count()) // the old decoder still owns the single global worker
        } finally { release.countDown(); thread.join(5000) }
        assertFalse(thread.isAlive); assertEquals(listOf("new"), host.consumed); assertTrue(host.events.isEmpty())
        assertEquals(0, time.outstanding()); fresh.invalidate(); host.gate.invalidate()
    }

    @Test fun watchdogRejectionAndFreezeSchedulingFailureStayFailClosed() {
        val host = Host(); host.addActiveResource(); host.freezeRejected = true
        val time = FakeTime(); time.reject = true; val worker = ManualExecutor(); val ingress = ingress(host, worker, time)
        assertEquals(BotNativeWorkspaceIngressCandidate.Result.RETIRED, ingress.accept(host.source()) { msg("x") })
        assertEquals(1, host.cancelled); assertEquals(listOf("retire", "freeze-post-failed"), host.events)
        assertEquals(0, worker.count()); assertEquals(0, time.outstanding())
    }
}

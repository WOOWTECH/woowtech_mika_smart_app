package com.wangzan101.mika.woowbot

import java.util.ArrayDeque
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import kotlinx.serialization.json.JsonObject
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
        val ui = ArrayDeque<() -> Unit>()
        var cancelled = 0
        var freezeRejected = false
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
        override fun retireAndCancelIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source) = synchronized(lock) {
            if (!same(source) || !gate.isTrusted(view, source.origin, source.mainFrame, binding, context)) false
            else { gate.invalidate(); events.add("retire"); true }
        }
        override fun postToDocumentThread(action: () -> Unit) {
            if (freezeRejected) throw RejectedExecutionException()
            ui.addLast(action)
        }
        override fun freezeIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source) { synchronized(lock) {
            if (same(source)) events.add("freeze:${source.generation}")
        } }
        override fun consumeIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source,
            cancellation: BotNativeWorkspaceIngressCandidate.Cancellation, envelope: JsonObject) { synchronized(lock) {
            if (same(source) && !cancellation.isCancelled() && gate.isTrusted(view, source.origin, source.mainFrame, binding, context))
                consumed.add(envelope["id"]!!.jsonPrimitive.content)
        } }
        override fun onFreezeScheduleFailure(source: BotNativeWorkspaceIngressCandidate.Source) { events.add("freeze-post-failed") }
        fun replace() { synchronized(lock) { gate.invalidate(); generation++; context = gate.open(view, binding) } }
        fun drainUi() { while (true) (ui.pollFirst() ?: return).invoke() }
    }
    private fun msg(id: String) = """{"v":1,"id":"$id","op":"request","args":{}}"""
    private fun ingress(host: Host, worker: Executor, time: FakeTime,
        decoder: (String) -> JsonObject = { kotlinx.serialization.json.Json.parseToJsonElement(it) as JsonObject }) =
        BotNativeWorkspaceIngressCandidate(host.source(), host, worker, time, time, decoder)

    @Test fun fifoUsesOneWorkerAndCleansAllWatchdogs() {
        val host = Host(); val worker = ManualExecutor(); val time = FakeTime(); val ingress = ingress(host, worker, time)
        repeat(4) { n -> assertEquals(BotNativeWorkspaceIngressCandidate.Result.ACCEPTED, ingress.accept(host.source()) { msg("p$n") }) }
        assertEquals(1, worker.count()); assertEquals(4, time.outstanding())
        worker.runNext()
        assertEquals(listOf("p0", "p1", "p2", "p3"), host.consumed); assertEquals(0, time.outstanding())
        ingress.invalidate(); host.gate.invalidate()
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
        val oldSource = host.source(); host.replace()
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
        try { host.replace() } finally { release.countDown(); thread.join(5000) }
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
        worker.runNext() // stale scheduled runnable cannot consume the replacement
        assertTrue(replacement.consumed.isEmpty())
        worker.runNext(); assertEquals(listOf("new"), replacement.consumed)
        fresh.invalidate(); replacement.gate.invalidate()
    }

    @Test fun lateCancelledWatchdogCannotRetireCompletedOrReplacementContext() {
        val host = Host(); val worker = ManualExecutor(); val time = FakeTime(); val ingress = ingress(host, worker, time)
        ingress.accept(host.source()) { msg("done") }; worker.runNext()
        assertEquals(listOf("done"), host.consumed)
        host.replace(); time.now = BotNativeWorkspaceIngressCandidate.TIMEOUT_NANOS; time.fireEvenCancelled(); host.drainUi()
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

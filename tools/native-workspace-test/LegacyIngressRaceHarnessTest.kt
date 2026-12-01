package com.wangzan101.mika.woowbot

import java.util.ArrayDeque
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.Executor
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CompletionStage
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import kotlinx.serialization.json.JsonObject
import org.junit.Assert.*
import org.junit.Test

/** Runs the formerly failing interleavings against the integrated candidate and a fake host. */
class LegacyIngressRaceHarnessTest {
    private class Worker : Executor {
        val tasks = ArrayDeque<Runnable>()
        override fun execute(command: Runnable) { tasks.addLast(command) }
        fun runOne() { tasks.removeFirst().run() }
    }
    private class Time : BotNativeWorkspaceIngressCandidate.Clock, BotNativeWorkspaceIngressCandidate.Watchdog {
        val now = AtomicLong(0)
        val callback = AtomicReference<() -> Unit>()
        override fun nowNanos() = now.get()
        override fun schedule(deadlineNanos: Long, timeout: () -> Unit): BotNativeWorkspaceIngressCandidate.Timer {
            callback.set(timeout)
            return BotNativeWorkspaceIngressCandidate.Timer { }
        }
    }
    private class Host : BotNativeWorkspaceIngressCandidate.Host {
        val source = BotNativeWorkspaceIngressCandidate.Source(Any(), "https://fixture.example", true, 1)
        private val lock = Any()
        var retired = false
        @Volatile var current = true
        val events = ConcurrentLinkedQueue<String>()
        val ui = ConcurrentLinkedQueue<() -> Unit>()
        val admissions = AtomicInteger()
        val starts = AtomicInteger()
        val afterAdmit = CountDownLatch(1)
        val resumeAdmit = CountDownLatch(1)
        val retirementAttempt = CountDownLatch(1)
        var pauseOverflow = false
        override fun admitIfAuthorized(source: BotNativeWorkspaceIngressCandidate.Source, action: () -> Unit): Boolean {
            val allowed = synchronized(lock) {
                if (retired || !current || source != this.source) false else { action(); true }
            }
            if (pauseOverflow && admissions.incrementAndGet() == 13) {
                afterAdmit.countDown(); check(resumeAdmit.await(5, TimeUnit.SECONDS))
            }
            return allowed
        }
        override fun retireAndCancelIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source): CompletionStage<Boolean> {
            retirementAttempt.countDown()
            val result = synchronized(lock) {
                if (retired || !current || source != this.source) false
                else { retired = true; events.add("gate-retire"); events.add("cancel-resources"); true }
            }
            return CompletableFuture.completedFuture(result)
        }
        override fun postToDocumentThread(action: () -> Unit) { events.add("freeze-post"); ui.add(action) }
        override fun freezeIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source) {
            if (current && source == this.source) events.add("freeze")
        }
        override fun startCandidate(source: BotNativeWorkspaceIngressCandidate.Source, envelope: JsonObject) {
            starts.incrementAndGet() // test primitive: no gate, lifecycle or host lock
        }
        override fun onFreezeScheduleFailure(source: BotNativeWorkspaceIngressCandidate.Source) { }
        override fun onCancellationFailure(source: BotNativeWorkspaceIngressCandidate.Source, failure: Throwable) { events.add("cancel-failed") }
        fun drainUi() { while (true) (ui.poll() ?: return).invoke() }
    }
    private fun message(id: Int) = """{"id":"$id"}"""

    @Test fun overflowStopsBeforeHostReturnsAndFreshContextStillStarts() {
        val host = Host(); host.pauseOverflow = true
        val time = Time(); val worker = Worker()
        val ingress = BotNativeWorkspaceIngressCandidate(host.source, host, worker, time, time)
        repeat(12) { assertEquals(BotNativeWorkspaceIngressCandidate.Result.ACCEPTED, ingress.accept(host.source) { message(it) }) }
        val result = AtomicReference<BotNativeWorkspaceIngressCandidate.Result>()
        val overflow = Thread { result.set(ingress.accept(host.source) { message(12) }) }
        overflow.start()
        try {
            assertTrue(host.afterAdmit.await(5, TimeUnit.SECONDS))
            worker.runOne()
            assertEquals("overflow must stop every start before host returns", 0, host.starts.get())
        } finally { host.resumeAdmit.countDown(); overflow.join(5000) }
        assertFalse(overflow.isAlive); assertEquals(BotNativeWorkspaceIngressCandidate.Result.RETIRED, result.get())
        assertEquals(listOf("gate-retire", "cancel-resources", "freeze-post"), host.events.toList())
        host.drainUi(); assertEquals("freeze", host.events.last())
        assertFreshContextStarts()
    }

    @Test fun timeoutStopsAfterTokenCheckAndFreshContextStillStarts() {
        val host = Host()
        val time = Time(); val worker = Worker()
        val checked = CountDownLatch(1); val resume = CountDownLatch(1)
        val ingress = BotNativeWorkspaceIngressCandidate(host.source, host, worker, time, time,
            beforeStartForTest = { checked.countDown(); check(resume.await(5, TimeUnit.SECONDS)) })
        ingress.accept(host.source) { message(1) }
        val running = Thread { worker.runOne() }; running.start()
        assertTrue(checked.await(5, TimeUnit.SECONDS))
        time.now.set(BotNativeWorkspaceIngressCandidate.TIMEOUT_NANOS)
        val timeout = Thread { time.callback.get().invoke() }; timeout.start()
        try {
            assertTrue(host.retirementAttempt.await(5, TimeUnit.SECONDS))
        } finally { resume.countDown(); running.join(5000); timeout.join(5000) }
        assertFalse(running.isAlive); assertFalse(timeout.isAlive)
        assertEquals("timeout must stop the decoded envelope", 0, host.starts.get())
        assertEquals(listOf("gate-retire", "cancel-resources", "freeze-post"), host.events.toList())
        ingress.invalidate(); host.current = false; host.drainUi()
        assertEquals("replacement must not receive old freeze", listOf("gate-retire", "cancel-resources", "freeze-post"), host.events.toList())
        assertFreshContextStarts()
    }

    @Test fun unauthorizedCannotRetireAndRejectedExecutorRetiresBeforeFreeze() {
        val host = Host(); val time = Time()
        val ingress = BotNativeWorkspaceIngressCandidate(host.source, host,
            Executor { throw RejectedExecutionException() }, time, time)
        assertEquals(BotNativeWorkspaceIngressCandidate.Result.UNAUTHORIZED,
            ingress.accept(host.source.copy(mainFrame = false)) { fail("unauthorized data read"); null })
        assertTrue(host.events.isEmpty()); assertNull(time.callback.get())
        assertEquals(BotNativeWorkspaceIngressCandidate.Result.RETIRED, ingress.accept(host.source) { message(1) })
        assertEquals(0, host.starts.get())
        assertEquals(listOf("gate-retire", "cancel-resources", "freeze-post"), host.events.toList())
        host.drainUi(); assertEquals(listOf("gate-retire", "cancel-resources", "freeze-post", "freeze"), host.events.toList())
    }

    private fun assertFreshContextStarts() {
        val host = Host(); val time = Time(); val worker = Worker()
        val ingress = BotNativeWorkspaceIngressCandidate(host.source, host, worker, time, time)
        assertEquals(BotNativeWorkspaceIngressCandidate.Result.ACCEPTED, ingress.accept(host.source) { message(42) })
        worker.runOne(); assertEquals(1, host.starts.get()); ingress.invalidate()
    }
}

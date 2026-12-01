package com.wangzan101.mika.woowbot

import java.util.ArrayDeque
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import kotlinx.serialization.json.JsonObject
import org.junit.Assert.*
import org.junit.Test

/** Demonstrates the old ingress races against its real code with a deliberately controlled fake host. */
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
        val admissions = AtomicInteger()
        val starts = AtomicInteger()
        val afterAdmit = CountDownLatch(1)
        val resumeAdmit = CountDownLatch(1)
        val checkedToken = CountDownLatch(1)
        val resumeStart = CountDownLatch(1)
        val retirementAttempt = CountDownLatch(1)
        val token = AtomicReference<BotNativeWorkspaceIngressCandidate.Cancellation>()
        val startedAfterTokenCancelled = AtomicInteger()
        var pauseOverflow = false
        var pauseStart = false
        override fun admitIfAuthorized(source: BotNativeWorkspaceIngressCandidate.Source, action: () -> Unit): Boolean {
            val allowed = synchronized(lock) {
                if (retired || source != this.source) false else { action(); true }
            }
            if (pauseOverflow && admissions.incrementAndGet() == 13) {
                afterAdmit.countDown(); check(resumeAdmit.await(5, TimeUnit.SECONDS))
            }
            return allowed
        }
        override fun retireAndCancelIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source): Boolean {
            retirementAttempt.countDown()
            return synchronized(lock) { if (retired || source != this.source) false else { retired = true; true } }
        }
        override fun postToDocumentThread(action: () -> Unit) { }
        override fun freezeIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source) { }
        override fun consumeIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source,
            cancellation: BotNativeWorkspaceIngressCandidate.Cancellation, envelope: JsonObject) {
            synchronized(lock) {
                if (!retired && source == this.source && !cancellation.isCancelled()) {
                    if (pauseStart) {
                        token.set(cancellation); checkedToken.countDown(); check(resumeStart.await(5, TimeUnit.SECONDS))
                    }
                    if (cancellation.isCancelled()) startedAfterTokenCancelled.incrementAndGet()
                    starts.incrementAndGet()
                }
            }
        }
        override fun onFreezeScheduleFailure(source: BotNativeWorkspaceIngressCandidate.Source) { }
    }
    private fun message(id: Int) = """{"id":"$id"}"""

    @Test fun oldOverflowAdmissionGapAllowsActualIngressWorkerToStart() {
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
            assertEquals("the old ingress starts work after the failed reservation", 12, host.starts.get())
        } finally { host.resumeAdmit.countDown(); overflow.join(5000) }
        assertFalse(overflow.isAlive); assertEquals(BotNativeWorkspaceIngressCandidate.Result.RETIRED, result.get())
    }

    @Test fun oldTimeoutCanCancelTokenBetweenActualIngressCheckAndStart() {
        val host = Host(); host.pauseStart = true
        val time = Time(); val worker = Worker()
        val ingress = BotNativeWorkspaceIngressCandidate(host.source, host, worker, time, time)
        ingress.accept(host.source) { message(1) }
        val running = Thread { worker.runOne() }; running.start()
        assertTrue(host.checkedToken.await(5, TimeUnit.SECONDS))
        time.now.set(BotNativeWorkspaceIngressCandidate.TIMEOUT_NANOS)
        val timeout = Thread { time.callback.get().invoke() }; timeout.start()
        try {
            assertTrue(host.retirementAttempt.await(5, TimeUnit.SECONDS))
            assertTrue(host.token.get().isCancelled())
        } finally { host.resumeStart.countDown(); running.join(5000); timeout.join(5000) }
        assertFalse(running.isAlive); assertFalse(timeout.isAlive)
        assertEquals("the old ingress starts after cancellation", 1, host.startedAfterTokenCancelled.get())
    }
}

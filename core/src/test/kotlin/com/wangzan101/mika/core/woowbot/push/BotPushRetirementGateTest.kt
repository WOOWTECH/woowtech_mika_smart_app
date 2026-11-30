package com.wangzan101.mika.core.woowbot.push

import org.junit.Assert.*
import org.junit.Test
import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

class BotPushRetirementGateTest {
    @Test fun scheduledJobCannotFinishBeforeRetirementIsDurable() {
        val gate = BotPushRetirementGate()
        val events = Collections.synchronizedList(mutableListOf<String>())
        val workerStarted = CountDownLatch(1)
        val jobFinished = CountDownLatch(1)
        lateinit var worker: Thread
        assertTrue(gate.retire(schedule = {
            events.add("scheduled")
            worker = thread {
                workerStarted.countDown()
                gate.awaitRetirement()
                events.add("job")
                jobFinished.countDown()
            }
            assertTrue(workerStarted.await(2, TimeUnit.SECONDS))
            true
        }, persist = {
            assertFalse(jobFinished.await(100, TimeUnit.MILLISECONDS))
            events.add("persisted"); true
        }, invalidate = { events.add("invalidated") }))
        assertTrue(jobFinished.await(2, TimeUnit.SECONDS)); worker.join()
        assertEquals(listOf("scheduled", "persisted", "invalidated", "job"), events)
    }
    @Test fun failedScheduleNeverPersistsAndSuccessfulScheduleSurvivesLaterFailure() {
        val gate = BotPushRetirementGate()
        var persisted = false
        assertFalse(gate.retire({ false }, { persisted = true; true }, {}))
        assertFalse(persisted)
        var scheduled = false
        try {
            gate.retire({ scheduled = true; true }, { persisted = true; true }, { throw IllegalStateException("cancelled after persistence") })
            fail("expected failure")
        } catch (_: IllegalStateException) { }
        assertTrue(scheduled); assertTrue(persisted)
        gate.awaitRetirement()
    }
}

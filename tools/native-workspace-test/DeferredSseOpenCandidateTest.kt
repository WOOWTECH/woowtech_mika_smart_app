package com.wangzan101.mika.woowbot

import android.webkit.WebView
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.*
import org.junit.Test

/** Synthetic terminal interceptors only; this fixture never opens a socket. */
class DeferredSseOpenCandidateTest {
    private val binding = BotNativeWorkspaceGate.Binding("service", "profile", "https://example.invalid", "env", "synthetic-session", true)
    private val path = "/api/events?screens=off&frames=thread&window=1"

    private inner class Fixture : AutoCloseable {
        val calls = AtomicInteger()
        val session = BotNativeWorkspaceVerifiedSession(binding, "synthetic-bearer", BotNativeWorkspaceRoutes.POLICY)
        val view = WebView()
        val gate = session.gateCandidate()
        val context = gate.open(view, binding)
        val identity = BotNativeWorkspaceLifecycleCandidate.Identity(view, binding.origin, true, 1)
        val life = session.lifecycleCandidate(identity) { 0 }
        @Volatile var generation = 1L
        @Volatile var selection: BotNativeWorkspaceGate.Binding? = binding
        val responses = LinkedBlockingQueue<Result<BotNativeWorkspaceEvents.Opened>>()
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            calls.incrementAndGet()
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(403).message("synthetic")
                .body("synthetic".toResponseBody()).build()
        }.build()
        val candidate = BotNativeWorkspaceDeferredSseOpenCandidate(session, gate, life, identity, context,
            { generation }, { selection }, client)
        fun ticket(id: String, cancellation: BotNativeWorkspaceEvents.Cancellation): BotNativeWorkspaceGate.Ticket {
            val ticket = gate.register(view, binding.origin, true, binding, context, id, cancellable = true) { cancellation.cancel() }!!
            assertTrue(gate.startIfActive(view, binding.origin, true, binding, context, ticket, life::allowsStartUnderBoundary) { })
            return ticket
        }
        fun start(ticket: BotNativeWorkspaceGate.Ticket, cancellation: BotNativeWorkspaceEvents.Cancellation, target: String = path) =
            candidate.startQueued(ticket, target, null, cancellation, responses::add)
        override fun close() { gate.invalidate(); candidate.close() }
    }

    @Test fun cancelledQueuedTicketCannotStartOrAffectReusedId() = Fixture().use { f ->
        val oldCancel = BotNativeWorkspaceEvents.Cancellation(); val old = f.ticket("same", oldCancel)
        assertTrue(f.gate.cancel(f.view, binding.origin, true, binding, f.context, "same"))
        assertTrue(f.gate.deliverCancellation(f.view, binding.origin, true, binding, f.context, old) { })
        val newCancel = BotNativeWorkspaceEvents.Cancellation(); val replacement = f.ticket("same", newCancel)
        assertFalse(f.start(old, oldCancel)); assertEquals(0, f.calls.get())
        assertTrue(f.start(replacement, newCancel))
        assertEquals(403, (f.responses.poll(3, TimeUnit.SECONDS)!!.exceptionOrNull() as BotNativeWorkspaceEvents.Failure).httpStatus)
        assertEquals(1, f.calls.get()); assertNull(f.responses.poll(100, TimeUnit.MILLISECONDS))
    }

    @Test fun cancellationMarkerBlocksQueuedOpenWhileCleanupStillRuns() = Fixture().use { f ->
        val entered = CountDownLatch(1); val release = CountDownLatch(1)
        val cancel = BotNativeWorkspaceEvents.Cancellation()
        val ticket = f.gate.register(f.view, binding.origin, true, binding, f.context, "queued", cancellable = true) {
            entered.countDown(); check(release.await(3, TimeUnit.SECONDS)); cancel.cancel()
        }!!
        assertTrue(f.gate.startIfActive(f.view, binding.origin, true, binding, f.context, ticket, f.life::allowsStartUnderBoundary) { })
        val thread = Thread { f.gate.cancel(f.view, binding.origin, true, binding, f.context, "queued") }
        thread.start()
        try {
            assertTrue(entered.await(3, TimeUnit.SECONDS))
            assertFalse(f.start(ticket, cancel)); assertEquals(0, f.calls.get())
        } finally { release.countDown(); thread.join(3000) }
        assertFalse(thread.isAlive)
    }

    @Test fun navigationAndContextReplacementBlockOldQueuedOpen() {
        Fixture().use { f ->
            val cancel = BotNativeWorkspaceEvents.Cancellation(); val ticket = f.ticket("old", cancel)
            f.gate.invalidate().toCompletableFuture().get(3, TimeUnit.SECONDS)
            assertFalse(f.start(ticket, cancel)); assertEquals(0, f.calls.get())
        }
        Fixture().use { f ->
            val cancel = BotNativeWorkspaceEvents.Cancellation(); val ticket = f.ticket("old", cancel)
            f.gate.open(f.view, binding)
            assertFalse(f.start(ticket, cancel)); assertEquals(0, f.calls.get())
        }
    }

    @Test fun sharedSessionOrIngressLifecycleRetirementBlocksQueuedOpen() {
        Fixture().use { f ->
            val cancel = BotNativeWorkspaceEvents.Cancellation(); val ticket = f.ticket("old", cancel)
            f.session.markEnded()
            assertFalse(f.start(ticket, cancel)); assertEquals(0, f.calls.get())
        }
        Fixture().use { f ->
            val cancel = BotNativeWorkspaceEvents.Cancellation(); val ticket = f.ticket("old", cancel)
            assertTrue(f.life.invalidate(f.identity))
            assertFalse(f.start(ticket, cancel)); assertEquals(0, f.calls.get())
        }
    }

    @Test fun anotherContextCurrent401StopsThisQueuedOpenThroughSharedSession() = Fixture().use { f ->
        val queuedCancel = BotNativeWorkspaceEvents.Cancellation(); val queued = f.ticket("queued", queuedCancel)
        val otherView = WebView(); val otherGate = f.session.gateCandidate(); val otherContext = otherGate.open(otherView, binding)
        val otherIdentity = BotNativeWorkspaceLifecycleCandidate.Identity(otherView, binding.origin, true, 2)
        val otherLife = f.session.lifecycleCandidate(otherIdentity) { 0 }
        val current = otherGate.register(otherView, binding.origin, true, binding, otherContext, "http", cancellable = true) { }!!
        assertTrue(otherGate.startIfActive(otherView, binding.origin, true, binding, otherContext, current, otherLife::allowsStartUnderBoundary) { })
        assertNotNull(otherGate.retireOnSessionEndedAsync(otherView, binding.origin, true, binding, otherContext, current) { f.session.markEnded() })
        assertFalse(f.start(queued, queuedCancel)); assertEquals(0, f.calls.get())
        otherGate.invalidate()
        Unit
    }

    @Test fun unstartedOrNonCancellableTicketsCannotStartDeferredWork() = Fixture().use { f ->
        val cancel = BotNativeWorkspaceEvents.Cancellation()
        val unstarted = f.gate.register(f.view, binding.origin, true, binding, f.context, "unstarted", cancellable = true) { cancel.cancel() }!!
        assertFalse(f.start(unstarted, cancel))
        val control = f.gate.register(f.view, binding.origin, true, binding, f.context, "control", control = true) { }!!
        assertTrue(f.gate.startIfActive(f.view, binding.origin, true, binding, f.context, control, f.life::allowsStartUnderBoundary) { })
        assertFalse(f.start(control, cancel)); assertEquals(0, f.calls.get())
    }

    @Test fun completedTicketCannotStartDeferredWork() = Fixture().use { f ->
        val cancel = BotNativeWorkspaceEvents.Cancellation(); val ticket = f.ticket("done", cancel)
        assertTrue(f.gate.deliver(f.view, binding.origin, true, binding, f.context, ticket) { })
        assertFalse(f.start(ticket, cancel)); assertEquals(0, f.calls.get())
    }

    @Test fun changedNativeSelectionOrGenerationBlocksQueuedOpen() {
        Fixture().use { f ->
            val cancel = BotNativeWorkspaceEvents.Cancellation(); val ticket = f.ticket("old", cancel)
            f.selection = null
            assertFalse(f.start(ticket, cancel)); assertEquals(0, f.calls.get())
        }
        Fixture().use { f ->
            val cancel = BotNativeWorkspaceEvents.Cancellation(); val ticket = f.ticket("old", cancel)
            f.generation = 2
            assertFalse(f.start(ticket, cancel)); assertEquals(0, f.calls.get())
        }
    }

    @Test fun successfulStartIsOnceAndIndividualCancelReachesEnqueuedCall() {
        val entered = CountDownLatch(1); val release = CountDownLatch(1); val observed = LinkedBlockingQueue<Boolean>()
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            entered.countDown(); check(release.await(3, TimeUnit.SECONDS)); observed.add(chain.call().isCanceled())
            throw IOException("synthetic")
        }.build()
        Fixture().use { f ->
            val candidate = BotNativeWorkspaceDeferredSseOpenCandidate(f.session, f.gate, f.life, f.identity, f.context,
                { f.generation }, { f.selection }, client)
            try {
                val cancel = BotNativeWorkspaceEvents.Cancellation(); val ticket = f.ticket("one", cancel)
                assertTrue(candidate.startQueued(ticket, path, null, cancel, f.responses::add))
                assertTrue(entered.await(3, TimeUnit.SECONDS))
                assertFalse(candidate.startQueued(ticket, path, null, cancel, f.responses::add))
                assertTrue(f.gate.cancel(f.view, binding.origin, true, binding, f.context, "one"))
                release.countDown(); assertEquals(true, observed.poll(3, TimeUnit.SECONDS))
                assertNotNull(f.responses.poll(3, TimeUnit.SECONDS))
                assertNull(f.responses.poll(100, TimeUnit.MILLISECONDS))
            } finally { release.countDown(); candidate.close() }
        }
    }

    @Test fun synchronousRejectionCompletesOutsideSharedBoundaryAndOnlyOnce() = Fixture().use { f ->
        val cancel = BotNativeWorkspaceEvents.Cancellation(); val ticket = f.ticket("invalid", cancel)
        val completed = AtomicInteger(); val done = CountDownLatch(1)
        assertTrue(f.candidate.startQueued(ticket, "/wrong", null, cancel) { result ->
            assertEquals("FORBIDDEN_ROUTE", (result.exceptionOrNull() as BotNativeWorkspaceEvents.Failure).code)
            val other = Thread { f.session.markEnded(); done.countDown() }
            other.start(); assertTrue("callback held shared boundary", done.await(2, TimeUnit.SECONDS)); other.join()
            completed.incrementAndGet()
        })
        assertEquals(1, completed.get()); assertEquals(0, f.calls.get())
    }

    @Test fun rejectsUnsharedGateOrLifecycle() = Fixture().use { f ->
        val alienGate = BotNativeWorkspaceGate(); alienGate.open(f.view, binding)
        try {
            BotNativeWorkspaceDeferredSseOpenCandidate(f.session, alienGate, f.life, f.identity, f.context, { 1 }, { binding }, f.client)
            fail("unshared gate accepted")
        } catch (_: IllegalArgumentException) { }
        val other = BotNativeWorkspaceVerifiedSession(binding, "other-bearer", BotNativeWorkspaceRoutes.POLICY)
        val alienLife = other.lifecycleCandidate(f.identity) { 0 }
        try {
            BotNativeWorkspaceDeferredSseOpenCandidate(f.session, f.gate, alienLife, f.identity, f.context, { 1 }, { binding }, f.client)
            fail("unshared lifecycle accepted")
        } catch (_: IllegalArgumentException) { }
    }
}

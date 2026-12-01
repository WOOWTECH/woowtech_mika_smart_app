package com.wangzan101.mika.woowbot

import android.net.Uri
import android.os.Handler
import android.webkit.WebView
import androidx.webkit.JavaScriptReplyProxy
import java.io.IOException
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CompletionStage
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import kotlinx.serialization.json.*
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody
import okhttp3.MediaType
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import okio.Pipe
import okio.BufferedSource
import okio.ForwardingSource
import okio.buffer
import org.junit.Assert.*
import org.junit.Test

/** Complete JVM composition with synthetic HTTP and fake document scheduling; no Android OS proof. */
class IntegratedIngressJsonHarnessTest {
    private class ManualExecutor : Executor {
        private val tasks = ConcurrentLinkedQueue<Runnable>()
        override fun execute(command: Runnable) { tasks.add(command) }
        fun runOne() { (tasks.poll() ?: error("no queued task")).run() }
        fun drain() { while (true) (tasks.poll() ?: return).run() }
        fun count() = tasks.size
    }
    private class Time : BotNativeWorkspaceIngressCandidate.Clock, BotNativeWorkspaceIngressCandidate.Watchdog {
        private class Event(val deadline: Long, val action: () -> Unit) { val active = AtomicBoolean(true) }
        val now = AtomicLong(0); private val events = CopyOnWriteArrayList<Event>()
        override fun nowNanos() = now.get()
        override fun schedule(deadlineNanos: Long, timeout: () -> Unit): BotNativeWorkspaceIngressCandidate.Timer {
            val event = Event(deadlineNanos, timeout); events.add(event)
            return BotNativeWorkspaceIngressCandidate.Timer { event.active.set(false) }
        }
        fun advance(delta: Long) {
            now.addAndGet(delta)
            events.forEach { if (now.get() - it.deadline >= 0 && it.active.compareAndSet(true, false)) it.action() }
        }
        fun outstanding() = events.count { it.active.get() }
    }
    private val binding = BotNativeWorkspaceGate.Binding("service", "profile", "https://fixture.example", "env", "native-session-fixture", true)
    private val bearer = "native-bearer-fixture"
    private val decode = ManualExecutor(); private val dispatch = ManualExecutor(); private val time = Time()
    private fun verified() = BotNativeWorkspaceVerifiedSession(binding, bearer, BotNativeWorkspaceRoutes.POLICY)
    private fun response(chain: okhttp3.Interceptor.Chain, code: Int = 200) =
        Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(code).message("fixture")
            .header("content-type", "application/json").body("{}".toResponseBody()).build()

    private inner class Document(val session: BotNativeWorkspaceVerifiedSession, client: OkHttpClient,
        enableSse: Boolean = false, beforeSseDeferredStart: () -> Unit = {},
        afterSseDeferredStart: () -> Unit = {}, sseCleanup: BotNativeWorkspaceCleanupExecutor? = null,
        beforeGateStart: () -> Unit = {}) {
        val view = WebView(); val gate = session.gateCandidate(); val context = gate.open(view, binding)
        val source = BotNativeWorkspaceIngressCandidate.Source(view, binding.origin, true, 1)
        val identity = BotNativeWorkspaceLifecycleCandidate.Identity(view, binding.origin, true, 1)
        val life = session.lifecycleCandidate(identity) { time.nowNanos() }
        val replies = ConcurrentLinkedQueue<JsonObject>(); val events = ConcurrentLinkedQueue<String>()
        val ui = ConcurrentLinkedQueue<() -> Unit>(); val frozen = AtomicInteger()
        private val lock = Any(); @Volatile var current = true; var rejectHandoff = false
        @Volatile var failReplyId: String? = null
        val reply = object : JavaScriptReplyProxy() {
            override fun postMessage(message: String) {
                val decoded = Json.parseToJsonElement(message).jsonObject
                if (decoded["id"]?.jsonPrimitive?.content == failReplyId) throw IllegalStateException("synthetic delivery failure")
                events.add("reply:${decoded["id"]!!.jsonPrimitive.content}"); replies.add(decoded)
            }
        }
        val dispatcher = BotNativeWorkspaceJsonDispatcher(session, client)
        lateinit var callback: BotNativeWorkspaceWebMessageCallback
        val host = object : BotNativeWorkspaceIngressCandidate.Host {
            override fun admitIfAuthorized(source: BotNativeWorkspaceIngressCandidate.Source, action: () -> Unit): Boolean = synchronized(lock) {
                if (!current || source.view !== view || source.origin != binding.origin || !source.mainFrame || source.generation != 1L ||
                    !gate.isTrusted(view, source.origin, true, binding, context)) false else { action(); true }
            }
            override fun retireAndCancelIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source): CompletionStage<Boolean> = synchronized(lock) {
                if (!current || source.view !== view || source.generation != 1L) CompletableFuture.completedFuture(false)
                else {
                    events.add("gate-stop")
                    gate.invalidateIfCurrent(view, binding, context).thenApply { events.add("cancel-returned"); true }
                }
            }
            override fun postToDocumentThread(action: () -> Unit) { ui.add(action) }
            override fun freezeIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source) {
                if (current && source.view === view && source.generation == 1L) { events.add("freeze"); frozen.incrementAndGet() }
            }
            override fun startCandidate(source: BotNativeWorkspaceIngressCandidate.Source, envelope: JsonObject) { }
            override fun afterStartCandidate(source: BotNativeWorkspaceIngressCandidate.Source, envelope: JsonObject, finished: () -> Unit) {
                if (rejectHandoff) throw RejectedExecutionException()
                ui.add { try { callback.onDecodedMessage(view, envelope, Uri(source.origin), source.mainFrame, reply) } finally { finished() } }
            }
            override fun onFreezeScheduleFailure(source: BotNativeWorkspaceIngressCandidate.Source) { events.add("freeze-post-failed") }
            override fun onCancellationFailure(source: BotNativeWorkspaceIngressCandidate.Source, failure: Throwable) { events.add("cancel-failed") }
        }
        val ingress = BotNativeWorkspaceIngressCandidate(source, host, decode, time, time, sharedLifecycle = life)
        init { callback = dispatcher.callbackForIngress(view, gate, context, 1, life, ingress, { 1 }, { if (current) binding else null }, dispatch, beforeGateStart, enableSseCandidate = enableSse, beforeSseDeferredStartForTest = beforeSseDeferredStart, afterSseDeferredStartForTest = afterSseDeferredStart, sseCleanupForTest = sseCleanup) }
        fun post(id: String, op: String, args: JsonObject = buildJsonObject {}): BotNativeWorkspaceIngressCandidate.Result {
            val raw = buildJsonObject { put("v", 1); put("id", id); put("op", op); put("context", context); put("args", args) }.toString()
            return ingress.accept(source) { raw }
        }
        fun deliver() { decode.runOne(); (ui.poll() ?: error("missing document handoff")).invoke() }
        fun drainUi() { while (true) (ui.poll() ?: return).invoke() }
        fun response(id: String) = replies.firstOrNull { it["id"]!!.jsonPrimitive.content == id }
        fun runningCalls(): Int {
            val http = BotNativeWorkspaceJsonDispatcher::class.java.getDeclaredField("http").apply { isAccessible = true }.get(dispatcher)
            val isolated = BotNativeWorkspaceHttp::class.java.getDeclaredField("client").apply { isAccessible = true }.get(http) as OkHttpClient
            return isolated.dispatcher.runningCallsCount()
        }
        fun close() { ingress.invalidate(); val stopped = gate.invalidate(); dispatch.drain(); drainUi(); Handler.drain(); stopped.toCompletableFuture().get(5, TimeUnit.SECONDS) }
    }
    private fun request(path: String) = buildJsonObject { put("method", "GET"); put("path", path); put("headers", buildJsonObject {}) }
    private fun cancel(id: String) = buildJsonObject { put("requestId", id) }
    private fun until(message: String, check: () -> Boolean) {
        val end = System.nanoTime() + TimeUnit.SECONDS.toNanos(8)
        while (System.nanoTime() < end) { Handler.drain(); if (check()) return; Thread.sleep(5) }
        fail(message)
    }

    @Test fun sessionRetirementJoinsPreviousDocumentsWithoutFreezingTheWrongView() {
        for (failA in listOf(false, true)) {
            val session = verified(); val gate = session.gateCandidate()
            val pendingA = CompletableFuture<Void>(); val pendingB = CompletableFuture<Void>()
            val frozen = CopyOnWriteArrayList<Long>()
            val ingresses = mutableListOf<BotNativeWorkspaceIngressCandidate>()
            val views = mutableListOf<WebView>()
            fun attach(generation: Long, cleanup: CompletableFuture<Void>): String {
                val view = WebView().also { views.add(it) }
                val context = gate.open(view, binding)
                val identity = BotNativeWorkspaceLifecycleCandidate.Identity(view, binding.origin, true, generation)
                val lifecycle = session.lifecycleCandidate(identity) { time.nowNanos() }
                val source = BotNativeWorkspaceIngressCandidate.Source(view, binding.origin, true, generation)
                val host = object : BotNativeWorkspaceIngressCandidate.Host {
                    override fun admitIfAuthorized(source: BotNativeWorkspaceIngressCandidate.Source, action: () -> Unit) = false
                    override fun retireAndCancelIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source) =
                        gate.invalidateIfCurrent(view, binding, context).thenApply { true }
                    override fun postToDocumentThread(action: () -> Unit) { action() }
                    override fun freezeIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source) { frozen.add(source.generation) }
                    override fun startCandidate(source: BotNativeWorkspaceIngressCandidate.Source, envelope: JsonObject) {}
                    override fun onFreezeScheduleFailure(source: BotNativeWorkspaceIngressCandidate.Source) { fail("freeze scheduling failed") }
                    override fun onCancellationFailure(source: BotNativeWorkspaceIngressCandidate.Source, failure: Throwable) {}
                }
                val ingress = BotNativeWorkspaceIngressCandidate(source, host, decode, time, time, sharedLifecycle = lifecycle)
                ingresses.add(ingress)
                assertTrue(session.attachIngress(gate, view, context, generation, lifecycle, ingress) { cleanup })
                return context
            }
            val a = attach(1, pendingA)
            val b = attach(2, pendingB)
            val c = attach(3, CompletableFuture.completedFuture(null))
            try {
                val retirement = session.invalidateBoundContextsAsync().toCompletableFuture()
                assertFalse("session must wait for both old documents", retirement.isDone)
                assertFalse(gate.invalidateIfCurrent(views[0], binding, a).toCompletableFuture().isDone)
                assertFalse(gate.invalidateIfCurrent(views[1], binding, b).toCompletableFuture().isDone)
                assertTrue(gate.invalidateIfCurrent(views[2], binding, c).toCompletableFuture().isDone)
                if (failA) pendingA.completeExceptionally(IOException("synthetic old cleanup failure")) else pendingA.complete(null)
                assertFalse("B must still finish before session retirement", retirement.isDone)
                assertTrue("current view must not freeze before cleanup", frozen.isEmpty())
                pendingB.complete(null)
                if (failA) {
                    try { retirement.get(5, TimeUnit.SECONDS); fail("old failure was hidden") }
                    catch (expected: java.util.concurrent.ExecutionException) { assertNotNull(expected.cause) }
                    assertTrue(session.hadCancellationFailure())
                } else retirement.get(5, TimeUnit.SECONDS)
                assertEquals(listOf(3L), frozen.toList())
                assertSame(retirement, session.invalidateBoundContextsAsync().toCompletableFuture())
            } finally {
                pendingA.complete(null); pendingB.complete(null)
                ingresses.forEach { it.invalidate() }
            }
        }
    }

    @Test fun sessionRetirementKeepsOldFailureWhenLatestWeakViewIsGone() {
        val session = verified(); val gate = BotNativeWorkspaceGate()
        val oldView = WebView(); val lostView = WebView(); val replacement = WebView()
        val pending = CompletableFuture<Void>()
        val a = gate.open(oldView, binding)
        assertTrue(gate.attachAsyncResource(oldView, binding, a, { true }) { pending })
        val b = gate.open(lostView, binding)
        assertTrue(session.attach(gate, lostView, b))
        val c = gate.open(replacement, binding)
        // Deterministically model the weak view disappearing after its document was replaced.
        val contextsField = session.javaClass.getDeclaredField("contexts").apply { isAccessible = true }
        val contexts = contextsField.get(session) as Map<*, *>
        val bound = checkNotNull(contexts[gate])
        val viewField = bound.javaClass.getDeclaredField("view").apply { isAccessible = true }
        (viewField.get(bound) as java.lang.ref.WeakReference<*>).clear()
        val retirement = session.invalidateBoundContextsAsync().toCompletableFuture()
        assertFalse("lost weak view must not hide old cleanup", retirement.isDone)
        assertTrue("stale document must not retire its replacement", gate.isTrusted(replacement, binding.origin, true, binding, c))
        pending.completeExceptionally(IllegalStateException("synthetic old cleanup failure"))
        try { retirement.get(5, TimeUnit.SECONDS); fail("old failure was hidden") }
        catch (expected: java.util.concurrent.ExecutionException) { assertNotNull(expected.cause) }
        assertTrue(session.hadCancellationFailure())
        assertTrue(gate.isTrusted(replacement, binding.origin, true, binding, c))
    }

    @Test fun failedSecondSseAttachmentKeepsOriginalIngressInSession() {
        val d = Document(verified(), OkHttpClient(), enableSse = true)
        val rogueFrozen = AtomicInteger(); val start = CountDownLatch(1); val done = CountDownLatch(1)
        val failure = java.util.concurrent.atomic.AtomicReference<Throwable>()
        val rogueHost = object : BotNativeWorkspaceIngressCandidate.Host by d.host {
            override fun freezeIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source) { rogueFrozen.incrementAndGet() }
        }
        val rogue = BotNativeWorkspaceIngressCandidate(d.source, rogueHost, decode, time, time, sharedLifecycle = d.life)
        try {
            val attempt = Thread {
                try {
                    check(start.await(5, TimeUnit.SECONDS))
                    d.dispatcher.callbackForIngress(d.view, d.gate, d.context, 1, d.life, rogue, { 1 }, { binding }, dispatch, enableSseCandidate = true)
                } catch (error: Throwable) { failure.set(error) } finally { done.countDown() }
            }
            attempt.start(); start.countDown(); assertTrue(done.await(5, TimeUnit.SECONDS)); attempt.join()
            assertNotNull("second resource attachment must fail", failure.get())
            d.session.markEnded()
            d.session.invalidateBoundContextsAsync().toCompletableFuture().get(5, TimeUnit.SECONDS)
            d.drainUi()
            assertEquals("original ingress must receive retirement", 1, d.frozen.get())
            assertEquals("failed attachment must not replace original ingress", 0, rogueFrozen.get())
        } finally { start.countDown(); d.close() }
    }

    @Test fun retirementWaitsForRejectedSseCandidateCleanup() = checkRejectedSseCleanup(false)

    @Test fun retirementReportsRejectedSseCandidateCleanupFailure() = checkRejectedSseCleanup(true)

    private fun checkRejectedSseCleanup(failClose: Boolean) {
        val d = Document(verified(), OkHttpClient(), enableSse = true)
        val pool = BotNativeWorkspaceCleanupExecutor(1, 1)
        val entered = CountDownLatch(1); val release = CountDownLatch(1); val returned = CountDownLatch(1)
        val held = mutableListOf<BotNativeWorkspaceCleanupExecutor.Reservation>()
        val blocker = checkNotNull(pool.reserve()).submit { entered.countDown(); check(release.await(10, TimeUnit.SECONDS)) }
        try {
            assertTrue(entered.await(5, TimeUnit.SECONDS))
            try {
                d.dispatcher.callbackForIngress(d.view, d.gate, d.context, 1, d.life, d.ingress, { 1 }, { binding }, dispatch,
                    enableSseCandidate = true, sseCleanupForTest = pool,
                    beforeSseDocumentCloseForTest = { if (failClose) throw IllegalStateException("synthetic candidate close failure") })
                fail("second attachment must fail")
            } catch (expected: IllegalArgumentException) { assertTrue(expected.message!!.contains("attachment")) }
            assertNull("rejected candidate retains cleanup capacity", pool.reserve())
            val stage = java.util.concurrent.atomic.AtomicReference<java.util.concurrent.CompletionStage<Void>>()
            d.session.markEnded()
            val caller = Thread { stage.set(d.session.invalidateBoundContextsAsync()); returned.countDown() }; caller.start()
            assertTrue("retirement must return promptly", returned.await(1, TimeUnit.SECONDS)); caller.join(5000)
            d.gate.invalidate().toCompletableFuture().get(5, TimeUnit.SECONDS)
            try { stage.get().toCompletableFuture().get(250, TimeUnit.MILLISECONDS); fail("retirement must join rejected candidate") }
            catch (expected: java.util.concurrent.TimeoutException) { }
            release.countDown(); blocker.toCompletableFuture().get(5, TimeUnit.SECONDS)
            if (failClose) {
                try { stage.get().toCompletableFuture().get(5, TimeUnit.SECONDS); fail("cleanup failure falsely succeeded") }
                catch (expected: java.util.concurrent.ExecutionException) { assertNotNull(expected.cause) }
                assertTrue(d.session.hadCancellationFailure())
            } else stage.get().toCompletableFuture().get(5, TimeUnit.SECONDS)
            repeat(2) { held.add(checkNotNull(pool.reserve())) }; assertNull(pool.reserve())
        } finally { release.countDown(); held.forEach { it.close() }; d.close() }
    }

    @Test fun retirementDuringCandidateConstructionWaitsForItsRejectedCleanup() {
        val d = Document(verified(), OkHttpClient())
        val pool = BotNativeWorkspaceCleanupExecutor(1, 1)
        val constructed = CountDownLatch(1); val continueAttach = CountDownLatch(1)
        val cleanupEntered = CountDownLatch(1); val finishCleanup = CountDownLatch(1); val returned = CountDownLatch(1)
        val error = java.util.concurrent.atomic.AtomicReference<Throwable>()
        try {
            val worker = Thread {
                try {
                    d.dispatcher.callbackForIngress(d.view, d.gate, d.context, 1, d.life, d.ingress, { 1 }, { binding }, dispatch,
                        enableSseCandidate = true, sseCleanupForTest = pool,
                        afterSseCandidateForTest = { constructed.countDown(); check(continueAttach.await(5, TimeUnit.SECONDS)) },
                        beforeSseDocumentCloseForTest = { cleanupEntered.countDown(); check(finishCleanup.await(5, TimeUnit.SECONDS)) })
                } catch (failure: Throwable) { error.set(failure) } finally { returned.countDown() }
            }
            worker.start(); assertTrue(constructed.await(5, TimeUnit.SECONDS))
            d.session.markEnded()
            val retirement = d.session.invalidateBoundContextsAsync().toCompletableFuture()
            assertSame("repeat retirement joins the same work", retirement, d.session.invalidateBoundContextsAsync().toCompletableFuture())
            assertFalse("construction must remain tracked", retirement.isDone)
            continueAttach.countDown(); assertTrue(returned.await(5, TimeUnit.SECONDS)); worker.join(5000)
            assertTrue(error.get() is IllegalArgumentException)
            assertTrue(cleanupEntered.await(5, TimeUnit.SECONDS)); assertFalse("cleanup must remain tracked", retirement.isDone)
            val held = checkNotNull(pool.reserve()); assertNull("cleanup retains its capacity", pool.reserve()); held.close()
            finishCleanup.countDown(); retirement.get(5, TimeUnit.SECONDS)
            val first = checkNotNull(pool.reserve()); val second = checkNotNull(pool.reserve()); assertNull(pool.reserve())
            first.close(); second.close()
        } finally { continueAttach.countDown(); finishCleanup.countDown(); d.close() }
    }

    @Test fun completedRejectedCleanupFailureRemainsVisibleToLaterRetirement() {
        val d = Document(verified(), OkHttpClient(), enableSse = true)
        val pool = BotNativeWorkspaceCleanupExecutor(1, 1)
        try {
            try {
                d.dispatcher.callbackForIngress(d.view, d.gate, d.context, 1, d.life, d.ingress, { 1 }, { binding }, dispatch,
                    enableSseCandidate = true, sseCleanupForTest = pool,
                    beforeSseDocumentCloseForTest = { throw IllegalStateException("synthetic cleanup failure") })
                fail("attachment should fail")
            } catch (expected: IllegalArgumentException) { assertTrue(expected.message!!.contains("attachment")) }
            until("cleanup failure was not recorded") { d.session.hadCancellationFailure() }
            val retirement = d.session.invalidateBoundContextsAsync().toCompletableFuture()
            try { retirement.get(5, TimeUnit.SECONDS); fail("earlier failure falsely succeeded") }
            catch (expected: java.util.concurrent.ExecutionException) { assertNotNull(expected.cause) }
            assertSame(retirement, d.session.invalidateBoundContextsAsync().toCompletableFuture())
        } finally { d.close() }
    }

    @Test fun pendingAttachmentTrackingIsBoundedAndReleasesAdmission() {
        val session = verified()
        val tickets = List(34) { checkNotNull(session.beginSseAttachment()) }
        assertNull(session.beginSseAttachment())
        session.finishSseAttachment(tickets.first(), CompletableFuture.completedFuture(null))
        val replacement = checkNotNull(session.beginSseAttachment()); assertNull(session.beginSseAttachment())
        val retirement = session.invalidateBoundContextsAsync().toCompletableFuture()
        assertFalse(retirement.isDone); assertNull(session.beginSseAttachment())
        (tickets.drop(1) + replacement).forEach { session.finishSseAttachment(it, CompletableFuture.completedFuture(null)) }
        retirement.get(5, TimeUnit.SECONDS)
    }

    @Test fun adapterTimeoutWireCancelTargetsOneRealCallAndLeavesOtherLive() {
        val entered = CountDownLatch(1); val release = CountDownLatch(1); val finished = CountDownLatch(1)
        val stopped = AtomicInteger(); val client = OkHttpClient.Builder().addInterceptor { chain ->
            if (chain.request().url.encodedPath == "/api/bots") {
                entered.countDown()
                try {
                    check(release.await(5, TimeUnit.SECONDS))
                    if (chain.call().isCanceled()) { stopped.incrementAndGet(); throw IOException("synthetic cancel") }
                    response(chain)
                } finally { finished.countDown() }
            } else response(chain)
        }.build()
        val d = Document(verified(), client)
        try {
            d.post("a", "request", request("/api/bots")); d.deliver(); dispatch.runOne(); assertTrue(entered.await(5, TimeUnit.SECONDS))
            d.post("b", "request", request("/api/health")); d.deliver(); dispatch.runOne()
            until("other response") { d.response("b") != null }
            // The separately tested pinned IIFE emits this cancel when its request deadline fires.
            time.advance(BotNativeWorkspaceIngressCandidate.TIMEOUT_NANOS)
            d.post("cancel-a", "cancel", cancel("a")); d.deliver(); Handler.drain()
            assertEquals("CANCELLED", d.response("a")!!["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
            assertTrue(d.response("cancel-a")!!["result"]!!.jsonObject["cancelled"]!!.jsonPrimitive.boolean)
            release.countDown(); assertTrue(finished.await(5, TimeUnit.SECONDS)); assertEquals(1, stopped.get())
            assertEquals(200, d.response("b")!!["result"]!!.jsonObject["status"]!!.jsonPrimitive.int)
            assertFalse(d.replies.toString().contains(bearer)); assertFalse(d.replies.toString().contains(binding.sessionId))
        } finally { release.countDown(); d.close() }
    }

    @Test fun queuedTargetAndCancelRemainFifoAcrossDocumentHandoff() {
        val calls = AtomicInteger(); val client = OkHttpClient.Builder().addInterceptor { chain -> calls.incrementAndGet(); response(chain) }.build()
        val d = Document(verified(), client)
        try {
            d.post("target", "request", request("/api/bots")); d.post("cancel", "cancel", cancel("target"))
            assertEquals(1, decode.count()); decode.runOne(); d.drainUi(); Handler.drain(); dispatch.drain(); Handler.drain()
            assertEquals("CANCELLED", d.response("target")!!["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
            assertTrue(d.response("cancel")!!["result"]!!.jsonObject["cancelled"]!!.jsonPrimitive.boolean)
            assertEquals(0, calls.get()); assertEquals(0, time.outstanding())
        } finally { d.close() }
    }

    @Test fun eightRequestsFourControlsAndReservedCancelUseRealGate() {
        val client = OkHttpClient.Builder().addInterceptor { chain -> response(chain) }.build(); val d = Document(verified(), client)
        try {
            repeat(8) { d.post("r$it", "request", request("/api/bots")); d.deliver() }
            repeat(4) { d.post("c$it", "events.close"); d.deliver() }
            d.post("r-over", "request", request("/api/bots")); d.deliver()
            d.post("c-over", "events.close"); d.deliver()
            assertEquals("BUSY", d.response("r-over")!!["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
            assertEquals("BUSY", d.response("c-over")!!["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
            d.post("cancel-c0", "cancel", cancel("c0")); d.deliver(); Handler.drain()
            assertFalse(d.response("cancel-c0")!!["result"]!!.jsonObject["cancelled"]!!.jsonPrimitive.boolean)
            d.post("cancel-r0", "cancel", cancel("r0")); d.deliver(); Handler.drain()
            assertTrue(d.response("cancel-r0")!!["result"]!!.jsonObject["cancelled"]!!.jsonPrimitive.boolean)
            assertEquals("CANCELLED", d.response("r0")!!["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
        } finally { d.close() }
    }

    @Test fun cancelledTicketRetainsIdUntilTerminalAndOldHttpCompletionCannotSettleReuse() {
        val entered = CountDownLatch(1); val release = CountDownLatch(1); val oldFinished = CountDownLatch(1)
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            if (chain.request().url.encodedPath == "/api/bots") {
                entered.countDown()
                try { check(release.await(5, TimeUnit.SECONDS)); throw IOException("old call completed late") }
                finally { oldFinished.countDown() }
            } else response(chain)
        }.build()
        val d = Document(verified(), client)
        try {
            d.post("same", "request", request("/api/bots")); d.deliver(); dispatch.runOne()
            assertTrue(entered.await(5, TimeUnit.SECONDS))
            d.post("cancel", "cancel", cancel("same")); d.deliver()
            val before = dispatch.count()
            d.post("same", "request", request("/api/health")); d.deliver()
            assertEquals("duplicate must not get a second ticket before CANCELLED", before, dispatch.count())
            Handler.drain()
            assertEquals("CANCELLED", d.response("same")!!["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
            d.post("same", "request", request("/api/health")); d.deliver(); dispatch.runOne()
            until("reused request response") { d.replies.count { it["id"]!!.jsonPrimitive.content == "same" } == 2 }
            release.countDown(); assertTrue(oldFinished.await(5, TimeUnit.SECONDS))
            until("old callback did not finish") { d.runningCalls() == 0 }; Handler.drain()
            val same = d.replies.filter { it["id"]!!.jsonPrimitive.content == "same" }
            assertEquals(2, same.size); assertEquals(200, same.last()["result"]!!.jsonObject["status"]!!.jsonPrimitive.int)
        } finally { release.countDown(); d.close() }
    }

    @Test fun timeoutDuringDocumentHandoffAndOverflowBeforeStartPreventNetwork() {
        val calls = AtomicInteger(); val client = OkHttpClient.Builder().addInterceptor { chain -> calls.incrementAndGet(); response(chain) }.build()
        val d = Document(verified(), client)
        try {
            assertEquals(BotNativeWorkspaceIngressCandidate.Result.UNAUTHORIZED,
                d.ingress.accept(d.source.copy(mainFrame = false)) { fail("untrusted payload read"); null })
            d.post("queued", "request", request("/api/bots")); decode.runOne()
            time.advance(BotNativeWorkspaceIngressCandidate.TIMEOUT_NANOS); d.drainUi(); dispatch.drain(); Handler.drain()
            assertEquals(0, calls.get()); assertEquals(1, d.frozen.get()); assertEquals(0, time.outstanding())
        } finally { d.close() }
        val fresh = Document(verified(), client)
        try {
            fresh.post("prepared", "request", request("/api/bots")); fresh.deliver()
            repeat(12) { fresh.post("fill$it", "request", request("/api/bots")) }
            assertEquals(BotNativeWorkspaceIngressCandidate.Result.RETIRED, fresh.post("over", "request", request("/api/bots")))
            dispatch.drain(); decode.drain(); fresh.drainUi(); Handler.drain()
            assertEquals(0, calls.get()); assertEquals(1, fresh.frozen.get())
        } finally { fresh.close() }
    }

    @Test fun stoppedIngressGuardBlocksAlreadyQueuedDispatcherEvenBeforeGateRetires() {
        val calls = AtomicInteger(); val client = OkHttpClient.Builder().addInterceptor { chain -> calls.incrementAndGet(); response(chain) }.build()
        val session = verified(); val old = Document(session, client)
        try {
            old.post("queued", "request", request("/api/bots")); old.deliver()
            old.ingress.invalidate()
            assertTrue("the guard, not prior gate retirement, must prevent start", old.gate.isTrusted(old.view, binding.origin, true, binding, old.context))
            dispatch.runOne(); Handler.drain(); assertEquals(0, calls.get())
            val fresh = Document(session, client)
            try {
                fresh.post("fresh", "request", request("/api/health")); fresh.deliver(); dispatch.runOne()
                until("fresh response") { fresh.response("fresh") != null }; assertEquals(1, calls.get())
            } finally { fresh.close() }
        } finally { old.close() }
    }

    @Test fun cancelAfterRealPrepareBeforeStartPreventsEnqueue() {
        val entered = CountDownLatch(1); val release = CountDownLatch(1); val calls = AtomicInteger()
        val client = OkHttpClient.Builder().addInterceptor { chain -> calls.incrementAndGet(); response(chain) }.build()
        val d = Document(verified(), client) { entered.countDown(); check(release.await(5, TimeUnit.SECONDS)) }
        d.post("target", "request", request("/api/bots")); d.deliver()
        val preparing = Thread { dispatch.runOne() }; preparing.start()
        assertTrue(entered.await(5, TimeUnit.SECONDS))
        try {
            d.post("cancel", "cancel", cancel("target")); d.deliver(); Handler.drain()
            assertNull(d.response("target")); assertNull(d.response("cancel"))
        } finally { release.countDown(); preparing.join(5000) }
        try {
            assertFalse(preparing.isAlive); Handler.drain(); assertEquals(0, calls.get())
            assertEquals("CANCELLED", d.response("target")!!["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
            assertTrue(d.response("cancel")!!["result"]!!.jsonObject["cancelled"]!!.jsonPrimitive.boolean)
            d.post("positive", "request", request("/api/health")); d.deliver(); dispatch.runOne()
            until("positive response") { d.response("positive") != null }; assertEquals(1, calls.get())
        } finally { d.close() }
    }

    @Test fun overflowFreezeWaitsForPreviouslyCancelledPreparationToExit() {
        val entered = CountDownLatch(1); val release = CountDownLatch(1); val calls = AtomicInteger()
        val client = OkHttpClient.Builder().addInterceptor { chain -> calls.incrementAndGet(); response(chain) }.build()
        val d = Document(verified(), client) { entered.countDown(); check(release.await(5, TimeUnit.SECONDS)) }
        d.post("target", "request", request("/api/bots")); d.deliver()
        val preparing = Thread { dispatch.runOne() }; preparing.start()
        assertTrue(entered.await(5, TimeUnit.SECONDS))
        try {
            d.post("cancel", "cancel", cancel("target")); d.deliver(); Handler.drain()
            assertNull(d.response("target")); assertNull(d.response("cancel"))
            repeat(12) { d.post("fill$it", "request", request("/api/bots")) }
            assertEquals(BotNativeWorkspaceIngressCandidate.Result.RETIRED, d.post("overflow", "request", request("/api/bots")))
            d.drainUi(); assertEquals(0, d.frozen.get()); assertEquals(listOf("gate-stop"), d.events.filter { it == "gate-stop" || it == "cancel-returned" || it == "freeze" })
            release.countDown(); preparing.join(5000)
            d.drainUi(); decode.drain(); Handler.drain()
            assertFalse(preparing.isAlive); assertEquals(0, calls.get()); assertEquals(1, d.frozen.get())
            assertEquals(listOf("gate-stop", "cancel-returned", "freeze"), d.events.filter { it == "gate-stop" || it == "cancel-returned" || it == "freeze" })
        } finally { release.countDown(); preparing.join(5000); decode.drain(); d.close() }
    }

    @Test fun rejectedDocumentHandoffRetiresWithoutStartingOrLeakingReservation() {
        val calls = AtomicInteger(); val client = OkHttpClient.Builder().addInterceptor { chain -> calls.incrementAndGet(); response(chain) }.build()
        val d = Document(verified(), client)
        try {
            d.rejectHandoff = true
            d.post("rejected", "request", request("/api/bots")); decode.runOne(); d.drainUi(); dispatch.drain(); Handler.drain()
            assertEquals(0, calls.get()); assertEquals(0, time.outstanding()); assertEquals(1, d.frozen.get())
            assertEquals(listOf("gate-stop", "cancel-returned", "freeze"), d.events.toList())
        } finally { d.close() }
    }

    @Test fun oldQueuedFreezeDoesNotTouchReplacementDocument() {
        val client = OkHttpClient.Builder().addInterceptor { chain -> response(chain) }.build()
        val session = verified(); val old = Document(session, client)
        try {
            repeat(12) { old.post("p$it", "request", request("/api/bots")) }
            assertEquals(BotNativeWorkspaceIngressCandidate.Result.RETIRED, old.post("over", "request", request("/api/bots")))
            old.current = false
            val replacement = Document(session, client)
            try {
                old.drainUi(); decode.drain(); old.drainUi()
                assertEquals(0, old.frozen.get()); assertEquals(0, replacement.frozen.get())
                replacement.post("new", "request", request("/api/health")); replacement.deliver(); dispatch.runOne()
                until("replacement request") { replacement.response("new") != null }
                assertEquals(200, replacement.response("new")!!["result"]!!.jsonObject["status"]!!.jsonPrimitive.int)
            } finally { replacement.close() }
        } finally { old.close() }
    }

    @Test fun real401RetiresAndFreezesBothModeledDocuments() {
        val entered = CountDownLatch(1); val release = CountDownLatch(1); val finished = CountDownLatch(1); val stopped = AtomicInteger()
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            when (chain.request().url.encodedPath) {
                "/api/bots" -> {
                    entered.countDown()
                    try { check(release.await(5, TimeUnit.SECONDS)); if (chain.call().isCanceled()) { stopped.incrementAndGet(); throw IOException("cancelled") }; response(chain) }
                    finally { finished.countDown() }
                }
                "/api/edition" -> response(chain, 401)
                else -> error("unexpected path")
            }
        }.build()
        val session = verified(); val a = Document(session, client); val b = Document(session, client)
        try {
            a.post("pending", "request", request("/api/bots")); a.deliver(); dispatch.runOne(); assertTrue(entered.await(5, TimeUnit.SECONDS))
            b.post("expired", "request", request("/api/edition")); b.deliver(); dispatch.runOne()
            until("401 terminal and frozen contexts") { a.drainUi(); b.drainUi(); b.response("expired") != null && a.frozen.get() == 1 && b.frozen.get() == 1 }
            val error = b.response("expired")!!["error"]!!.jsonObject
            assertEquals("SESSION_ENDED", error["code"]!!.jsonPrimitive.content); assertEquals(401, error["httpStatus"]!!.jsonPrimitive.int)
            assertTrue(b.events.toList().indexOf("reply:expired") < b.events.toList().indexOf("freeze"))
            assertFalse(b.replies.toString().contains(bearer)); assertFalse(b.replies.toString().contains(binding.sessionId))
            assertFalse(session.isActive()); release.countDown(); assertTrue(finished.await(5, TimeUnit.SECONDS)); assertEquals(1, stopped.get())
            assertEquals(BotNativeWorkspaceIngressCandidate.Result.UNAUTHORIZED, a.post("late", "request", request("/api/bots")))
        } finally { release.countDown(); a.close(); b.close() }
    }

    @Test fun rejected401TerminalScheduleStillFreezesAndRecordsFailure() {
        val client = OkHttpClient.Builder().addInterceptor { chain -> response(chain, 401) }.build()
        val session = verified(); val d = Document(session, client)
        try {
            d.post("expired", "request", request("/api/edition")); d.deliver()
            Handler.rejectNext.set(true); dispatch.runOne()
            until("freeze after terminal post rejection") { d.drainUi(); d.frozen.get() == 1 }
            assertFalse(session.isActive()); assertTrue(session.hadTerminalScheduleFailure())
            assertNull(d.response("expired"))
        } finally { Handler.rejectNext.set(false); d.close() }
    }

    @Test fun real403KeepsIntegratedSessionUsable() {
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            response(chain, if (chain.request().url.encodedPath == "/api/edition") 403 else 200)
        }.build()
        val session = verified(); val d = Document(session, client)
        try {
            d.post("forbidden", "request", request("/api/edition")); d.deliver(); dispatch.runOne()
            until("403 response") { d.response("forbidden") != null }
            assertEquals(403, d.response("forbidden")!!["result"]!!.jsonObject["status"]!!.jsonPrimitive.int)
            assertTrue(session.isActive()); assertEquals(0, d.frozen.get())
            d.post("after", "request", request("/api/bots")); d.deliver(); dispatch.runOne()
            until("request after 403") { d.response("after") != null }
            assertEquals(200, d.response("after")!!["result"]!!.jsonObject["status"]!!.jsonPrimitive.int)
        } finally { d.close() }
    }

    @Test fun mismatchedGateOrDifferentLifecycleCannotConstructTheBridge() {
        val calls = AtomicInteger(); val client = OkHttpClient.Builder().addInterceptor { chain -> calls.incrementAndGet(); response(chain) }.build()
        val session = verified(); val d = Document(session, client)
        try {
            val otherLife = session.lifecycleCandidate(d.identity) { time.nowNanos() }
            try {
                d.dispatcher.callbackForIngress(d.view, d.gate, d.context, 1, otherLife, d.ingress, { 1 }, { binding }, dispatch)
                fail("different lifecycle must not be accepted")
            } catch (_: IllegalArgumentException) { }
            try {
                d.dispatcher.callback(d.view, d.gate, d.context, 1, { 1 }, { binding }, dispatch)
                fail("legacy callback must not bypass the shared lifecycle")
            } catch (_: IllegalArgumentException) { }
            val otherGate = BotNativeWorkspaceGate(); val otherContext = otherGate.open(d.view, binding)
            try {
                d.dispatcher.callbackForIngress(d.view, otherGate, otherContext, 1, d.life, d.ingress, { 1 }, { binding }, dispatch)
                fail("gate without the session boundary must not be accepted")
            } catch (_: IllegalArgumentException) { }
            otherGate.invalidate(); assertEquals(0, calls.get())
        } finally { d.close() }
    }

    private fun eventBody(pipe: Pipe, closed: AtomicInteger) = object : ResponseBody() {
        private val source = object : ForwardingSource(pipe.source) {
            override fun close() { closed.incrementAndGet(); super.close() }
        }.buffer()
        override fun contentType(): MediaType? = null
        override fun contentLength() = -1L
        override fun source(): BufferedSource = source
    }
    private fun eventClient(pipe: Pipe, closed: AtomicInteger) = OkHttpClient.Builder().addInterceptor { chain ->
        Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(200).message("synthetic")
            .header("Content-Type", "text/event-stream").body(eventBody(pipe, closed)).build()
    }.build()
    private fun eventOpenArgs() = buildJsonObject { put("path", "/api/events?screens=off&frames=thread&window=1") }
    private fun eventReadArgs(stream: String) = buildJsonObject { put("stream", stream); put("maxBytes", 64); put("waitMs", 1000) }
    @Test fun sse401ReturnsAllExhaustedCleanupCapacityOnlyAfterResponseClose() {
        val pool = BotNativeWorkspaceCleanupExecutor(1, 1)
        repeat(3) {
            val entered = CountDownLatch(1); val release = CountDownLatch(1)
            val client = OkHttpClient.Builder().addInterceptor { chain ->
                val body = object : ResponseBody() {
                    val input = object : ForwardingSource(Buffer()) {
                        override fun close() {
                            entered.countDown(); check(release.await(5, TimeUnit.SECONDS)); super.close()
                        }
                    }.buffer()
                    override fun contentType(): MediaType? = null
                    override fun contentLength() = -1L
                    override fun source(): BufferedSource = input
                }
                Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(401)
                    .message("synthetic").body(body).build()
            }.build()
            val d = Document(verified(), client, enableSse = true, sseCleanup = pool)
            val held = mutableListOf<BotNativeWorkspaceCleanupExecutor.Reservation>()
            try {
                d.post("open", "events.open", eventOpenArgs()); d.deliver(); dispatch.runOne()
                assertTrue(entered.await(5, TimeUnit.SECONDS))
                assertNull("document and operation exhaust the pool", pool.reserve())
                Handler.drain(); assertNull("401 cannot settle before response close", d.response("open"))
                release.countDown()
                until("401 did not settle") { d.drainUi(); d.response("open") != null }
                assertEquals("SESSION_ENDED", d.response("open")!!["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
                assertEquals(1, d.replies.count { it["id"]!!.jsonPrimitive.content == "open" })
                d.session.invalidateBoundContextsAsync().toCompletableFuture().get(5, TimeUnit.SECONDS)
                repeat(2) { held.add(checkNotNull(pool.reserve()) { "401 leaked cleanup capacity" }) }
                assertNull(pool.reserve())
            } finally {
                release.countDown(); held.forEach { it.close() }; d.close()
                client.dispatcher.executorService.shutdown(); client.connectionPool.evictAll()
            }
        }
    }

    @Test fun cancelledSseOpenIgnoresLate401AndRepeatedCancelDoesNotDoubleRelease() {
        val pool = BotNativeWorkspaceCleanupExecutor(1, 1)
        val entered = CountDownLatch(1); val release = CountDownLatch(1)
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            entered.countDown(); check(release.await(5, TimeUnit.SECONDS)); response(chain, 401)
        }.build()
        val d = Document(verified(), client, enableSse = true, sseCleanup = pool)
        val held = mutableListOf<BotNativeWorkspaceCleanupExecutor.Reservation>()
        try {
            d.post("open", "events.open", eventOpenArgs()); d.deliver(); dispatch.runOne()
            assertTrue(entered.await(5, TimeUnit.SECONDS)); assertNull(pool.reserve())
            d.post("cancel1", "cancel", cancel("open")); d.deliver()
            d.post("cancel2", "cancel", cancel("open")); d.deliver()
            Handler.drain()
            assertNull("first cancel waits for actual open completion", d.response("cancel1"))
            assertFalse(d.response("cancel2")!!["result"]!!.jsonObject["cancelled"]!!.jsonPrimitive.boolean)
            release.countDown()
            until("cancel did not settle") { d.response("open") != null && d.response("cancel1") != null }
            assertEquals("CANCELLED", d.response("open")!!["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
            assertTrue(d.response("cancel1")!!["result"]!!.jsonObject["cancelled"]!!.jsonPrimitive.boolean)
            assertTrue("late 401 must not end the session", d.session.isActive())
            assertEquals(1, d.replies.count { it["id"]!!.jsonPrimitive.content == "open" })
            held.add(checkNotNull(pool.reserve())); assertNull("document owns the other permit", pool.reserve())
            held.removeAt(0).close()
            d.session.invalidateBoundContextsAsync().toCompletableFuture().get(5, TimeUnit.SECONDS)
            repeat(2) { held.add(checkNotNull(pool.reserve())) }; assertNull(pool.reserve())
        } finally {
            release.countDown(); held.forEach { it.close() }; d.close()
            client.dispatcher.executorService.shutdown(); client.connectionPool.evictAll()
        }
    }

    @Test fun sse401ResponseCloseFailureRemainsVisibleToSessionRetirement() {
        val pool = BotNativeWorkspaceCleanupExecutor(1, 1)
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            val body = object : ResponseBody() {
                val input = object : ForwardingSource(Buffer()) {
                    override fun close() { throw IOException("synthetic response close failure") }
                }.buffer()
                override fun contentType(): MediaType? = null
                override fun contentLength() = -1L
                override fun source(): BufferedSource = input
            }
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(401)
                .message("synthetic").body(body).build()
        }.build()
        val d = Document(verified(), client, enableSse = true, sseCleanup = pool)
        val held = mutableListOf<BotNativeWorkspaceCleanupExecutor.Reservation>()
        try {
            d.post("open", "events.open", eventOpenArgs()); d.deliver(); dispatch.runOne()
            until("401 terminal was not delivered") { d.response("open") != null }
            assertEquals("SESSION_ENDED", d.response("open")!!["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
            try {
                d.session.invalidateBoundContextsAsync().toCompletableFuture().get(5, TimeUnit.SECONDS)
                fail("failed response cleanup must not report successful retirement")
            } catch (expected: java.util.concurrent.ExecutionException) { assertNotNull(expected.cause) }
            assertTrue(d.session.hadCancellationFailure())
            repeat(2) { held.add(checkNotNull(pool.reserve())) }; assertNull(pool.reserve())
        } finally {
            held.forEach { it.close() }; runCatching { d.close() }
            client.dispatcher.executorService.shutdown(); client.connectionPool.evictAll()
        }
    }

    private fun eventOpen(d: Document): String {
        d.post("open", "events.open", eventOpenArgs()); d.deliver(); dispatch.runOne()
        until("missing synthetic SSE open") { d.response("open") != null }
        return d.response("open")!!["result"]!!.jsonObject["stream"]!!.jsonPrimitive.content
    }
    private fun waitForQueuedReply() {
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
        while (Handler.pending() == 0 && System.nanoTime() < deadline) Thread.sleep(5)
        assertTrue("reply was not queued", Handler.pending() > 0)
    }
    private fun writeEvent(pipe: Pipe, value: String) {
        val bytes = value.toByteArray(); pipe.sink.write(Buffer().write(bytes), bytes.size.toLong())
    }

    @Test fun integratedSseOpenAndReadPreserveConsecutiveSequenceOnDelivery() {
        val pipe = Pipe(8192); val closed = AtomicInteger(); val d = Document(verified(), eventClient(pipe, closed), enableSse = true)
        try {
            val stream = eventOpen(d)
            writeEvent(pipe, "data: one\n\n")
            d.post("r1", "events.read", eventReadArgs(stream)); d.deliver(); dispatch.runOne()
            until("missing first read") { d.response("r1") != null }
            assertEquals(0L, d.response("r1")!!["result"]!!.jsonObject["sequence"]!!.jsonPrimitive.long)
            writeEvent(pipe, "data: two\n\n")
            d.post("r2", "events.read", eventReadArgs(stream)); d.deliver(); dispatch.runOne()
            until("missing second read") { d.response("r2") != null }
            assertEquals(1L, d.response("r2")!!["result"]!!.jsonObject["sequence"]!!.jsonPrimitive.long)
        } finally { d.close(); pipe.cancel() }
        assertTrue(closed.get() > 0)
    }

    @Test fun cancelledConsumedReadClosesStreamBeforeAnyFurtherRead() {
        val pipe = Pipe(8192); val closed = AtomicInteger(); val d = Document(verified(), eventClient(pipe, closed), enableSse = true)
        try {
            val stream = eventOpen(d); writeEvent(pipe, "data: one\n\n")
            d.post("read", "events.read", eventReadArgs(stream)); d.deliver(); dispatch.runOne(); waitForQueuedReply()
            d.post("cancel-read", "cancel", cancel("read")); d.deliver(); Handler.drain()
            until("missing cancellation replies") { d.response("read") != null && d.response("cancel-read") != null }
            assertEquals("CANCELLED", d.response("read")!!["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
            assertTrue(d.response("cancel-read")!!["result"]!!.jsonObject["cancelled"]!!.jsonPrimitive.boolean)
            d.post("after", "events.read", eventReadArgs(stream)); d.deliver(); dispatch.runOne()
            until("missing read after cancel") { d.response("after") != null }
            assertEquals("INVALID_REQUEST", d.response("after")!!["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
            assertTrue(closed.get() > 0)
        } finally { d.close(); pipe.cancel() }
    }

    @Test fun failedReadDeliveryClosesConsumedStream() {
        val pipe = Pipe(8192); val closed = AtomicInteger(); val d = Document(verified(), eventClient(pipe, closed), enableSse = true)
        try {
            val stream = eventOpen(d); writeEvent(pipe, "data: one\n\n")
            d.failReplyId = "read"
            d.post("read", "events.read", eventReadArgs(stream)); d.deliver(); dispatch.runOne(); waitForQueuedReply(); Handler.drain()
            assertNull(d.response("read")); until("failed delivery did not close SSE") { closed.get() > 0 }
            d.post("after", "events.read", eventReadArgs(stream)); d.deliver(); dispatch.runOne()
            until("missing read after rejected delivery") { d.response("after") != null }
            assertEquals("INVALID_REQUEST", d.response("after")!!["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
        } finally { d.close(); pipe.cancel() }
    }

    @Test fun anotherContext401ClosesAnAlreadyDeliveredSseStream() {
        val pipe = Pipe(8192); val closed = AtomicInteger(); val calls = AtomicInteger()
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            val status = if (calls.getAndIncrement() == 0) 200 else 401
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(status).message("synthetic")
                .header("Content-Type", "text/event-stream").body(if (status == 200) eventBody(pipe, closed) else "synthetic".toResponseBody()).build()
        }.build()
        val session = verified(); val a = Document(session, client, enableSse = true); val b = Document(session, client, enableSse = true)
        try {
            eventOpen(a)
            b.post("unauth", "events.open", eventOpenArgs()); b.deliver(); dispatch.runOne()
            until("missing session terminal") { b.response("unauth") != null }
            assertEquals("SESSION_ENDED", b.response("unauth")!!["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
            assertFalse(session.isActive()); assertTrue(closed.get() > 0)
        } finally { a.close(); b.close(); pipe.cancel() }
    }


    @Test fun cancelledQueuedSseOpenNeverStartsAfterReplacement() {
        val entered = CountDownLatch(1); val release = CountDownLatch(1); val finished = CountDownLatch(1); val first = AtomicBoolean(true)
        val oldWorker = java.util.concurrent.atomic.AtomicReference<Thread>()
        val calls = AtomicInteger(); val pipe = Pipe(8192); val closed = AtomicInteger()
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            calls.incrementAndGet()
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(200).message("synthetic")
                .header("Content-Type", "text/event-stream").body(eventBody(pipe, closed)).build()
        }.build()
        val d = Document(verified(), client, enableSse = true, beforeSseDeferredStart = {
            if (first.compareAndSet(true, false)) { oldWorker.set(Thread.currentThread()); entered.countDown(); check(release.await(5, TimeUnit.SECONDS)) }
        }, afterSseDeferredStart = { if (Thread.currentThread() === oldWorker.get()) finished.countDown() })
        try {
            d.post("old", "events.open", eventOpenArgs()); d.deliver(); dispatch.runOne()
            assertTrue(entered.await(3, TimeUnit.SECONDS))
            d.post("cancel-old", "cancel", cancel("old")); d.deliver(); Handler.drain()
            assertNull(d.response("old"))
            d.post("new", "events.open", eventOpenArgs()); d.deliver(); dispatch.runOne()
            until("missing replacement open") { d.response("new") != null }
            assertTrue(d.response("new")!!["ok"]!!.jsonPrimitive.boolean)
            release.countDown(); assertTrue(finished.await(3, TimeUnit.SECONDS))
            until("cancelled old open did not settle") { d.response("old") != null }
            assertEquals("CANCELLED", d.response("old")!!["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
            assertEquals(1, calls.get())
        } finally { release.countDown(); d.close(); pipe.cancel() }
    }

    @Test fun secondReadIsBusyUntilFirstReplyActuallyDelivered() {
        val pipe = Pipe(8192); val closed = AtomicInteger(); val d = Document(verified(), eventClient(pipe, closed), enableSse = true)
        try {
            val stream = eventOpen(d); writeEvent(pipe, "data: one\n\n")
            d.post("first", "events.read", eventReadArgs(stream)); d.deliver(); dispatch.runOne(); waitForQueuedReply()
            d.post("second", "events.read", eventReadArgs(stream)); d.deliver(); dispatch.runOne()
            val end = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
            while (Handler.pending() < 2 && System.nanoTime() < end) Thread.sleep(5)
            assertTrue(Handler.pending() >= 2)
            Handler.drain()
            assertEquals(0L, d.response("first")!!["result"]!!.jsonObject["sequence"]!!.jsonPrimitive.long)
            assertEquals("BUSY", d.response("second")!!["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
        } finally { d.close(); pipe.cancel() }
    }

    @Test fun navigationAfterReadConsumptionSuppressesReplyAndClosesStream() {
        val pipe = Pipe(8192); val closed = AtomicInteger(); val d = Document(verified(), eventClient(pipe, closed), enableSse = true)
        try {
            val stream = eventOpen(d); writeEvent(pipe, "data: one\n\n")
            d.post("read", "events.read", eventReadArgs(stream)); d.deliver(); dispatch.runOne(); waitForQueuedReply()
            d.ingress.invalidate(); d.gate.invalidate().toCompletableFuture().get(3, TimeUnit.SECONDS); Handler.drain()
            assertNull(d.response("read")); assertTrue(closed.get() > 0)
        } finally { d.close(); pipe.cancel() }
    }


    @Test fun cancellationBeforeReadConsumesPreservesStreamAndSequence() {
        val pipe = Pipe(8192); val closed = AtomicInteger(); val d = Document(verified(), eventClient(pipe, closed), enableSse = true)
        try {
            val stream = eventOpen(d)
            d.post("waiting", "events.read", eventReadArgs(stream)); d.deliver(); dispatch.runOne()
            val end = System.nanoTime() + TimeUnit.SECONDS.toNanos(3)
            fun waiting() = Thread.getAllStackTraces().any { (thread, stack) ->
                thread.name == "workspace-sse-integrated" && thread.state == Thread.State.TIMED_WAITING &&
                    stack.any { it.className.contains("BotNativeWorkspaceEvents") && it.methodName == "read" }
            }
            while (!waiting() && System.nanoTime() < end) Thread.yield()
            assertTrue(waiting())
            d.post("cancel-waiting", "cancel", cancel("waiting")); d.deliver(); Handler.drain()
            until("waiting read cancellation did not settle") { d.response("waiting") != null }
            assertEquals("CANCELLED", d.response("waiting")!!["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
            assertEquals(0, closed.get())
            writeEvent(pipe, "data: one\n\n")
            d.post("after", "events.read", eventReadArgs(stream)); d.deliver(); dispatch.runOne()
            until("missing post-cancellation read") { d.response("after") != null }
            assertEquals(0L, d.response("after")!!["result"]!!.jsonObject["sequence"]!!.jsonPrimitive.long)
        } finally { d.close(); pipe.cancel() }
    }

    @Test fun failedAsyncCancelReplyRetiresIngressAndFreezesAfterCleanup() {
        val entered = CountDownLatch(1); val release = CountDownLatch(1)
        val client = OkHttpClient.Builder().addInterceptor { chain -> response(chain) }.build()
        val d = Document(verified(), client, beforeGateStart = { entered.countDown(); check(release.await(5, TimeUnit.SECONDS)) })
        var worker: Thread? = null
        try {
            assertEquals(BotNativeWorkspaceIngressCandidate.Result.ACCEPTED, d.post("target", "request", request("/api/bots")))
            d.deliver(); worker = Thread { dispatch.runOne() }.also { it.start() }
            assertTrue(entered.await(5, TimeUnit.SECONDS))
            assertEquals(BotNativeWorkspaceIngressCandidate.Result.ACCEPTED, d.post("cancel", "cancel", cancel("target")))
            d.deliver(); Handler.drain(); assertNull(d.response("cancel")); assertNull(d.response("target"))
            Handler.rejectNext.set(true); release.countDown(); worker.join(5000); assertFalse(worker.isAlive)
            until("gate was not retired") { !d.gate.isTrusted(d.view, binding.origin, true, binding, d.context) }
            assertTrue(d.session.hadTerminalScheduleFailure())
            // The host refuses admission once its gate is stopped, before ingress can
            // report RETIRED. Either way the new operation must never be accepted.
            assertEquals(BotNativeWorkspaceIngressCandidate.Result.UNAUTHORIZED, d.post("after", "request", request("/api/bots")))
            until("document was not frozen after cancellation") { d.drainUi(); d.frozen.get() == 1 }
            assertTrue(d.session.isActive())
        } finally { release.countDown(); worker?.join(5000); Handler.rejectNext.set(false); d.close() }
    }

    @Test fun failedReplySchedulingClosesConsumedReadStream() {
        val pipe = Pipe(8192); val closed = AtomicInteger(); val d = Document(verified(), eventClient(pipe, closed), enableSse = true)
        try {
            val stream = eventOpen(d); writeEvent(pipe, "data: one\n\n")
            d.post("read", "events.read", eventReadArgs(stream)); d.deliver()
            Handler.rejectNext.set(true); dispatch.runOne()
            val end = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
            while (closed.get() == 0 && System.nanoTime() < end) Thread.sleep(5)
            assertTrue("failed scheduling did not close the consumed stream", closed.get() > 0)
            assertTrue(d.session.hadTerminalScheduleFailure())
            assertNull(d.response("read"))
            d.post("after", "events.read", eventReadArgs(stream)); d.deliver(); dispatch.runOne()
            until("missing read after rejected scheduling") { d.response("after") != null }
            assertEquals("INVALID_REQUEST", d.response("after")!!["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
        } finally { Handler.rejectNext.set(false); d.close(); pipe.cancel() }
    }


    @Test fun sseRemainsDisabledUnlessExplicitCandidateSwitchIsSet() {
        val calls = AtomicInteger()
        val client = OkHttpClient.Builder().addInterceptor { chain -> calls.incrementAndGet(); response(chain) }.build()
        val d = Document(verified(), client)
        try {
            d.post("open", "events.open", eventOpenArgs()); d.deliver(); dispatch.runOne()
            until("missing disabled SSE response") { d.response("open") != null }
            assertEquals("UNSUPPORTED_OPERATION", d.response("open")!!["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
            assertEquals(0, calls.get())
        } finally { d.close() }
    }

    @Test fun integratedCloseReleasesTheCurrentStream() {
        val pipe = Pipe(8192); val closed = AtomicInteger(); val d = Document(verified(), eventClient(pipe, closed), enableSse = true)
        try {
            val stream = eventOpen(d)
            d.post("close", "events.close", buildJsonObject { put("stream", stream) }); d.deliver(); dispatch.runOne()
            until("missing close reply") { d.response("close") != null }
            assertTrue(d.response("close")!!["result"]!!.jsonObject["closed"]!!.jsonPrimitive.boolean)
            assertTrue(closed.get() > 0)
            d.post("after", "events.read", eventReadArgs(stream)); d.deliver(); dispatch.runOne()
            until("missing read after close") { d.response("after") != null }
            assertEquals("INVALID_REQUEST", d.response("after")!!["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
        } finally { d.close(); pipe.cancel() }
    }

}

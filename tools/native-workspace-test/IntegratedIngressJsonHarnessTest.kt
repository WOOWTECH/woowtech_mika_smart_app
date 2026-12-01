package com.wangzan101.mika.woowbot

import android.net.Uri
import android.os.Handler
import android.webkit.WebView
import androidx.webkit.JavaScriptReplyProxy
import androidx.webkit.WebMessageCompat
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
import okhttp3.ResponseBody.Companion.toResponseBody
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
        val view: WebView = WebView(), val generation: Long = 1, beforeGateStart: () -> Unit = {}) {
        val gate = session.gateCandidate(); val context = gate.open(view, binding)
        val source = BotNativeWorkspaceIngressCandidate.Source(view, binding.origin, true, generation)
        val identity = BotNativeWorkspaceLifecycleCandidate.Identity(view, binding.origin, true, generation)
        val life = session.lifecycleCandidate(identity) { time.nowNanos() }
        val replies = ConcurrentLinkedQueue<JsonObject>(); val events = ConcurrentLinkedQueue<String>()
        val ui = ConcurrentLinkedQueue<() -> Unit>(); val frozen = AtomicInteger()
        private val lock = Any(); @Volatile var current = true; var rejectHandoff = false
        val reply = object : JavaScriptReplyProxy() {
            override fun postMessage(message: String) {
                val decoded = Json.parseToJsonElement(message).jsonObject
                events.add("reply:${decoded["id"]!!.jsonPrimitive.content}"); replies.add(decoded)
            }
        }
        val dispatcher = BotNativeWorkspaceJsonDispatcher(session, client)
        lateinit var callback: BotNativeWorkspaceWebMessageCallback
        val host = object : BotNativeWorkspaceIngressCandidate.Host {
            override fun admitIfAuthorized(source: BotNativeWorkspaceIngressCandidate.Source, action: () -> Unit): Boolean = synchronized(lock) {
                if (!current || source.view !== view || source.origin != binding.origin || !source.mainFrame || source.generation != generation ||
                    !gate.isTrusted(view, source.origin, true, binding, context)) false else { action(); true }
            }
            override fun retireAndCancelIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source): CompletionStage<Boolean> = synchronized(lock) {
                if (!current || source.view !== view || source.generation != generation) CompletableFuture.completedFuture(false)
                else {
                    events.add("gate-stop")
                    gate.invalidateIfCurrent(view, binding, context).thenApply { events.add("cancel-returned"); true }
                }
            }
            override fun postToDocumentThread(action: () -> Unit) { ui.add(action) }
            override fun freezeIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source) {
                if (current && source.view === view && source.generation == generation) { events.add("freeze"); frozen.incrementAndGet() }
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
        val listener = BotNativeWorkspaceIngressListener(source, reply, ingress)
        init { callback = dispatcher.callbackForIngress(view, gate, context, generation, life, ingress, { generation }, { if (current) binding else null }, dispatch, beforeGateStart) }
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
        fun close() { ingress.invalidate(); gate.invalidate(); dispatch.drain(); drainUi(); Handler.drain() }
    }
    private fun request(path: String) = buildJsonObject { put("method", "GET"); put("path", path); put("headers", buildJsonObject {}) }
    private fun cancel(id: String) = buildJsonObject { put("requestId", id) }
    private fun until(message: String, check: () -> Boolean) {
        val end = System.nanoTime() + TimeUnit.SECONDS.toNanos(8)
        while (System.nanoTime() < end) { Handler.drain(); if (check()) return; Thread.sleep(5) }
        fail(message)
    }

    @Test fun platformListenerChecksProxyAndMetadataBeforeReadingAndDispatchesBoundMessage() {
        val calls = AtomicInteger()
        val client = OkHttpClient.Builder().addInterceptor { chain -> calls.incrementAndGet(); response(chain) }.build()
        val d = Document(verified(), client)
        try {
            val unreadable = object : WebMessageCompat(null) {
                override val data: String? get() = throw AssertionError("unauthorized payload was read")
            }
            val origin = Uri(binding.origin)
            d.listener.onPostMessage(d.view, unreadable, origin, true, object : JavaScriptReplyProxy() {})
            d.listener.onPostMessage(WebView(), unreadable, origin, true, d.reply)
            d.listener.onPostMessage(d.view, unreadable, Uri("https://elsewhere.example"), true, d.reply)
            d.listener.onPostMessage(d.view, unreadable, origin, false, d.reply)
            assertEquals(0, decode.count()); assertEquals(0, time.outstanding())

            val raw = buildJsonObject { put("v", 1); put("id", "bound"); put("op", "request")
                put("context", d.context); put("args", request("/api/health")) }.toString()
            d.listener.onPostMessage(d.view, WebMessageCompat(raw), origin, true, d.reply)
            d.deliver(); dispatch.runOne()
            until("bound listener response") { d.response("bound") != null }
            assertEquals(1, calls.get())

            d.ingress.invalidate(); d.current = false
            d.listener.onPostMessage(d.view, unreadable, origin, true, d.reply)
            assertEquals(0, decode.count()); assertEquals(1, calls.get())
        } finally { d.close() }
    }

    @Test fun listenerCannotAssociateIngressWithDifferentDocumentIdentity() {
        val client = OkHttpClient.Builder().addInterceptor { chain -> response(chain) }.build()
        val d = Document(verified(), client)
        try {
            for (wrong in listOf(d.source.copy(view = WebView()), d.source.copy(origin = "https://elsewhere.example"),
                d.source.copy(mainFrame = false), d.source.copy(generation = 2))) {
                try { BotNativeWorkspaceIngressListener(wrong, d.reply, d.ingress); fail("mismatched identity") }
                catch (_: IllegalArgumentException) { }
            }
        } finally { d.close() }
    }

    @Test fun sameViewReplacementRejectsOldProxyAndCannotStartOldQueuedWork() {
        val calls = AtomicInteger()
        val client = OkHttpClient.Builder().addInterceptor { chain -> calls.incrementAndGet(); response(chain) }.build()
        val session = verified(); val old = Document(session, client)
        val oldListener = BotNativeWorkspaceIngressListener(old.source, old.reply, old.ingress)
        var replacement: Document? = null
        try {
            val oldRaw = buildJsonObject { put("v", 1); put("id", "old"); put("op", "request")
                put("context", old.context); put("args", request("/api/bots")) }.toString()
            oldListener.onPostMessage(old.view, WebMessageCompat(oldRaw), Uri(binding.origin), true, old.reply)
            old.deliver() // preparation is queued but has not started
            old.ingress.invalidate(); old.gate.invalidate(); old.current = false
            val fresh = Document(session, client, old.view, generation = 2); replacement = fresh
            val freshListener = BotNativeWorkspaceIngressListener(fresh.source, fresh.reply, fresh.ingress)
            val unreadable = object : WebMessageCompat(null) {
                override val data: String? get() = throw AssertionError("stale proxy payload was read")
            }
            freshListener.onPostMessage(fresh.view, unreadable, Uri(binding.origin), true, old.reply)
            oldListener.onPostMessage(old.view, unreadable, Uri(binding.origin), true, old.reply)
            assertEquals(0, decode.count()); assertEquals(0, time.outstanding())
            dispatch.drain(); Handler.drain(); assertEquals(0, calls.get())

            val freshRaw = buildJsonObject { put("v", 1); put("id", "fresh"); put("op", "request")
                put("context", fresh.context); put("args", request("/api/health")) }.toString()
            freshListener.onPostMessage(fresh.view, WebMessageCompat(freshRaw), Uri(binding.origin), true, fresh.reply)
            fresh.deliver(); dispatch.runOne()
            until("replacement response") { fresh.response("fresh") != null }
            assertEquals(1, calls.get()); assertNull(old.response("old"))
        } finally { replacement?.close(); old.close() }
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
            assertEquals("CANCELLED", d.response("target")!!["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
        } finally { release.countDown(); preparing.join(5000) }
        try {
            assertFalse(preparing.isAlive); Handler.drain(); assertEquals(0, calls.get())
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
            assertEquals("CANCELLED", d.response("target")!!["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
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
}

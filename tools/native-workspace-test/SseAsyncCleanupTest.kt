package com.wangzan101.mika.woowbot

import android.net.Uri
import android.os.Handler
import android.webkit.WebView
import androidx.webkit.JavaScriptReplyProxy
import androidx.webkit.WebMessageCompat
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.serialization.json.*
import okhttp3.*
import okio.*
import org.junit.Assert.*
import org.junit.Test

/** Real candidate callback and SSE broker; only the WebView and transport are synthetic. */
class SseAsyncCleanupTest {
    private class Fixture(val failClose: Boolean = false, val pool: BotNativeWorkspaceCleanupExecutor = BotNativeWorkspaceCleanupExecutor(1, 1)) {
        val binding = BotNativeWorkspaceGate.Binding("service", "profile", "https://fixture.example", "env", "session", true)
        val session = BotNativeWorkspaceVerifiedSession(binding, "synthetic-bearer", BotNativeWorkspaceRoutes.POLICY)
        val view = WebView(); val gate = session.gateCandidate(); val context = gate.open(view, binding)
        val identity = BotNativeWorkspaceLifecycleCandidate.Identity(view, binding.origin, true, 1)
        val life = session.lifecycleCandidate(identity) { System.nanoTime() }
        val pipe = Pipe(8192); val consumed = CountDownLatch(1); val readRelease = CountDownLatch(1)
        val closeEntered = CountDownLatch(1); val closeRelease = CountDownLatch(1); val closeCount = AtomicInteger()
        val replies = java.util.concurrent.CopyOnWriteArrayList<JsonObject>()
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            val body = object : ResponseBody() {
                val input = object : ForwardingSource(pipe.source) {
                    override fun close() {
                        closeCount.incrementAndGet(); closeEntered.countDown(); check(closeRelease.await(10, TimeUnit.SECONDS))
                        if (failClose) throw java.io.IOException("synthetic close failure")
                        super.close()
                    }
                }.buffer()
                override fun contentType(): MediaType? = null
                override fun contentLength() = -1L
                override fun source(): BufferedSource = input
            }
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(200).message("synthetic")
                .header("Content-Type", "text/event-stream").body(body).build()
        }.build()
        val sse = BotNativeWorkspaceSseDispatcherCandidate(session, gate, life, identity, context, { 1 }, { binding }, client,
            beforeReadDeliveryForTest = { consumed.countDown(); check(readRelease.await(10, TimeUnit.SECONDS)) }, cleanup = pool)
        val cb = BotNativeWorkspaceWebMessageCallback(view, gate, context, 1, { 1 }, { binding }, Executor { it.run() },
            session, { binding }, life::allowsStartUnderBoundary) { sse.prepare(it) }
        val reply = object : JavaScriptReplyProxy() { override fun postMessage(message: String) { replies.add(Json.parseToJsonElement(message).jsonObject) } }
        init { check(gate.attachAsyncResource(view, binding, context, life::allowsStartUnderBoundary, sse::closeAsync)) }
        fun send(id: String, op: String, args: JsonObject) {
            val message = buildJsonObject { put("v", 1); put("id", id); put("op", op); put("context", context); put("args", args) }
            cb.onPostMessage(view, WebMessageCompat(message.toString()), Uri(binding.origin), true, reply)
        }
        fun response(id: String) = replies.firstOrNull { it["id"]!!.jsonPrimitive.content == id }
        fun until(message: String, predicate: () -> Boolean) {
            val end = System.nanoTime() + TimeUnit.SECONDS.toNanos(8)
            while (System.nanoTime() < end) { Handler.drain(); if (predicate()) return; Thread.sleep(2) }
            fail(message)
        }
        fun open(): String {
            send("open", "events.open", buildJsonObject { put("path", "/api/events?screens=off&frames=thread&window=1") })
            until("open did not complete") { response("open") != null }
            return response("open")!!["result"]!!.jsonObject["stream"]!!.jsonPrimitive.content
        }
        fun startRead() {
            val stream = open()
            send("read", "events.read", buildJsonObject { put("stream", stream); put("maxBytes", 4096); put("waitMs", 1000) })
            pipe.sink.buffer().apply { writeUtf8("data: {}\n\n"); flush() }
            assertTrue(consumed.await(5, TimeUnit.SECONDS))
        }
        fun cancel() = send("cancel", "cancel", buildJsonObject { put("requestId", "read") })
        fun release() { readRelease.countDown(); closeRelease.countDown() }
        fun attachSession() {
            val source = BotNativeWorkspaceIngressCandidate.Source(view, binding.origin, true, 1)
            val host = object : BotNativeWorkspaceIngressCandidate.Host {
                override fun admitIfAuthorized(source: BotNativeWorkspaceIngressCandidate.Source, action: () -> Unit) = false
                override fun retireAndCancelIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source) =
                    gate.invalidateIfCurrent(view, binding, context).thenApply { true }
                override fun postToDocumentThread(action: () -> Unit) { action() }
                override fun freezeIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source) {}
                override fun startCandidate(source: BotNativeWorkspaceIngressCandidate.Source, envelope: JsonObject) {}
                override fun onFreezeScheduleFailure(source: BotNativeWorkspaceIngressCandidate.Source) { fail("freeze scheduling failed") }
                override fun onCancellationFailure(source: BotNativeWorkspaceIngressCandidate.Source, failure: Throwable) {}
            }
            val watchdog = BotNativeWorkspaceIngressCandidate.Watchdog { _, _ -> BotNativeWorkspaceIngressCandidate.Timer {} }
            val ingress = BotNativeWorkspaceIngressCandidate(source, host, Executor { it.run() }, watchdog, { System.nanoTime() }, sharedLifecycle = life)
            check(session.attachIngress(gate, view, context, 1, life, ingress))
        }
        fun end() {
            release()
            runCatching { gate.invalidate().toCompletableFuture().get(5, TimeUnit.SECONDS) }
            runCatching { sse.closeAsync().toCompletableFuture().get(5, TimeUnit.SECONDS) }
            Handler.drain(); pipe.cancel()
        }
    }

    @Test fun blockedCloseDoesNotBlockCallbackAndNeitherReplyClaimsEarlyCleanup() {
        val f = Fixture(); val returned = CountDownLatch(1)
        try {
            f.startRead(); val ui = Thread { try { f.cancel() } finally { returned.countDown() } }; ui.start()
            assertTrue("callback blocked by close", returned.await(1, TimeUnit.SECONDS)); ui.join(5000)
            assertTrue(f.closeEntered.await(5, TimeUnit.SECONDS)); Handler.drain()
            assertNull(f.response("read")); assertNull(f.response("cancel"))
            f.readRelease.countDown(); Handler.drain(); assertNull(f.response("cancel"))
            f.closeRelease.countDown()
            f.until("cancellation did not settle") { f.response("read") != null && f.response("cancel") != null }
            assertEquals("CANCELLED", f.response("read")!!["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
            assertTrue(f.response("cancel")!!["result"]!!.jsonObject["cancelled"]!!.jsonPrimitive.boolean)
            assertEquals(1, f.replies.count { it["id"]!!.jsonPrimitive.content == "read" })
            assertEquals(1, f.closeCount.get())
        } finally { f.end() }
    }

    @Test fun closeFailureFailsTargetControlAndLaterRetirement() {
        val f = Fixture(failClose = true)
        try {
            f.startRead(); f.cancel(); assertTrue(f.closeEntered.await(5, TimeUnit.SECONDS))
            f.release(); f.until("missing failure replies") { f.response("read") != null && f.response("cancel") != null }
            assertEquals("NETWORK_FAILURE", f.response("read")!!["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
            assertEquals("NETWORK_FAILURE", f.response("cancel")!!["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
            try { f.gate.invalidate().toCompletableFuture().get(5, TimeUnit.SECONDS); fail("retirement falsely succeeded") }
            catch (expected: java.util.concurrent.ExecutionException) { assertNotNull(expected.cause) }
        } finally { f.end() }
    }

    @Test fun saturatedPoolRejectsNewWorkButReservedDocumentRetirementWaits() {
        val f = Fixture()
        try {
            f.startRead(); f.cancel(); assertTrue(f.closeEntered.await(5, TimeUnit.SECONDS))
            f.send("extra", "events.open", buildJsonObject { put("path", "/api/events?screens=off&frames=thread&window=1") })
            f.until("saturation was not reported") { f.response("extra") != null }
            assertEquals("BUSY", f.response("extra")!!["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
            val returned = CountDownLatch(1); val stage = java.util.concurrent.atomic.AtomicReference<java.util.concurrent.CompletionStage<Void>>()
            val ui = Thread { stage.set(f.gate.invalidate()); returned.countDown() }; ui.start()
            assertTrue("retirement blocked callback", returned.await(1, TimeUnit.SECONDS)); ui.join(5000)
            assertFalse("retirement must wait for cleanup", stage.get().toCompletableFuture().isDone)
            f.release(); stage.get().toCompletableFuture().get(5, TimeUnit.SECONDS); Handler.drain()
            assertTrue(f.replies.none { it["id"]!!.jsonPrimitive.content == "read" || it["id"]!!.jsonPrimitive.content == "cancel" })
            assertEquals(1, f.closeCount.get())
        } finally { f.end() }
    }

    @Test fun verifiedSessionRetirementWaitsForSseCloseWithoutBlockingCaller() {
        val f = Fixture(); f.attachSession()
        try {
            f.startRead(); f.session.markEnded()
            val returned = CountDownLatch(1); val stage = java.util.concurrent.atomic.AtomicReference<java.util.concurrent.CompletionStage<Void>>()
            val caller = Thread { stage.set(f.session.invalidateBoundContextsAsync()); returned.countDown() }; caller.start()
            assertTrue("session retirement blocked caller", returned.await(1, TimeUnit.SECONDS)); caller.join(5000)
            assertTrue(f.closeEntered.await(5, TimeUnit.SECONDS)); assertFalse(stage.get().toCompletableFuture().isDone)
            assertFalse(f.session.isActive()); assertFalse(f.gate.isTrusted(f.view, f.binding.origin, true, f.binding, f.context))
            f.release(); stage.get().toCompletableFuture().get(5, TimeUnit.SECONDS); Handler.drain()
            assertTrue(f.replies.none { it["id"]!!.jsonPrimitive.content == "read" })
            assertEquals(1, f.closeCount.get())
        } finally { f.end() }
    }

    @Test fun failedSseCloseFailsVerifiedSessionRetirement() {
        val f = Fixture(failClose = true); f.attachSession()
        try {
            f.startRead(); f.session.markEnded()
            val stage = f.session.invalidateBoundContextsAsync().toCompletableFuture()
            assertTrue(f.closeEntered.await(5, TimeUnit.SECONDS)); assertFalse(stage.isDone)
            f.release()
            try { stage.get(5, TimeUnit.SECONDS); fail("failed close must fail session retirement") }
            catch (expected: java.util.concurrent.ExecutionException) { assertNotNull(expected.cause) }
            assertTrue(f.session.hadCancellationFailure())
        } finally { f.end() }
    }

    @Test fun deliveredStreamCloseFailureFailsDocumentRetirement() {
        val f = Fixture(failClose = true)
        try {
            f.open()
            val stage = f.gate.invalidate().toCompletableFuture()
            assertTrue(f.closeEntered.await(5, TimeUnit.SECONDS))
            assertFalse("document retirement cannot precede close", stage.isDone)
            f.closeRelease.countDown()
            try { stage.get(5, TimeUnit.SECONDS); fail("failed close must fail retirement") }
            catch (expected: java.util.concurrent.ExecutionException) { assertNotNull(expected.cause) }
        } finally { f.end() }
    }

    @Test fun documentCleanupReservationRejectsConstructionAtCapacity() {
        val f = Fixture()
        try {
            f.startRead()
            try {
                BotNativeWorkspaceSseDispatcherCandidate(f.session, f.gate, f.life, f.identity, f.context,
                    { 1 }, { f.binding }, f.client, cleanup = f.pool)
                fail("an unreserved document must not acquire SSE ownership")
            } catch (expected: IllegalArgumentException) {
                assertTrue(expected.message!!.contains("capacity"))
            }
            f.cancel(); assertTrue(f.closeEntered.await(5, TimeUnit.SECONDS))
            f.release(); f.until("reserved request cleanup did not finish") { f.response("cancel") != null }
            assertTrue(f.response("cancel")!!["result"]!!.jsonObject["cancelled"]!!.jsonPrimitive.boolean)
        } finally { f.end() }
    }
}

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
import java.util.concurrent.atomic.AtomicReference
import kotlinx.serialization.json.*
import okhttp3.*
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.*
import org.junit.Assert.*
import org.junit.Test

/** Real candidate callback and SSE broker; only the WebView and transport are synthetic. */
class SseAsyncCleanupTest {
    @Test fun unauthorizedInitiatorCleanupIsInTheRetiredGateBarrier() {
        for (failCleanup in listOf(false, true)) {
            val binding = BotNativeWorkspaceGate.Binding("service", "profile", "https://fixture.example", "env", "session", true)
            val view = WebView(); val gate = BotNativeWorkspaceGate(); val context = gate.open(view, binding)
            val ticket = checkNotNull(gate.register(view, binding.origin, true, binding, context, "open", cancellable = true) {})
            assertTrue(gate.startIfActive(view, binding.origin, true, binding, context, ticket) {})
            val pending = CompletableFuture<Void>()
            val retirement = checkNotNull(gate.retireOnSessionEndedAsync(view, binding.origin, true, binding, context, ticket,
                initiatorCleanup = { pending }) {}).toCompletableFuture()
            val observed = gate.invalidateIfCurrent(view, binding, context).toCompletableFuture()
            assertFalse(retirement.isDone); assertFalse("later observers must join initiator cleanup", observed.isDone)
            if (failCleanup) {
                pending.completeExceptionally(java.io.IOException("synthetic cleanup failure"))
                for (stage in listOf(retirement, observed)) {
                    try { stage.get(5, TimeUnit.SECONDS); fail("cleanup failure was hidden") }
                    catch (expected: java.util.concurrent.ExecutionException) { assertNotNull(expected.cause) }
                }
            } else {
                pending.complete(null)
                retirement.get(5, TimeUnit.SECONDS); observed.get(5, TimeUnit.SECONDS)
            }
            var delivered = 0
            assertTrue(gate.deliverSessionEnded(view, binding.origin, true, binding, context, ticket) { delivered++ })
            assertEquals(1, delivered)
            assertFalse(gate.deliverSessionEnded(view, binding.origin, true, binding, context, ticket) { delivered++ })
            assertEquals(1, delivered)
        }
    }

    @Test fun repeatedUnauthorizedCleanupJoinsTheStillRunningCallbackExactlyOnce() {
        val pool = BotNativeWorkspaceCleanupExecutor(1, 1)
        val binding = BotNativeWorkspaceGate.Binding("service", "profile", "https://fixture.example", "env", "session", true)
        val session = BotNativeWorkspaceVerifiedSession(binding, "synthetic-bearer", BotNativeWorkspaceRoutes.POLICY)
        val view = WebView(); val gate = session.gateCandidate(); val context = gate.open(view, binding)
        val identity = BotNativeWorkspaceLifecycleCandidate.Identity(view, binding.origin, true, 1)
        val life = session.lifecycleCandidate(identity) { System.nanoTime() }
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(401)
                .message("synthetic").body("".toResponseBody()).build()
        }.build()
        val sse = BotNativeWorkspaceSseDispatcherCandidate(session, gate, life, identity, context, { 1 }, { binding }, client, cleanup = pool)
        val operation = sse.prepare(buildJsonObject {
            put("id", "open"); put("op", "events.open")
            put("args", buildJsonObject { put("path", "/api/events?screens=off&frames=thread&window=1") })
        })
        val ticket = checkNotNull(gate.register(view, binding.origin, true, binding, context, "open", cancellable = true) {})
        (operation as BotNativeWorkspaceTicketAware).bindTicket(ticket)
        val entered = CountDownLatch(1); val release = CountDownLatch(1)
        val stage = AtomicReference<java.util.concurrent.CompletionStage<Void>>()
        val second = AtomicReference<java.util.concurrent.CompletionStage<Void>>()
        val held = mutableListOf<BotNativeWorkspaceCleanupExecutor.Reservation>()
        try {
            assertTrue(gate.startIfActive(view, binding.origin, true, binding, context, ticket) {
                operation.start({ fail("unexpected normal reply") }, {
                    stage.set(operation.cancelAsync()); second.set(operation.cancelAsync())
                    entered.countDown(); check(release.await(5, TimeUnit.SECONDS))
                })
            })
            assertTrue(entered.await(5, TimeUnit.SECONDS))
            assertSame(stage.get(), second.get())
            assertFalse("cleanup cannot complete while its 401 callback is still running", stage.get().toCompletableFuture().isDone)
            release.countDown(); stage.get().toCompletableFuture().get(5, TimeUnit.SECONDS)
            assertSame(stage.get(), operation.cancelAsync())
            sse.closeAsync().toCompletableFuture().get(5, TimeUnit.SECONDS)
            repeat(2) { held.add(checkNotNull(pool.reserve())) }; assertNull(pool.reserve())
        } finally {
            release.countDown(); held.forEach { it.close() }; sse.closeAsync().toCompletableFuture().get(5, TimeUnit.SECONDS)
            client.dispatcher.executorService.shutdown(); client.connectionPool.evictAll()
        }
    }

    private class Fixture(val failClose: Boolean = false, val pool: BotNativeWorkspaceCleanupExecutor = BotNativeWorkspaceCleanupExecutor(1, 1)) {
        val binding = BotNativeWorkspaceGate.Binding("service", "profile", "https://fixture.example", "env", "session", true)
        val session = BotNativeWorkspaceVerifiedSession(binding, "synthetic-bearer", BotNativeWorkspaceRoutes.POLICY)
        val view = WebView(); val gate = session.gateCandidate(); val context = gate.open(view, binding)
        val identity = BotNativeWorkspaceLifecycleCandidate.Identity(view, binding.origin, true, 1)
        val life = session.lifecycleCandidate(identity) { System.nanoTime() }
        val pipe = Pipe(8192); val consumed = CountDownLatch(1); val readRelease = CountDownLatch(1)
        val closeEntered = CountDownLatch(1); val closeRelease = CountDownLatch(1); val closeCount = AtomicInteger()
        val lastRead = AtomicReference<BotNativeWorkspacePreparedOperation>()
        @Volatile var onClose: (() -> Unit)? = null
        @Volatile var onReply: ((JsonObject) -> Unit)? = null
        val replies = java.util.concurrent.CopyOnWriteArrayList<JsonObject>()
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            val body = object : ResponseBody() {
                val input = object : ForwardingSource(pipe.source) {
                    override fun close() {
                        closeCount.incrementAndGet(); onClose?.invoke(); closeEntered.countDown(); check(closeRelease.await(10, TimeUnit.SECONDS))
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
            session, { binding }, life::allowsStartUnderBoundary) {
                sse.prepare(it).also { operation -> if (it["op"]?.jsonPrimitive?.content == "events.read") lastRead.set(operation) }
            }
        val reply = object : JavaScriptReplyProxy() { override fun postMessage(message: String) {
            val value = Json.parseToJsonElement(message).jsonObject; onReply?.invoke(value); replies.add(value)
        } }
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
        fun startRead(): String {
            val stream = open()
            send("read", "events.read", buildJsonObject { put("stream", stream); put("maxBytes", 4096); put("waitMs", 1000) })
            pipe.sink.buffer().apply { writeUtf8("data: {}\n\n"); flush() }
            assertTrue(consumed.await(5, TimeUnit.SECONDS))
            return stream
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

    @Test fun lateDeliveryAcceptedCannotReleaseReadOwnerWhileCancellationIsClosing() {
        val f = Fixture(pool = BotNativeWorkspaceCleanupExecutor(2, 2))
        try {
            val stream = f.startRead()
            // Model a delivery-aware reference captured before cancellation, invoked afterwards.
            val accepted = f.lastRead.get() as BotNativeWorkspaceDeliveryAware
            f.cancel(); assertTrue(f.closeEntered.await(5, TimeUnit.SECONDS))
            accepted.deliveryAccepted()
            f.send("second", "events.read", buildJsonObject { put("stream", stream); put("maxBytes", 4096); put("waitMs", 0) })
            f.until("second read did not settle") { f.response("second") != null }
            assertEquals("BUSY", f.response("second")!!["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
            f.release(); f.until("cancel did not settle") { f.response("cancel") != null }
        } finally { f.end() }
    }

    @Test fun sourceCloseCanReenterDocumentCloseWithoutBlockingOrDoubleClosing() {
        val f = Fixture(); val called = CountDownLatch(1)
        val reentered = AtomicReference<java.util.concurrent.CompletionStage<Void>>()
        try {
            f.open()
            f.onClose = { reentered.set(f.sse.closeAsync()); called.countDown() }
            val stage = f.sse.closeAsync()
            assertTrue("source close did not reenter", called.await(5, TimeUnit.SECONDS))
            assertSame(stage, reentered.get())
            assertFalse("reentrant close must wait for source", stage.toCompletableFuture().isDone)
            f.closeRelease.countDown(); stage.toCompletableFuture().get(5, TimeUnit.SECONDS)
            assertSame(stage, f.sse.closeAsync())
            assertEquals(1, f.closeCount.get())
        } finally { f.end() }
    }

    @Test fun cancellationRacingWithAcceptedDeliveryObservesGateSettlement() {
        val f = Fixture(); val delivering = CountDownLatch(1); val release = CountDownLatch(1); val cancelReturned = CountDownLatch(1)
        try {
            f.startRead()
            f.onReply = { reply -> if (reply["id"]!!.jsonPrimitive.content == "read") {
                delivering.countDown(); check(release.await(5, TimeUnit.SECONDS))
            } }
            f.readRelease.countDown()
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
            while (Handler.pending() == 0 && System.nanoTime() < deadline) Thread.sleep(2)
            assertTrue("read delivery queued", Handler.pending() > 0)
            val ui = Thread { Handler.drain() }; ui.start()
            assertTrue("delivery entered", delivering.await(5, TimeUnit.SECONDS))
            val cancel = Thread { try { f.cancel() } finally { cancelReturned.countDown() } }; cancel.start()
            assertFalse("cancel cannot pass delivery gate", cancelReturned.await(100, TimeUnit.MILLISECONDS))
            release.countDown(); ui.join(5000); assertTrue(cancelReturned.await(5, TimeUnit.SECONDS)); cancel.join(5000)
            f.until("missing cancel result") { f.response("cancel") != null }
            assertTrue(f.response("read")!!["ok"]!!.jsonPrimitive.boolean)
            assertFalse(f.response("cancel")!!["result"]!!.jsonObject["cancelled"]!!.jsonPrimitive.boolean)
            assertEquals(1, f.replies.count { it["id"]!!.jsonPrimitive.content == "read" })
        } finally { release.countDown(); f.end() }
    }

    @Test fun saturatedReservationsReturnExactlyOnceAfterCancellationAndRetirement() {
        val pool = BotNativeWorkspaceCleanupExecutor(2, 2); val f = Fixture(pool = pool)
        val held = mutableListOf<BotNativeWorkspaceCleanupExecutor.Reservation>()
        try {
            f.startRead()
            repeat(2) { held.add(checkNotNull(pool.reserve())) }
            assertNull("document, read and two held reservations fill capacity", pool.reserve())
            f.cancel(); assertTrue(f.closeEntered.await(5, TimeUnit.SECONDS))
            held.removeAt(0).also { it.close(); it.close() }
            val replacement = checkNotNull(pool.reserve()); assertNull("double close cannot release twice", pool.reserve())
            replacement.close(); held.removeAt(0).close()
            f.release(); f.until("cancel did not finish") { f.response("cancel") != null }
            repeat(3) { held.add(checkNotNull(pool.reserve())) }
            assertNull("document still owns one permit", pool.reserve())
            held.forEach { it.close() }; held.clear()
            f.gate.invalidate().toCompletableFuture().get(5, TimeUnit.SECONDS)
            repeat(4) { held.add(checkNotNull(pool.reserve())) }
            assertNull("all four permits accounted for", pool.reserve())
        } finally { held.forEach { it.close() }; f.end() }
    }

    @Test fun failedCloseStillReturnsBothCleanupReservations() {
        val pool = BotNativeWorkspaceCleanupExecutor(1, 1); val f = Fixture(failClose = true, pool = pool)
        val held = mutableListOf<BotNativeWorkspaceCleanupExecutor.Reservation>()
        try {
            f.startRead(); assertNull(pool.reserve())
            f.cancel(); assertTrue(f.closeEntered.await(5, TimeUnit.SECONDS)); f.release()
            f.until("failure reply") { f.response("cancel") != null }
            try { f.gate.invalidate().toCompletableFuture().get(5, TimeUnit.SECONDS); fail("failed close falsely succeeded") }
            catch (expected: java.util.concurrent.ExecutionException) { assertNotNull(expected.cause) }
            repeat(2) { held.add(checkNotNull(pool.reserve())) }
            assertNull(pool.reserve())
        } finally { held.forEach { it.close() }; f.end() }
    }

    @Test fun deliveredReadReleasesItsPermitWhileDocumentKeepsItsReservation() {
        val pool = BotNativeWorkspaceCleanupExecutor(1, 1); val f = Fixture(pool = pool)
        val held = mutableListOf<BotNativeWorkspaceCleanupExecutor.Reservation>()
        try {
            f.startRead(); assertNull(pool.reserve())
            f.readRelease.countDown(); f.until("read delivery") { f.response("read") != null }
            assertTrue(f.response("read")!!["ok"]!!.jsonPrimitive.boolean)
            held.add(checkNotNull(pool.reserve())); assertNull("document retains its permit", pool.reserve())
            val stage = f.gate.invalidate().toCompletableFuture()
            assertTrue(f.closeEntered.await(5, TimeUnit.SECONDS)); assertFalse(stage.isDone)
            assertNull("blocked document cleanup still owns its permit", pool.reserve())
            f.closeRelease.countDown(); stage.get(5, TimeUnit.SECONDS)
            held.add(checkNotNull(pool.reserve())); assertNull(pool.reserve())
        } finally { held.forEach { it.close() }; f.end() }
    }
}

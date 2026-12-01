package com.wangzan101.mika.woowbot

import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.serialization.json.*
import okhttp3.*
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import okio.Pipe
import okio.BufferedSource
import okio.buffer
import org.junit.Assert.*
import org.junit.Test

class SseWireCandidateTest {
    private val path = "/api/events?screens=off&frames=thread&window=1"
    private val policy = BotNativeWorkspaceRoutes.POLICY
    private fun obj(vararg items: Pair<String, JsonElement>) = JsonObject(mapOf(*items))
    private fun s(value: String) = JsonPrimitive(value)
    private fun response(req: Request, code: Int, body: ResponseBody, type: String = "text/event-stream") =
        Response.Builder().request(req).protocol(Protocol.HTTP_1_1).code(code).message("synthetic")
            .header("Content-Type", type).body(body).build()
    private fun read(q: LinkedBlockingQueue<String>): JsonObject = Json.parseToJsonElement(checkNotNull(q.poll(3, TimeUnit.SECONDS))) as JsonObject
    private fun args(handle: String, wait: Int = 0) = obj("stream" to s(handle), "maxBytes" to JsonPrimitive(64), "waitMs" to JsonPrimitive(wait))
    private fun body(pipe: Pipe) = object : ResponseBody() {
        private val source = pipe.source.buffer()
        override fun contentType(): MediaType? = null
        override fun contentLength() = -1L
        override fun source(): BufferedSource = source
    }

    @Test fun wireSequenceTimeoutDataEofAndClose() {
        val pipe = Pipe(8192)
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            assertEquals("Bearer synthetic", chain.request().header("Authorization"))
            assertEquals("old:1", chain.request().header("Last-Event-ID"))
            response(chain.request(), 200, body(pipe))
        }.build()
        val replies = LinkedBlockingQueue<String>()
        BotNativeWorkspaceSseWireCandidate(BotNativeWorkspaceEvents("https://example.invalid", "synthetic", client), policy).use { d ->
            fun send(id: String, op: String, a: JsonObject) = assertTrue(d.submit(id, "ctx", op, a, replies::add) { fail("401") })
            send("open", "events.open", obj("path" to s(path), "lastEventId" to s("old:1")))
            val open = read(replies)["result"]!!.jsonObject
            assertEquals("text/event-stream", open["contentType"]!!.jsonPrimitive.content)
            val handle = open["stream"]!!.jsonPrimitive.content
            send("timeout", "events.read", args(handle))
            val timeout = read(replies)["result"]!!.jsonObject
            assertEquals(0, timeout["sequence"]!!.jsonPrimitive.int)
            assertTrue(timeout["timedOut"]!!.jsonPrimitive.boolean)
            val bytes = "data: hello\n\n".toByteArray()
            pipe.sink.write(Buffer().write(bytes), bytes.size.toLong()); pipe.sink.close()
            send("data", "events.read", args(handle, 1000))
            val first = read(replies)["result"]!!.jsonObject
            assertEquals(1, first["sequence"]!!.jsonPrimitive.int)
            assertArrayEquals(bytes, java.util.Base64.getDecoder().decode(first["bytesBase64"]!!.jsonPrimitive.content))
            send("eof", "events.read", args(handle, 1000))
            val eof = read(replies)["result"]!!.jsonObject
            assertEquals(2, eof["sequence"]!!.jsonPrimitive.int)
            assertTrue(eof["eof"]!!.jsonPrimitive.boolean)
            send("close", "events.close", obj("stream" to s(handle)))
            assertTrue(read(replies)["result"]!!.jsonObject["closed"]!!.jsonPrimitive.boolean)
        }
        pipe.cancel()
    }

    @Test fun pendingReadCancellationLeavesStreamAndSequenceIntact() {
        val pipe = Pipe(8192)
        val client = OkHttpClient.Builder().addInterceptor { response(it.request(), 200, body(pipe)) }.build()
        val events = BotNativeWorkspaceEvents("https://example.invalid", "synthetic", client)
        val handle = events.open(policy, path, null).stream
        val cancel = BotNativeWorkspaceEvents.Cancellation()
        val started = CountDownLatch(1)
        val outcome = LinkedBlockingQueue<String>()
        val t = Thread {
            started.countDown()
            try { events.read(handle, 64, 15000, cancel); outcome.add("unexpected") }
            catch (e: BotNativeWorkspaceEvents.Failure) { outcome.add(e.code) }
        }
        t.start(); assertTrue(started.await(2, TimeUnit.SECONDS))
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(2)
        while (t.state != Thread.State.TIMED_WAITING && System.nanoTime() < deadline) Thread.yield()
        assertEquals(Thread.State.TIMED_WAITING, t.state)
        cancel.cancel(); assertEquals("CANCELLED", outcome.poll(2, TimeUnit.SECONDS))
        val read = events.read(handle, 64, 0)
        assertEquals(0L, read.sequence); assertTrue(read.timedOut)
        events.close(); pipe.cancel(); t.join(2000)
    }


    @Test fun wireCancelOnlyPendingReadPreservesOpenStream() {
        val pipe = Pipe(8192)
        val client = OkHttpClient.Builder().addInterceptor { response(it.request(), 200, body(pipe)) }.build()
        val replies = LinkedBlockingQueue<String>()
        BotNativeWorkspaceSseWireCandidate(BotNativeWorkspaceEvents("https://example.invalid", "synthetic", client), policy).use { d ->
            assertTrue(d.submit("open", "ctx", "events.open", obj("path" to s(path)), replies::add) { fail() })
            val stream = read(replies)["result"]!!.jsonObject["stream"]!!.jsonPrimitive.content
            assertTrue(d.submit("waiting", "ctx", "events.read", args(stream, 15000), replies::add) { fail() })
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(2)
            fun waiting() = Thread.getAllStackTraces().any { (thread, stack) ->
                thread.name == "workspace-sse-candidate" && thread.state == Thread.State.TIMED_WAITING &&
                    stack.any { it.className.contains("BotNativeWorkspaceEvents") && it.methodName == "read" }
            }
            while (!waiting() && System.nanoTime() < deadline) Thread.yield()
            assertTrue(waiting()); assertTrue(d.cancel("waiting"))
            var result: JsonObject
            do {
                assertTrue(d.submit("next", "ctx", "events.read", args(stream, 0), replies::add) { fail() })
                result = read(replies)
            } while (result["error"]?.jsonObject?.get("code")?.jsonPrimitive?.content == "BUSY" && System.nanoTime() < deadline)
            assertEquals(0, result["result"]!!.jsonObject["sequence"]!!.jsonPrimitive.int)
            assertTrue(result["result"]!!.jsonObject["timedOut"]!!.jsonPrimitive.boolean)
            assertNull(replies.poll(100, TimeUnit.MILLISECONDS))
        }
        pipe.cancel()
    }

    @Test fun cancellationAfterReadCommitRetiresStreamInsteadOfSkippingSequence() {
        val pipe = Pipe(8192)
        val client = OkHttpClient.Builder().addInterceptor { response(it.request(), 200, body(pipe)) }.build()
        BotNativeWorkspaceEvents("https://example.invalid", "synthetic", client).use { events ->
            val handle = events.open(policy, path, null).stream
            val cancellation = BotNativeWorkspaceEvents.Cancellation()
            assertEquals(0L, events.read(handle, 64, 0, cancellation).sequence)
            cancellation.cancel()
            try { events.read(handle, 64, 0); fail() } catch (e: BotNativeWorkspaceEvents.Failure) { assertEquals("INVALID_REQUEST", e.code) }
        }
        pipe.cancel()
    }

    @Test fun pendingOpenCancelAndRejectedStatuses() {
        val entered = CountDownLatch(1); val release = CountDownLatch(1); val calls = AtomicInteger()
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            when (calls.getAndIncrement()) {
                0 -> { entered.countDown(); release.await(3, TimeUnit.SECONDS); throw IOException("cancelled") }
                1 -> response(chain.request(), 403, "denied".toResponseBody(), "text/plain")
                else -> response(chain.request(), 401, "denied".toResponseBody(), "text/plain")
            }
        }.build()
        val q = LinkedBlockingQueue<String>(); val unauthorized = CountDownLatch(1)
        BotNativeWorkspaceSseWireCandidate(BotNativeWorkspaceEvents("https://example.invalid", "synthetic", client), policy).use { d ->
            val open = obj("path" to s(path))
            assertTrue(d.submit("a", "ctx", "events.open", open, q::add) { fail() })
            assertTrue(entered.await(2, TimeUnit.SECONDS)); assertTrue(d.cancel("a")); release.countDown()
            // Wait until the broker's cancelled open has relinquished its one slot.
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(2)
            var error: JsonObject
            do {
                assertTrue(d.submit("b", "ctx", "events.open", open, q::add) { fail() })
                error = read(q)["error"]!!.jsonObject
            } while (error["code"]!!.jsonPrimitive.content == "BUSY" && System.nanoTime() < deadline)
            assertEquals(403, error["httpStatus"]!!.jsonPrimitive.int)
            assertTrue(d.submit("c", "ctx", "events.open", open, q::add) { unauthorized.countDown() })
            assertTrue(unauthorized.await(2, TimeUnit.SECONDS)); assertNull(q.poll(100, TimeUnit.MILLISECONDS))
        }
    }


    @Test fun quotaChargesQueuedWorkAndRetirementSuppressesQueuedCallbacks() {
        val calls = AtomicInteger(); val started = CountDownLatch(2); val release = CountDownLatch(1)
        val client = OkHttpClient.Builder().addInterceptor { calls.incrementAndGet(); throw IOException("unexpected") }.build()
        val replies = LinkedBlockingQueue<String>()
        val owner = BotNativeWorkspaceSseOwnerCandidate()
        val d = BotNativeWorkspaceSseWireCandidate(BotNativeWorkspaceEvents("https://example.invalid", "synthetic", client), policy,
            owner = owner, beforeInitiationForTest = { started.countDown(); runCatching { release.await(3, TimeUnit.SECONDS) } })
        try {
            repeat(8) { assertTrue(d.submit("q$it", "ctx", "events.open", obj("path" to s(path)), replies::add) { fail() }) }
            assertTrue(started.await(2, TimeUnit.SECONDS))
            assertFalse(d.submit("overflow", "ctx", "events.open", obj("path" to s(path)), replies::add) { fail() })
            assertTrue(d.cancel("q0")); assertFalse(d.cancel("q0"))
            owner.retire(); release.countDown()
            assertFalse(d.submit("after", "ctx", "events.open", obj("path" to s(path)), replies::add) { fail() })
            assertNull(replies.poll(150, TimeUnit.MILLISECONDS)); assertEquals(0, calls.get())
        } finally { release.countDown(); d.close() }
    }

    @Test fun cancelBeforeEnqueueDoesNotStartOldCallAndOtherRequestProceeds() {
        val first = java.util.concurrent.atomic.AtomicBoolean(true)
        val entered = CountDownLatch(1); val release = CountDownLatch(1); val calls = AtomicInteger()
        val client = OkHttpClient.Builder().addInterceptor {
            calls.incrementAndGet(); response(it.request(), 403, "denied".toResponseBody())
        }.build()
        val replies = LinkedBlockingQueue<String>()
        val d = BotNativeWorkspaceSseWireCandidate(BotNativeWorkspaceEvents("https://example.invalid", "synthetic", client), policy,
            beforeInitiationForTest = { if (first.compareAndSet(true, false)) { entered.countDown(); release.await(3, TimeUnit.SECONDS) } })
        try {
            val open = obj("path" to s(path))
            assertTrue(d.submit("old", "ctx", "events.open", open, replies::add) { fail() })
            assertTrue(entered.await(2, TimeUnit.SECONDS)); assertTrue(d.cancel("old"))
            assertTrue(d.submit("new", "ctx", "events.open", open, replies::add) { fail() })
            assertEquals(403, read(replies)["error"]!!.jsonObject["httpStatus"]!!.jsonPrimitive.int)
            release.countDown(); assertNull(replies.poll(150, TimeUnit.MILLISECONDS)); assertEquals(1, calls.get())
        } finally { release.countDown(); d.close() }
    }

    @Test fun cancelledOld401CannotRetireOwnerOrSettleReusedId() {
        val entered = CountDownLatch(1); val release = CountDownLatch(1); val denied = AtomicInteger()
        val calls = AtomicInteger(); val holdFirst = java.util.concurrent.atomic.AtomicBoolean(true)
        val client = OkHttpClient.Builder().addInterceptor {
            val status = if (calls.getAndIncrement() == 0) 401 else 403
            response(it.request(), status, "denied".toResponseBody())
        }.build()
        val replies = LinkedBlockingQueue<String>(); val owner = BotNativeWorkspaceSseOwnerCandidate()
        val d = BotNativeWorkspaceSseWireCandidate(BotNativeWorkspaceEvents("https://example.invalid", "synthetic", client), policy,
            owner = owner, beforeDeliveryForTest = { if (holdFirst.compareAndSet(true, false)) { entered.countDown(); release.await(3, TimeUnit.SECONDS) } })
        try {
            val open = obj("path" to s(path))
            assertTrue(d.submit("same", "ctx", "events.open", open, replies::add) { denied.incrementAndGet() })
            assertTrue(entered.await(2, TimeUnit.SECONDS))
            assertFalse(d.submit("same", "ctx", "events.open", open, replies::add) { denied.incrementAndGet() })
            assertTrue(d.cancel("same"))
            assertTrue(d.submit("same", "ctx", "events.open", open, replies::add) { denied.incrementAndGet() })
            assertEquals(403, read(replies)["error"]!!.jsonObject["httpStatus"]!!.jsonPrimitive.int)
            release.countDown()
            assertNull(replies.poll(150, TimeUnit.MILLISECONDS)); assertEquals(0, denied.get())
            assertTrue(owner.active)
        } finally { release.countDown(); d.close() }
    }

    @Test fun cancelledConsumedReadRetiresStreamBeforeIdReuse() {
        val pipe = Pipe(8192); val entered = CountDownLatch(1); val release = CountDownLatch(1)
        val pause = java.util.concurrent.atomic.AtomicBoolean(false)
        val client = OkHttpClient.Builder().addInterceptor { response(it.request(), 200, body(pipe)) }.build()
        val replies = LinkedBlockingQueue<String>()
        val d = BotNativeWorkspaceSseWireCandidate(BotNativeWorkspaceEvents("https://example.invalid", "synthetic", client), policy,
            beforeDeliveryForTest = { if (pause.compareAndSet(true, false)) { entered.countDown(); release.await(3, TimeUnit.SECONDS) } })
        try {
            assertTrue(d.submit("open", "ctx", "events.open", obj("path" to s(path)), replies::add) { fail() })
            val stream = read(replies)["result"]!!.jsonObject["stream"]!!.jsonPrimitive.content
            val bytes = "data: one\n\n".toByteArray()
            pipe.sink.write(Buffer().write(bytes), bytes.size.toLong())
            pause.set(true)
            assertTrue(d.submit("read", "ctx", "events.read", args(stream, 1000), replies::add) { fail() })
            assertTrue(entered.await(2, TimeUnit.SECONDS))
            assertFalse(d.submit("overlap", "ctx", "events.read", args(stream), replies::add) { fail() })
            assertTrue(d.cancel("read"))
            assertTrue(d.submit("read", "ctx", "events.read", args(stream), replies::add) { fail() })
            assertEquals("INVALID_REQUEST", read(replies)["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
            release.countDown(); assertNull(replies.poll(150, TimeUnit.MILLISECONDS))
        } finally { release.countDown(); d.close(); pipe.cancel() }
    }

    @Test fun current401RetiresModeledOwnerAndStopsOtherTickets() {
        val release = CountDownLatch(1); val entered = CountDownLatch(1); val unauth = CountDownLatch(1)
        val client = OkHttpClient.Builder().addInterceptor { response(it.request(), 401, "denied".toResponseBody()) }.build()
        val owner = BotNativeWorkspaceSseOwnerCandidate(); val replies = LinkedBlockingQueue<String>()
        val d = BotNativeWorkspaceSseWireCandidate(BotNativeWorkspaceEvents("https://example.invalid", "synthetic", client), policy, owner = owner,
            beforeInitiationForTest = { if (Thread.currentThread().name == "workspace-sse-candidate" && entered.count > 0) {
                entered.countDown(); runCatching { release.await(3, TimeUnit.SECONDS) }
            } })
        try {
            assertTrue(d.submit("blocked", "ctx", "events.read", args("fake"), replies::add) { fail() })
            assertTrue(entered.await(2, TimeUnit.SECONDS))
            assertTrue(d.submit("auth", "ctx", "events.open", obj("path" to s(path)), replies::add) { unauth.countDown() })
            assertTrue(unauth.await(2, TimeUnit.SECONDS)); release.countDown()
            assertFalse(owner.active); assertNull(replies.poll(150, TimeUnit.MILLISECONDS))
            assertFalse(d.submit("after", "ctx", "events.read", args("fake"), replies::add) { fail() })
        } finally { release.countDown(); d.close() }
    }

    @Test fun rejectsMalformedAndUnsupportedWireOperationsWithoutNetwork() {
        val calls = AtomicInteger()
        val client = OkHttpClient.Builder().addInterceptor { calls.incrementAndGet(); throw IOException() }.build()
        val q = LinkedBlockingQueue<String>()
        BotNativeWorkspaceSseWireCandidate(BotNativeWorkspaceEvents("https://example.invalid", "synthetic", client), policy).use { d ->
            assertTrue(d.submit("bad", "ctx", "events.open", obj("path" to s(path), "extra" to s("x")), q::add) { fail() })
            assertEquals("INVALID_REQUEST", read(q)["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
            assertTrue(d.submit("bad2", "ctx", "events.read", obj("stream" to s("x"), "maxBytes" to s("64"), "waitMs" to JsonPrimitive(0)), q::add) { fail() })
            assertEquals("INVALID_REQUEST", read(q)["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
            assertEquals(0, calls.get())
        }
    }

    @Test fun terminalCallbackCannotCancelItsSettledRequestAndMayReuseId() {
        val client = OkHttpClient.Builder().addInterceptor { throw IOException("unexpected network") }.build()
        val replies = LinkedBlockingQueue<String>()
        val observations = LinkedBlockingQueue<Pair<Boolean, Boolean>>()
        BotNativeWorkspaceSseWireCandidate(BotNativeWorkspaceEvents("https://example.invalid", "synthetic", client), policy).use { d ->
            assertTrue(d.submit("same", "ctx", "events.read", args("missing"), { first ->
                val cancelled = d.cancel("same")
                val reused = d.submit("same", "ctx", "events.read", args("replacement"), replies::add) { }
                observations.add(cancelled to reused)
                replies.add(first)
            }) { })
            assertEquals(false to true, observations.poll(3, TimeUnit.SECONDS))
            repeat(2) { assertEquals("INVALID_REQUEST", read(replies)["error"]!!.jsonObject["code"]!!.jsonPrimitive.content) }
            assertNull(replies.poll(100, TimeUnit.MILLISECONDS))
        }
    }

    @Test fun throwingTerminalCallbackCannotRemoveReusedId() {
        val client = OkHttpClient.Builder().addInterceptor { throw IOException("unexpected network") }.build()
        val replies = LinkedBlockingQueue<String>()
        val reused = LinkedBlockingQueue<Boolean>()
        BotNativeWorkspaceSseWireCandidate(BotNativeWorkspaceEvents("https://example.invalid", "synthetic", client), policy).use { d ->
            assertTrue(d.submit("same", "ctx", "events.read", args("missing"), {
                reused.add(d.submit("same", "ctx", "events.read", args("replacement"), replies::add) { })
                throw IllegalStateException("synthetic delivery failure")
            }) { })
            assertEquals(true, reused.poll(3, TimeUnit.SECONDS))
            assertEquals("INVALID_REQUEST", read(replies)["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
            assertNull(replies.poll(100, TimeUnit.MILLISECONDS))
        }
    }

}

package com.wangzan101.mika.woowbot

import java.util.concurrent.atomic.AtomicInteger
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import okhttp3.MediaType
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import okio.BufferedSource
import okio.Pipe
import okio.buffer
import org.junit.Assert.*
import org.junit.Test

class BotNativeWorkspaceEventsTest {
    private val policy = BotNativeWorkspaceRoutes.POLICY
    private val path = "/api/events?screens=off&frames=thread&window=1"
    private fun failure(block: () -> Unit): BotNativeWorkspaceEvents.Failure {
        try { block(); fail("expected failure") } catch (e: BotNativeWorkspaceEvents.Failure) { return e }
        error("unreachable")
    }

    @Test fun timeoutAndEofConsumeSequenceAndCursorUsesHeader() {
        val pipe = Pipe(8192)
        val body = object : ResponseBody() {
            private val source = pipe.source.buffer()
            override fun contentType(): MediaType = "text/event-stream".toMediaType()
            override fun contentLength() = -1L
            override fun source(): BufferedSource = source
        }
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            assertEquals("Bearer synthetic-token", chain.request().header("Authorization"))
            assertEquals("prior:1", chain.request().header("Last-Event-ID"))
            assertNull(chain.request().header("Cookie"))
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(200).message("ok")
                .header("Content-Type", "text/event-stream; charset=utf-8").body(body).build()
        }.build()
        BotNativeWorkspaceEvents("https://bot.example", "synthetic-token", client).use { events ->
            val stream = events.open(policy, path, "prior:1").stream
            assertEquals("BUSY", failure { events.open(policy, path, null) }.code)
            assertEquals("INVALID_REQUEST", failure { events.read(stream, 65537, 0) }.code)
            val timeout = events.read(stream, 32, 10)
            assertEquals(0, timeout.sequence); assertTrue(timeout.timedOut); assertFalse(timeout.eof); assertEquals(0, timeout.bytes.size)
            val expected = "id: next:2\ndata: 測試\n\n".toByteArray()
            val input = Buffer().write(expected)
            pipe.sink.write(input, expected.size.toLong()); pipe.sink.close()
            val received = Buffer()
            var seq = 1L
            while (true) {
                val part = events.read(stream, 4, 1000)
                assertEquals(seq++, part.sequence)
                assertFalse(part.timedOut)
                received.write(part.bytes)
                if (part.eof) break
            }
            assertArrayEquals(expected, received.readByteArray())
            assertTrue(events.close(stream)); assertFalse(events.close(stream))
        }
    }

    @Test fun refusesUnverifiedRoutesRedirectAndWrongMime() {
        val calls = AtomicInteger()
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            val index = calls.getAndIncrement()
            val code = if (index == 0) 302 else if (index == 1) 403 else 200
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(code).message("test")
                .header("Content-Type", "text/html").body("{}".toResponseBody()).build()
        }.build()
        BotNativeWorkspaceEvents("https://bot.example", "synthetic-token", client).use { events ->
            assertEquals("FORBIDDEN_ROUTE", failure { events.open(null, path, null) }.code)
            assertEquals("FORBIDDEN_ROUTE", failure { events.open(policy, "/api/events?screens=on&frames=thread", null) }.code)
            assertEquals("INVALID_REQUEST", failure { events.open(policy, path, "bad\nheader") }.code)
            assertEquals("REDIRECT_REFUSED", failure { events.open(policy, path, null) }.code)
            val forbidden = failure { events.open(policy, path, null) }
            assertEquals(403, forbidden.httpStatus)
            assertEquals("UNSUPPORTED_MEDIA_TYPE", failure { events.open(policy, path, null) }.code)
            assertEquals(3, calls.get())
        }
    }

    @Test fun openingTimeoutCancelsCallAndReportsNetworkFailure() {
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            val deadline = System.nanoTime() + java.util.concurrent.TimeUnit.SECONDS.toNanos(5)
            while (!chain.call().isCanceled() && System.nanoTime() < deadline) Thread.sleep(5)
            if (chain.call().isCanceled()) throw IOException("synthetic cancellation")
            error("opening did not time out")
        }.build()
        BotNativeWorkspaceEvents("https://bot.example", "synthetic-token", client, openTimeoutMs = 40).use { events ->
            assertEquals("NETWORK_FAILURE", failure { events.open(policy, path, null) }.code)
        }
    }

    @Test fun closingStreamUnblocksPendingRead() {
        val pipe = Pipe(8192)
        val body = object : ResponseBody() {
            private val source = pipe.source.buffer()
            override fun contentType(): MediaType = "text/event-stream".toMediaType()
            override fun contentLength() = -1L
            override fun source(): BufferedSource = source
        }
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(200).message("ok")
                .header("Content-Type", "text/event-stream").body(body).build()
        }.build()
        val executor = Executors.newSingleThreadExecutor()
        try {
            BotNativeWorkspaceEvents("https://bot.example", "synthetic-token", client).use { events ->
                val handle = events.open(policy, path, null).stream
                val thread = AtomicReference<Thread>()
                val started = CountDownLatch(1)
                val result = executor.submit<String> {
                    thread.set(Thread.currentThread()); started.countDown()
                    failure { events.read(handle, 64, 15000) }.code
                }
                assertTrue(started.await(2, TimeUnit.SECONDS))
                val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(2)
                while (thread.get().state != Thread.State.TIMED_WAITING && System.nanoTime() < deadline) Thread.yield()
                assertEquals(Thread.State.TIMED_WAITING, thread.get().state)
                assertTrue(events.close(handle))
                assertEquals("CANCELLED", result.get(2, TimeUnit.SECONDS))
            }
        } finally {
            pipe.cancel()
            executor.shutdownNow()
        }
    }
}

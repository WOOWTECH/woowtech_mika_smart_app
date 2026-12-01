package com.wangzan101.mika.woowbot

import android.net.Uri
import android.os.Handler
import android.webkit.WebView
import androidx.webkit.JavaScriptReplyProxy
import androidx.webkit.WebMessageCompat
import java.io.IOException
import java.util.Base64
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.serialization.json.*
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import org.junit.Assert.*
import org.junit.Test

/** Real candidate callback, request dispatcher, gate and OkHttp; no actual server. */
class JsonDispatcherHarnessTest {
    private val token = "synthetic-bearer-1234567890"
    private val session = "synthetic-session-abcdefgh"
    private val binding = BotNativeWorkspaceGate.Binding("service", "profile", "https://bot.example", "env", session, true)
    private val view = WebView()
    private val gate = BotNativeWorkspaceGate()
    private val context = gate.open(view, binding)
    private val tasks = LinkedBlockingQueue<Runnable>()
    private val replies = ConcurrentLinkedQueue<JsonObject>()
    private val reply = object : JavaScriptReplyProxy() {
        override fun postMessage(message: String) { replies.add(Json.parseToJsonElement(message).jsonObject) }
    }
    private val executor = Executor { tasks.add(it) }
    private fun dispatcher(client: OkHttpClient, binding: BotNativeWorkspaceGate.Binding = this.binding) =
        BotNativeWorkspaceJsonDispatcher(BotNativeWorkspaceVerifiedSession(binding, token, BotNativeWorkspaceRoutes.POLICY), client)
    private fun callback(client: OkHttpClient) = dispatcher(client).callback(view, gate, context, 1, { 1 }, { binding }, executor)
    private fun send(cb: BotNativeWorkspaceWebMessageCallback, id: String, op: String, args: JsonObject) {
        val text = buildJsonObject {
            put("v", 1); put("id", id); put("op", op); put("context", context); put("args", args)
        }.toString()
        cb.onPostMessage(view, WebMessageCompat(text), Uri(binding.origin), true, reply)
    }
    private fun request(path: String = "/api/bots", method: String = "GET", body: String? = null) = buildJsonObject {
        put("method", method); put("path", path)
        put("headers", buildJsonObject { if (method == "POST") put("content-type", "application/json") })
        if (body != null) put("bodyBase64", Base64.getEncoder().encodeToString(body.toByteArray()))
    }
    private fun cancel(cb: BotNativeWorkspaceWebMessageCallback, target: String) =
        send(cb, "cancel-$target", "cancel", buildJsonObject { put("requestId", target) })
    private fun runTask() { (tasks.poll(5, TimeUnit.SECONDS) ?: error("no queued task")).run() }
    private fun waitReply(id: String): JsonObject {
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(8)
        while (System.nanoTime() < deadline) {
            Handler.drain()
            replies.firstOrNull { it["id"]!!.jsonPrimitive.content == id }?.let { return it }
            Thread.sleep(5)
        }
        fail("missing reply for $id"); error("unreachable")
    }
    private fun response(chain: okhttp3.Interceptor.Chain, body: String = "{\"ok\":true}") =
        Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(200).message("ok")
            .header("content-type", "application/json").body(body.toResponseBody()).build()
    private fun code(reply: JsonObject) = reply["error"]!!.jsonObject["code"]!!.jsonPrimitive.content

    @Test fun unverifiedOrMismatchedBindingCannotConstructCallback() {
        fun invalid(block: () -> Unit) { try { block(); fail("expected rejection") } catch (_: IllegalArgumentException) {} }
        invalid { BotNativeWorkspaceVerifiedSession(binding, token, "page-claimed-policy") }
        invalid { BotNativeWorkspaceVerifiedSession(binding.copy(enabled = false), token, BotNativeWorkspaceRoutes.POLICY) }
        invalid { BotNativeWorkspaceVerifiedSession(binding.copy(origin = "https://$token.example"), token, BotNativeWorkspaceRoutes.POLICY) }
        val client = OkHttpClient.Builder().addInterceptor { error("no network") }.build()
        invalid { dispatcher(client, binding.copy(sessionId = "other-native-session")).callback(view, gate, context, 1, { 1 }, { binding }, executor) }
        val otherSelected = dispatcher(client).callback(view, gate, context, 1, { 1 }, { binding.copy(sessionId = "other-native-session") }, executor)
        send(otherSelected, "mismatch", "request", request())
        assertTrue(tasks.isEmpty()); assertTrue(replies.isEmpty())
        assertFalse(BotNativeWorkspaceVerifiedSession(binding, token, BotNativeWorkspaceRoutes.POLICY).toString().contains(token))
    }

    @Test fun prepareDoesNotRunCallAndRetirementBeforeStartPreventsIt() {
        val calls = AtomicInteger()
        val client = OkHttpClient.Builder().addInterceptor { chain -> calls.incrementAndGet(); response(chain) }.build()
        val cb = callback(client)
        send(cb, "a", "request", request()); assertEquals(0, calls.get())
        gate.invalidate(); runTask(); Handler.drain()
        assertEquals(0, calls.get()); assertTrue(replies.isEmpty())
    }

    @Test fun explicitCancelBeforeStartPreventsOnlyItsCall() {
        val paths = ConcurrentLinkedQueue<String>()
        val client = OkHttpClient.Builder().addInterceptor { chain -> paths.add(chain.request().url.encodedPath); response(chain) }.build()
        val cb = callback(client)
        send(cb, "a", "request", request("/api/bots")); send(cb, "b", "request", request("/api/health"))
        cancel(cb, "a"); Handler.drain()
        runTask(); runTask()
        assertEquals("CANCELLED", code(waitReply("a")))
        assertTrue(waitReply("b")["ok"]!!.jsonPrimitive.boolean)
        assertEquals(listOf("/api/health"), paths.toList())
        gate.invalidate(); Handler.drain()
    }

    @Test fun jsonMutationTransmitsExactBodyOnlyThroughNativeTransport() {
        val seen = AtomicInteger(); val body = "{\"message\":\"測試\"}"
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            seen.incrementAndGet()
            assertEquals("POST", chain.request().method)
            assertEquals("/api/bots/b/messages", chain.request().url.encodedPath)
            assertEquals("Bearer $token", chain.request().header("Authorization"))
            val bytes = Buffer(); chain.request().body!!.writeTo(bytes); assertEquals(body, bytes.readUtf8())
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(201).message("created")
                .header("content-type", "application/json").header("set-cookie", "hidden=fixture")
                .body("{\"created\":true}".toResponseBody()).build()
        }.build()
        val cb = callback(client)
        send(cb, "post", "request", request("/api/bots/b/messages", "POST", body))
        assertEquals(0, seen.get()); runTask()
        val result = waitReply("post")["result"]!!.jsonObject
        assertEquals(201, result["status"]!!.jsonPrimitive.int)
        assertEquals("{\"created\":true}", Base64.getDecoder().decode(result["bodyBase64"]!!.jsonPrimitive.content).toString(Charsets.UTF_8))
        assertFalse(result["headers"]!!.jsonObject.containsKey("set-cookie"))
        assertEquals(1, seen.get()); assertFalse(replies.joinToString().contains(token))
        gate.invalidate(); Handler.drain()
    }

    @Test fun cancelStartedCallDoesNotCancelOtherAndNeverExposesSecrets() {
        val entered = CountDownLatch(2); val release = CountDownLatch(1); val calls = ConcurrentLinkedQueue<String>()
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            val request = chain.request(); calls.add(request.url.toString())
            assertEquals("Bearer $token", request.header("Authorization")); assertNull(request.header("Cookie"))
            entered.countDown(); check(release.await(5, TimeUnit.SECONDS))
            if (chain.call().isCanceled()) throw IOException("synthetic cancelled")
            response(chain)
        }.build()
        val cb = callback(client)
        try {
            send(cb, "a", "request", request("/api/bots")); send(cb, "b", "request", request("/api/health"))
            runTask(); runTask(); assertTrue(entered.await(5, TimeUnit.SECONDS))
            cancel(cb, "a"); release.countDown()
            assertEquals("CANCELLED", code(waitReply("a")))
            assertTrue(waitReply("b")["ok"]!!.jsonPrimitive.boolean)
            val serialized = replies.joinToString("|")
            assertFalse(serialized.contains(token)); assertFalse(serialized.contains(session))
            assertTrue(calls.all { !it.contains(token) && !it.contains(session) })
        } finally { release.countDown(); gate.invalidate(); Handler.drain() }
    }

    @Test fun invalidationCancelsStartedCallAndPreventsQueuedCallFromStarting() {
        val entered = CountDownLatch(1); val release = CountDownLatch(1); val finished = CountDownLatch(1)
        val calls = AtomicInteger(); val cancelled = AtomicInteger(); val startThread = Thread.currentThread()
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            calls.incrementAndGet(); assertNotSame("I/O is not run on the gate-start thread", startThread, Thread.currentThread())
            entered.countDown()
            try {
                check(release.await(5, TimeUnit.SECONDS))
                if (chain.call().isCanceled()) { cancelled.incrementAndGet(); throw IOException("synthetic cancelled") }
                response(chain)
            } finally { finished.countDown() }
        }.build()
        val cb = callback(client)
        try {
            send(cb, "a", "request", request("/api/bots")); send(cb, "b", "request", request("/api/health"))
            runTask(); assertTrue(entered.await(5, TimeUnit.SECONDS))
            gate.invalidate(); runTask(); release.countDown()
            assertTrue(finished.await(5, TimeUnit.SECONDS)); Handler.drain()
            assertEquals(1, calls.get()); assertEquals(1, cancelled.get()); assertTrue(replies.isEmpty())
        } finally { release.countDown(); gate.invalidate(); Handler.drain() }
    }

    @Test fun rejectsSessionRouteInvalidInputAndSecretBearingReplies() {
        var body = "{}"; var responseHeader = "clean"; val calls = AtomicInteger()
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            calls.incrementAndGet(); response(chain, body).newBuilder().header("ETag", responseHeader).build()
        }.build()
        val cb = callback(client)
        send(cb, "raw", "request", request("/api/auth/session")); runTask()
        assertEquals("UNSUPPORTED_OPERATION", code(waitReply("raw"))); assertEquals(0, calls.get())
        val bad = buildJsonObject { put("method", "POST"); put("path", "/api/bots/b/read"); put("headers", buildJsonObject { put("content-type", "application/json") }); put("bodyBase64", "e30") }
        send(cb, "bad", "request", bad); runTask(); assertEquals("INVALID_REQUEST", code(waitReply("bad"))); assertEquals(0, calls.get())
        val forged = buildJsonObject {
            put("method", "GET"); put("path", "/api/bots")
            put("headers", buildJsonObject { put("Authorization", "Bearer page-value") })
        }
        send(cb, "forged", "request", forged); runTask(); assertEquals("INVALID_REQUEST", code(waitReply("forged"))); assertEquals(0, calls.get())
        val fakeProfile = buildJsonObject {
            put("method", "GET"); put("path", "/api/bots"); put("headers", buildJsonObject {})
            put("routePolicy", BotNativeWorkspaceRoutes.POLICY)
        }
        send(cb, "profile", "request", fakeProfile); runTask(); assertEquals("INVALID_REQUEST", code(waitReply("profile"))); assertEquals(0, calls.get())
        send(cb, "events", "events.read", buildJsonObject {}); runTask()
        assertEquals("UNSUPPORTED_OPERATION", code(waitReply("events"))); assertEquals(0, calls.get())
        send(cb, "secretpath", "request", request("/api/search?q=$token")); runTask()
        assertEquals("INVALID_REQUEST", code(waitReply("secretpath"))); assertEquals(0, calls.get())
        body = "{\"value\":\"${session.replace("s", "\\u0073")}\"}"
        send(cb, "escaped", "request", request()); runTask()
        assertEquals("INVALID_RESPONSE", code(waitReply("escaped")))
        body = "{}"; responseHeader = "\"$token\""
        send(cb, "header", "request", request()); runTask()
        assertEquals("INVALID_RESPONSE", code(waitReply("header")))
        assertFalse(replies.joinToString().contains(token)); assertFalse(replies.joinToString().contains(session))
        gate.invalidate(); Handler.drain()
    }

    @Test fun asyncPathEnforcesTheBrokerResponseLimit() {
        val client = OkHttpClient.Builder().addInterceptor { chain -> response(chain, "\"" + "x".repeat(2 * 1024 * 1024) + "\"") }.build()
        val cb = callback(client)
        send(cb, "large", "request", request()); runTask()
        assertEquals("TOO_LARGE", code(waitReply("large")))
        gate.invalidate(); Handler.drain()
    }
}

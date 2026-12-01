package com.wangzan101.mika.woowbot

import android.net.Uri
import android.os.Handler
import android.webkit.WebView
import androidx.webkit.JavaScriptReplyProxy
import androidx.webkit.WebMessageCompat
import java.io.IOException
import java.lang.management.ManagementFactory
import java.util.Base64
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import kotlinx.serialization.json.*
import okhttp3.OkHttpClient
import okhttp3.Call
import okhttp3.Callback
import okhttp3.Request
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import okio.Timeout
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

    // Inspect the actual private prepared-operation boundary without exposing a new production API.
    private fun prepareForBoundaryReview(dispatcher: BotNativeWorkspaceJsonDispatcher, args: JsonObject): BotNativeWorkspacePreparedOperation {
        val envelope = buildJsonObject { put("id", "review"); put("op", "request"); put("args", args) }
        val method = BotNativeWorkspaceJsonDispatcher::class.java.getDeclaredMethod("prepare", JsonObject::class.java, String::class.java)
        method.isAccessible = true
        return method.invoke(dispatcher, envelope, context) as BotNativeWorkspacePreparedOperation
    }

    @Test fun realJsonStartWaitsForTheVerifiedSessionMonitor() {
        val calls = AtomicInteger(); val completed = CountDownLatch(1)
        val client = OkHttpClient.Builder().addInterceptor { chain -> calls.incrementAndGet(); response(chain) }.build()
        val verified = BotNativeWorkspaceVerifiedSession(binding, token, BotNativeWorkspaceRoutes.POLICY)
        val operation = prepareForBoundaryReview(BotNativeWorkspaceJsonDispatcher(verified, client), request())
        assertEquals(0, calls.get())
        val held = CountDownLatch(1); val release = CountDownLatch(1); val attempting = CountDownLatch(1)
        val returned = CountDownLatch(1); val failure = AtomicReference<Throwable>()
        val owner = Thread { verified.runIfActive { held.countDown(); check(release.await(5, TimeUnit.SECONDS)) } }
        val starter = Thread {
            try {
                attempting.countDown(); operation.start({ completed.countDown() }, { error("unexpected 401") })
                operation.afterStart()
            }
            catch (error: Throwable) { failure.set(error) }
            finally { returned.countDown() }
        }
        owner.start(); assertTrue(held.await(5, TimeUnit.SECONDS)); starter.start()
        try {
            assertTrue(attempting.await(5, TimeUnit.SECONDS))
            val until = System.nanoTime() + TimeUnit.SECONDS.toNanos(3)
            var ownerId = -1L
            while (System.nanoTime() < until) {
                ownerId = ManagementFactory.getThreadMXBean().getThreadInfo(starter.id)?.lockOwnerId ?: -1L
                if (starter.state == Thread.State.BLOCKED && ownerId == owner.id) break
                Thread.yield()
            }
            assertEquals("actual start waits on the verified-session monitor", Thread.State.BLOCKED, starter.state)
            assertEquals(owner.id, ownerId); assertEquals(1L, returned.count); assertEquals(0, calls.get())
        } finally { release.countDown(); owner.join(5000); starter.join(5000) }
        assertFalse(owner.isAlive); assertFalse(starter.isAlive); assertNull(failure.get())
        assertTrue(completed.await(5, TimeUnit.SECONDS)); assertEquals(1, calls.get()); operation.cancel()
    }

    @Test fun realJsonValidationErrorIsPreparedWithoutCallingBackFromStart() {
        val calls = AtomicInteger()
        val client = OkHttpClient.Builder().addInterceptor { calls.incrementAndGet(); error("unexpected call") }.build()
        val operation = prepareForBoundaryReview(dispatcher(client), buildJsonObject { })
        assertTrue(operation is BotNativeWorkspacePreparedRejection)
        val response = (operation as BotNativeWorkspacePreparedRejection).response
        assertEquals("INVALID_REQUEST", code(Json.parseToJsonElement(response).jsonObject))
        assertFalse(response.contains(token)); assertFalse(response.contains(session))
        try { operation.start({ fail("synchronous completion") }, { fail("unexpected 401") }); fail("must not start rejection") }
        catch (_: IllegalStateException) { }
        assertEquals(0, calls.get())
        operation.cancel()
    }

    @Test fun rejectedOkHttpExecutorCannotCompleteInsideStartBoundary() {
        val network = AtomicInteger()
        val client = OkHttpClient.Builder().addInterceptor { network.incrementAndGet(); error("unexpected call") }.build()
        val dispatcher = dispatcher(client)
        val operation = prepareForBoundaryReview(dispatcher, request())
        // Force OkHttp's real AsyncCall rejection path, which invokes onFailure inline.
        val httpField = BotNativeWorkspaceJsonDispatcher::class.java.getDeclaredField("http").apply { isAccessible = true }
        val http = httpField.get(dispatcher)
        val clientField = BotNativeWorkspaceHttp::class.java.getDeclaredField("client").apply { isAccessible = true }
        val isolated = clientField.get(http) as OkHttpClient
        isolated.dispatcher.executorService.shutdown()
        val replies = mutableListOf<String>()
        operation.start({ replies.add(it) }, { fail("unexpected 401") })
        assertTrue("rejection callback must be buffered during start", replies.isEmpty())
        operation.afterStart()
        assertEquals(1, replies.size); assertEquals("NETWORK_FAILURE", code(Json.parseToJsonElement(replies.single()).jsonObject))
        assertEquals(0, network.get()); operation.cancel()
    }

    @Test fun callbackDeliversOneErrorWhenRealOkHttpExecutorRejects() {
        val network = AtomicInteger()
        val client = OkHttpClient.Builder().addInterceptor { network.incrementAndGet(); error("unexpected call") }.build()
        val dispatcher = dispatcher(client)
        val httpField = BotNativeWorkspaceJsonDispatcher::class.java.getDeclaredField("http").apply { isAccessible = true }
        val http = httpField.get(dispatcher)
        val clientField = BotNativeWorkspaceHttp::class.java.getDeclaredField("client").apply { isAccessible = true }
        (clientField.get(http) as OkHttpClient).dispatcher.executorService.shutdown()
        val cb = dispatcher.callback(view, gate, context, 1, { 1 }, { binding }, executor)
        send(cb, "rejected", "request", request()); runTask()
        assertEquals("NETWORK_FAILURE", code(waitReply("rejected"))); Handler.drain()
        assertEquals(1, replies.count { it["id"]!!.jsonPrimitive.content == "rejected" }); assertEquals(0, network.get())
        gate.invalidate(); Handler.drain()
    }

    @Test fun sessionEndedAndConcurrentGateRetirementCancelOnePendingOnlyOnce() {
        val cancellations = AtomicInteger()
        val call = object : Call {
            override fun request() = Request.Builder().url("https://bot.example/api/bots").build()
            override fun execute(): Response = error("must not execute")
            override fun enqueue(responseCallback: Callback) = error("ended session must not enqueue")
            override fun cancel() { cancellations.incrementAndGet() }
            override fun isExecuted() = false
            override fun isCanceled() = cancellations.get() != 0
            override fun timeout() = Timeout()
            override fun clone(): Call = error("must not clone")
        }
        val verified = BotNativeWorkspaceVerifiedSession(binding, token, BotNativeWorkspaceRoutes.POLICY)
        val operation = prepareForBoundaryReview(BotNativeWorkspaceJsonDispatcher(verified, OkHttpClient()), request())
        val pendingField = operation.javaClass.declaredFields.single { it.type == BotNativeWorkspaceHttp.Pending::class.java }
            .apply { isAccessible = true }
        val pending = pendingField.get(operation)
        val callField = BotNativeWorkspaceHttp.Pending::class.java.getDeclaredField("call").apply { isAccessible = true }
        callField.set(pending, call)
        verified.markEnded(); operation.start({ fail("unexpected response") }, { fail("unexpected 401") })
        val begin = CountDownLatch(1)
        val cancel = Thread { begin.await(); operation.cancel() }
        val release = Thread { begin.await(); operation.afterStart() }
        cancel.start(); release.start(); begin.countDown(); cancel.join(5000); release.join(5000)
        assertFalse(cancel.isAlive); assertFalse(release.isAlive); assertEquals(1, cancellations.get())
    }

    @Test fun sharedSessionBoundaryCancelsOneRealCallWithoutCancellingAnother() {
        val entered = CountDownLatch(2); val release = CountDownLatch(1); val finished = CountDownLatch(2)
        val cancelled = ConcurrentLinkedQueue<String>()
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            entered.countDown()
            try {
                check(release.await(5, TimeUnit.SECONDS))
                if (chain.call().isCanceled()) { cancelled.add(chain.request().url.encodedPath); throw IOException("synthetic cancellation") }
                response(chain)
            } finally { finished.countDown() }
        }.build()
        val verified = BotNativeWorkspaceVerifiedSession(binding, token, BotNativeWorkspaceRoutes.POLICY)
        val dispatcher = BotNativeWorkspaceJsonDispatcher(verified, client)
        val identity = BotNativeWorkspaceLifecycleCandidate.Identity(view, binding.origin, true, 1)
        val lifecycle = verified.lifecycleCandidate(identity) { 0L }
        val a = prepareForBoundaryReview(dispatcher, request("/api/bots"))
        val b = prepareForBoundaryReview(dispatcher, request("/api/health"))
        val beforeStart = prepareForBoundaryReview(dispatcher, request("/api/edition"))
        val completions = CountDownLatch(2)
        fun wrap(op: BotNativeWorkspacePreparedOperation) = object : BotNativeWorkspaceLifecycleCandidate.Prepared {
            override fun start() = op.start({ completions.countDown() }, { fail("unexpected 401") })
            override fun cancel() = op.cancel()
        }
        fun admitted(op: BotNativeWorkspacePreparedOperation) =
            (lifecycle.admit(identity, 100, wrap(op)) as BotNativeWorkspaceLifecycleCandidate.Admission.Accepted).ticket
        val ta = admitted(a); val tb = admitted(b); val tc = admitted(beforeStart)
        try {
            assertTrue(lifecycle.cancel(tc))
            assertEquals(BotNativeWorkspaceLifecycleCandidate.Start.REJECTED, lifecycle.start(identity, tc))
            assertTrue(lifecycle.complete(tc))
            assertEquals(BotNativeWorkspaceLifecycleCandidate.Start.STARTED, lifecycle.start(identity, ta)); a.afterStart()
            assertEquals(BotNativeWorkspaceLifecycleCandidate.Start.STARTED, lifecycle.start(identity, tb)); b.afterStart()
            assertTrue(entered.await(5, TimeUnit.SECONDS))
            assertTrue(lifecycle.cancel(ta)); assertFalse(lifecycle.cancel(ta))
            release.countDown(); assertTrue(finished.await(5, TimeUnit.SECONDS)); assertTrue(completions.await(5, TimeUnit.SECONDS))
            assertEquals(listOf("/api/bots"), cancelled.toList())
            assertTrue(lifecycle.complete(ta)); assertTrue(lifecycle.complete(tb)); assertTrue(verified.isActive())
        } finally { release.countDown(); lifecycle.invalidate(identity) }
    }

    @Test fun sharedSessionRetirementWinsBeforeRealDispatcherStart() {
        val calls = AtomicInteger()
        val client = OkHttpClient.Builder().addInterceptor { chain -> calls.incrementAndGet(); response(chain) }.build()
        val verified = BotNativeWorkspaceVerifiedSession(binding, token, BotNativeWorkspaceRoutes.POLICY)
        val operation = prepareForBoundaryReview(BotNativeWorkspaceJsonDispatcher(verified, client), request())
        val identity = BotNativeWorkspaceLifecycleCandidate.Identity(view, binding.origin, true, 1)
        val lifecycle = verified.lifecycleCandidate(identity) { 0L }
        val prepared = object : BotNativeWorkspaceLifecycleCandidate.Prepared {
            override fun start() = operation.start({ fail("unexpected completion") }, { fail("unexpected 401") })
            override fun cancel() = operation.cancel()
        }
        val ticket = (lifecycle.admit(identity, 100, prepared) as BotNativeWorkspaceLifecycleCandidate.Admission.Accepted).ticket
        val held = CountDownLatch(1); val release = CountDownLatch(1); val attempting = CountDownLatch(1)
        val result = AtomicReference<BotNativeWorkspaceLifecycleCandidate.Start>()
        val retirement = Thread { verified.runIfActive { held.countDown(); check(release.await(5, TimeUnit.SECONDS)); verified.markEnded() } }
        val starter = Thread { attempting.countDown(); result.set(lifecycle.start(identity, ticket)) }
        retirement.start(); assertTrue(held.await(5, TimeUnit.SECONDS)); starter.start()
        try { assertTrue(attempting.await(5, TimeUnit.SECONDS)) }
        finally { release.countDown(); retirement.join(5000); starter.join(5000) }
        assertFalse(retirement.isAlive); assertFalse(starter.isAlive)
        assertEquals(BotNativeWorkspaceLifecycleCandidate.Start.REJECTED, result.get())
        assertEquals(0, calls.get()); assertFalse(verified.isActive()); lifecycle.invalidate(identity)
    }

    @Test fun real401StopsAnotherSharedContextAndCancelsItsStartedCall() {
        val entered = CountDownLatch(1); val release = CountDownLatch(1); val finished = CountDownLatch(1)
        val ended = CountDownLatch(1); val cancelled = AtomicInteger(); val calls = ConcurrentLinkedQueue<String>()
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            val path = chain.request().url.encodedPath; calls.add(path)
            if (path == "/api/bots") {
                entered.countDown()
                try {
                    check(release.await(5, TimeUnit.SECONDS))
                    if (chain.call().isCanceled()) { cancelled.incrementAndGet(); throw IOException("synthetic cancellation") }
                    response(chain)
                } finally { finished.countDown() }
            } else Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(401).message("unauthorized")
                .header("content-type", "text/html").body("fixture".toResponseBody()).build()
        }.build()
        val verified = BotNativeWorkspaceVerifiedSession(binding, token, BotNativeWorkspaceRoutes.POLICY)
        val dispatcher = BotNativeWorkspaceJsonDispatcher(verified, client)
        val firstIdentity = BotNativeWorkspaceLifecycleCandidate.Identity(view, binding.origin, true, 1)
        val secondIdentity = BotNativeWorkspaceLifecycleCandidate.Identity(Any(), binding.origin, true, 2)
        val first = verified.lifecycleCandidate(firstIdentity) { 0L }; val second = verified.lifecycleCandidate(secondIdentity) { 0L }
        val pending = prepareForBoundaryReview(dispatcher, request("/api/bots"))
        val unauthorized = prepareForBoundaryReview(dispatcher, request("/api/edition"))
        val late = prepareForBoundaryReview(dispatcher, request("/api/health"))
        fun wrap(op: BotNativeWorkspacePreparedOperation, on401: () -> Unit = { fail("unexpected 401") }) =
            object : BotNativeWorkspaceLifecycleCandidate.Prepared {
                override fun start() = op.start({ }, on401)
                override fun cancel() = op.cancel()
            }
        fun admit(life: BotNativeWorkspaceLifecycleCandidate, id: BotNativeWorkspaceLifecycleCandidate.Identity,
            op: BotNativeWorkspaceLifecycleCandidate.Prepared) =
            (life.admit(id, 100, op) as BotNativeWorkspaceLifecycleCandidate.Admission.Accepted).ticket
        val p = admit(first, firstIdentity, wrap(pending)); val l = admit(first, firstIdentity, wrap(late))
        val u = admit(second, secondIdentity, wrap(unauthorized) {
            verified.markEnded(); first.invalidate(firstIdentity); second.invalidate(secondIdentity); ended.countDown()
        })
        try {
            assertEquals(BotNativeWorkspaceLifecycleCandidate.Start.STARTED, first.start(firstIdentity, p)); pending.afterStart()
            assertTrue(entered.await(5, TimeUnit.SECONDS))
            assertEquals(BotNativeWorkspaceLifecycleCandidate.Start.STARTED, second.start(secondIdentity, u)); unauthorized.afterStart()
            assertTrue(ended.await(5, TimeUnit.SECONDS)); assertFalse(verified.isActive())
            assertEquals(BotNativeWorkspaceLifecycleCandidate.Start.REJECTED, first.start(firstIdentity, l))
            release.countDown(); assertTrue(finished.await(5, TimeUnit.SECONDS))
            assertEquals(1, cancelled.get()); assertEquals(setOf("/api/bots", "/api/edition"), calls.toSet())
        } finally { release.countDown(); first.invalidate(firstIdentity); second.invalidate(secondIdentity) }
    }

    @Test fun real403DoesNotEndSharedCandidateSession() {
        val reply = AtomicReference<String>(); val completed = CountDownLatch(1)
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(403).message("forbidden")
                .header("content-type", "application/json").body("{}".toResponseBody()).build()
        }.build()
        val verified = BotNativeWorkspaceVerifiedSession(binding, token, BotNativeWorkspaceRoutes.POLICY)
        val dispatcher = BotNativeWorkspaceJsonDispatcher(verified, client)
        val identity = BotNativeWorkspaceLifecycleCandidate.Identity(view, binding.origin, true, 1)
        val lifecycle = verified.lifecycleCandidate(identity) { 0L }
        val operation = prepareForBoundaryReview(dispatcher, request())
        val prepared = object : BotNativeWorkspaceLifecycleCandidate.Prepared {
            override fun start() = operation.start({ reply.set(it); completed.countDown() }, { fail("403 cannot end session") })
            override fun cancel() = operation.cancel()
        }
        val ticket = (lifecycle.admit(identity, 100, prepared) as BotNativeWorkspaceLifecycleCandidate.Admission.Accepted).ticket
        assertEquals(BotNativeWorkspaceLifecycleCandidate.Start.STARTED, lifecycle.start(identity, ticket)); operation.afterStart()
        assertTrue(completed.await(5, TimeUnit.SECONDS)); assertTrue(verified.isActive())
        assertEquals(403, Json.parseToJsonElement(reply.get()).jsonObject["result"]!!.jsonObject["status"]!!.jsonPrimitive.int)
        assertTrue(lifecycle.complete(ticket)); lifecycle.invalidate(identity)
    }

    @Test fun cancelQueuedValidationErrorBeforeDeliveryAndReuseIdAfterTerminal() {
        val calls = AtomicInteger()
        val client = OkHttpClient.Builder().addInterceptor { chain -> calls.incrementAndGet(); response(chain) }.build()
        val cb = callback(client)
        send(cb, "same", "request", buildJsonObject { }); runTask()
        assertTrue(replies.isEmpty()); cancel(cb, "same")
        send(cb, "same", "request", request()); assertTrue(tasks.isEmpty())
        Handler.drain()
        assertEquals("CANCELLED", code(waitReply("same")))
        assertEquals(1, replies.count { it["id"]!!.jsonPrimitive.content == "same" }); assertEquals(0, calls.get())
        replies.clear(); send(cb, "same", "request", request()); runTask()
        assertTrue(waitReply("same")["ok"]!!.jsonPrimitive.boolean); assertEquals(1, calls.get())
        gate.invalidate(); Handler.drain()
    }

    @Test fun unverifiedOrMismatchedBindingCannotConstructCallback() {
        fun invalid(block: () -> Unit) { try { block(); fail("expected rejection") } catch (_: IllegalArgumentException) {} }
        invalid { BotNativeWorkspaceVerifiedSession(binding, token, "page-claimed-policy") }
        invalid { BotNativeWorkspaceVerifiedSession(binding, token, BotNativeWorkspaceStartupCandidate.POLICY) }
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

    @Test fun nearLimitJsonBodyIsPreparedOnWorkerAndSentExactly() {
        val body = "{\"text\":\"" + "x".repeat(1024 * 1024 - 11) + "\"}"
        assertEquals(1024 * 1024, body.toByteArray().size)
        val seen = AtomicInteger()
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            val bytes = Buffer(); chain.request().body!!.writeTo(bytes)
            assertEquals(body, bytes.readUtf8()); seen.incrementAndGet(); response(chain)
        }.build()
        val cb = callback(client)
        send(cb, "large-post", "request", request("/api/bots/b/messages", "POST", body))
        assertEquals(0, seen.get()); assertTrue(replies.isEmpty())
        val worker = Thread { runTask() }; worker.start(); worker.join(10000)
        assertFalse(worker.isAlive)
        assertTrue(waitReply("large-post")["ok"]!!.jsonPrimitive.boolean)
        assertEquals(1, seen.get()); gate.invalidate(); Handler.drain()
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

    @Test fun html401RetiresNativeSessionBeforeSendingSessionEnded() {
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(401).message("unauthorized")
                .header("content-type", "text/html").body("<html>$token $session</html>".toResponseBody()).build()
        }.build()
        val verified = BotNativeWorkspaceVerifiedSession(binding, token, BotNativeWorkspaceRoutes.POLICY)
        val dispatcher = BotNativeWorkspaceJsonDispatcher(verified, client)
        val cb = dispatcher.callback(view, gate, context, 1, { 1 }, { binding }, executor)
        send(cb, "expired", "request", request()); runTask()
        val expired = waitReply("expired")
        assertEquals("SESSION_ENDED", code(expired))
        assertEquals(401, expired["error"]!!.jsonObject["httpStatus"]!!.jsonPrimitive.int)
        assertFalse(gate.isTrusted(view, binding.origin, true, binding, context))
        assertFalse(verified.isActive())
        assertFalse(replies.joinToString().contains(token)); assertFalse(replies.joinToString().contains(session))
        send(cb, "late", "request", request()); assertTrue(tasks.isEmpty())
        val replacement = gate.open(view, binding)
        try { dispatcher.callback(view, gate, replacement, 2, { 2 }, { binding }, executor); fail("revoked native session reused") }
        catch (_: IllegalArgumentException) { }
        gate.invalidate(); Handler.drain()
    }

    @Test fun forbidden403DoesNotRetireSessionOrBlockNextRequest() {
        val calls = AtomicInteger()
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            val status = if (calls.getAndIncrement() == 0) 403 else 200
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(status).message("fixture")
                .header("content-type", "application/json").body("{\"ok\":true}".toResponseBody()).build()
        }.build()
        val verified = BotNativeWorkspaceVerifiedSession(binding, token, BotNativeWorkspaceRoutes.POLICY)
        val cb = BotNativeWorkspaceJsonDispatcher(verified, client).callback(view, gate, context, 1, { 1 }, { binding }, executor)
        send(cb, "denied", "request", request()); runTask()
        assertEquals(403, waitReply("denied")["result"]!!.jsonObject["status"]!!.jsonPrimitive.int)
        assertTrue(verified.isActive()); assertTrue(gate.isTrusted(view, binding.origin, true, binding, context))
        send(cb, "next", "request", request()); runTask()
        assertEquals(200, waitReply("next")["result"]!!.jsonObject["status"]!!.jsonPrimitive.int)
        assertEquals(2, calls.get()); gate.invalidate(); Handler.drain()
    }

    @Test fun nonJson403IsRejectedWithoutEndingTheNativeSession() {
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(403).message("forbidden")
                .header("content-type", "text/html").body("<html>forbidden</html>".toResponseBody()).build()
        }.build()
        val verified = BotNativeWorkspaceVerifiedSession(binding, token, BotNativeWorkspaceRoutes.POLICY)
        val cb = BotNativeWorkspaceJsonDispatcher(verified, client).callback(view, gate, context, 1, { 1 }, { binding }, executor)
        send(cb, "denied", "request", request()); runTask()
        val denied = waitReply("denied")
        assertEquals("UNSUPPORTED_MEDIA_TYPE", code(denied))
        assertNull(denied["error"]!!.jsonObject["httpStatus"])
        assertTrue(verified.isActive()); assertTrue(gate.isTrusted(view, binding.origin, true, binding, context))
        gate.invalidate(); Handler.drain()
    }

    @Test fun session401AlsoRetiresOtherContextsSharingTheNativeSession() {
        val paths = ConcurrentLinkedQueue<String>()
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            paths.add(chain.request().url.encodedPath)
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(401).message("unauthorized")
                .body(ByteArray(0).toResponseBody()).build()
        }.build()
        val verified = BotNativeWorkspaceVerifiedSession(binding, token, BotNativeWorkspaceRoutes.POLICY)
        val dispatcher = BotNativeWorkspaceJsonDispatcher(verified, client)
        val first = dispatcher.callback(view, gate, context, 1, { 1 }, { binding }, executor)
        val otherView = WebView(); val otherGate = BotNativeWorkspaceGate(); val otherContext = otherGate.open(otherView, binding)
        val other = dispatcher.callback(otherView, otherGate, otherContext, 1, { 1 }, { binding }, executor)
        send(first, "expired", "request", request())
        val otherMessage = buildJsonObject {
            put("v", 1); put("id", "other"); put("op", "request"); put("context", otherContext); put("args", request("/api/health"))
        }.toString()
        other.onPostMessage(otherView, WebMessageCompat(otherMessage), Uri(binding.origin), true, reply)
        runTask(); assertEquals("SESSION_ENDED", code(waitReply("expired")))
        runTask(); Handler.drain()
        assertEquals(listOf("/api/bots"), paths.toList())
        assertFalse(otherGate.isTrusted(otherView, binding.origin, true, binding, otherContext))
        assertFalse(replies.any { it["id"]!!.jsonPrimitive.content == "other" })
        gate.invalidate(); otherGate.invalidate(); Handler.drain()
    }

    @Test fun session401CancelsAlreadyStartedWorkInAnotherBoundContext() {
        val entered = CountDownLatch(1); val release = CountDownLatch(1); val finished = CountDownLatch(1)
        val stopped = AtomicInteger()
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            if (chain.request().url.encodedPath == "/api/health") {
                entered.countDown()
                try {
                    check(release.await(5, TimeUnit.SECONDS))
                    if (chain.call().isCanceled()) { stopped.incrementAndGet(); throw IOException("synthetic cancellation") }
                    response(chain)
                } finally { finished.countDown() }
            } else Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(401).message("unauthorized")
                .body(ByteArray(0).toResponseBody()).build()
        }.build()
        val verified = BotNativeWorkspaceVerifiedSession(binding, token, BotNativeWorkspaceRoutes.POLICY)
        val dispatcher = BotNativeWorkspaceJsonDispatcher(verified, client)
        val first = dispatcher.callback(view, gate, context, 1, { 1 }, { binding }, executor)
        val otherView = WebView(); val otherGate = BotNativeWorkspaceGate(); val otherContext = otherGate.open(otherView, binding)
        val other = dispatcher.callback(otherView, otherGate, otherContext, 1, { 1 }, { binding }, executor)
        try {
            val message = buildJsonObject {
                put("v", 1); put("id", "other"); put("op", "request"); put("context", otherContext); put("args", request("/api/health"))
            }.toString()
            other.onPostMessage(otherView, WebMessageCompat(message), Uri(binding.origin), true, reply)
            runTask(); assertTrue(entered.await(5, TimeUnit.SECONDS))
            send(first, "expired", "request", request()); runTask()
            assertEquals("SESSION_ENDED", code(waitReply("expired")))
            assertFalse(otherGate.isTrusted(otherView, binding.origin, true, binding, otherContext))
            release.countDown(); assertTrue(finished.await(5, TimeUnit.SECONDS)); Handler.drain()
            assertEquals(1, stopped.get()); assertFalse(replies.any { it["id"]!!.jsonPrimitive.content == "other" })
        } finally { release.countDown(); gate.invalidate(); otherGate.invalidate(); Handler.drain() }
    }

    @Test fun sessionRevocationAndDeliveryDecisionShareAnAtomicBoundary() {
        val verified = BotNativeWorkspaceVerifiedSession(binding, token, BotNativeWorkspaceRoutes.POLICY)
        val entered = CountDownLatch(1); val release = CountDownLatch(1); val ended = CountDownLatch(1)
        val deliveries = AtomicInteger()
        val delivery = Thread {
            verified.runIfActive {
                entered.countDown(); check(release.await(5, TimeUnit.SECONDS)); deliveries.incrementAndGet()
            }
        }
        delivery.start(); assertTrue(entered.await(5, TimeUnit.SECONDS))
        val retirement = Thread { verified.markEnded(); ended.countDown() }; retirement.start()
        try { assertFalse(ended.await(100, TimeUnit.MILLISECONDS)) }
        finally { release.countDown(); delivery.join(5000); retirement.join(5000) }
        assertFalse(delivery.isAlive); assertFalse(retirement.isAlive)
        assertEquals(1, deliveries.get())
        assertFalse(verified.runIfActive { deliveries.incrementAndGet() })
        assertEquals(1, deliveries.get())
    }
}

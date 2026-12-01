package com.wangzan101.mika.woowbot

import android.net.Uri
import android.os.Handler
import android.webkit.WebView
import androidx.webkit.JavaScriptReplyProxy
import androidx.webkit.WebMessageCompat
import java.nio.file.Files
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutionException
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import kotlinx.serialization.json.*
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.*
import org.junit.Test

/** Exercises a prepared-operation prototype, not the production ingress integration. */
class TransferAsyncCleanupTest {
    @Test fun idleSiblingTransferIsNotYetOwnedBySessionRetirement() {
        val dir = Files.createTempDirectory("transfer-idle-gap-").toFile()
        val peerDir = java.io.File(dir, "peer").apply { check(mkdir()) }
        val callerDir = java.io.File(dir, "caller").apply { check(mkdir()) }
        val worker = Executors.newCachedThreadPool(); val done = CountDownLatch(1)
        val releaseStart = CountDownLatch(1); val retirementDone = CountDownLatch(1)
        val binding = BotNativeWorkspaceGate.Binding("svc", "profile", "https://bot.example", "env", "native-session-id", true)
        val session = BotNativeWorkspaceVerifiedSession(binding, "synthetic-token", BotNativeWorkspaceRoutes.POLICY)
        val retirement = object : BotNativeWorkspaceSessionRetirement by session {
            override fun invalidateBoundContextsAsync(initiatingGate: BotNativeWorkspaceGate): java.util.concurrent.CompletionStage<Void> =
                session.invalidateBoundContextsAsync(initiatingGate).also { it.whenComplete { _, _ -> retirementDone.countDown() } }
        }
        val callerView = WebView(); val callerGate = BotNativeWorkspaceGate(); val callerContext = callerGate.open(callerView, binding)
        val peerView = WebView(); val peerGate = BotNativeWorkspaceGate(); val peerContext = peerGate.open(peerView, binding)
        assertTrue(session.attach(callerGate, callerView, callerContext)); assertTrue(session.attach(peerGate, peerView, peerContext))
        val unauthorized = AtomicReference<(() -> Unit)?>()
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(401).message("synthetic")
                .body("refused".toResponseBody()).build()
        }.build()
        try {
            BotNativeWorkspaceTransferDispatcher(session, peerContext, peerDir, client,
                onUpstreamUnauthorized = {}, resolveRequest = { null }).use { peer ->
                val open = buildJsonObject {
                    put("v", 1); put("id", "idle"); put("context", peerContext); put("op", "upload.open")
                    put("args", buildJsonObject {
                        put("path", "/api/files?name=a.csv&uploadId=12345678-1234-1234-1234-123456789abc")
                        put("contentType", "text/csv"); put("byteCount", 1)
                    })
                }
                assertTrue(Json.parseToJsonElement(peer.call(open).execute()).jsonObject["ok"]!!.jsonPrimitive.boolean)
                assertEquals(1, peerDir.listFiles()!!.size)
                BotNativeWorkspaceTransferDispatcher(session, callerContext, callerDir, client,
                    onUpstreamUnauthorized = { unauthorized.get()!!.invoke() }, resolveRequest = { null }).use { caller ->
                    val cb = BotNativeWorkspaceWebMessageCallback(callerView, callerGate, callerContext, 1, { 1 }, { binding }, worker, retirement) { request ->
                        val call = caller.call(request)
                        object : BotNativeWorkspacePreparedOperation {
                            override fun start(complete: (String) -> Unit, onUpstreamUnauthorized: () -> Unit) {
                                unauthorized.set(onUpstreamUnauthorized)
                                worker.execute { try { complete(call.execute()) } finally { done.countDown() } }
                            }
                            override fun cancel() { call.cancel() }
                            override fun afterStart() { check(releaseStart.await(5, TimeUnit.SECONDS)) }
                        }
                    }
                    val request = buildJsonObject {
                        put("v", 1); put("id", "expired"); put("context", callerContext); put("op", "download.open")
                        put("args", buildJsonObject { put("threadId", "t"); put("messageId", "m"); put("reference", "f") })
                    }
                    val reply = object : JavaScriptReplyProxy() { override fun postMessage(message: String) {} }
                    cb.onPostMessage(callerView, WebMessageCompat(request.toString()), Uri(binding.origin), true, reply)
                    assertTrue(done.await(5, TimeUnit.SECONDS))
                    // The response worker may finish before the start barrier releases the 401 callback.
                    assertTrue(session.isActive())
                    releaseStart.countDown()
                    assertTrue(retirementDone.await(5, TimeUnit.SECONDS)); Handler.drain()
                    assertFalse(session.isActive())
                    assertFalse(peerGate.isTrusted(peerView, binding.origin, true, binding, peerContext))
                    // This is a gap assertion: no registered owner has closed the idle peer store.
                    assertEquals(1, peerDir.listFiles()!!.size)
                }
            }
            assertEquals(0, peerDir.listFiles()!!.size)
        } finally { releaseStart.countDown(); worker.shutdownNow(); worker.awaitTermination(5, TimeUnit.SECONDS); dir.deleteRecursively() }
    }

    @Test fun syntheticTransfer401RetiresBoundSessionWhile403LeavesItActive() {
        for (status in listOf(401, 403)) {
            val dir = Files.createTempDirectory("transfer-http-status-").toFile()
            val worker = Executors.newSingleThreadExecutor(); val workerDone = CountDownLatch(1)
            val view = WebView(); val gate = BotNativeWorkspaceGate()
            val binding = BotNativeWorkspaceGate.Binding("svc", "profile", "https://bot.example", "env", "native-session-id", true)
            val context = gate.open(view, binding)
            val session = BotNativeWorkspaceVerifiedSession(binding, "synthetic-token", BotNativeWorkspaceRoutes.POLICY)
            assertTrue(session.attach(gate, view, context))
            val unauthorized = AtomicReference<(() -> Unit)?>()
            val replies = ConcurrentLinkedQueue<JsonObject>()
            val client = OkHttpClient.Builder().addInterceptor { chain ->
                Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(status).message("synthetic")
                    .body("refused".toResponseBody()).build()
            }.build()
            try {
                BotNativeWorkspaceTransferDispatcher(session, context, dir, client,
                    onUpstreamUnauthorized = { unauthorized.get()!!.invoke() }, resolveRequest = { null }).use { dispatcher ->
                    val callback = BotNativeWorkspaceWebMessageCallback(view, gate, context, 1, { 1 }, { binding }, worker, session) { request ->
                        val call = dispatcher.call(request)
                        object : BotNativeWorkspacePreparedOperation {
                            override fun start(complete: (String) -> Unit, onUpstreamUnauthorized: () -> Unit) {
                                unauthorized.set(onUpstreamUnauthorized)
                                worker.execute { try { complete(call.execute()) } finally { workerDone.countDown() } }
                            }
                            override fun cancel() { call.cancel() }
                        }
                    }
                    val reply = object : JavaScriptReplyProxy() { override fun postMessage(message: String) { replies.add(Json.parseToJsonElement(message).jsonObject) } }
                    val envelope = buildJsonObject {
                        put("v", 1); put("id", "download"); put("context", context); put("op", "download.open")
                        put("args", buildJsonObject { put("threadId", "t"); put("messageId", "m"); put("reference", "f") })
                    }
                    callback.onPostMessage(view, WebMessageCompat(envelope.toString()), Uri(binding.origin), true, reply)
                    assertTrue(workerDone.await(5, TimeUnit.SECONDS))
                    val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
                    while (replies.isEmpty() && System.nanoTime() < deadline) { Handler.drain(); Thread.sleep(5) }
                    Handler.drain(); val error = replies.single()["error"]!!.jsonObject
                    assertEquals(if (status == 401) "SESSION_ENDED" else "DOWNLOAD_REFUSED", error["code"]!!.jsonPrimitive.content)
                    assertEquals(status, error["httpStatus"]!!.jsonPrimitive.int)
                    assertEquals(status != 401, session.isActive())
                    assertEquals(0, dir.listFiles()!!.size)
                }
            } finally { worker.shutdownNow(); worker.awaitTermination(5, TimeUnit.SECONDS); dir.deleteRecursively() }
        }
    }

    @Test fun generationRetirementBeforeWorkerClaimPreventsCandidateFileAllocation() {
        val dir = Files.createTempDirectory("transfer-generation-").toFile()
        val cleanup = BotNativeWorkspaceCleanupExecutor(1, 2)
        val view = WebView(); val gate = BotNativeWorkspaceGate()
        val binding = BotNativeWorkspaceGate.Binding("svc", "profile", "https://bot.example", "env", "native-session-id", true)
        val context = gate.open(view, binding); val generation = AtomicLong(1); val entered = AtomicInteger()
        val session = BotNativeWorkspaceVerifiedSession(binding, "synthetic-token", BotNativeWorkspaceRoutes.POLICY)
        val cleanupStage = AtomicReference<java.util.concurrent.CompletionStage<Void>>(CompletableFuture.completedFuture(null))
        try {
            BotNativeWorkspaceTransferDispatcher(session, context, dir, OkHttpClient(), onUpstreamUnauthorized = {}, resolveRequest = { null }).use { dispatcher ->
                val envelope = buildJsonObject {
                    put("v", 1); put("id", "queued"); put("context", context); put("op", "upload.open")
                    put("args", buildJsonObject {
                        put("path", "/api/files?name=a.csv&uploadId=12345678-1234-1234-1234-123456789abc")
                        put("contentType", "text/csv"); put("byteCount", 1)
                    })
                }
                val call = dispatcher.call(envelope); val reservation = cleanup.reserve()!!
                val ticket = (gate.registerResult(view, binding.origin, true, binding, context, "queued",
                    cancellable = true, cleanup = { cleanupStage.get() }) {
                    cleanupStage.set(reservation.submit { call.cancel(); Unit })
                } as BotNativeWorkspaceGate.Registration.Accepted).ticket
                assertTrue(gate.startIfActive(view, binding.origin, true, binding, context, ticket) {})
                // The candidate worker is deliberately delayed until the old document is retired.
                gate.invalidate().toCompletableFuture().get(5, TimeUnit.SECONDS)
                generation.set(2); val replacement = gate.open(view, binding)
                val claimed = gate.claimStartedIfActive(view, binding.origin, true, binding, context, ticket,
                    guard = { generation.get() == 1L }) { entered.incrementAndGet() }
                if (claimed) call.execute()
                assertFalse(claimed); assertEquals(0, entered.get()); assertEquals(0, dir.listFiles()!!.size)
                assertTrue(gate.isTrusted(view, binding.origin, true, binding, replacement))
                gate.invalidate().toCompletableFuture().get(5, TimeUnit.SECONDS)
            }
        } finally { dir.deleteRecursively() }
    }

    @Test fun failedCleanupDoesNotProduceSuccessfulCancellationReplies() {
        val view = WebView(); val gate = BotNativeWorkspaceGate()
        val binding = BotNativeWorkspaceGate.Binding("svc", "profile", "https://bot.example", "env", "session", true)
        val context = gate.open(view, binding)
        val completion = CompletableFuture<Void>()
        val replies = ConcurrentLinkedQueue<JsonObject>()
        val callback = BotNativeWorkspaceWebMessageCallback(view, gate, context, 1, { 1 }, { binding }, java.util.concurrent.Executor { it.run() }) { _ ->
            object : BotNativeWorkspacePreparedOperation {
                override fun start(complete: (String) -> Unit, onUpstreamUnauthorized: () -> Unit) { }
                override fun cancel() { error("must use asynchronous cancellation") }
                override fun cancelAsync() = completion
            }
        }
        val reply = object : JavaScriptReplyProxy() { override fun postMessage(message: String) { replies.add(Json.parseToJsonElement(message).jsonObject) } }
        fun send(id: String, op: String, args: JsonObject) {
            val message = buildJsonObject { put("v", 1); put("id", id); put("context", context); put("op", op); put("args", args) }
            callback.onPostMessage(view, WebMessageCompat(message.toString()), Uri(binding.origin), true, reply)
        }
        send("target", "request", buildJsonObject {})
        send("cancel", "cancel", buildJsonObject { put("requestId", "target") })
        Handler.drain(); assertTrue(replies.isEmpty())
        completion.completeExceptionally(IllegalStateException("cleanup failed")); Handler.drain()
        assertEquals(2, replies.size)
        replies.forEach { assertEquals("NETWORK_FAILURE", it["error"]!!.jsonObject["code"]!!.jsonPrimitive.content) }
        try { gate.invalidate().toCompletableFuture().get(); fail("retirement must expose cleanup failure") }
        catch (expected: ExecutionException) { assertTrue(expected.cause is IllegalStateException) }
    }

    @Test fun boundedReservationsNeverExecuteOnCallerAndExposeFailure() {
        val executor = BotNativeWorkspaceCleanupExecutor(workers = 1, queued = 1)
        val entered = CountDownLatch(1); val release = CountDownLatch(1)
        val first = executor.reserve()!!; val second = executor.reserve()!!
        assertNull(executor.reserve())
        val running = first.submit { entered.countDown(); check(release.await(5, TimeUnit.SECONDS)) }
        assertTrue(entered.await(5, TimeUnit.SECONDS))
        val failed = second.submit { throw IllegalStateException("synthetic cleanup failure") }
        assertFalse(running.toCompletableFuture().isDone); assertFalse(failed.toCompletableFuture().isDone)
        assertNull(executor.reserve())
        release.countDown(); running.toCompletableFuture().get(5, TimeUnit.SECONDS)
        try { failed.toCompletableFuture().get(5, TimeUnit.SECONDS); fail("failure must be surfaced") }
        catch (expected: ExecutionException) { assertTrue(expected.cause is IllegalStateException) }
        val reused = executor.reserve(); assertNotNull(reused); reused!!.close()
    }

    @Test fun blockedChunkCleanupDoesNotBlockCallbackOrGateAndRepliesWaitForCleanup() {
        val dir = Files.createTempDirectory("transfer-async-cleanup-").toFile()
        val worker = Executors.newCachedThreadPool(); val cleanup = BotNativeWorkspaceCleanupExecutor(1, 2)
        val moved = CountDownLatch(1); val release = CountDownLatch(1); val cancelling = CountDownLatch(1)
        val view = WebView(); val gate = BotNativeWorkspaceGate()
        val binding = BotNativeWorkspaceGate.Binding("svc", "profile", "https://bot.example", "env", "native-session-id", true)
        val context = gate.open(view, binding)
        val verified = BotNativeWorkspaceVerifiedSession(binding, "synthetic-token", BotNativeWorkspaceRoutes.POLICY)
        val replies = ConcurrentLinkedQueue<JsonObject>()
        try {
            BotNativeWorkspaceTransferDispatcher(verified, context, dir, OkHttpClient(), onUpstreamUnauthorized = {},
                resolveRequest = { null }, afterChunkIo = { if (it == "upload.write") { moved.countDown(); check(release.await(5, TimeUnit.SECONDS)) } },
                onCancelForTest = { cancelling.countDown() }).use { dispatcher ->
                fun envelope(id: String, op: String, args: JsonObject) = buildJsonObject {
                    put("v", 1); put("id", id); put("context", context); put("op", op); put("args", args)
                }
                val opened = Json.parseToJsonElement(dispatcher.call(envelope("open", "upload.open", buildJsonObject {
                    put("path", "/api/files?name=a.csv&uploadId=12345678-1234-1234-1234-123456789abc")
                    put("contentType", "text/csv"); put("byteCount", 1)
                })).execute()).jsonObject
                val handle = opened["result"]!!.jsonObject["transfer"]!!.jsonPrimitive.content
                val callback = BotNativeWorkspaceWebMessageCallback(view, gate, context, 1, { 1 }, { binding }, worker) { request ->
                    val call = dispatcher.call(request)
                    val reservation = checkNotNull(cleanup.reserve())
                    object : BotNativeWorkspacePreparedOperation {
                        override fun start(complete: (String) -> Unit, onUpstreamUnauthorized: () -> Unit) {
                            worker.execute { complete(call.execute()) }
                        }
                        override fun cancel() { error("blocking cancellation must not run on caller") }
                        override fun cancelAsync() = reservation.submit { call.cancel(); Unit }
                    }
                }
                val reply = object : JavaScriptReplyProxy() { override fun postMessage(message: String) { replies.add(Json.parseToJsonElement(message).jsonObject) } }
                fun send(request: JsonObject) = callback.onPostMessage(view, WebMessageCompat(request.toString()), Uri(binding.origin), true, reply)
                send(envelope("write", "upload.write", buildJsonObject { put("transfer", handle); put("sequence", 0); put("bytesBase64", "AQ==") }))
                assertTrue(moved.await(5, TimeUnit.SECONDS))
                val returned = CountDownLatch(1)
                val ui = Thread({ send(envelope("cancel", "cancel", buildJsonObject { put("requestId", "write") })); returned.countDown() }, "synthetic-webview")
                ui.start()
                try {
                    assertTrue(cancelling.await(5, TimeUnit.SECONDS)); assertTrue("UI callback must return", returned.await(1, TimeUnit.SECONDS))
                    assertTrue("gate remains available", gate.isTrusted(view, binding.origin, true, binding, context))
                    Handler.drain(); assertTrue("neither reply may claim cleanup finished", replies.isEmpty())
                } finally { release.countDown(); ui.join(5000) }
                val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
                while (replies.size < 2 && System.nanoTime() < deadline) { Handler.drain(); Thread.sleep(5) }
                Handler.drain(); assertEquals(2, replies.size)
                assertEquals("CANCELLED", replies.single { it["id"]!!.jsonPrimitive.content == "write" }["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
                assertTrue(replies.single { it["id"]!!.jsonPrimitive.content == "cancel" }["result"]!!.jsonObject["cancelled"]!!.jsonPrimitive.boolean)
                assertEquals(0, dir.listFiles()!!.size)
                gate.invalidate().toCompletableFuture().get(5, TimeUnit.SECONDS)
            }
        } finally { release.countDown(); worker.shutdownNow(); worker.awaitTermination(5, TimeUnit.SECONDS); dir.deleteRecursively() }
    }
}

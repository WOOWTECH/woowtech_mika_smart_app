package com.wangzan101.mika.woowbot

import android.net.Uri
import android.os.Handler
import android.webkit.WebView
import androidx.webkit.JavaScriptReplyProxy
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CompletionStage
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import kotlinx.serialization.json.*
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.*
import org.junit.Test

/** Test-only composition. No WebView, native session, or renderer is authenticated here. */
class JointTransferIngressHarnessTest {
    private class ManualExecutor : Executor {
        private val tasks = ConcurrentLinkedQueue<Runnable>()
        override fun execute(command: Runnable) { tasks.add(command) }
        fun drain() { while (true) (tasks.poll() ?: return).run() }
    }
    private class Time : BotNativeWorkspaceIngressCandidate.Clock, BotNativeWorkspaceIngressCandidate.Watchdog {
        override fun nowNanos() = 0L
        override fun schedule(deadlineNanos: Long, timeout: () -> Unit) = BotNativeWorkspaceIngressCandidate.Timer { }
    }
    private val binding = BotNativeWorkspaceGate.Binding("service", "profile", "https://fixture.example", "env", "session-fixture", true)
    private val uploadPath = "/api/files?name=a.csv&uploadId=12345678-1234-1234-1234-123456789abc"
    private fun upload() = buildJsonObject { put("path", uploadPath); put("contentType", "text/csv"); put("byteCount", 1) }
    private fun download(reference: String = "file") = buildJsonObject { put("threadId", "t"); put("messageId", "m"); put("reference", reference) }
    private fun transfer(handle: String) = buildJsonObject { put("transfer", handle) }
    private fun write(handle: String) = buildJsonObject { put("transfer", handle); put("sequence", 0); put("bytesBase64", "AQ==") }
    private fun cancel(id: String) = buildJsonObject { put("requestId", id) }
    private fun response(chain: okhttp3.Interceptor.Chain, status: Int = 200) =
        Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(status).message("synthetic")
            .header("Content-Type", "application/octet-stream").body(byteArrayOf(1, 2).toResponseBody()).build()

    private inner class Harness(client: OkHttpClient = OkHttpClient(),
        afterChunk: (String) -> Unit = {}, afterCancel: () -> Unit = {}, afterClaim: (String) -> Unit = {},
        beforeBroker: (String) -> Unit = {},
        private val beforeGateStart: () -> Unit = {}, private val afterPreparedStart: () -> Unit = {},
        delete: (File) -> Boolean = { it.delete() },
        cleanup: BotNativeWorkspaceCleanupExecutor = BotNativeWorkspaceCleanupExecutor(2, 32)) {
        val root = Files.createTempDirectory("joint-ingress-").toFile()
        val session = BotNativeWorkspaceVerifiedSession(binding, "synthetic-bearer", BotNativeWorkspaceRoutes.POLICY)
        val owner = BotNativeWorkspaceTransferJointOwner(session, client, cleanup = cleanup,
            afterChunkIo = afterChunk, afterCancelForTest = afterCancel,
            afterWorkerClaimForTest = afterClaim, beforeBrokerForTest = beforeBroker, deleteStagingForTest = delete)
        val decode = ManualExecutor(); val time = Time()
        val dispatch = Executors.newFixedThreadPool(4)
        val failures = ConcurrentLinkedQueue<Throwable>()
        val documents = CopyOnWriteArrayList<Doc>()
        val pendingUnauthorized = AtomicReference<CompletableFuture<Boolean>?>(null)

        // Test-only acknowledgement bridge; session and gates now own transfer retirement.
        val retirement = object : BotNativeWorkspaceSessionRetirement {
            override fun markEnded() {
                session.markEnded()
                pendingUnauthorized.getAndSet(null)?.let { ack -> dispatch.execute { ack.complete(true) } }
            }
            override fun invalidateBoundContexts() { invalidateBoundContextsAsync() }
            override fun invalidateBoundContextsAsync(): CompletionStage<Void> = session.invalidateBoundContextsAsync()
            override fun invalidateBoundContextsAsync(initiatingGate: BotNativeWorkspaceGate): CompletionStage<Void> =
                session.invalidateBoundContextsAsync(initiatingGate)
            override fun afterSessionTerminal(initiatingGate: BotNativeWorkspaceGate) = session.afterSessionTerminal(initiatingGate)
            override fun onCancellationFailure(failure: Throwable) { failures.add(failure); session.onCancellationFailure(failure) }
            override fun onTerminalScheduleFailure() = session.onTerminalScheduleFailure()
            override fun runIfActive(block: () -> Unit) = session.runIfActive(block)
        }

        inner class Doc(name: String) {
            val dir = File(root, name).apply { check(mkdir()) }
            val view = WebView(); val gate = session.gateCandidate(); val context = gate.open(view, binding)
            val source = BotNativeWorkspaceIngressCandidate.Source(view, binding.origin, true, 1)
            val identity = BotNativeWorkspaceLifecycleCandidate.Identity(view, binding.origin, true, 1)
            val lifecycle = session.lifecycleCandidate(identity) { time.nowNanos() }
            val owned: BotNativeWorkspaceTransferJointOwner.Document
            val ui = ConcurrentLinkedQueue<() -> Unit>()
            val replies = ConcurrentLinkedQueue<JsonObject>()
            @Volatile var current = true
            private val reply = object : JavaScriptReplyProxy() {
                override fun postMessage(message: String) { replies.add(Json.parseToJsonElement(message).jsonObject) }
            }
            lateinit var callback: BotNativeWorkspaceWebMessageCallback
            val host = object : BotNativeWorkspaceIngressCandidate.Host {
                override fun admitIfAuthorized(source: BotNativeWorkspaceIngressCandidate.Source, action: () -> Unit): Boolean {
                    var admitted = false
                    session.runIfActive {
                        if (current && source.view === view && source.origin == binding.origin && source.mainFrame && source.generation == 1L &&
                            gate.isTrusted(view, source.origin, true, binding, context, lifecycle::allowsStartUnderBoundary)) {
                            action(); admitted = true
                        }
                    }
                    return admitted
                }
                override fun retireAndCancelIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source): CompletionStage<Boolean> {
                    if (!current || source.view !== view || source.generation != 1L) return CompletableFuture.completedFuture(false)
                    return gate.invalidateIfCurrent(view, binding, context).thenApply { true }
                }
                override fun postToDocumentThread(action: () -> Unit) { ui.add(action) }
                override fun freezeIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source) { }
                override fun startCandidate(source: BotNativeWorkspaceIngressCandidate.Source, envelope: JsonObject) { }
                override fun afterStartCandidate(source: BotNativeWorkspaceIngressCandidate.Source, envelope: JsonObject, finished: () -> Unit) {
                    ui.add { try { callback.onDecodedMessage(view, envelope, Uri(source.origin), source.mainFrame, reply) } finally { finished() } }
                }
                override fun onFreezeScheduleFailure(source: BotNativeWorkspaceIngressCandidate.Source) { }
                override fun onCancellationFailure(source: BotNativeWorkspaceIngressCandidate.Source, failure: Throwable) { failures.add(failure) }
            }
            val ingress = BotNativeWorkspaceIngressCandidate(source, host, decode, time, time, sharedLifecycle = lifecycle)

            init {
                check(session.ownsBoundary(gate, lifecycle, identity))
                check(session.attachIngress(gate, view, context, 1, lifecycle, ingress))
                owned = owner.openBoundDocument(view, gate, context, 1, lifecycle, ingress, dir).toCompletableFuture().get(5, TimeUnit.SECONDS)
                callback = BotNativeWorkspaceWebMessageCallback(view, gate, context, 1, { if (current) 1 else 2 },
                    { binding.takeIf { current && session.isActive() } }, dispatch, retirement,
                    { binding.takeIf { current } }, lifecycle::allowsStartUnderBoundary, beforeGateStart) { envelope -> prepare(envelope) }
                documents.add(this)
            }

            /** prepare creates no owner operation; start and cancel remain prompt under the gate. */
            private fun prepare(envelope: JsonObject): BotNativeWorkspacePreparedOperation = object : BotNativeWorkspacePreparedOperation {
                private val lock = Any()
                private var cancelled = false
                private var operation: BotNativeWorkspaceTransferJointOwner.Operation? = null
                private var unauthorized: CompletableFuture<Boolean>? = null
                override fun start(complete: (String) -> Unit, onUpstreamUnauthorized: () -> Unit) {
                    when (val admitted = owned.submit(envelope) {
                        val ack = CompletableFuture<Boolean>()
                        val wasCancelled = synchronized(lock) { unauthorized = ack; cancelled }
                        check(pendingUnauthorized.compareAndSet(null, ack))
                        if (wasCancelled) ack.complete(false) else onUpstreamUnauthorized()
                        if (!session.isActive()) ack.complete(true)
                        ack.whenComplete { _, _ -> pendingUnauthorized.compareAndSet(ack, null) }
                        ack
                    }) {
                        is BotNativeWorkspaceTransferJointOwner.Admission.Rejected -> complete(error(envelope, admitted.code))
                        is BotNativeWorkspaceTransferJointOwner.Admission.Accepted -> {
                            val op = admitted.operation
                            val cancelNow = synchronized(lock) { operation = op; cancelled }
                            if (cancelNow) op.cancel()
                            op.result.whenComplete { response, failure ->
                                if (failure == null) {
                                    val status = runCatching { Json.parseToJsonElement(response).jsonObject["error"]?.jsonObject?.get("httpStatus")?.jsonPrimitive?.intOrNull }.getOrNull()
                                    if (status != 401) complete(response)
                                } else if (failure is BotNativeWorkspaceTransferJointOwner.UnauthorizedRetirementFailure ||
                                    failure.cause is BotNativeWorkspaceTransferJointOwner.UnauthorizedRetirementFailure) Unit
                                else complete(error(envelope, "NETWORK_FAILURE"))
                            }
                        }
                    }
                }
                override fun cancel() { cancelAsync() }
                override fun afterStart() = afterPreparedStart()
                override fun cancelAsync(): CompletionStage<Void> {
                    val op = synchronized(lock) { cancelled = true; unauthorized?.complete(false); operation } ?: return CompletableFuture.completedFuture(null)
                    op.cancel()
                    // cancel() can lose to owner retirement; the ticket still waits for that exact operation.
                    return op.settled.thenApply { null }
                }
            }
            private fun error(envelope: JsonObject, code: String) = buildJsonObject {
                put("v", 1); put("id", envelope["id"]!!); put("context", context); put("ok", false)
                put("error", buildJsonObject { put("code", code); put("retryable", false) })
            }.toString()
            fun post(id: String, op: String, args: JsonObject = buildJsonObject {}): BotNativeWorkspaceIngressCandidate.Result {
                val raw = buildJsonObject { put("v", 1); put("id", id); put("op", op); put("context", context); put("args", args) }.toString()
                return ingress.accept(source) { raw }
            }
            fun reply(id: String) = replies.firstOrNull { it["id"]!!.jsonPrimitive.content == id }
            fun retire(): CompletionStage<Void> = CompletableFuture.allOf(ingress.invalidate().toCompletableFuture(),
                gate.invalidateIfCurrent(view, binding, context).toCompletableFuture())
        }
        fun doc(name: String) = Doc(name)
        fun pump() { decode.drain(); documents.forEach { d -> while (true) (d.ui.poll() ?: break).invoke() }; Handler.drain() }
        fun until(message: String, predicate: () -> Boolean) {
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
            while (System.nanoTime() < deadline) { pump(); if (predicate()) return; Thread.sleep(5) }
            fail(message)
        }
        fun close() {
            documents.forEach { runCatching { it.retire() } }
            runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }
            dispatch.shutdown(); dispatch.awaitTermination(5, TimeUnit.SECONDS); pump(); root.deleteRecursively()
        }
    }

    private fun awaitReply(h: Harness, d: Harness.Doc, id: String): JsonObject {
        h.until("missing reply $id") { d.reply(id) != null }
        return d.reply(id)!!
    }
    private fun openUpload(h: Harness, d: Harness.Doc, id: String): String {
        assertEquals(BotNativeWorkspaceIngressCandidate.Result.ACCEPTED, d.post(id, "upload.open", upload()))
        return awaitReply(h, d, id)["result"]!!.jsonObject["transfer"]!!.jsonPrimitive.content
    }
    private fun code(response: JsonObject) = response["error"]!!.jsonObject["code"]!!.jsonPrimitive.content

    @Test fun realIngressSharesTransferQuotaAndRejectsUntrustedSource() {
        val client = OkHttpClient.Builder().addInterceptor { chain -> response(chain) }.build(); val h = Harness(client)
        try {
            val d = h.doc("quota")
            var inspected = false
            val hostile = BotNativeWorkspaceIngressCandidate.Source(d.view, binding.origin, false, 1)
            assertEquals(BotNativeWorkspaceIngressCandidate.Result.UNAUTHORIZED, d.ingress.accept(hostile) { inspected = true; "{}" })
            assertFalse(inspected)
            val first = openUpload(h, d, "one"); openUpload(h, d, "two")
            d.post("overflow", "download.open", download()); assertEquals("BUSY", code(awaitReply(h, d, "overflow")))
            d.post("free", "transfer.cancel", transfer(first))
            assertTrue(awaitReply(h, d, "free")["result"]!!.jsonObject["cancelled"]!!.jsonPrimitive.boolean)
            d.post("download", "download.open", download())
            val handle = awaitReply(h, d, "download")["result"]!!.jsonObject["transfer"]!!.jsonPrimitive.content
            d.post("read", "download.read", buildJsonObject { put("transfer", handle); put("maxBytes", 2) })
            assertFalse(awaitReply(h, d, "read")["result"]!!.jsonObject["eof"]!!.jsonPrimitive.boolean)
            d.post("eof", "download.read", buildJsonObject { put("transfer", handle); put("maxBytes", 2) })
            assertTrue(awaitReply(h, d, "eof")["result"]!!.jsonObject["eof"]!!.jsonPrimitive.boolean)
            assertTrue(h.session.isActive())
        } finally { h.close() }
    }

    @Test fun actualCallbackWaitsForBlockedOwnerCancellationAndPreservesPeer() {
        val moved = CountDownLatch(1); val release = CountDownLatch(1)
        val h = Harness(afterChunk = { if (it == "upload.write") { moved.countDown(); check(release.await(5, TimeUnit.SECONDS)) } })
        try {
            val d = h.doc("cancel"); val target = openUpload(h, d, "target"); openUpload(h, d, "peer")
            d.post("write", "upload.write", write(target)); h.until("chunk did not start") { moved.count == 0L }
            d.post("cancel-write", "cancel", cancel("write"))
            val returned = CountDownLatch(1)
            val ui = Thread { h.pump(); returned.countDown() }; ui.start()
            try {
                assertTrue("gate cancellation blocked UI", returned.await(1, TimeUnit.SECONDS))
                h.pump(); assertNull(d.reply("write")); assertNull(d.reply("cancel-write"))
            } finally { release.countDown(); ui.join(5000) }
            assertEquals("CANCELLED", code(awaitReply(h, d, "write")))
            assertTrue(awaitReply(h, d, "cancel-write")["result"]!!.jsonObject["cancelled"]!!.jsonPrimitive.boolean)
            assertEquals(1, d.dir.listFiles()!!.size); assertTrue(h.session.isActive())
        } finally { release.countDown(); h.close() }
    }

    @Test fun cancelledTicketKeepsItsIdUntilReplyAndReuseCannotCancelOldOrPeer() {
        val moved = CountDownLatch(1); val release = CountDownLatch(1)
        val h = Harness(afterChunk = { if (it == "upload.write") { moved.countDown(); check(release.await(5, TimeUnit.SECONDS)) } })
        try {
            val d = h.doc("reuse"); val target = openUpload(h, d, "target"); openUpload(h, d, "peer")
            d.post("same-id", "upload.write", write(target)); h.until("chunk did not start") { moved.count == 0L }
            d.post("cancel-one", "cancel", cancel("same-id")); h.pump()
            d.post("same-id", "upload.open", upload()); h.pump()
            assertNull(d.reply("same-id")); release.countDown()
            assertEquals("CANCELLED", code(awaitReply(h, d, "same-id")))
            assertTrue(awaitReply(h, d, "cancel-one")["result"]!!.jsonObject["cancelled"]!!.jsonPrimitive.boolean)
            d.post("same-id", "upload.open", upload())
            h.until("reused ID did not reply") { d.replies.count { it["id"]!!.jsonPrimitive.content == "same-id" } == 2 }
            val reused = d.replies.filter { it["id"]!!.jsonPrimitive.content == "same-id" }.last()
            assertTrue(reused["ok"]!!.jsonPrimitive.boolean)
            d.post("cancel-again", "cancel", cancel("same-id"))
            assertFalse(awaitReply(h, d, "cancel-again")["result"]!!.jsonObject["cancelled"]!!.jsonPrimitive.boolean)
            assertEquals(2, d.dir.listFiles()!!.size); assertTrue(h.session.isActive())
        } finally { release.countDown(); h.close() }
    }

    @Test fun early401WaitsForStartBarrierThenUsesActiveSessionSelection() {
        val afterStart = CountDownLatch(1); val release = CountDownLatch(1)
        val h = Harness(OkHttpClient.Builder().addInterceptor { chain -> response(chain, 401) }.build(),
            afterPreparedStart = { afterStart.countDown(); check(release.await(5, TimeUnit.SECONDS)) })
        try {
            val d = h.doc("early"); d.post("early-401", "download.open", download())
            h.until("401 did not reach start barrier") { afterStart.count == 0L && h.pendingUnauthorized.get() != null }
            assertTrue(h.session.isActive()); assertNull(d.reply("early-401"))
            release.countDown()
            h.until("terminal 401 was not delivered") { d.reply("early-401") != null }
            assertEquals("SESSION_ENDED", code(d.reply("early-401")!!)); assertFalse(h.session.isActive())
        } finally { release.countDown(); h.close() }
    }

    @Test fun gateRetirementBeforeQueued401ClaimDoesNotEndSharedSession() {
        val afterStart = CountDownLatch(1); val release = CountDownLatch(1)
        val h = Harness(OkHttpClient.Builder().addInterceptor { chain -> response(chain, 401) }.build(),
            afterPreparedStart = { afterStart.countDown(); check(release.await(5, TimeUnit.SECONDS)) })
        try {
            val d = h.doc("stale"); d.post("stale-401", "download.open", download())
            h.until("401 did not reach barrier") { afterStart.count == 0L && h.pendingUnauthorized.get() != null }
            val retired = d.retire().toCompletableFuture()
            release.countDown(); retired.get(5, TimeUnit.SECONDS); h.pump()
            assertTrue(h.session.isActive()); assertNull(d.reply("stale-401"))
            h.owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS)
            assertTrue(h.session.isActive())
        } finally { release.countDown(); h.close() }
    }

    @Test fun callback401RetiresSiblingIdleTransferWhile403PreservesSession() {
        for (status in listOf(401, 403)) {
            val h = Harness(OkHttpClient.Builder().addInterceptor { chain -> response(chain, status) }.build())
            try {
                val caller = h.doc("caller"); val peer = h.doc("peer"); openUpload(h, peer, "idle")
                caller.post("denied", "download.open", download())
                val reply = awaitReply(h, caller, "denied")
                assertEquals(if (status == 401) "SESSION_ENDED" else "DOWNLOAD_REFUSED", code(reply))
                assertEquals(status, reply["error"]!!.jsonObject["httpStatus"]!!.jsonPrimitive.int)
                h.pump(); assertEquals(1, caller.replies.count { it["id"]!!.jsonPrimitive.content == "denied" })
                if (status == 401) {
                    assertFalse(h.session.isActive()); assertEquals(0, peer.dir.listFiles()!!.size)
                    assertFalse(peer.gate.isTrusted(peer.view, binding.origin, true, binding, peer.context))
                } else { assertTrue(h.session.isActive()); assertEquals(1, peer.dir.listFiles()!!.size) }
            } finally { h.close() }
        }
    }

    @Test fun actualJson401RetiresBoundIdleTransferAndRepliesOnce() {
        val client = OkHttpClient.Builder().addInterceptor { chain -> response(chain, 401) }.build()
        val h = Harness(client)
        try {
            val caller = h.doc("json-caller"); val peer = h.doc("json-peer")
            openUpload(h, peer, "idle")
            val callback = BotNativeWorkspaceJsonDispatcher(h.session, client).callbackForIngress(
                caller.view, caller.gate, caller.context, 1, caller.lifecycle, caller.ingress,
                { 1 }, { binding }, h.dispatch)
            val replies = ConcurrentLinkedQueue<JsonObject>()
            val reply = object : JavaScriptReplyProxy() {
                override fun postMessage(message: String) { replies.add(Json.parseToJsonElement(message).jsonObject) }
            }
            val request = buildJsonObject {
                put("v", 1); put("id", "json-401"); put("context", caller.context); put("op", "request")
                put("args", buildJsonObject { put("method", "GET"); put("path", "/api/bots"); put("headers", buildJsonObject {}) })
            }
            callback.onDecodedMessage(caller.view, request, Uri(binding.origin), true, reply)
            h.until("JSON 401 missing") { replies.isNotEmpty() }
            assertEquals(1, replies.size); assertEquals("SESSION_ENDED", code(replies.single()))
            assertEquals(401, replies.single()["error"]!!.jsonObject["httpStatus"]!!.jsonPrimitive.int)
            assertFalse(h.session.isActive()); assertEquals(0, peer.dir.listFiles()!!.size)
            assertFalse(peer.gate.isTrusted(peer.view, binding.origin, true, binding, peer.context))
            h.pump(); assertEquals(1, replies.size)
        } finally { h.close() }
    }

    @Test fun actualSseCandidateAndBoundTransferShareGateRetirement() {
        val h = Harness()
        try {
            val current = h.doc("sse-transfer"); val peer = h.doc("peer")
            openUpload(h, current, "current"); openUpload(h, peer, "peer")
            BotNativeWorkspaceJsonDispatcher(h.session).callbackForIngress(
                current.view, current.gate, current.context, 1, current.lifecycle, current.ingress,
                { 1 }, { binding }, h.dispatch, enableSseCandidate = true)
            current.retire().toCompletableFuture().get(5, TimeUnit.SECONDS)
            assertEquals(0, current.dir.listFiles()!!.size)
            assertEquals(1, peer.dir.listFiles()!!.size)
            assertTrue(h.session.isActive())
            assertTrue(peer.gate.isTrusted(peer.view, binding.origin, true, binding, peer.context))
        } finally { h.close() }
    }

    @Test fun navigationWaitsForBlockedTransferWithoutBlockingCallerOrRetiringPeer() {
        val entered = CountDownLatch(1); val release = CountDownLatch(1)
        val h = Harness(afterChunk = { if (it == "upload.write") { entered.countDown(); check(release.await(5, TimeUnit.SECONDS)) } })
        try {
            val current = h.doc("navigation"); val peer = h.doc("navigation-peer")
            val handle = openUpload(h, current, "nav-open"); openUpload(h, peer, "peer-open")
            current.post("nav-write", "upload.write", write(handle)); h.until("write did not start") { entered.count == 0L }
            val returned = CountDownLatch(1); val pending = AtomicReference<CompletionStage<Void>>()
            val caller = Thread { pending.set(current.retire()); returned.countDown() }; caller.start()
            try {
                assertTrue("navigation must return promptly", returned.await(1, TimeUnit.SECONDS))
                assertFalse(pending.get().toCompletableFuture().isDone)
                assertTrue(h.session.isActive()); assertEquals(1, peer.dir.listFiles()!!.size)
                release.countDown(); pending.get().toCompletableFuture().get(5, TimeUnit.SECONDS); h.pump()
                assertEquals(0, current.dir.listFiles()!!.size); assertNull(current.reply("nav-write"))
                assertEquals(1, peer.dir.listFiles()!!.size); assertTrue(h.session.isActive())
            } finally { release.countDown(); caller.join(5000) }
        } finally { release.countDown(); h.close() }
    }

    @Test fun callback401WaitsForBlockedSiblingAndItsCleanup() {
        val moved = CountDownLatch(1); val release = CountDownLatch(1)
        val h = Harness(OkHttpClient.Builder().addInterceptor { chain -> response(chain, 401) }.build(),
            afterChunk = { if (it == "upload.write") { moved.countDown(); check(release.await(5, TimeUnit.SECONDS)) } })
        try {
            val caller = h.doc("caller"); val peer = h.doc("peer"); val handle = openUpload(h, peer, "idle")
            peer.post("blocked", "upload.write", write(handle)); h.until("peer write did not start") { moved.count == 0L }
            caller.post("unauthorized", "download.open", download()); h.until("session did not retire") { !h.session.isActive() }
            assertNull(caller.reply("unauthorized")); assertNull(peer.reply("blocked")); assertEquals(1, peer.dir.listFiles()!!.size)
            release.countDown()
            assertEquals("SESSION_ENDED", code(awaitReply(h, caller, "unauthorized")))
            assertEquals(0, peer.dir.listFiles()!!.size); assertNull(peer.reply("blocked"))
        } finally { release.countDown(); h.close() }
    }

    @Test fun callback401WaitsForFailedSiblingCloseAndReportsFailure() {
        val h = Harness(OkHttpClient.Builder().addInterceptor { chain -> response(chain, 401) }.build(),
            delete = { file -> if (file.name.startsWith("workspace-upload-")) false else file.delete() })
        try {
            val caller = h.doc("caller"); val peer = h.doc("peer"); openUpload(h, peer, "idle")
            caller.post("unauthorized", "download.open", download())
            val terminal = awaitReply(h, caller, "unauthorized")
            assertEquals("SESSION_ENDED", code(terminal)); assertEquals(401, terminal["error"]!!.jsonObject["httpStatus"]!!.jsonPrimitive.int)
            assertFalse(h.session.isActive()); assertTrue(h.session.hadCancellationFailure()); assertTrue(h.failures.isNotEmpty())
            assertEquals(1, peer.dir.listFiles()!!.size)
            try { h.owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS); fail("failed close must fail retirement") }
            catch (_: java.util.concurrent.ExecutionException) { }
        } finally { h.close() }
    }

    @Test fun retiringDuringGatePreparationPreventsOwnerAdmissionAndAllowsReplacement() {
        val entered = CountDownLatch(1); val release = CountDownLatch(1); val once = AtomicInteger()
        val h = Harness(beforeGateStart = {
            if (once.getAndIncrement() == 0) { entered.countDown(); check(release.await(5, TimeUnit.SECONDS)) }
        })
        try {
            val old = h.doc("old"); old.post("old-open", "upload.open", upload())
            h.until("preparation did not reach gate") { entered.count == 0L }
            val retirement = old.retire().toCompletableFuture(); assertFalse(retirement.isDone)
            release.countDown(); retirement.get(5, TimeUnit.SECONDS); old.current = false; h.pump()
            assertNull(old.reply("old-open")); assertEquals(0, old.dir.listFiles()!!.size)
            assertEquals(BotNativeWorkspaceIngressCandidate.Result.UNAUTHORIZED, old.post("late", "upload.open", upload()))
            val fresh = h.doc("fresh"); openUpload(h, fresh, "fresh-open")
            assertEquals(1, fresh.dir.listFiles()!!.size); assertTrue(h.session.isActive())
        } finally { release.countDown(); h.close() }
    }

    @Test fun retiredExactTicketCannotTurnLate401IntoSessionRetirement() {
        val entered = CountDownLatch(1); val release = CountDownLatch(1)
        val h = Harness(OkHttpClient.Builder().addInterceptor { chain ->
            entered.countDown(); check(release.await(5, TimeUnit.SECONDS)); response(chain, 401)
        }.build())
        try {
            val old = h.doc("old"); old.post("late-401", "download.open", download())
            h.until("network did not start") { entered.count == 0L }
            val retirement = old.retire().toCompletableFuture(); assertFalse(retirement.isDone)
            release.countDown(); retirement.get(5, TimeUnit.SECONDS); old.current = false; h.pump()
            assertNull(old.reply("late-401")); assertTrue(h.session.isActive())
            val fresh = h.doc("fresh"); openUpload(h, fresh, "new-open")
            assertEquals(1, fresh.dir.listFiles()!!.size)
        } finally { release.countDown(); h.close() }
    }

    @Test fun actualCallbackPropagatesCancellationCleanupFailure() {
        val moved = CountDownLatch(1); val release = CountDownLatch(1)
        val h = Harness(afterChunk = { if (it == "upload.write") { moved.countDown(); check(release.await(5, TimeUnit.SECONDS)) } },
            afterCancel = { throw IOException("synthetic cleanup failure") })
        try {
            val d = h.doc("failure"); val handle = openUpload(h, d, "open")
            d.post("write", "upload.write", write(handle)); h.until("write did not start") { moved.count == 0L }
            d.post("cancel", "cancel", cancel("write")); h.pump()
            assertNull(d.reply("cancel")); release.countDown()
            assertEquals("NETWORK_FAILURE", code(awaitReply(h, d, "write")))
            assertEquals("NETWORK_FAILURE", code(awaitReply(h, d, "cancel")))
            assertTrue(h.session.hadCancellationFailure()); assertTrue(h.failures.isNotEmpty())
            try { d.retire().toCompletableFuture().get(5, TimeUnit.SECONDS); fail("retirement lost failure") }
            catch (_: java.util.concurrent.ExecutionException) { }
            assertEquals(0, d.dir.listFiles()!!.size)
        } finally { release.countDown(); h.close() }
    }

    @Test fun retirementAfterValidationStopsWorkerBeforeBroker() {
        val entered = CountDownLatch(1); val release = CountDownLatch(1); val calls = AtomicInteger()
        val client = OkHttpClient.Builder().addInterceptor { chain -> calls.incrementAndGet(); response(chain) }.build()
        val h = Harness(client, beforeBroker = { if (it == "download.open") { entered.countDown(); check(release.await(5, TimeUnit.SECONDS)) } })
        try {
            val d = h.doc("before-broker"); d.post("request", "download.open", download())
            h.until("worker did not reach broker boundary") { entered.count == 0L }
            val retired = d.retire().toCompletableFuture(); assertFalse(retired.isDone)
            release.countDown(); retired.get(5, TimeUnit.SECONDS); h.pump()
            assertEquals(0, calls.get()); assertNull(d.reply("request")); assertTrue(h.session.isActive())
        } finally { release.countDown(); h.close() }
    }

    @Test fun claimedWorkerObservesRetirementBeforeDispatcherEvenIfCleanupIsBlocked() {
        val firstEntered = CountDownLatch(1); val lateEntered = CountDownLatch(1); val releaseNetwork = CountDownLatch(1)
        val cleanupEntered = CountDownLatch(1); val releaseCleanup = CountDownLatch(1)
        val claimEntered = CountDownLatch(1); val releaseClaim = CountDownLatch(1); val calls = AtomicInteger()
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            val number = calls.incrementAndGet(); if (number == 1) firstEntered.countDown() else lateEntered.countDown()
            check(releaseNetwork.await(5, TimeUnit.SECONDS)); throw IOException("synthetic cancellation")
        }.build()
        val h = Harness(client, afterCancel = { if (cleanupEntered.count > 0) { cleanupEntered.countDown(); check(releaseCleanup.await(5, TimeUnit.SECONDS)) } },
            afterClaim = { if (it == "late") { claimEntered.countDown(); check(releaseClaim.await(5, TimeUnit.SECONDS)) } },
            cleanup = BotNativeWorkspaceCleanupExecutor(1, 12))
        try {
            val first = h.doc("first"); val late = h.doc("late")
            first.post("first-network", "download.open", download()); h.until("first call did not start") { firstEntered.count == 0L }
            first.post("stop-first", "cancel", cancel("first-network")); h.until("cleanup worker did not block") { cleanupEntered.count == 0L }
            late.post("late", "download.open", download()); h.until("worker did not claim") { claimEntered.count == 0L }
            val retired = late.retire().toCompletableFuture()
            assertFalse(late.gate.isTrusted(late.view, binding.origin, true, binding, late.context))
            assertFalse(retired.isDone); releaseClaim.countDown()
            assertFalse("signalled worker must not start I/O", lateEntered.await(250, TimeUnit.MILLISECONDS))
            assertFalse(retired.isDone); assertNull(late.reply("late"))
            releaseCleanup.countDown(); releaseNetwork.countDown(); retired.get(5, TimeUnit.SECONDS)
            h.pump(); assertEquals(1, calls.get()); assertNull(late.reply("late")); assertTrue(h.session.isActive())
        } finally { releaseClaim.countDown(); releaseCleanup.countDown(); releaseNetwork.countDown(); h.close() }
    }
}

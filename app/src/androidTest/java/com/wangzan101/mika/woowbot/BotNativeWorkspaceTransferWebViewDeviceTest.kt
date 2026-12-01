package com.wangzan101.mika.woowbot

import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.test.platform.app.InstrumentationRegistry
import androidx.webkit.JavaScriptReplyProxy
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import java.io.File
import java.util.UUID
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CompletionStage
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import kotlinx.serialization.json.*
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import org.junit.Assert.*
import org.junit.Test

/** Synthetic, test-only adapter. Nothing here registers a product handler. */
class BotNativeWorkspaceTransferWebViewDeviceTest {
    private class Fixture {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val binding = BotNativeWorkspaceGate.Binding("fixture", "profile", "https://workspace.example", "environment", "synthetic-session", true)
        val session = BotNativeWorkspaceVerifiedSession(binding, "synthetic-bearer", BotNativeWorkspaceRoutes.POLICY)
        val gate = session.gateCandidate()
        val decode = Executors.newSingleThreadExecutor()
        val dispatch = Executors.newFixedThreadPool(4)
        val scheduler = Executors.newSingleThreadScheduledExecutor()
        val ui = Handler(Looper.getMainLooper())
        val lock = Any()
        val proxies = ArrayDeque<JavaScriptReplyProxy>()
        val failures = ConcurrentLinkedQueue<Throwable>()
        val admissions = ConcurrentLinkedQueue<BotNativeWorkspaceIngressCandidate.Result>()
        val handoffs = ConcurrentLinkedQueue<String>()
        val pendingUnauthorized = AtomicReference<CompletableFuture<Boolean>?>(null)
        val loaded = CountDownLatch(1)
        val status = AtomicInteger(200)
        val requests = AtomicInteger()
        val uploaded = AtomicReference<ByteArray?>(null)
        val pauseWrite = AtomicBoolean(false)
        val writeEntered = CountDownLatch(1)
        val writeRelease = CountDownLatch(1)
        val root = File(instrumentation.targetContext.cacheDir, "synthetic-transfer-${UUID.randomUUID()}").apply { check(mkdir()) }
        @Volatile var current = true
        lateinit var view: WebView
        lateinit var context: String
        lateinit var ingress: BotNativeWorkspaceIngressCandidate
        lateinit var callback: BotNativeWorkspaceWebMessageCallback
        lateinit var document: BotNativeWorkspaceTransferJointOwner.Document
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            val request = chain.request(); requests.incrementAndGet()
            check(request.header("Authorization") == "Bearer synthetic-bearer")
            if (request.url.encodedPath == "/api/files") {
                val buffer = Buffer(); checkNotNull(request.body).writeTo(buffer); uploaded.set(buffer.readByteArray())
                Response.Builder().request(request).protocol(Protocol.HTTP_1_1).code(201).message("synthetic")
                    .header("Content-Type", "application/json").body("{\"synthetic\":true}".toResponseBody()).build()
            } else {
                check(request.method == "POST" && request.url.encodedPath == "/api/threads/t/messages/m/file")
                Response.Builder().request(request).protocol(Protocol.HTTP_1_1).code(status.get()).message("synthetic")
                    .header("Content-Type", "application/octet-stream").body(byteArrayOf(1, 2).toResponseBody()).build()
            }
        }.build()
        val owner = BotNativeWorkspaceTransferJointOwner(session, client, afterChunkIo = {
            if (it == "upload.write" && pauseWrite.compareAndSet(true, false)) {
                writeEntered.countDown(); check(writeRelease.await(20, TimeUnit.SECONDS))
            }
        })
        val retirement = object : BotNativeWorkspaceSessionRetirement {
            override fun markEnded() {
                session.markEnded()
                pendingUnauthorized.getAndSet(null)?.let { ack -> dispatch.execute { ack.complete(true) } }
            }
            override fun invalidateBoundContexts() { invalidateBoundContextsAsync() }
            override fun invalidateBoundContextsAsync(): CompletionStage<Void> = CompletableFuture.allOf(
                session.invalidateBoundContextsAsync().toCompletableFuture(), owner.retire().toCompletableFuture())
            override fun invalidateBoundContextsAsync(initiatingGate: BotNativeWorkspaceGate): CompletionStage<Void> = CompletableFuture.allOf(
                session.invalidateBoundContextsAsync(initiatingGate).toCompletableFuture(), owner.retire().toCompletableFuture())
            override fun afterSessionTerminal(initiatingGate: BotNativeWorkspaceGate) = session.afterSessionTerminal(initiatingGate)
            override fun onCancellationFailure(failure: Throwable) { failures.add(failure); session.onCancellationFailure(failure) }
            override fun onTerminalScheduleFailure() = session.onTerminalScheduleFailure()
            override fun runIfActive(block: () -> Unit) = session.runIfActive(block)
        }

        fun open() {
            assertTrue(WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER))
            instrumentation.runOnMainSync {
                view = WebView(instrumentation.targetContext)
                view.settings.javaScriptEnabled = true
                context = gate.open(view, binding)
            }
            document = owner.openDocument(context, root).toCompletableFuture().get(15, TimeUnit.SECONDS)
            instrumentation.runOnMainSync {
                val source = BotNativeWorkspaceIngressCandidate.Source(view, binding.origin, true, 1)
                val identity = BotNativeWorkspaceLifecycleCandidate.Identity(view, binding.origin, true, 1)
                val life = session.lifecycleCandidate(identity) { System.nanoTime() }
                val host = object : BotNativeWorkspaceIngressCandidate.Host {
                    override fun admitIfAuthorized(source: BotNativeWorkspaceIngressCandidate.Source, action: () -> Unit): Boolean {
                        var admitted = false
                        session.runIfActive {
                            if (current && source.view === view && source.origin == binding.origin && source.mainFrame && source.generation == 1L &&
                                gate.isTrusted(view, source.origin, true, binding, context, life::allowsStartUnderBoundary)) {
                                action(); admitted = true
                            }
                        }
                        return admitted
                    }
                    override fun retireAndCancelIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source): CompletionStage<Boolean> {
                        if (!current || source.view !== view || source.generation != 1L) return CompletableFuture.completedFuture(false)
                        return CompletableFuture.allOf(gate.invalidateIfCurrent(view, binding, context).toCompletableFuture(),
                            document.retire().toCompletableFuture()).thenApply { true }
                    }
                    override fun postToDocumentThread(action: () -> Unit) { check(ui.post(action)) }
                    override fun freezeIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source) { if (source.view === view) current = false }
                    override fun startCandidate(source: BotNativeWorkspaceIngressCandidate.Source, envelope: JsonObject) = Unit
                    override fun afterStartCandidate(source: BotNativeWorkspaceIngressCandidate.Source, envelope: JsonObject, finished: () -> Unit) {
                        val proxy = synchronized(lock) { proxies.removeFirst() }
                        check(ui.post {
                            try { callback.onDecodedMessage(view, envelope, Uri.parse(source.origin), source.mainFrame, proxy); handoffs.add(envelope.getValue("id").jsonPrimitive.content) }
                            finally { finished() }
                        })
                    }
                    override fun onFreezeScheduleFailure(source: BotNativeWorkspaceIngressCandidate.Source) { failures.add(IllegalStateException("freeze schedule")) }
                    override fun onCancellationFailure(source: BotNativeWorkspaceIngressCandidate.Source, failure: Throwable) { failures.add(failure) }
                }
                val watchdog = BotNativeWorkspaceIngressCandidate.Watchdog { deadline, timeout ->
                    val future = scheduler.schedule(timeout, (deadline - System.nanoTime()).coerceAtLeast(0), TimeUnit.NANOSECONDS)
                    BotNativeWorkspaceIngressCandidate.Timer { future.cancel(false); Unit }
                }
                ingress = BotNativeWorkspaceIngressCandidate(source, host, decode, watchdog, { System.nanoTime() }, sharedLifecycle = life)
                check(session.ownsBoundary(gate, life, identity)); check(session.attachIngress(gate, view, context, 1, life, ingress))
                callback = BotNativeWorkspaceWebMessageCallback(view, gate, context, 1, { if (current) 1 else 2 },
                    { binding.takeIf { current && session.isActive() } }, dispatch, retirement,
                    { binding.takeIf { current } }, life::allowsStartUnderBoundary) { envelope -> prepare(envelope) }
                WebViewCompat.addWebMessageListener(view, "woowWorkspace", setOf(binding.origin)) { actual, message, origin, main, reply ->
                    synchronized(lock) {
                        val result = ingress.accept(BotNativeWorkspaceIngressCandidate.Source(actual, origin.toString(), main, 1)) { message.data }
                        if (result == BotNativeWorkspaceIngressCandidate.Result.ACCEPTED) proxies.addLast(reply)
                        admissions.add(result)
                    }
                }
                view.webViewClient = object : WebViewClient() {
                    override fun onPageFinished(view: WebView?, url: String?) { loaded.countDown() }
                }
                view.loadDataWithBaseURL(binding.origin + "/", "<html><body>synthetic transfer fixture</body></html>", "text/html", "UTF-8", null)
            }
            assertTrue("fixture loaded", loaded.await(20, TimeUnit.SECONDS))
            js("window.events=[]; woowWorkspace.onmessage=e=>events.push(JSON.parse(e.data)); true")
        }

        private fun prepare(envelope: JsonObject): BotNativeWorkspacePreparedOperation = object : BotNativeWorkspacePreparedOperation {
            private val operationLock = Any()
            private var cancelled = false
            private var operation: BotNativeWorkspaceTransferJointOwner.Operation? = null
            private var unauthorized: CompletableFuture<Boolean>? = null
            override fun start(complete: (String) -> Unit, onUpstreamUnauthorized: () -> Unit) {
                when (val admitted = document.submit(envelope) {
                    val ack = CompletableFuture<Boolean>()
                    val wasCancelled = synchronized(operationLock) { unauthorized = ack; cancelled }
                    check(pendingUnauthorized.compareAndSet(null, ack))
                    if (wasCancelled) ack.complete(false) else onUpstreamUnauthorized()
                    if (!session.isActive()) ack.complete(true)
                    ack.whenComplete { _, _ -> pendingUnauthorized.compareAndSet(ack, null) }
                    ack
                }) {
                    is BotNativeWorkspaceTransferJointOwner.Admission.Rejected -> complete(error(envelope, admitted.code))
                    is BotNativeWorkspaceTransferJointOwner.Admission.Accepted -> {
                        val op = admitted.operation
                        val cancelNow = synchronized(operationLock) { operation = op; cancelled }
                        if (cancelNow) op.cancel()
                        op.result.whenComplete { response, failure ->
                            if (failure == null) {
                                val code = runCatching { Json.parseToJsonElement(response).jsonObject["error"]?.jsonObject?.get("httpStatus")?.jsonPrimitive?.intOrNull }.getOrNull()
                                if (code != 401) complete(response)
                            } else if (failure is BotNativeWorkspaceTransferJointOwner.UnauthorizedRetirementFailure ||
                                failure.cause is BotNativeWorkspaceTransferJointOwner.UnauthorizedRetirementFailure) Unit
                            else complete(error(envelope, "NETWORK_FAILURE"))
                        }
                    }
                }
            }
            override fun cancel() { cancelAsync() }
            override fun cancelAsync(): CompletionStage<Void> {
                val op = synchronized(operationLock) { cancelled = true; unauthorized?.complete(false); operation }
                    ?: return CompletableFuture.completedFuture(null)
                op.cancel()
                return op.settled.thenApply { null }
            }
        }
        private fun error(envelope: JsonObject, code: String) = buildJsonObject {
            put("v", 1); put("id", envelope.getValue("id")); put("context", context); put("ok", false)
            put("error", buildJsonObject { put("code", code); put("retryable", false) })
        }.toString()
        fun js(code: String): String {
            val done = CountDownLatch(1); var result = ""
            instrumentation.runOnMainSync { view.evaluateJavascript(code) { result = it; done.countDown() } }
            assertTrue("JavaScript completed", done.await(20, TimeUnit.SECONDS)); return result
        }
        fun post(id: String, op: String, args: String) {
            js("woowWorkspace.postMessage(JSON.stringify({v:1,id:'$id',context:'$context',op:'$op',args:$args})); true")
        }
        fun waitFor(expression: String) {
            val end = System.nanoTime() + TimeUnit.SECONDS.toNanos(20)
            while (System.nanoTime() < end) { if (js(expression) == "true") return; Thread.sleep(30) }
            fail("missing $expression; events=" + js("JSON.stringify(events)"))
        }
        fun reply(id: String, predicate: String) = waitFor("events.some(e=>e.id==='$id' && ($predicate))")
        fun upload(id: String, name: String) {
            post(id, "upload.open", "{path:'/api/files?name=a.csv&uploadId=12345678-1234-1234-1234-123456789abc',contentType:'text/csv',byteCount:1}")
            reply(id, "e.ok && !!e.result.transfer")
            js("window.$name=events.find(e=>e.id==='$id').result.transfer; true")
        }
        fun close() {
            writeRelease.countDown()
            if (::ingress.isInitialized) ingress.invalidate()
            if (::view.isInitialized) instrumentation.runOnMainSync { current = false; gate.invalidate(); view.destroy() }
            if (::document.isInitialized) document.retire().toCompletableFuture().get(20, TimeUnit.SECONDS)
            owner.retire().toCompletableFuture().get(20, TimeUnit.SECONDS)
            assertEquals("owned synthetic staging files removed", 0, root.listFiles()?.size ?: -1)
            check(root.delete())
            decode.shutdown(); dispatch.shutdown(); scheduler.shutdownNow()
            client.dispatcher.executorService.shutdownNow(); client.connectionPool.evictAll()
        }
    }

    @Test fun uploadDownloadShareQuotaAndRetireStaging() {
        val f = Fixture()
        try {
            f.open(); f.upload("one", "one"); f.upload("two", "two")
            f.post("busy", "download.open", "{threadId:'t',messageId:'m',reference:'file'}")
            f.reply("busy", "!e.ok && e.error.code==='BUSY'"); assertEquals(0, f.requests.get())
            f.post("free", "transfer.cancel", "{transfer:one}"); f.reply("free", "e.ok && e.result.cancelled")
            f.post("download", "download.open", "{threadId:'t',messageId:'m',reference:'file'}")
            f.reply("download", "e.ok && !!e.result.transfer")
            f.js("window.down=events.find(e=>e.id==='download').result.transfer; true")
            f.post("read", "download.read", "{transfer:down,maxBytes:2}")
            f.reply("read", "e.ok && e.result.bytesBase64==='AQI=' && !e.result.eof")
            f.post("eof", "download.read", "{transfer:down,maxBytes:2}"); f.reply("eof", "e.ok && e.result.eof")
            f.post("write", "upload.write", "{transfer:two,sequence:0,bytesBase64:'AQ=='}")
            f.reply("write", "e.ok && e.result.acceptedBytes===1")
            f.post("finish", "upload.finish", "{transfer:two}"); f.reply("finish", "e.ok && e.result.status===201")
            assertArrayEquals(byteArrayOf(1), f.uploaded.get()); assertTrue(f.session.isActive()); assertTrue(f.failures.isEmpty())
        } finally { f.close() }
    }

    @Test fun cancelWaitsForChunkCleanupAndLeavesPeerUsable() {
        val f = Fixture()
        try {
            f.open(); f.upload("target", "target"); f.upload("peer", "peer"); f.pauseWrite.set(true)
            f.post("write", "upload.write", "{transfer:target,sequence:0,bytesBase64:'AQ=='}")
            assertTrue(f.writeEntered.await(20, TimeUnit.SECONDS))
            f.post("cancel", "cancel", "{requestId:'write'}")
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(20)
            while (!f.handoffs.contains("cancel") && System.nanoTime() < deadline) Thread.sleep(20)
            assertTrue("cancel was handed to callback", f.handoffs.contains("cancel"))
            f.waitFor("true") // A responsive WebView thread must be able to evaluate while cleanup waits.
            assertEquals("true", f.js("!events.some(e=>e.id==='write'||e.id==='cancel')"))
            f.writeRelease.countDown(); f.reply("write", "e.error?.code==='CANCELLED'")
            f.reply("cancel", "e.ok && e.result.cancelled===true")
            f.post("peer-write", "upload.write", "{transfer:peer,sequence:0,bytesBase64:'AQ=='}")
            f.reply("peer-write", "e.ok && e.result.acceptedBytes===1")
            assertTrue(f.session.isActive()); assertTrue(f.failures.isEmpty())
        } finally { f.close() }
    }

    @Test fun forbiddenDownloadKeepsSessionAndIdleUpload() {
        val f = Fixture()
        try {
            f.open(); f.upload("upload", "upload"); f.status.set(403)
            f.post("forbidden", "download.open", "{threadId:'t',messageId:'m',reference:'file'}")
            f.reply("forbidden", "e.error?.code==='DOWNLOAD_REFUSED' && e.error.httpStatus===403")
            assertTrue(f.session.isActive()); assertEquals(1, f.root.listFiles()!!.size)
            f.post("free", "transfer.cancel", "{transfer:upload}"); f.reply("free", "e.ok && e.result.cancelled")
            assertTrue(f.failures.isEmpty())
        } finally { f.close() }
    }

    @Test fun unauthorizedDownloadRetiresSessionAndIdleUploadBeforeReply() {
        val f = Fixture()
        try {
            f.open(); f.upload("upload", "upload"); f.status.set(401)
            f.post("unauthorized", "download.open", "{threadId:'t',messageId:'m',reference:'file'}")
            f.reply("unauthorized", "e.error?.code==='SESSION_ENDED' && e.error.httpStatus===401")
            assertFalse(f.session.isActive()); assertEquals(0, f.root.listFiles()!!.size)
            val replies = f.js("JSON.stringify(events)")
            assertFalse(replies.contains("synthetic-bearer")); assertFalse(replies.contains("synthetic-session"))
            assertTrue(f.failures.isEmpty())
        } finally { f.close() }
    }
}

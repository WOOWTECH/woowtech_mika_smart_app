package com.wangzan101.mika.woowbot

import android.net.Uri
import android.os.Build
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
import org.junit.Assert.*
import org.junit.Test

/** Two real WebViews, one synthetic session and owner; no product handler or external server. */
class BotNativeBoundTransferWebViewDeviceTest {
    private class Shared(private val failPeerErasure: Boolean = false, private val blockPeerErasure: Boolean = false) {
        init { check(Build.HARDWARE.contains("ranchu") || Build.HARDWARE.contains("goldfish")) }
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val binding = BotNativeWorkspaceGate.Binding("synthetic-service", "synthetic-profile", "https://fixture.invalid",
            "synthetic-environment", "synthetic-session", true)
        val session = BotNativeWorkspaceVerifiedSession(binding, "synthetic-bearer", BotNativeWorkspaceRoutes.POLICY)
        val decode = Executors.newFixedThreadPool(2)
        val dispatch = Executors.newFixedThreadPool(4)
        val scheduler = Executors.newSingleThreadScheduledExecutor()
        val ui = Handler(Looper.getMainLooper())
        val root = File(instrumentation.targetContext.cacheDir, "synthetic-bound-transfer-${UUID.randomUUID()}").apply { check(mkdir()) }
        val calls = AtomicInteger()
        val status = AtomicInteger(200)
        val deletionEntered = CountDownLatch(1)
        val deletionRelease = CountDownLatch(1)
        val pendingUnauthorized = AtomicReference<CompletableFuture<Boolean>?>(null)
        val failures = ConcurrentLinkedQueue<Throwable>()
        val documents = mutableListOf<Doc>()
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            calls.incrementAndGet()
            val request = chain.request()
            check(request.url.host == "fixture.invalid")
            check(request.header("Authorization") == "Bearer synthetic-bearer")
            check(request.method == "POST" && request.url.encodedPath == "/api/threads/t/messages/m/file")
            Response.Builder().request(request).protocol(Protocol.HTTP_1_1).code(status.get()).message("synthetic")
                .header("Content-Type", "application/octet-stream").body(byteArrayOf(1, 2).toResponseBody()).build()
        }.build()
        val owner = BotNativeWorkspaceTransferJointOwner(session, client, deleteStagingForTest = { file ->
            if (file.parentFile.name == "peer" && (blockPeerErasure || failPeerErasure)) {
                deletionEntered.countDown()
                if (blockPeerErasure) check(deletionRelease.await(20, TimeUnit.SECONDS))
                if (failPeerErasure) false else file.delete()
            } else file.delete()
        })
        // Test-only 401 acknowledgement bridge. Retirement itself is the real session implementation.
        val retirement = object : BotNativeWorkspaceSessionRetirement by session {
            override fun markEnded() {
                session.markEnded()
                pendingUnauthorized.getAndSet(null)?.let { ack -> dispatch.execute { ack.complete(true) } }
            }
            override fun onCancellationFailure(failure: Throwable) { failures.add(failure); session.onCancellationFailure(failure) }
        }

        inner class Doc(val name: String) {
            val dir = File(root, name).apply { check(mkdir()) }
            val gate = session.gateCandidate()
            val loaded = CountDownLatch(1)
            val lock = Any()
            val proxies = ArrayDeque<JavaScriptReplyProxy>()
            @Volatile var current = true
            lateinit var view: WebView
            lateinit var context: String
            lateinit var life: BotNativeWorkspaceLifecycleCandidate
            lateinit var ingress: BotNativeWorkspaceIngressCandidate
            lateinit var callback: BotNativeWorkspaceWebMessageCallback
            lateinit var document: BotNativeWorkspaceTransferJointOwner.Document

            fun open() {
                instrumentation.runOnMainSync {
                    view = WebView(instrumentation.targetContext)
                    view.settings.javaScriptEnabled = true
                    context = gate.open(view, binding)
                    val source = BotNativeWorkspaceIngressCandidate.Source(view, binding.origin, true, 1)
                    val identity = BotNativeWorkspaceLifecycleCandidate.Identity(view, binding.origin, true, 1)
                    life = session.lifecycleCandidate(identity) { System.nanoTime() }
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
                            return gate.invalidateIfCurrent(view, binding, context).thenApply { true }
                        }
                        override fun postToDocumentThread(action: () -> Unit) { check(ui.post(action)) }
                        override fun freezeIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source) { if (source.view === view) current = false }
                        override fun startCandidate(source: BotNativeWorkspaceIngressCandidate.Source, envelope: JsonObject) = Unit
                        override fun afterStartCandidate(source: BotNativeWorkspaceIngressCandidate.Source, envelope: JsonObject, finished: () -> Unit) {
                            val proxy = synchronized(lock) { proxies.removeFirst() }
                            check(ui.post { try { callback.onDecodedMessage(view, envelope, Uri.parse(source.origin), source.mainFrame, proxy) } finally { finished() } })
                        }
                        override fun onFreezeScheduleFailure(source: BotNativeWorkspaceIngressCandidate.Source) { failures.add(IllegalStateException("freeze scheduling")) }
                        override fun onCancellationFailure(source: BotNativeWorkspaceIngressCandidate.Source, failure: Throwable) { failures.add(failure) }
                    }
                    val watchdog = BotNativeWorkspaceIngressCandidate.Watchdog { deadline, timeout ->
                        val future = scheduler.schedule(timeout, (deadline - System.nanoTime()).coerceAtLeast(0), TimeUnit.NANOSECONDS)
                        BotNativeWorkspaceIngressCandidate.Timer { future.cancel(false); Unit }
                    }
                    ingress = BotNativeWorkspaceIngressCandidate(source, host, decode, watchdog, { System.nanoTime() }, sharedLifecycle = life)
                    check(session.ownsBoundary(gate, life, identity))
                    check(session.attachIngress(gate, view, context, 1, life, ingress))
                }
                document = owner.openBoundDocument(view, gate, context, 1, life, ingress, dir).toCompletableFuture().get(20, TimeUnit.SECONDS)
                instrumentation.runOnMainSync {
                    callback = BotNativeWorkspaceWebMessageCallback(view, gate, context, 1, { if (current) 1 else 2 },
                        { binding.takeIf { current && session.isActive() } }, dispatch, retirement,
                        { binding.takeIf { current } }, life::allowsStartUnderBoundary) { envelope -> prepare(envelope) }
                    WebViewCompat.addWebMessageListener(view, "woowWorkspace", setOf(binding.origin)) { actual, message, origin, main, reply ->
                        synchronized(lock) {
                            val result = ingress.accept(BotNativeWorkspaceIngressCandidate.Source(actual, origin.toString(), main, 1)) { message.data }
                            if (result == BotNativeWorkspaceIngressCandidate.Result.ACCEPTED) proxies.addLast(reply)
                        }
                    }
                    view.webViewClient = object : WebViewClient() {
                        override fun onPageFinished(view: WebView?, url: String?) { loaded.countDown() }
                    }
                    view.loadDataWithBaseURL(binding.origin + "/", "<html><body>synthetic bound transfer</body></html>", "text/html", "UTF-8", null)
                }
                assertTrue("synthetic document loaded", loaded.await(20, TimeUnit.SECONDS))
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
                                } else if (failure !is BotNativeWorkspaceTransferJointOwner.UnauthorizedRetirementFailure &&
                                    failure.cause !is BotNativeWorkspaceTransferJointOwner.UnauthorizedRetirementFailure) complete(error(envelope, "NETWORK_FAILURE"))
                            }
                        }
                    }
                }
                override fun cancel() { cancelAsync() }
                override fun cancelAsync(): CompletionStage<Void> {
                    val op = synchronized(operationLock) { cancelled = true; unauthorized?.complete(false); operation }
                        ?: return CompletableFuture.completedFuture(null)
                    op.cancel(); return op.settled.thenApply { null }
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
                val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(20)
                while (System.nanoTime() < deadline) { if (js(expression) == "true") return; Thread.sleep(30) }
                fail("synthetic reply condition not met: $expression")
            }
            fun reply(id: String, predicate: String) = waitFor("events.some(e=>e.id==='$id' && ($predicate))")
            fun upload(id: String, variable: String) {
                post(id, "upload.open", "{path:'/api/files?name=a.csv&uploadId=12345678-1234-1234-1234-123456789abc',contentType:'text/csv',byteCount:1}")
                reply(id, "e.ok && !!e.result.transfer")
                js("window.$variable=events.find(e=>e.id==='$id').result.transfer; true")
            }
            fun retireGate(): CompletionStage<Void> {
                val result = AtomicReference<CompletionStage<Void>>()
                instrumentation.runOnMainSync { result.set(gate.invalidateIfCurrent(view, binding, context)); current = false }
                return result.get()
            }
            fun destroy() {
                if (::view.isInitialized) instrumentation.runOnMainSync { current = false; view.destroy() }
            }
        }
        fun doc(name: String): Doc = Doc(name).also { documents.add(it); it.open() }
        fun close() {
            deletionRelease.countDown()
            val retirement = runCatching { session.invalidateBoundContextsAsync().toCompletableFuture().get(20, TimeUnit.SECONDS) }
            if (!failPeerErasure) retirement.getOrThrow()
            documents.forEach { it.destroy() }
            decode.shutdownNow(); dispatch.shutdownNow(); scheduler.shutdownNow()
            client.dispatcher.executorService.shutdownNow(); client.connectionPool.evictAll()
            // This directory was created uniquely for this test and contains synthetic fixtures only.
            check(root.deleteRecursively())
        }
    }

    @Test fun twoDocumentsRetireOneAndReusePerDocumentQuota() {
        assertTrue(WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER))
        val f = Shared()
        try {
            val caller = f.doc("caller"); val peer = f.doc("peer")
            assertNotSame(caller.view, peer.view); assertNotEquals(caller.context, peer.context)
            peer.upload("one", "one"); peer.upload("two", "two")
            peer.post("busy", "download.open", "{threadId:'t',messageId:'m',reference:'file'}")
            peer.reply("busy", "!e.ok && e.error.code==='BUSY'"); assertEquals(0, f.calls.get())
            peer.post("cancel-one", "transfer.cancel", "{transfer:one}")
            peer.reply("cancel-one", "e.ok && e.result.cancelled===true")
            peer.post("reuse", "download.open", "{threadId:'t',messageId:'m',reference:'file'}")
            peer.reply("reuse", "e.ok && !!e.result.transfer")
            assertEquals(1, f.calls.get()); assertEquals(2, peer.dir.listFiles()!!.size)
            peer.retireGate().toCompletableFuture().get(20, TimeUnit.SECONDS)
            assertEquals(0, peer.dir.listFiles()!!.size); assertTrue(f.session.isActive())
            caller.upload("caller-one", "callerOne"); caller.upload("caller-two", "callerTwo")
            caller.post("caller-busy", "upload.open", "{path:'/api/files?name=a.csv&uploadId=12345678-1234-1234-1234-123456789abc',contentType:'text/csv',byteCount:1}")
            caller.reply("caller-busy", "!e.ok && e.error.code==='BUSY'")
            assertEquals("true", caller.js("['caller-one','caller-two','caller-busy'].every(id=>events.filter(e=>e.id===id).length===1)"))
            val replacement = f.doc("replacement")
            replacement.upload("replacement-one", "replacementOne"); replacement.upload("replacement-two", "replacementTwo")
            replacement.post("replacement-busy", "download.open", "{threadId:'t',messageId:'m',reference:'file'}")
            replacement.reply("replacement-busy", "!e.ok && e.error.code==='BUSY'")
            assertEquals(2, replacement.dir.listFiles()!!.size); assertEquals(2, caller.dir.listFiles()!!.size)
            assertTrue(f.failures.isEmpty())
        } finally { f.close() }
    }

    @Test fun unauthorizedWaitsForIdleSiblingCleanupAndRepliesExactlyOnce() {
        val f = Shared(blockPeerErasure = true)
        try {
            val caller = f.doc("caller"); val peer = f.doc("peer")
            peer.upload("idle", "idle"); f.status.set(401)
            caller.post("unauthorized", "download.open", "{threadId:'t',messageId:'m',reference:'file'}")
            assertTrue("sibling cleanup started", f.deletionEntered.await(20, TimeUnit.SECONDS))
            assertEquals("true", caller.js("!events.some(e=>e.id==='unauthorized')"))
            assertEquals("true", peer.js("true")); assertEquals(1, peer.dir.listFiles()!!.size)
            assertFalse(f.session.isActive()); f.deletionRelease.countDown()
            caller.reply("unauthorized", "e.error?.code==='SESSION_ENDED' && e.error.httpStatus===401")
            assertEquals(0, peer.dir.listFiles()!!.size); assertEquals(0, caller.dir.listFiles()!!.size)
            assertEquals("true", caller.js("events.filter(e=>e.id==='unauthorized').length===1"))
            assertTrue(f.failures.isEmpty())
        } finally { f.deletionRelease.countDown(); f.close() }
    }

    @Test fun unauthorizedCleanupFailureIsReportedAndNeverClaimsErasure() {
        val f = Shared(failPeerErasure = true)
        try {
            val caller = f.doc("caller"); val peer = f.doc("peer")
            peer.upload("idle", "idle"); f.status.set(401)
            caller.post("unauthorized", "download.open", "{threadId:'t',messageId:'m',reference:'file'}")
            caller.reply("unauthorized", "e.error?.code==='SESSION_ENDED' && e.error.httpStatus===401")
            assertTrue(f.deletionEntered.await(20, TimeUnit.SECONDS))
            assertEquals(1, peer.dir.listFiles()!!.size); assertTrue(f.session.hadCancellationFailure())
            assertFalse(f.session.isActive()); assertEquals("true", caller.js("events.filter(e=>e.id==='unauthorized').length===1"))
            try { f.session.invalidateBoundContextsAsync().toCompletableFuture().get(20, TimeUnit.SECONDS); fail("retirement must fail") }
            catch (_: java.util.concurrent.ExecutionException) { }
        } finally { f.close() }
    }
}

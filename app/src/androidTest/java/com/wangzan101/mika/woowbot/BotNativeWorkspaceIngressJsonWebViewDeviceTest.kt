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
import java.io.IOException
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CompletionStage
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.*
import org.junit.Test

/** Test-owned host and verified session; the candidate is not registered in the product. */
class BotNativeWorkspaceIngressJsonWebViewDeviceTest {
    private class ManualExecutor : Executor {
        private val tasks = LinkedBlockingQueue<Runnable>()
        override fun execute(command: Runnable) { tasks.put(command) }
        fun runOne() { (tasks.poll(10, TimeUnit.SECONDS) ?: error("missing queued task")).run() }
        fun drain() { while (true) (tasks.poll() ?: return).run() }
    }

    private class Fixture {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val binding = BotNativeWorkspaceGate.Binding("fixture", "profile", "https://workspace.example", "environment", "native-session-fixture", true)
        val bearer = "native-bearer-fixture"
        val session = BotNativeWorkspaceVerifiedSession(binding, bearer, BotNativeWorkspaceRoutes.POLICY)
        val gate = session.gateCandidate()
        val decode = ManualExecutor()
        val dispatch = ManualExecutor()
        val scheduler = Executors.newSingleThreadScheduledExecutor()
        val ui = Handler(Looper.getMainLooper())
        val lock = Any()
        val proxies = ArrayDeque<JavaScriptReplyProxy>()
        val admissions = LinkedBlockingQueue<BotNativeWorkspaceIngressCandidate.Result>()
        val handoffs = LinkedBlockingQueue<String>()
        val requests = LinkedBlockingQueue<Request>()
        val loaded = CountDownLatch(1)
        val blockedEntered = CountDownLatch(1)
        val blockedRelease = CountDownLatch(1)
        val blockedFinished = CountDownLatch(1)
        val blockedCancelled = AtomicBoolean(false)
        val failures = ConcurrentLinkedQueue<String>()
        @Volatile var current = true
        lateinit var view: WebView
        lateinit var context: String
        lateinit var ingress: BotNativeWorkspaceIngressCandidate
        lateinit var callback: BotNativeWorkspaceWebMessageCallback
        lateinit var dispatcher: BotNativeWorkspaceJsonDispatcher
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            val request = chain.request()
            requests.put(request)
            if (request.url.encodedPath == "/api/brand") {
                blockedEntered.countDown()
                try {
                    if (!blockedRelease.await(15, TimeUnit.SECONDS)) throw IOException("fixture timeout")
                    blockedCancelled.set(chain.call().isCanceled())
                    if (blockedCancelled.get()) throw IOException("fixture cancelled")
                } finally { blockedFinished.countDown() }
            }
            Response.Builder().request(request).protocol(Protocol.HTTP_1_1).code(200).message("fixture")
                .header("Content-Type", "application/json").body("{\"fixture\":true}".toResponseBody()).build()
        }.build()

        fun open() {
            assertTrue(WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER))
            instrumentation.runOnMainSync {
                view = WebView(instrumentation.targetContext)
                view.settings.javaScriptEnabled = true
                context = gate.open(view, binding)
                val source = BotNativeWorkspaceIngressCandidate.Source(view, binding.origin, true, 1)
                val identity = BotNativeWorkspaceLifecycleCandidate.Identity(view, binding.origin, true, 1)
                val life = session.lifecycleCandidate(identity) { System.nanoTime() }
                val host = object : BotNativeWorkspaceIngressCandidate.Host {
                    override fun admitIfAuthorized(source: BotNativeWorkspaceIngressCandidate.Source, action: () -> Unit): Boolean = synchronized(lock) {
                        if (!current || source.view !== view || source.origin != binding.origin || !source.mainFrame || source.generation != 1L ||
                            !gate.isTrusted(view, source.origin, source.mainFrame, binding, context)) false
                        else { action(); true }
                    }
                    override fun retireAndCancelIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source): CompletionStage<Boolean> = synchronized(lock) {
                        if (!current || source.view !== view || source.generation != 1L) CompletableFuture.completedFuture(false)
                        else gate.invalidateIfCurrent(view, binding, context).thenApply { true }
                    }
                    override fun postToDocumentThread(action: () -> Unit) { check(ui.post(action)) }
                    override fun freezeIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source) { synchronized(lock) { if (source.view === view) current = false } }
                    override fun startCandidate(source: BotNativeWorkspaceIngressCandidate.Source, envelope: JsonObject) = Unit
                    override fun afterStartCandidate(source: BotNativeWorkspaceIngressCandidate.Source, envelope: JsonObject, finished: () -> Unit) {
                        val proxy = synchronized(lock) { proxies.removeFirst() }
                        check(ui.post {
                            try {
                                callback.onDecodedMessage(view, envelope, Uri.parse(source.origin), source.mainFrame, proxy)
                                handoffs.put(envelope.getValue("id").jsonPrimitive.content)
                            } finally { finished() }
                        })
                    }
                    override fun onFreezeScheduleFailure(source: BotNativeWorkspaceIngressCandidate.Source) { failures.add("freeze schedule") }
                    override fun onCancellationFailure(source: BotNativeWorkspaceIngressCandidate.Source, failure: Throwable) { failures.add("cancellation: $failure") }
                }
                val clock = BotNativeWorkspaceIngressCandidate.Clock { System.nanoTime() }
                val watchdog = BotNativeWorkspaceIngressCandidate.Watchdog { deadline, timeout ->
                    val future = scheduler.schedule(timeout, (deadline - System.nanoTime()).coerceAtLeast(0), TimeUnit.NANOSECONDS)
                    BotNativeWorkspaceIngressCandidate.Timer { future.cancel(false); Unit }
                }
                ingress = BotNativeWorkspaceIngressCandidate(source, host, decode, watchdog, clock, sharedLifecycle = life)
                dispatcher = BotNativeWorkspaceJsonDispatcher(session, client)
                callback = dispatcher.callbackForIngress(
                    view, gate, context, 1, life, ingress, { 1 }, { if (current) binding else null }, dispatch)
                WebViewCompat.addWebMessageListener(view, "woowWorkspace", setOf(binding.origin)) { actual, message, origin, main, reply ->
                    synchronized(lock) {
                        val result = ingress.accept(BotNativeWorkspaceIngressCandidate.Source(actual, origin.toString(), main, 1)) { message.data }
                        if (result == BotNativeWorkspaceIngressCandidate.Result.ACCEPTED) proxies.addLast(reply)
                        admissions.put(result)
                    }
                }
                view.webViewClient = object : WebViewClient() {
                    override fun onPageFinished(view: WebView?, url: String?) { loaded.countDown() }
                }
                view.loadDataWithBaseURL(binding.origin + "/", "<html><body>fixture</body></html>", "text/html", "UTF-8", null)
            }
            assertTrue("fixture loaded", loaded.await(10, TimeUnit.SECONDS))
            js("window.events=[]; woowWorkspace.onmessage=e=>events.push(JSON.parse(e.data)); true")
        }

        fun js(code: String): String {
            val done = CountDownLatch(1); var result = ""
            instrumentation.runOnMainSync { view.evaluateJavascript(code) { result = it; done.countDown() } }
            assertTrue("JavaScript completed", done.await(10, TimeUnit.SECONDS))
            return result
        }
        fun post(id: String, path: String) = "woowWorkspace.postMessage(JSON.stringify({v:1,id:'$id',context:'$context',op:'request',args:{method:'GET',path:'$path',headers:{}}}));"
        fun admission(expected: BotNativeWorkspaceIngressCandidate.Result) { assertEquals(expected, admissions.poll(10, TimeUnit.SECONDS)) }
        fun handoff(id: String) { assertEquals(id, handoffs.poll(10, TimeUnit.SECONDS)) }
        fun waitFor(expression: String) {
            val end = System.nanoTime() + TimeUnit.SECONDS.toNanos(10)
            while (System.nanoTime() < end) { if (js(expression) == "true") return; Thread.sleep(30) }
            fail("missing expected reply: $expression; events=" + js("JSON.stringify(events)"))
        }
        fun take(path: String) {
            val request = requests.poll(10, TimeUnit.SECONDS)
            assertNotNull(request); assertEquals(path, request!!.url.encodedPath)
            assertEquals("GET", request.method); assertEquals("Bearer $bearer", request.header("Authorization"))
            assertNull(request.url.query); assertFalse(request.url.toString().contains(binding.sessionId))
        }
        fun awaitHttpIdle() {
            val http = BotNativeWorkspaceJsonDispatcher::class.java.getDeclaredField("http").apply { isAccessible = true }.get(dispatcher)
            val isolated = BotNativeWorkspaceHttp::class.java.getDeclaredField("client").apply { isAccessible = true }.get(http) as OkHttpClient
            val end = System.nanoTime() + TimeUnit.SECONDS.toNanos(10)
            while (isolated.dispatcher.runningCallsCount() != 0 && System.nanoTime() < end) Thread.sleep(20)
            assertEquals("HTTP callback finished", 0, isolated.dispatcher.runningCallsCount())
            instrumentation.runOnMainSync { } // Drain previously posted completion callbacks.
        }
        fun close() {
            blockedRelease.countDown()
            if (::ingress.isInitialized) ingress.invalidate()
            if (::view.isInitialized) instrumentation.runOnMainSync { current = false; gate.invalidate(); view.destroy() }
            decode.drain(); dispatch.drain(); scheduler.shutdownNow()
            client.dispatcher.executorService.shutdownNow(); client.connectionPool.evictAll()
        }
    }

    @Test fun realCallbacksStayFifoThroughIngressAndCancelBeforeDispatch() {
        val f = Fixture()
        try {
            f.open()
            f.js(f.post("target", "/api/bots") + "woowWorkspace.postMessage(JSON.stringify({v:1,id:'cancel',context:'${f.context}',op:'cancel',args:{requestId:'target'}})); true")
            f.admission(BotNativeWorkspaceIngressCandidate.Result.ACCEPTED)
            f.admission(BotNativeWorkspaceIngressCandidate.Result.ACCEPTED)
            f.decode.runOne(); f.handoff("target"); f.handoff("cancel")
            f.waitFor("events.some(e=>e.id==='target' && e.error?.code==='CANCELLED') && events.some(e=>e.id==='cancel' && e.result?.cancelled===true)")
            f.dispatch.drain()
            assertNull("cancelled queued request must not reach HTTP", f.requests.poll(300, TimeUnit.MILLISECONDS))
            f.js(f.post("positive", "/api/health") + "true")
            f.admission(BotNativeWorkspaceIngressCandidate.Result.ACCEPTED)
            f.decode.runOne(); f.handoff("positive"); f.dispatch.runOne(); f.take("/api/health")
            f.waitFor("events.some(e=>e.id==='positive' && e.ok===true && e.result.status===200 && JSON.parse(atob(e.result.bodyBase64)).fixture===true)")
            val events = f.js("JSON.stringify(events)")
            assertFalse(events.contains(f.bearer)); assertFalse(events.contains(f.binding.sessionId)); assertTrue(f.failures.isEmpty())
        } finally { f.close() }
    }

    @Test fun iframeRejectedAndInvalidationCancelsInFlightAndSuppressesReply() {
        val f = Fixture()
        try {
            f.open()
            f.js("var frame=document.createElement('iframe'); frame.srcdoc=\"<script>woowWorkspace.postMessage('frame')<\\/script>\"; document.body.appendChild(frame); true")
            f.admission(BotNativeWorkspaceIngressCandidate.Result.UNAUTHORIZED)
            assertNull(f.requests.poll(300, TimeUnit.MILLISECONDS))
            f.js(f.post("pending", "/api/brand") + "true")
            f.admission(BotNativeWorkspaceIngressCandidate.Result.ACCEPTED)
            f.decode.runOne(); f.handoff("pending"); f.dispatch.runOne(); f.take("/api/brand")
            assertTrue(f.blockedEntered.await(10, TimeUnit.SECONDS))
            f.ingress.invalidate()
            f.instrumentation.runOnMainSync { f.gate.invalidate() }
            f.blockedRelease.countDown(); assertTrue(f.blockedFinished.await(10, TimeUnit.SECONDS))
            assertTrue("synthetic call observed cancellation", f.blockedCancelled.get())
            f.awaitHttpIdle()
            f.js(f.post("stale", "/api/bots") + "true")
            f.admission(BotNativeWorkspaceIngressCandidate.Result.UNAUTHORIZED)
            assertNull(f.requests.poll(300, TimeUnit.MILLISECONDS))
            assertEquals("true", f.js("events.length===0")); assertTrue(f.failures.isEmpty())
        } finally { f.close() }
    }
}

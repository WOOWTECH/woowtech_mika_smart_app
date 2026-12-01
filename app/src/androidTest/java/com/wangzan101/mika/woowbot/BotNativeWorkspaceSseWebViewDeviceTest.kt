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
import java.security.MessageDigest
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.ExecutionException
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.MediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody
import okio.BufferedSource
import okio.ForwardingSource
import okio.Pipe
import okio.buffer
import org.junit.Assert.*
import org.junit.Test

/** Test-owned WebView, owner and synthetic interceptors. No product listener or HA service. */
class BotNativeWorkspaceSseWebViewDeviceTest {
    private class Fixture(private val blockClose: Boolean = false, private val failClose: Boolean = false) {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val binding = BotNativeWorkspaceGate.Binding("fixture", "profile", "https://workspace.example", "environment", "synthetic-session", true)
        val session = BotNativeWorkspaceVerifiedSession(binding, "synthetic-bearer", BotNativeWorkspaceRoutes.POLICY)
        val gate = session.gateCandidate()
        val decode = Executors.newSingleThreadExecutor()
        val dispatch = Executors.newSingleThreadExecutor()
        val scheduler = Executors.newSingleThreadScheduledExecutor()
        val ui = Handler(Looper.getMainLooper())
        val lock = Any()
        val proxies = ArrayDeque<JavaScriptReplyProxy>()
        val handoffs = ConcurrentLinkedQueue<String>()
        val failures = ConcurrentLinkedQueue<String>()
        val loaded = CountDownLatch(1)
        val requests = LinkedBlockingQueue<Request>()
        val pipes = List(2) { Pipe(8192) }
        val closes = List(2) { AtomicInteger() }
        val opens = AtomicInteger()
        val pauseRead = AtomicBoolean()
        val pausedThread = AtomicReference<Thread>()
        val readEntered = CountDownLatch(1)
        val readRelease = CountDownLatch(1)
        val readFinished = CountDownLatch(1)
        val closeEntered = CountDownLatch(1)
        val closeRelease = CountDownLatch(1)
        @Volatile var current = true
        lateinit var view: WebView
        lateinit var context: String
        lateinit var ingress: BotNativeWorkspaceIngressCandidate
        lateinit var callback: BotNativeWorkspaceWebMessageCallback
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            val index = opens.getAndIncrement()
            check(index in pipes.indices) { "unexpected synthetic open" }
            requests.put(chain.request())
            val body = object : ResponseBody() {
                private val input = object : ForwardingSource(pipes[index].source) {
                    override fun close() {
                        closes[index].incrementAndGet()
                        if (blockClose && index == 0) {
                            closeEntered.countDown()
                            check(closeRelease.await(30, TimeUnit.SECONDS)) { "synthetic close was not released" }
                            if (failClose) throw IOException("synthetic close failure")
                        }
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

        private fun asset(name: String, size: Int, sha256: String): String {
            val bytes = instrumentation.context.assets.open(name).use { it.readBytes() }
            assertEquals(size, bytes.size)
            assertEquals(sha256, MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it.toInt() and 255) })
            return bytes.toString(Charsets.UTF_8)
        }
        fun open() {
            assertTrue(WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER))
            val adapter = asset("message-invoke.js", 9380, "0d8ce4edf6c4e9b61cea20f2bf933011fa2dac6eeb6fffe74274ae31121e36fc")
            val renderer = asset("native-workspace-sse/bootstrap-iife.js", 28607, "4b659fd624d05fe78ca29f90ba9007a99e0729a79439e2122e828612569fdefc")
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
                            !gate.isTrusted(view, source.origin, true, binding, context, life::allowsStartUnderBoundary)) false
                        else { action(); true }
                    }
                    override fun retireAndCancelIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source) = synchronized(lock) {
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
                                handoffs.add(envelope.getValue("id").jsonPrimitive.content)
                            } finally { finished() }
                        })
                    }
                    override fun onFreezeScheduleFailure(source: BotNativeWorkspaceIngressCandidate.Source) { failures.add("freeze schedule") }
                    override fun onCancellationFailure(source: BotNativeWorkspaceIngressCandidate.Source, failure: Throwable) { failures.add("cancellation failure") }
                }
                val watchdog = BotNativeWorkspaceIngressCandidate.Watchdog { deadline, timeout ->
                    val future = scheduler.schedule(timeout, (deadline - System.nanoTime()).coerceAtLeast(0), TimeUnit.NANOSECONDS)
                    BotNativeWorkspaceIngressCandidate.Timer { future.cancel(false); Unit }
                }
                ingress = BotNativeWorkspaceIngressCandidate(source, host, decode, watchdog, { System.nanoTime() }, sharedLifecycle = life)
                callback = BotNativeWorkspaceJsonDispatcher(session, client).callbackForIngress(view, gate, context, 1, life, ingress,
                    { 1 }, { if (current) binding else null }, dispatch, enableSseCandidate = true,
                    beforeSseReadDeliveryForTest = {
                        if (pauseRead.compareAndSet(true, false)) {
                            pausedThread.set(Thread.currentThread()); readEntered.countDown()
                            check(readRelease.await(15, TimeUnit.SECONDS))
                        }
                    }, afterSseReadDeliveryForTest = {
                        if (Thread.currentThread() === pausedThread.get()) readFinished.countDown()
                    })
                WebViewCompat.addWebMessageListener(view, "woowWorkspace", setOf(binding.origin)) { actual, message, origin, main, reply ->
                    synchronized(lock) {
                        val data = message.data.orEmpty()
                        val envelope = runCatching { Json.parseToJsonElement(data).jsonObject }.getOrNull()
                        if (envelope?.get("op")?.jsonPrimitive?.content == "hello" &&
                            gate.isTrusted(actual, origin.toString(), main, binding, context, life::allowsStartUnderBoundary)) {
                            val id = envelope.getValue("id").jsonPrimitive.content
                            // Fixture handshake only: no product capability is registered or advertised.
                            reply.postMessage("""{"v":1,"id":"$id","context":"$context","ok":true,"result":{"protocol":1,"routePolicy":"woow.native-workspace.core.v1.2","session":{"kind":"session","id":"$context"},"operations":["request","cancel","events.open","events.read","events.close"],"limits":{"requestBytes":1048576,"responseBytes":2097152,"chunkBytes":65536,"fileBytes":67108864,"sseFrameBytes":1048576,"requestTimeoutMs":30000}}}""")
                        } else {
                            val accepted = ingress.accept(BotNativeWorkspaceIngressCandidate.Source(actual, origin.toString(), main, 1)) { message.data }
                            if (accepted == BotNativeWorkspaceIngressCandidate.Result.ACCEPTED) proxies.addLast(reply)
                        }
                    }
                }
                view.webViewClient = object : WebViewClient() {
                    override fun onPageFinished(view: WebView?, url: String?) { loaded.countDown() }
                }
                view.loadDataWithBaseURL(binding.origin + "/", "<html><body>synthetic fixture</body></html>", "text/html", "UTF-8", null)
            }
            assertTrue("fixture page loaded", loaded.await(15, TimeUnit.SECONDS))
            js(adapter + "\n" + renderer + "\n" + """
                window.wires=[]; window.replies=[]; window.observed=[];
                window.port={onmessage:null,postMessage(text){wires.push(JSON.parse(text));woowWorkspace.postMessage(text)}};
                woowWorkspace.onmessage=e=>{replies.push(JSON.parse(e.data));if(port.onmessage)port.onmessage(e)};
                window.bridge=WorkspaceMessageCandidate.createMessageInvoke(port,{realm:window});
                WorkspaceBootstrapCandidate.bootstrapNativeWorkspace({invoke:e=>bridge.invoke(e),realm:window,loadApp:async()=>true})
                    .then(x=>window.boot=x).catch(e=>window.bootError=e.code||String(e)); true
            """.trimIndent())
            waitFor("!!window.boot || !!window.bootError")
            assertEquals("null", js("window.bootError || null"))
        }
        fun js(code: String): String {
            val done = CountDownLatch(1); var result = ""
            instrumentation.runOnMainSync { view.evaluateJavascript(code) { result = it; done.countDown() } }
            assertTrue("JavaScript completed", done.await(15, TimeUnit.SECONDS))
            return result
        }
        // Unlike runOnMainSync, this still times out if a regression blocks the WebView thread.
        fun jsPromptly(code: String): String {
            val done = CountDownLatch(1)
            val result = AtomicReference<String>()
            val failure = AtomicReference<Throwable>()
            assertTrue("post to WebView thread", ui.post {
                try { view.evaluateJavascript(code) { result.set(it); done.countDown() } }
                catch (error: Throwable) { failure.set(error); done.countDown() }
            })
            assertTrue("WebView JavaScript remains responsive", done.await(5, TimeUnit.SECONDS))
            failure.get()?.let { throw AssertionError("WebView JavaScript failed", it) }
            return result.get()
        }
        fun waitFor(expression: String) {
            val end = System.nanoTime() + TimeUnit.SECONDS.toNanos(15)
            while (System.nanoTime() < end) { if (js(expression) == "true") return; Thread.sleep(30) }
            fail("missing expected condition: $expression; state=" + js("JSON.stringify({wires,replies,observed,bootError:window.bootError})"))
        }
        fun request(cursor: String?) {
            val request = requests.poll(15, TimeUnit.SECONDS)
            assertNotNull("synthetic SSE request", request)
            assertEquals("/api/events", request!!.url.encodedPath)
            assertEquals(cursor, request.header("Last-Event-ID"))
            assertEquals("Bearer synthetic-bearer", request.header("Authorization"))
        }
        fun feed(index: Int, text: String) { pipes[index].sink.buffer().apply { writeUtf8(text); flush() } }
        fun close() {
            closeRelease.countDown()
            readRelease.countDown()
            if (::ingress.isInitialized) ingress.invalidate()
            if (::view.isInitialized) instrumentation.runOnMainSync { current = false; gate.invalidate(); view.destroy() }
            decode.shutdownNow(); dispatch.shutdownNow(); scheduler.shutdownNow()
            client.dispatcher.executorService.shutdownNow(); client.connectionPool.evictAll(); pipes.forEach { it.cancel() }
        }
    }

    @Test fun fixedRendererCursorReconnectAndSequenceThroughRealWebView() {
        val f = Fixture()
        try {
            f.open()
            f.js("window.es=new EventSource('/api/events?screens=off&frames=thread&window=1&since=seed_0'); es.onmessage=e=>observed.push({data:e.data,cursor:e.lastEventId}); true")
            f.request("seed_0")
            f.waitFor("replies.some(r=>r.ok && r.result?.timedOut===true && r.result.sequence===0)")
            f.feed(0, "id: cursor_1\r\ndata: first\r\n\r\n")
            f.waitFor("observed.some(e=>e.data==='first' && e.cursor==='cursor_1')")
            assertEquals("true", f.js("replies.some(r=>r.ok && r.result?.sequence===1 && r.result?.stream)"))
            f.js("es.close(); true")
            f.waitFor("wires.some(w=>w.op==='events.close' && replies.some(r=>r.id===w.id && r.ok))")
            f.waitFor("wires.filter(w=>w.op==='events.read').every(w=>replies.some(r=>r.id===w.id))")
            f.js("boot.client.events('cursor_1').then(s=>window.second=s).catch(e=>window.failure=e.code); true")
            f.request("cursor_1"); f.waitFor("!!window.second || !!window.failure")
            assertEquals("null", f.js("window.failure || null"))
            f.feed(1, "id: cursor_2\ndata: second\n\n")
            f.js("second.read(1000).then(r=>window.secondRead=r).catch(e=>window.failure=e.code); true")
            f.waitFor("!!window.secondRead || !!window.failure")
            assertEquals("true", f.js("secondRead.events[0].data==='second' && secondRead.events[0].lastEventId==='cursor_2' && second.cursor==='cursor_2'"))
            assertEquals("true", f.js("replies.filter(r=>r.ok && r.result?.stream && r.result?.sequence===0).length>=2"))
            f.js("second.close(); true")
            f.waitFor("wires.filter(w=>w.op==='events.close').length>=2")
            f.js("woowWorkspace.postMessage(JSON.stringify({v:1,id:'wrong',context:'wrong_context',op:'events.open',args:{path:'/api/events?screens=off&frames=thread&window=1'}})); true")
            val end = System.nanoTime() + TimeUnit.SECONDS.toNanos(10)
            while (!f.handoffs.contains("wrong") && System.nanoTime() < end) Thread.sleep(20)
            assertTrue(f.handoffs.contains("wrong")); assertNull(f.requests.poll(300, TimeUnit.MILLISECONDS))
            assertEquals("true", f.js("!replies.some(r=>r.id==='wrong')"))
            assertTrue(f.session.isActive()); assertTrue(f.failures.isEmpty())
        } finally { f.close() }
    }

    @Test fun rendererFreezeCancelsConsumedReadAndSuppressesLateSuccess() {
        val f = Fixture()
        try {
            f.open()
            f.js("boot.client.events().then(s=>window.stream=s).catch(e=>window.failure=e.code); true")
            f.request(null); f.waitFor("!!window.stream || !!window.failure")
            assertEquals("null", f.js("window.failure || null"))
            f.pauseRead.set(true)
            f.feed(0, "id: lost_cursor\ndata: consumed\n\n")
            f.js("stream.read(1000).then(()=>window.outcome='resolved').catch(e=>window.outcome=e.code); true")
            assertTrue("read consumed before cancellation", f.readEntered.await(15, TimeUnit.SECONDS))
            f.js("window.oldWire=wires.filter(w=>w.op==='events.read').at(-1).id; boot.client.freeze(); true")
            f.waitFor("window.outcome==='SESSION_ENDED' && wires.some(w=>w.op==='cancel' && w.args.requestId===oldWire)")
            f.readRelease.countDown(); assertTrue("old completion returned", f.readFinished.await(15, TimeUnit.SECONDS))
            f.waitFor("replies.some(r=>r.id===oldWire && r.error?.code==='CANCELLED')")
            assertTrue("cancel closes consumed stream", f.closes[0].get() > 0)
            f.instrumentation.runOnMainSync { }
            assertEquals("true", f.js("replies.filter(r=>r.id===oldWire).length===1 && replies.filter(r=>r.id===oldWire)[0].error.code==='CANCELLED'"))
            f.js("port.onmessage({data:JSON.stringify({v:1,id:oldWire,context:'${f.context}',ok:true,result:{stream:'fake',sequence:0,bytesBase64:'',eof:false,timedOut:true}})}); true")
            assertEquals("true", f.js("window.outcome==='SESSION_ENDED'"))
            assertTrue(f.session.isActive()); assertTrue(f.failures.isEmpty())
        } finally { f.close() }
    }

    @Test fun blockedSourceCloseKeepsWebViewResponsiveAndDefersCancelAck() = checkSourceClose(false)

    @Test fun failedSourceCloseReturnsErrorsInsteadOfCancelSuccess() = checkSourceClose(true)

    private fun checkSourceClose(failClose: Boolean) {
        val f = Fixture(blockClose = true, failClose = failClose)
        try {
            f.open()
            f.js("boot.client.events().then(s=>window.stream=s).catch(e=>window.failure=e.code); true")
            f.request(null); f.waitFor("!!window.stream || !!window.failure")
            assertEquals("null", f.js("window.failure || null"))
            f.pauseRead.set(true)
            f.feed(0, "id: consumed_cursor\ndata: synthetic\n\n")
            f.js("stream.read(1000).then(()=>window.outcome='resolved').catch(e=>window.outcome=e.code); true")
            assertTrue("read consumed before cancellation", f.readEntered.await(15, TimeUnit.SECONDS))
            f.jsPromptly("window.readWire=wires.filter(w=>w.op==='events.read').at(-1).id; woowWorkspace.postMessage(JSON.stringify({v:1,id:'raw-cancel',context:'${f.context}',op:'cancel',args:{requestId:readWire}})); true")
            assertTrue("synthetic source close entered", f.closeEntered.await(10, TimeUnit.SECONDS))
            assertEquals("true", f.jsPromptly("window.uiProgress=1; !replies.some(r=>r.id===readWire || r.id==='raw-cancel')"))
            f.readRelease.countDown()
            assertTrue("consumed read worker returned", f.readFinished.await(10, TimeUnit.SECONDS))
            assertEquals("true", f.jsPromptly("window.uiProgress++; uiProgress===2 && !replies.some(r=>r.id===readWire || r.id==='raw-cancel')"))
            f.closeRelease.countDown()
            f.waitFor("replies.some(r=>r.id===readWire) && replies.some(r=>r.id==='raw-cancel')")
            val expected = if (failClose) "NETWORK_FAILURE" else "CANCELLED"
            assertEquals("true", f.js("replies.filter(r=>r.id===readWire).length===1 && replies.find(r=>r.id===readWire).error?.code==='$expected' && window.outcome!=='resolved'"))
            val control = if (failClose) "!r.ok && r.error?.code==='NETWORK_FAILURE'" else "r.ok && r.result?.cancelled===true"
            assertEquals("true", f.js("replies.filter(r=>r.id==='raw-cancel').length===1 && replies.filter(r=>r.id==='raw-cancel').every(r=>$control)"))
            assertEquals("source closed exactly once", 1, f.closes[0].get())
            if (failClose) {
                assertTrue("session recorded cleanup failure", f.session.hadCancellationFailure())
                try {
                    f.gate.invalidate().toCompletableFuture().get(5, TimeUnit.SECONDS)
                    fail("failed close must fail document retirement")
                } catch (expectedFailure: ExecutionException) { assertNotNull(expectedFailure.cause) }
            }
        } finally { f.close() }
    }
}

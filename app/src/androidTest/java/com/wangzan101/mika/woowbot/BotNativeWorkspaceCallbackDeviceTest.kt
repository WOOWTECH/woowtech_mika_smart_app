package com.wangzan101.mika.woowbot

import android.webkit.WebChromeClient
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.test.platform.app.InstrumentationRegistry
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import java.util.concurrent.CountDownLatch
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.Executor
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CompletionStage
import android.util.Base64
import org.junit.Assert.*
import org.junit.Test

/** Synthetic content only; verifies actual Android WebView callback metadata, not HA or a released bridge. */
class BotNativeWorkspaceCallbackDeviceTest {
    @Test fun mainFrameAcceptedAndIframeAndStaleGenerationRejected() {
        assertTrue("WebMessageListener is required for this test", WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER))
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val loaded = CountDownLatch(1); val frameSeen = CountDownLatch(1); val replied = CountDownLatch(1)
        val messages = LinkedBlockingQueue<String>()
        val generation = AtomicLong(1); val gate = BotNativeWorkspaceGate()
        val binding = BotNativeWorkspaceGate.Binding("fixture", "profile", "https://workspace.example", "environment", "session", true)
        lateinit var view: WebView
        instrumentation.runOnMainSync {
            view = WebView(instrumentation.targetContext)
            view.settings.javaScriptEnabled = true
            val context = gate.open(view, binding)
            val callback = BotNativeWorkspaceWebMessageCallback(view, gate, context, 1, { generation.get() }, { binding }, Executor { it.run() }) { envelope ->
                object : BotNativeWorkspacePreparedOperation {
                    override fun start(complete: (String) -> Unit, onUpstreamUnauthorized: () -> Unit) {
                        messages.offer(envelope["id"].toString()); complete("{\"ok\":true}")
                    }
                    override fun cancel() {}
                }
            }
            WebViewCompat.addWebMessageListener(view, "woowWorkspace", setOf(binding.origin)) { actual, message, origin, main, reply ->
                if (!main) frameSeen.countDown()
                callback.onPostMessage(actual, message, origin, main, reply)
            }
            view.webChromeClient = object : WebChromeClient() {
                override fun onReceivedTitle(view: WebView?, title: String?) { if (title == "fixture-reply") replied.countDown() }
            }
            view.webViewClient = object : WebViewClient() {
                override fun onPageFinished(view: WebView?, url: String?) { loaded.countDown() }
            }
            view.loadDataWithBaseURL(binding.origin + "/", "<html><body>fixture</body></html>", "text/html", "UTF-8", null)
        }
        try {
            assertTrue("fixture loaded", loaded.await(10, TimeUnit.SECONDS))
            instrumentation.runOnMainSync {
                view.evaluateJavascript("window.woowWorkspace.onmessage=function(){document.title='fixture-reply'}; window.woowWorkspace.postMessage(JSON.stringify({v:1,id:'main',op:'hello',args:{}}))", null)
            }
            assertEquals("\"main\"", messages.poll(10, TimeUnit.SECONDS))
            assertTrue("main frame received native reply", replied.await(10, TimeUnit.SECONDS))
            instrumentation.runOnMainSync {
                view.evaluateJavascript("var f=document.createElement('iframe'); f.srcdoc=\"<script>woowWorkspace.postMessage(JSON.stringify({v:1,id:'frame',op:'hello',args:{}}))<\\/script>\"; document.body.appendChild(f);", null)
            }
            assertTrue("iframe callback observed", frameSeen.await(10, TimeUnit.SECONDS))
            assertNull("iframe must not dispatch", messages.poll(500, TimeUnit.MILLISECONDS))
            generation.set(2)
            instrumentation.runOnMainSync {
                view.evaluateJavascript("window.woowWorkspace.postMessage(JSON.stringify({v:1,id:'stale',op:'hello',args:{}}))", null)
            }
            assertNull("old generation must not dispatch", messages.poll(1, TimeUnit.SECONDS))
        } finally {
            instrumentation.runOnMainSync { gate.invalidate(); view.destroy() }
        }
    }
    @Test fun actualCallbackHandlesSaturationCancellationReuseAndLargeResponses() {
        assertTrue(WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER))
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val loaded = CountDownLatch(1)
        val dispatches = LinkedBlockingQueue<String>()
        val completes = ConcurrentHashMap<String, (String) -> Unit>()
        val cancellations = AtomicInteger(0)
        val gate = BotNativeWorkspaceGate()
        val binding = BotNativeWorkspaceGate.Binding("fixture", "profile", "https://workspace.example", "environment", "session", true)
        lateinit var view: WebView
        lateinit var context: String
        instrumentation.runOnMainSync {
            view = WebView(instrumentation.targetContext)
            view.settings.javaScriptEnabled = true
            context = gate.open(view, binding)
            val callback = BotNativeWorkspaceWebMessageCallback(view, gate, context, 1, { 1 }, { binding }, Executor { it.run() }) { envelope ->
                val id = envelope["id"]!!.toString().trim('"')
                object : BotNativeWorkspacePreparedOperation {
                    override fun start(complete: (String) -> Unit, onUpstreamUnauthorized: () -> Unit) { completes[id] = complete; dispatches.offer(id) }
                    override fun cancel() { if (id == "p0") cancellations.incrementAndGet() }
                }
            }
            WebViewCompat.addWebMessageListener(view, "woowWorkspace", setOf(binding.origin), callback)
            view.webViewClient = object : WebViewClient() {
                override fun onPageFinished(view: WebView?, url: String?) { loaded.countDown() }
            }
            view.loadDataWithBaseURL(binding.origin + "/", "<html><body>fixture</body></html>", "text/html", "UTF-8", null)
        }
        fun js(code: String): String {
            val latch = CountDownLatch(1); var result = ""
            instrumentation.runOnMainSync { view.evaluateJavascript(code) { result = it; latch.countDown() } }
            assertTrue("javascript completed", latch.await(10, TimeUnit.SECONDS))
            return result
        }
        fun send(id: String, op: String = "request", args: String = "{}") {
            js("window.woowWorkspace.postMessage(JSON.stringify({v:1,id:'$id',op:'$op',context:'$context',args:$args})); true")
        }
        fun waitFor(predicate: (String) -> Boolean): String {
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(10)
            var value: String
            do { value = js("JSON.stringify(window.replies.map(x=>({marker:x.marker,code:x.error?.code,id:x.id,base64Length:x.result?.bodyBase64?.length})))"); if (predicate(value)) return value; Thread.sleep(30) }
            while (System.nanoTime() < deadline)
            fail("expected callback reply"); return value
        }
        try {
            assertTrue(loaded.await(10, TimeUnit.SECONDS))
            js("window.replies=[]; window.woowWorkspace.onmessage=e=>window.replies.push(JSON.parse(e.data)); true")
            repeat(8) { send("p$it"); assertEquals("p$it", dispatches.poll(10, TimeUnit.SECONDS)) }
            val old = completes["p0"]!!
            send("cancel0", "cancel", "{requestId:'p0'}")
            waitFor { it.contains("CANCELLED") && it.contains("cancel0") }
            assertNull("cancel does not reach the fake dispatcher", dispatches.poll(200, TimeUnit.MILLISECONDS))
            assertEquals("single pending native work cancelled", 1, cancellations.get())
            send("p0"); assertEquals("p0", dispatches.poll(10, TimeUnit.SECONDS))
            val fresh = completes["p0"]!!
            old("{\"marker\":\"old-late\"}")
            fresh("{\"marker\":\"fresh\"}")
            fresh("{\"marker\":\"fresh-duplicate\"}")
            val observed = waitFor { it.contains("fresh") }
            assertFalse(observed.contains("old-late")); assertFalse(observed.contains("fresh-duplicate"))
            val raw = ("{\"value\":\"" + "a".repeat(2 * 1024 * 1024 - 12) + "\"}").toByteArray()
            assertEquals(2 * 1024 * 1024, raw.size)
            val base64 = Base64.encodeToString(raw, Base64.NO_WRAP)
            completes["p1"]!!("{\"v\":1,\"id\":\"p1\",\"context\":\"$context\",\"ok\":true,\"result\":{\"status\":200,\"headers\":{\"content-type\":\"application/json\"},\"bodyBase64\":\"$base64\"}}")
            waitFor { it.contains("2796204") }
            send("fill0"); assertEquals("fill0", dispatches.poll(10, TimeUnit.SECONDS))
            send("fill1"); assertEquals("fill1", dispatches.poll(10, TimeUnit.SECONDS))
            completes["p2"]!!("x".repeat(BotNativeWorkspaceWebMessageCallback.MAX_OUTPUT_BYTES + 1))
            waitFor { it.contains("TOO_LARGE") }
            send("released"); assertEquals("released", dispatches.poll(10, TimeUnit.SECONDS))
            // A main-thread barrier lets queued duplicate completions run before final inspection.
            val final = js("JSON.stringify(window.replies.map(x=>({marker:x.marker,code:x.error?.code,id:x.id,base64Length:x.result?.bodyBase64?.length})))")
            assertFalse(final.contains("old-late")); assertFalse(final.contains("fresh-duplicate"))
            assertEquals(1, Regex("CANCELLED").findAll(final).count())
            assertEquals(1, Regex("TOO_LARGE").findAll(final).count())
        } finally { instrumentation.runOnMainSync { gate.invalidate(); view.destroy() } }
    }

    @Test fun simultaneousCancelsWaitForTheirOwnCleanup() {
        assertTrue(WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER))
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val loaded = CountDownLatch(1)
        val starts = LinkedBlockingQueue<String>()
        val completions = ConcurrentHashMap<String, (String) -> Unit>()
        val slowCleanup = CompletableFuture<Void>()
        val gate = BotNativeWorkspaceGate()
        val binding = BotNativeWorkspaceGate.Binding("fixture", "profile", "https://workspace.example", "environment", "session", true)
        lateinit var view: WebView
        lateinit var context: String
        instrumentation.runOnMainSync {
            view = WebView(instrumentation.targetContext)
            view.settings.javaScriptEnabled = true
            context = gate.open(view, binding)
            val callback = BotNativeWorkspaceWebMessageCallback(view, gate, context, 1, { 1 }, { binding }, Executor { it.run() }) { envelope ->
                val id = envelope["id"].toString().trim('"')
                object : BotNativeWorkspacePreparedOperation {
                    override fun start(complete: (String) -> Unit, onUpstreamUnauthorized: () -> Unit) { completions[id] = complete; starts.offer(id) }
                    override fun cancel() {}
                    override fun cancelAsync(): CompletionStage<Void> = if (id == "slow") slowCleanup else CompletableFuture.completedFuture(null)
                }
            }
            WebViewCompat.addWebMessageListener(view, "woowWorkspace", setOf(binding.origin), callback)
            view.webViewClient = object : WebViewClient() {
                override fun onPageFinished(view: WebView?, url: String?) { loaded.countDown() }
            }
            view.loadDataWithBaseURL(binding.origin + "/", "<html><body>fixture</body></html>", "text/html", "UTF-8", null)
        }
        fun js(code: String): String {
            val done = CountDownLatch(1); var result = ""
            instrumentation.runOnMainSync { view.evaluateJavascript(code) { result = it; done.countDown() } }
            assertTrue(done.await(10, TimeUnit.SECONDS)); return result
        }
        fun send(id: String, op: String, args: String = "{}") {
            js("window.woowWorkspace.postMessage(JSON.stringify({v:1,id:'$id',op:'$op',context:'$context',args:$args}));true")
        }
        fun waitFor(expression: String) {
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(10)
            while (System.nanoTime() < deadline) { if (js(expression) == "true") return; Thread.sleep(20) }
            fail("expected callback result")
        }
        try {
            assertTrue(loaded.await(10, TimeUnit.SECONDS))
            js("window.replies=[];window.woowWorkspace.onmessage=e=>replies.push(JSON.parse(e.data));true")
            send("slow", "request"); assertEquals("slow", starts.poll(10, TimeUnit.SECONDS))
            send("fast", "request"); assertEquals("fast", starts.poll(10, TimeUnit.SECONDS))
            send("cancel-slow", "cancel", "{requestId:'slow'}")
            send("cancel-fast", "cancel", "{requestId:'fast'}")
            waitFor("replies.some(r=>r.id==='fast'&&r.error?.code==='CANCELLED')&&replies.some(r=>r.id==='cancel-fast'&&r.ok&&r.result.cancelled)")
            assertEquals("true", js("!replies.some(r=>r.id==='slow'||r.id==='cancel-slow')"))
            completions["fast"]!!("{\"marker\":\"late\"}")
            slowCleanup.complete(null)
            waitFor("replies.some(r=>r.id==='slow'&&r.error?.code==='CANCELLED')&&replies.some(r=>r.id==='cancel-slow'&&r.ok&&r.result.cancelled)")
            assertEquals("true", js("replies.filter(r=>r.id==='fast').length===1&&!replies.some(r=>r.marker==='late')"))
        } finally {
            slowCleanup.complete(null)
            instrumentation.runOnMainSync { gate.invalidate(); view.destroy() }
        }
    }
}

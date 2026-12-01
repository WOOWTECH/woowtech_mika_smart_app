package com.wangzan101.mika.woowbot

import android.webkit.WebView
import android.webkit.WebViewClient
import android.util.Log
import androidx.test.platform.app.InstrumentationRegistry
import androidx.webkit.JavaScriptReplyProxy
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import java.io.IOException
import java.security.MessageDigest
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.*
import org.junit.Test

/** Instrumentation-only synthetic hello and HTTP; no product registration or external network. */
class BotNativeWorkspaceJsonWebViewDeviceTest {
    @Test fun proxyIdentityAcrossSameOriginDocumentReplacement() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        assertTrue(WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER))
        val messages = LinkedBlockingQueue<Pair<String, JavaScriptReplyProxy>>()
        var view: WebView? = null
        try {
            instrumentation.runOnMainSync {
                val webView = WebView(instrumentation.targetContext)
                view = webView
                webView.settings.javaScriptEnabled = true
                WebViewCompat.addWebMessageListener(webView, "identityProbe", setOf("https://workspace.example")) { _, message, origin, main, proxy ->
                    if (main && origin.toString() == "https://workspace.example") messages.offer(message.data.orEmpty() to proxy)
                }
                webView.loadDataWithBaseURL("https://workspace.example/first", """
                    <script>identityProbe.postMessage('first'); identityProbe.postMessage('again');</script>
                """.trimIndent(), "text/html", "UTF-8", null)
            }
            val first = messages.poll(10, TimeUnit.SECONDS)
            val again = messages.poll(10, TimeUnit.SECONDS)
            assertNotNull(first); assertNotNull(again)
            assertEquals("first", first!!.first); assertEquals("again", again!!.first)
            instrumentation.runOnMainSync {
                view!!.loadDataWithBaseURL("https://workspace.example/second", """
                    <script>identityProbe.postMessage('replacement');</script>
                """.trimIndent(), "text/html", "UTF-8", null)
            }
            val replacement = messages.poll(10, TimeUnit.SECONDS)
            assertNotNull(replacement); assertEquals("replacement", replacement!!.first)
            val sameDocument = first.second === again.second
            val sameAfterReplacement = first.second === replacement.second
            Log.i("ReplyProxyProbe", "sameDocument=$sameDocument sameAfterReplacement=$sameAfterReplacement")
            assertTrue("expected same Java proxy within a document; replacementSame=$sameAfterReplacement", sameDocument)
            assertFalse("expected distinct Java proxy after same-origin replacement; sameDocument=$sameDocument", sameAfterReplacement)
        } finally {
            instrumentation.runOnMainSync { view?.destroy() }
        }
    }

    private class Fixture {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val binding = BotNativeWorkspaceGate.Binding("fixture", "profile", "https://workspace.example", "environment", "native-session-fixture", true)
        val bearer = "native-bearer-fixture"
        val verified = BotNativeWorkspaceVerifiedSession(binding, bearer, BotNativeWorkspaceRoutes.POLICY)
        val gate = BotNativeWorkspaceGate()
        val executor = Executors.newSingleThreadExecutor()
        val requests = LinkedBlockingQueue<Request>()
        val frameSeen = CountDownLatch(1)
        val loaded = CountDownLatch(1)
        val blockedEntered = CountDownLatch(1)
        val blockedRelease = CountDownLatch(1)
        val blockedFinished = CountDownLatch(1)
        val blockedCancelled = AtomicBoolean(false)
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            val request = chain.request()
            requests.offer(request)
            val status = when (request.url.encodedPath) {
                "/api/bots" -> 200
                "/api/health" -> 403
                "/api/edition" -> 401
                "/api/brand" -> {
                    blockedEntered.countDown()
                    try {
                        if (!blockedRelease.await(15, TimeUnit.SECONDS)) throw IOException("fixture timed out")
                        blockedCancelled.set(chain.call().isCanceled())
                        if (blockedCancelled.get()) throw IOException("fixture cancelled")
                        200
                    } finally { blockedFinished.countDown() }
                }
                else -> throw IOException("fixture forbids network")
            }
            val body = when (status) { 200 -> "{\"fixture\":true}"; 403 -> "{\"forbidden\":true}"; else -> "<html>unauthorized</html>" }
            Response.Builder().request(request).protocol(Protocol.HTTP_1_1).code(status).message("fixture")
                .header("Content-Type", if (status == 401) "text/html" else "application/json")
                .body(body.toResponseBody()).build()
        }.build()
        lateinit var view: WebView
        lateinit var context: String

        fun open() {
            assertTrue(WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER))
            val bytes = instrumentation.context.assets.open("message-invoke.js").use { it.readBytes() }
            assertEquals(9380, bytes.size)
            assertEquals("0d8ce4edf6c4e9b61cea20f2bf933011fa2dac6eeb6fffe74274ae31121e36fc",
                MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it.toInt() and 255) })
            instrumentation.runOnMainSync {
                view = WebView(instrumentation.targetContext)
                view.settings.javaScriptEnabled = true
                context = gate.open(view, binding)
                val callback = BotNativeWorkspaceJsonDispatcher(verified, client)
                    .callback(view, gate, context, 1, { 1 }, { binding }, executor)
                WebViewCompat.addWebMessageListener(view, "woowWorkspace", setOf(binding.origin)) { actual, message, origin, main, reply ->
                    if (!main) frameSeen.countDown()
                    val data = message.data.orEmpty()
                    val hello = data.contains("\"op\":\"hello\"") &&
                        runCatching { Json.parseToJsonElement(data).jsonObject["op"]?.jsonPrimitive?.content == "hello" }.getOrDefault(false)
                    if (hello && gate.isTrusted(actual, origin.toString(), main, binding, context)) {
                        // Fixture only: candidate JSON dispatcher deliberately does not implement hello.
                        val id = Json.parseToJsonElement(message.data!!).jsonObject["id"]!!.jsonPrimitive.content
                        reply.postMessage("""{"v":1,"id":"$id","context":"$context","ok":true,"result":{"protocol":1,"routePolicy":"woow.native-workspace.core.v1.2","session":{"kind":"session","id":"$context"},"operations":["request","cancel"],"limits":{"requestBytes":1048576,"responseBytes":2097152,"chunkBytes":65536,"fileBytes":67108864,"sseFrameBytes":1048576,"requestTimeoutMs":30000}}}""")
                    } else callback.onPostMessage(actual, message, origin, main, reply)
                }
                view.webViewClient = object : WebViewClient() {
                    override fun onPageFinished(view: WebView?, url: String?) { loaded.countDown() }
                }
                view.loadDataWithBaseURL(binding.origin + "/", "<html><body>fixture</body></html>", "text/html", "UTF-8", null)
            }
            assertTrue("fixture page loaded", loaded.await(10, TimeUnit.SECONDS))
            js(bytes.toString(Charsets.UTF_8) + "\nwindow.events=[]; window.bridge=WorkspaceMessageCandidate.createMessageInvoke(window.woowWorkspace); true")
            js("bridge.invoke({v:1,id:'hello',op:'hello',args:{rendererProtocol:1,routePolicy:'woow.native-workspace.core.v1.2'}}).then(r=>events.push({id:r.id,ok:r.ok})).catch(e=>events.push({id:'hello',exception:e.code})); true")
            waitFor("hello")
            assertEquals("true", js("events.some(e=>e.id==='hello' && e.ok===true)"))
        }

        fun js(code: String): String {
            val done = CountDownLatch(1); var result = ""
            instrumentation.runOnMainSync { view.evaluateJavascript(code) { result = it; done.countDown() } }
            assertTrue("JavaScript completed", done.await(10, TimeUnit.SECONDS))
            return result
        }
        fun waitFor(needle: String): String {
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(10)
            var result: String
            do {
                result = js("JSON.stringify(window.events)")
                if (result.contains(needle)) return result
                Thread.sleep(30)
            } while (System.nanoTime() < deadline)
            fail("missing fixture event $needle: $result"); return result
        }
        fun send(id: String, path: String) {
            js("bridge.invoke({v:1,id:'$id',context:'$context',op:'request',args:{method:'GET',path:'$path',headers:{}}}).then(r=>events.push({id:r.id,ok:r.ok,status:r.result?.status,body:r.result?.bodyBase64?atob(r.result.bodyBase64):null,code:r.error?.code,httpStatus:r.error?.httpStatus})).catch(e=>events.push({id:'$id',exception:e.code,httpStatus:e.httpStatus})); true")
        }
        fun take(path: String): Request {
            val request = requests.poll(10, TimeUnit.SECONDS)
            assertNotNull("expected intercepted request $path", request)
            assertEquals(path, request!!.url.encodedPath)
            assertEquals("GET", request.method)
            assertEquals("Bearer $bearer", request.header("Authorization"))
            assertNull(request.url.query)
            assertFalse(request.url.toString().contains(bearer))
            assertFalse(request.url.toString().contains(binding.sessionId))
            return request
        }
        fun close() {
            blockedRelease.countDown()
            if (::view.isInitialized) instrumentation.runOnMainSync { gate.invalidate(); view.destroy() }
            executor.shutdownNow()
            client.dispatcher.executorService.shutdownNow()
            client.connectionPool.evictAll()
        }
    }

    @Test fun fixedIifeUsesRealJsonDispatcherFor200And403Then401RetiresPending() {
        val f = Fixture()
        try {
            f.open()
            f.send("get200", "/api/bots"); f.take("/api/bots")
            val ok = f.waitFor("get200")
            assertEquals("true", f.js("events.some(e=>e.id==='get200' && e.status===200 && JSON.parse(e.body).fixture===true)"))
            assertFalse(ok.contains(f.bearer)); assertFalse(ok.contains(f.binding.sessionId))
            f.send("forbidden", "/api/health"); f.take("/api/health")
            f.waitFor("forbidden")
            assertEquals("true", f.js("events.some(e=>e.id==='forbidden' && e.status===403 && e.httpStatus===undefined && JSON.parse(e.body).forbidden===true)"))
            assertTrue(f.verified.isActive())
            f.send("pending", "/api/brand"); f.take("/api/brand")
            assertTrue(f.blockedEntered.await(10, TimeUnit.SECONDS))
            f.send("expired", "/api/edition"); f.take("/api/edition")
            f.waitFor("expired")
            assertFalse(f.verified.isActive())
            f.waitFor("pending")
            assertEquals("true", f.js("events.some(e=>e.id==='expired' && e.code==='SESSION_ENDED' && e.httpStatus===401) && events.some(e=>e.id==='pending' && e.exception==='SESSION_ENDED' && e.httpStatus===undefined)"))
            f.blockedRelease.countDown(); assertTrue(f.blockedFinished.await(10, TimeUnit.SECONDS))
            assertTrue("other in-flight OkHttp call was cancelled", f.blockedCancelled.get())
            f.send("after", "/api/bots")
            val events = f.waitFor("after")
            assertTrue(events.contains("SESSION_ENDED")); assertFalse(events.contains(f.bearer)); assertFalse(events.contains(f.binding.sessionId))
            assertNull("retired adapter cannot initiate another HTTP call", f.requests.poll(300, TimeUnit.MILLISECONDS))
        } finally { f.close() }
    }

    @Test fun iframeAndInvalidatedContextCannotStartOrDeliverWork() {
        val f = Fixture()
        try {
            f.open()
            f.js("var frame=document.createElement('iframe'); frame.srcdoc=\"<script>woowWorkspace.postMessage(JSON.stringify({v:1,id:'frame',context:'${f.context}',op:'request',args:{method:'GET',path:'/api/bots',headers:{}}}))<\\/script>\"; document.body.appendChild(frame); true")
            assertTrue("same-origin iframe reached listener", f.frameSeen.await(10, TimeUnit.SECONDS))
            assertNull("iframe cannot start request", f.requests.poll(300, TimeUnit.MILLISECONDS))
            f.send("pending", "/api/brand"); f.take("/api/brand")
            assertTrue(f.blockedEntered.await(10, TimeUnit.SECONDS))
            f.instrumentation.runOnMainSync { f.gate.invalidate() }
            f.blockedRelease.countDown(); assertTrue(f.blockedFinished.await(10, TimeUnit.SECONDS))
            assertTrue(f.blockedCancelled.get())
            val events = f.js("JSON.stringify(window.events)")
            assertFalse("invalidated context receives no completion", events.contains("pending"))
            f.send("stale", "/api/bots")
            assertNull("invalidated context cannot initiate request", f.requests.poll(300, TimeUnit.MILLISECONDS))
            val foreignLoaded = CountDownLatch(1)
            f.instrumentation.runOnMainSync {
                f.view.webViewClient = object : WebViewClient() {
                    override fun onPageFinished(view: WebView?, url: String?) {
                        if (url?.startsWith("https://other.example/") == true) foreignLoaded.countDown()
                    }
                }
                f.view.loadDataWithBaseURL("https://other.example/", "<html><body>other fixture</body></html>", "text/html", "UTF-8", null)
            }
            assertTrue(foreignLoaded.await(10, TimeUnit.SECONDS))
            assertEquals("\"undefined\"", f.js("typeof window.woowWorkspace"))
            assertNull("foreign origin cannot initiate request", f.requests.poll(300, TimeUnit.MILLISECONDS))
        } finally { f.close() }
    }
}

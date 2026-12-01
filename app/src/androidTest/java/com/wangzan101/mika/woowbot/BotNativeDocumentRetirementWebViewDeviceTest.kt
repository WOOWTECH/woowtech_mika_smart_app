package com.wangzan101.mika.woowbot

import android.os.Handler
import android.os.Looper
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.test.platform.app.InstrumentationRegistry
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import java.io.ByteArrayInputStream
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.serialization.json.JsonObject
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

/** Test-owned document host: real WebView metadata and synthetic cleanup; no product registration or network. */
class BotNativeDocumentRetirementWebViewDeviceTest {
    private data class Observation(val tag: String, val view: WebView, val origin: String, val main: Boolean, val trusted: Boolean)

    @Test fun replacementsKeepOldCleanupAndAuthenticateEachRealDocument() {
        assertTrue(WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER))
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val ui = Handler(Looper.getMainLooper())
        val binding = BotNativeWorkspaceGate.Binding("fixture", "profile", "https://workspace.example", "env", "session-fixture", true)
        val session = BotNativeWorkspaceVerifiedSession(binding, "bearer-fixture", BotNativeWorkspaceRoutes.POLICY)
        val gate = session.gateCandidate()
        val pendingA = CompletableFuture<Void>()
        val cleanupCalls = AtomicInteger()
        val frozen = LinkedBlockingQueue<Long>()
        val observations = LinkedBlockingQueue<Observation>()
        val loaded = LinkedBlockingQueue<String>()
        val ingresses = mutableListOf<BotNativeWorkspaceIngressCandidate>()
        lateinit var view: WebView
        lateinit var otherView: WebView
        var viewCreated = false
        var otherViewCreated = false
        var generation = 0L
        var activeContext = ""
        val clock = BotNativeWorkspaceIngressCandidate.Clock { System.nanoTime() }
        // No messages are submitted to this ingress; it supplies the candidate session's lifecycle ownership.
        val watchdog = BotNativeWorkspaceIngressCandidate.Watchdog { _, _ -> BotNativeWorkspaceIngressCandidate.Timer {} }
        val worker = Executor { it.run() }

        fun openDocument(label: String, cleanup: (() -> java.util.concurrent.CompletionStage<Void>)? = null): String {
            var context = ""
            instrumentation.runOnMainSync {
                ingresses.lastOrNull()?.invalidate()
                generation++
                val documentGeneration = generation
                context = gate.open(view, binding)
                activeContext = context
                val identity = BotNativeWorkspaceLifecycleCandidate.Identity(view, binding.origin, true, documentGeneration)
                val lifecycle = session.lifecycleCandidate(identity) { System.nanoTime() }
                val source = BotNativeWorkspaceIngressCandidate.Source(view, binding.origin, true, documentGeneration)
                val host = object : BotNativeWorkspaceIngressCandidate.Host {
                    override fun admitIfAuthorized(source: BotNativeWorkspaceIngressCandidate.Source, action: () -> Unit) = false
                    override fun retireAndCancelIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source) =
                        gate.invalidateIfCurrent(view, binding, context).thenApply { true }
                    override fun postToDocumentThread(action: () -> Unit) { check(ui.post(action)) }
                    override fun freezeIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source) {
                        if (generation == source.generation && activeContext == context) frozen.add(source.generation)
                    }
                    override fun startCandidate(source: BotNativeWorkspaceIngressCandidate.Source, envelope: JsonObject) = Unit
                    override fun onFreezeScheduleFailure(source: BotNativeWorkspaceIngressCandidate.Source) { error("freeze scheduling failed") }
                    override fun onCancellationFailure(source: BotNativeWorkspaceIngressCandidate.Source, failure: Throwable) { error("cleanup failed: $failure") }
                }
                val ingress = BotNativeWorkspaceIngressCandidate(source, host, worker, watchdog, clock, sharedLifecycle = lifecycle)
                check(session.attachIngress(gate, view, context, documentGeneration, lifecycle, ingress, cleanup))
                ingresses.add(ingress)
                view.loadDataWithBaseURL("${binding.origin}/$label", "<html><body>$label</body></html>", "text/html", "UTF-8", null)
            }
            assertEquals("document $label loaded", "${binding.origin}/$label", loaded.poll(15, TimeUnit.SECONDS))
            return context
        }

        fun js(code: String) {
            val done = CountDownLatch(1)
            instrumentation.runOnMainSync { view.evaluateJavascript(code) { done.countDown() } }
            assertTrue("JavaScript completed", done.await(10, TimeUnit.SECONDS))
        }
        fun post(tag: String, context: String) {
            val payload = JSONObject().put("tag", tag).put("context", context).toString()
            js("woowWorkspace.postMessage(${JSONObject.quote(payload)}); true")
        }
        fun expect(tag: String, origin: String, main: Boolean, trusted: Boolean): Observation {
            val result = observations.poll(15, TimeUnit.SECONDS)
            assertNotNull("missing callback $tag", result)
            assertEquals(tag, result!!.tag)
            assertSame(view, result.view)
            assertEquals(origin, result.origin)
            assertEquals(main, result.main)
            assertEquals("trust for $tag", trusted, result.trusted)
            return result
        }

        try {
            instrumentation.runOnMainSync {
                view = WebView(instrumentation.targetContext)
                viewCreated = true
                otherView = WebView(instrumentation.targetContext)
                otherViewCreated = true
                view.settings.javaScriptEnabled = true
                view.webViewClient = object : WebViewClient() {
                    override fun onPageFinished(view: WebView, url: String) {
                        if (url.startsWith(binding.origin + "/")) loaded.add(url)
                    }
                    override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
                        val url = request.url
                        // These schemes are local to WebView and may have opaque, non-queryable URIs.
                        if (url.scheme in setOf("data", "about", "blob")) return null
                        // Serve only the synthetic foreign frame; block every other network request.
                        val body = if (url.isHierarchical && url.scheme == "https" &&
                            url.host == "other.example" && url.path == "/frame") {
                            val context = url.getQueryParameter("context") ?: ""
                            val payload = JSONObject().put("tag", "foreign-frame").put("context", context).toString()
                            "<html><script>woowWorkspace.postMessage(${JSONObject.quote(payload)})</script></html>"
                        } else ""
                        return WebResourceResponse("text/html", "UTF-8", ByteArrayInputStream(body.toByteArray(Charsets.UTF_8)))
                    }
                }
                WebViewCompat.addWebMessageListener(view, "woowWorkspace", setOf("*")) { actual, message, origin, main, _ ->
                    val payload = JSONObject(message.data ?: "{}")
                    val context = payload.optString("context")
                    observations.add(Observation(payload.optString("tag"), actual, origin.toString(), main,
                        gate.isTrusted(actual, origin.toString(), main, binding, context)))
                }
            }
            val a = openDocument("a") { cleanupCalls.incrementAndGet(); pendingA }
            post("a", a); expect("a", binding.origin, true, true)
            val b = openDocument("b")
            post("b", b); expect("b", binding.origin, true, true)
            val c = openDocument("c")
            post("c", c); expect("c", binding.origin, true, true)
            assertEquals(3, setOf(a, b, c).size)
            assertEquals(1, cleanupCalls.get())

            val oldA = gate.invalidateIfCurrent(view, binding, a).toCompletableFuture()
            assertFalse("A cleanup is still pending after A→B→C", oldA.isDone)
            assertSame(oldA, gate.invalidateIfCurrent(view, binding, a).toCompletableFuture())
            assertTrue("wrong view cannot join A", gate.invalidateIfCurrent(otherView, binding, a).toCompletableFuture().isDone)
            assertTrue("wrong binding cannot join A", gate.invalidateIfCurrent(view, binding.copy(sessionId = "other"), a).toCompletableFuture().isDone)
            assertTrue("old B is settled", gate.invalidateIfCurrent(view, binding, b).toCompletableFuture().isDone)
            post("stale-a", a); expect("stale-a", binding.origin, true, false)
            post("stale-b", b); expect("stale-b", binding.origin, true, false)
            assertFalse(gate.isTrusted(otherView, binding.origin, true, binding, c))
            assertFalse(gate.isTrusted(view, binding.origin, true, binding.copy(sessionId = "other"), c))

            val framePayload = JSONObject().put("tag", "same-frame").put("context", c).toString()
            val frameHtml = "<script>woowWorkspace.postMessage(${JSONObject.quote(framePayload)})</script>"
            js("var f=document.createElement('iframe'); f.srcdoc=${JSONObject.quote(frameHtml)}; document.body.appendChild(f); true")
            expect("same-frame", binding.origin, false, false)
            js("var x=document.createElement('iframe'); x.src='https://other.example/frame?context=$c'; document.body.appendChild(x); true")
            val foreign = expect("foreign-frame", "https://other.example", false, false)
            assertFalse("foreign callback origin is rejected even as a main frame", gate.isTrusted(view, foreign.origin, true, binding, c))
            post("still-c", c); expect("still-c", binding.origin, true, true)

            val retirement = session.invalidateBoundContextsAsync().toCompletableFuture()
            assertFalse("session must not claim completion while A is pending", retirement.isDone)
            assertFalse(oldA.isDone)
            assertNull("current document must not freeze before prior cleanup settles", frozen.poll(300, TimeUnit.MILLISECONDS))
            pendingA.complete(null)
            oldA.get(10, TimeUnit.SECONDS)
            retirement.get(10, TimeUnit.SECONDS)
            assertEquals("only C freezes after cleanup", 3L, frozen.poll(10, TimeUnit.SECONDS) ?: -1L)
            assertSame(retirement, session.invalidateBoundContextsAsync().toCompletableFuture())
            assertEquals(1, cleanupCalls.get())
            assertFalse(gate.isTrusted(view, binding.origin, true, binding, c))
            assertFalse(session.hadCancellationFailure())
        } finally {
            pendingA.complete(null)
            ingresses.forEach { it.invalidate() }
            gate.invalidate()
            instrumentation.runOnMainSync {
                if (viewCreated) view.destroy()
                if (otherViewCreated) otherView.destroy()
            }
        }
    }
}

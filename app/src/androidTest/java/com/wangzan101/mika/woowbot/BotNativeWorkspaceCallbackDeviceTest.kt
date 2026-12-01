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
import java.util.concurrent.atomic.AtomicLong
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
            val callback = BotNativeWorkspaceWebMessageCallback(view, gate, context, 1, { generation.get() }, { binding }) { envelope, complete ->
                messages.offer(envelope["id"].toString())
                complete("{\"ok\":true}")
                val cancellation: () -> Unit = { }
                cancellation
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
}

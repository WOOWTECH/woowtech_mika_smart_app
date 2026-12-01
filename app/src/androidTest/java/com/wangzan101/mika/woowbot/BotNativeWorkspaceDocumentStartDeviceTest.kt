package com.wangzan101.mika.woowbot

import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.test.platform.app.InstrumentationRegistry
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import java.security.MessageDigest
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.serialization.json.JsonPrimitive
import org.junit.Assert.*
import org.junit.Test

/** Candidate document-start barrier with a synthetic native hello; no product registration or network. */
class BotNativeWorkspaceDocumentStartDeviceTest {
    @Test fun trustedMainDocumentWaitsForHelloBeforeLoadingApplication() {
        assertTrue(WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER))
        assertTrue(WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT))
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val bytes = instrumentation.context.assets.open("message-invoke.js").use { it.readBytes() }
        assertEquals("bf4c2c165dcf43e4d3a963e4591ea09656c554738135ac83e1f199bd23d3ce7e", MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it.toInt() and 255) })
        val loaded = CountDownLatch(1)
        val dispatched = CountDownLatch(1)
        val gate = BotNativeWorkspaceGate()
        val binding = BotNativeWorkspaceGate.Binding("fixture", "profile", "https://workspace.example", "environment", "session", true)
        val calls = AtomicInteger(0)
        lateinit var view: WebView
        lateinit var context: String
        instrumentation.runOnMainSync {
            view = WebView(instrumentation.targetContext)
            view.settings.javaScriptEnabled = true
            context = gate.open(view, binding)
            val callback = BotNativeWorkspaceWebMessageCallback(view, gate, context, 1, { 1 }, { binding }) { envelope, complete ->
                val id = (envelope["id"] as JsonPrimitive).content
                calls.incrementAndGet()
                complete("""{"v":1,"id":"$id","context":"$context","ok":true,"result":{"protocol":1,"routePolicy":"woow.native-workspace.core.v1.2","session":{"kind":"session","id":"$context"},"operations":["request","cancel"],"limits":{"requestBytes":1048576,"responseBytes":2097152,"chunkBytes":65536,"fileBytes":67108864,"sseFrameBytes":1048576,"requestTimeoutMs":30000}}}""")
                dispatched.countDown()
                val stop: () -> Unit = {}
                stop
            }
            WebViewCompat.addWebMessageListener(view, "woowWorkspace", setOf(binding.origin), callback)
            val init = bytes.toString(Charsets.UTF_8) + """
                ;if(window.top===window){
                  window.fixtureOrder=['document-start'];
                  window.candidateBridge=WorkspaceMessageCandidate.createMessageInvoke(window.woowWorkspace);
                  window.workspaceReady=window.candidateBridge.invoke({v:1,id:'hello',op:'hello',args:{rendererProtocol:1,routePolicy:'woow.native-workspace.core.v1.2'}})
                    .then(r=>{if(!r.ok)throw Error('hello');window.fixtureOrder.push('hello');return r;});
                }
            """.trimIndent()
            WebViewCompat.addDocumentStartJavaScript(view, init, setOf(binding.origin))
            view.webViewClient = object : WebViewClient() {
                override fun onPageFinished(view: WebView?, url: String?) { loaded.countDown() }
            }
            view.loadDataWithBaseURL(binding.origin + "/", """<html><head><script>
                window.fixtureOrder.push('inline');
                window.workspaceReady.then(()=>{window.fixtureOrder.push('load-app');window.fixtureDone=true;})
                    .catch(()=>{window.fixtureError=true;});
                </script></head><body>fixture</body></html>""", "text/html", "UTF-8", null)
        }
        fun js(code: String): String {
            val latch = CountDownLatch(1); var value = ""
            instrumentation.runOnMainSync { view.evaluateJavascript(code) { value = it; latch.countDown() } }
            assertTrue(latch.await(10, TimeUnit.SECONDS)); return value
        }
        try {
            assertTrue("page loaded", loaded.await(10, TimeUnit.SECONDS))
            assertTrue("main-frame hello reached native", dispatched.await(10, TimeUnit.SECONDS))
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(10)
            var done = false
            while (System.nanoTime() < deadline) { if (js("window.fixtureDone===true") == "true") { done = true; break }; Thread.sleep(30) }
            assertTrue("application fixture starts after hello", done)
            assertEquals("exactly one hello", 1, calls.get())
            assertEquals("true", js("window.fixtureOrder[0]==='document-start' && window.fixtureOrder.includes('inline') && window.fixtureOrder.indexOf('load-app')>window.fixtureOrder.indexOf('hello')"))
            assertEquals("false", js("window.fixtureError===true"))
        } finally { instrumentation.runOnMainSync { gate.invalidate(); view.destroy() } }
    }
}

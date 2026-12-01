package com.wangzan101.mika.woowbot

import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.test.platform.app.InstrumentationRegistry
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.Executor
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import org.junit.Assert.*
import org.junit.Test

/** Isolated synthetic WebView, adapter and native callback; not product registration or server validation. */
class BotNativeWorkspaceMessageInvokeDeviceTest {
    @Test fun fixedAdapterInvokesNativeCallbackAndRetiresPendingCalls() {
        assertTrue(WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER))
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val bytes = instrumentation.context.assets.open("message-invoke.js").use { it.readBytes() }
        assertEquals(9380, bytes.size)
        assertEquals("bf4c2c165dcf43e4d3a963e4591ea09656c554738135ac83e1f199bd23d3ce7e", MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it.toInt() and 255) })
        val script = bytes.toString(Charsets.UTF_8)
        val loaded = CountDownLatch(1)
        val calls = LinkedBlockingQueue<String>()
        val completed = ConcurrentHashMap<String, (String) -> Unit>()
        val wireByTag = ConcurrentHashMap<String, String>()
        val cancelled = AtomicInteger(0)
        val gate = BotNativeWorkspaceGate()
        val binding = BotNativeWorkspaceGate.Binding("fixture", "profile", "https://workspace.example", "environment", "session", true)
        lateinit var view: WebView
        lateinit var context: String
        instrumentation.runOnMainSync {
            view = WebView(instrumentation.targetContext)
            view.settings.javaScriptEnabled = true
            context = gate.open(view, binding)
            val callback = BotNativeWorkspaceWebMessageCallback(view, gate, context, 1, { 1 }, { binding }, Executor { it.run() }) { envelope ->
                val id = (envelope["id"] as JsonPrimitive).content
                val op = (envelope["op"] as JsonPrimitive).content
                val args = envelope["args"] as JsonObject
                object : BotNativeWorkspacePreparedOperation {
                override fun start(complete: (String) -> Unit, onUpstreamUnauthorized: () -> Unit) { when (op) {
                    "hello" -> complete("""{"v":1,"id":"$id","context":"$context","ok":true,"result":{"protocol":1,"routePolicy":"woow.native-workspace.core.v1.2","session":{"kind":"session","id":"$context"},"operations":["request","cancel","events.read","download.open","upload.finish"],"limits":{"requestBytes":1048576,"responseBytes":2097152,"chunkBytes":65536,"fileBytes":67108864,"sseFrameBytes":1048576,"requestTimeoutMs":30000}}}""")
                    "request", "events.read", "download.open", "upload.finish" -> {
                        val tag = (args["tag"] as JsonPrimitive).content
                        wireByTag[tag] = id
                        completed[tag] = complete
                    }
                }; calls.offer(op) }
                override fun cancel() { if (op != "hello") cancelled.incrementAndGet() }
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
            assertTrue("JavaScript completed", done.await(10, TimeUnit.SECONDS))
            return result
        }
        fun waitFor(needle: String): String {
            val until = System.nanoTime() + TimeUnit.SECONDS.toNanos(15)
            var result: String
            do { result = js("JSON.stringify(window.events)"); if (result.contains(needle)) return result; Thread.sleep(30) } while (System.nanoTime() < until)
            fail("missing expected adapter reply: $needle"); return result
        }
        try {
            assertTrue(loaded.await(10, TimeUnit.SECONDS))
            js(script + "\nwindow.events=[]; window.bridge=WorkspaceMessageCandidate.createMessageInvoke(window.woowWorkspace); true")
            js("bridge.invoke({v:1,id:'hello',op:'hello',args:{rendererProtocol:1,routePolicy:'woow.native-workspace.core.v1.2'}}).then(r=>events.push({id:r.id,ok:r.ok})).catch(e=>events.push({error:e.code})); true")
            assertEquals("hello", calls.poll(10, TimeUnit.SECONDS)); waitFor("hello")
            repeat(8) { n ->
                val op = when (n) { 2 -> "events.read"; 3 -> "download.open"; 4 -> "upload.finish"; else -> "request" }
                js("bridge.invoke({v:1,id:'r$n',context:'$context',op:'$op',args:{tag:'t$n'}}).then(r=>events.push({id:r.id,code:r.error?.code,marker:r.result?.marker})).catch(e=>events.push({id:'r$n',exception:e.code})); true")
                assertEquals(op, calls.poll(10, TimeUnit.SECONDS))
                assertNotEquals("r$n", wireByTag["t$n"])
            }
            js("bridge.invoke({v:1,id:'cancel0',context:'$context',op:'cancel',args:{requestId:'r0'}}).then(r=>events.push({id:r.id,cancelled:r.result.cancelled})); true")
            val afterCancel = waitFor("CANCELLED")
            assertTrue(afterCancel.contains("r0")); waitFor("cancel0")
            assertNull("cancel is handled by the candidate callback", calls.poll(200, TimeUnit.MILLISECONDS))
            assertEquals(1, cancelled.get())
            val id7 = wireByTag["t7"]!!; val id1 = wireByTag["t1"]!!
            completed["t7"]!!("""{"v":1,"id":"$id7","context":"$context","ok":true,"result":{"marker":"last-first"}}""")
            completed["t1"]!!("""{"v":1,"id":"$id1","ok":false,"error":{"code":"FORBIDDEN_ROUTE","retryable":false}}""")
            val afterReplies = waitFor("FORBIDDEN_ROUTE"); waitFor("last-first")
            assertTrue(afterReplies.contains("r1"))
            js("bridge.invoke({v:1,id:'r0',context:'$context',op:'request',args:{tag:'reused'}}).then(r=>events.push({id:r.id,marker:r.result?.marker})).catch(e=>events.push({id:'new-r0',exception:e.code})); true")
            assertEquals("request", calls.poll(10, TimeUnit.SECONDS))
            assertNotEquals(wireByTag["t0"], wireByTag["reused"])
            completed["t0"]!!("""{"v":1,"id":"${wireByTag["t0"]}","context":"$context","ok":true,"result":{"marker":"old-late"}}""")
            val reused = wireByTag["reused"]!!
            completed["reused"]!!("""{"v":1,"id":"$reused","context":"$context","ok":true,"result":{"marker":"reused-ok"}}""")
            assertFalse(waitFor("reused-ok").contains("old-late"))
            js("bridge.freeze(); true")
            waitFor("SESSION_ENDED")
            val terminated = js("JSON.stringify(window.events.filter(e=>e.exception==='SESSION_ENDED').map(e=>e.id).sort())")
            for (n in 2..6) assertTrue("pending Promise r$n terminated", terminated.contains("r$n"))
            assertEquals("exactly five pending Promises terminated", 5, Regex("r[2-6]").findAll(terminated).count())
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(10)
            while (cancelled.get() < 6 && System.nanoTime() < deadline) Thread.sleep(30)
            assertEquals("adapter cleanup cancels all five operations before invalidation", 6, cancelled.get())
            assertNull("cleanup cancel bypasses dispatch", calls.poll(200, TimeUnit.MILLISECONDS))
            instrumentation.runOnMainSync { gate.invalidate() }
            assertEquals("invalidation does not cancel them twice", 6, cancelled.get())
            assertFalse(js("JSON.stringify(window.events)").contains("old-late"))
        } finally { instrumentation.runOnMainSync { gate.invalidate(); view.destroy() } }
    }
}

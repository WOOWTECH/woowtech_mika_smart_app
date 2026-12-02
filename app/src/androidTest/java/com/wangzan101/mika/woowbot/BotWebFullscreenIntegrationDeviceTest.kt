package com.wangzan101.mika.woowbot

import android.accessibilityservice.AccessibilityService
import android.os.SystemClock
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.accessibility.AccessibilityNodeInfo
import android.webkit.WebChromeClient
import android.webkit.WebView
import androidx.lifecycle.Lifecycle
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.R
import com.wangzan101.mika.BuildConfig
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.json.JSONObject
import org.json.JSONTokener
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.net.InetAddress
import java.security.KeyStore
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/** Product WebChromeClient and disposable, emulator-local HTTPS fixture; never a real service. */
@RunWith(AndroidJUnit4::class)
class BotWebFullscreenIntegrationDeviceTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context = instrumentation.targetContext
    private lateinit var origin: String
    private val server = MockWebServer()
    private val services = mutableListOf<BotService>()
    private var scenario: ActivityScenario<BotServiceActivity>? = null
    private val page = """<!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Fullscreen fixture</title><button id="start" style="width:260px;height:90px">Fullscreen</button>
        <video id="video" muted playsinline style="width:160px;height:90px;background:black"></video>
        <canvas id="canvas" width="32" height="32"></canvas><script>
        let canvas=document.querySelector('#canvas'); let ctx=canvas.getContext('2d');
        ctx.fillStyle='rgb(0,180,80)';ctx.fillRect(0,0,32,32);
        let video=document.querySelector('#video'); video.srcObject=canvas.captureStream(5);
        window.result='idle'; document.querySelector('#start').onclick=()=>{
          video.play().catch(e=>window.result='play:'+e.name);
          video.requestFullscreen().then(()=>window.result='fullscreen').catch(e=>window.result='fullscreen:'+e.name);
        };
        </script>""".trimIndent()

    private class Callback : WebChromeClient.CustomViewCallback {
        var count = 0
        override fun onCustomViewHidden() { count++ }
    }

    @Before fun setup() {
        assertTrue(BuildConfig.DEBUG && BuildConfig.PLAY_EDITION && BuildConfig.WOOWTECHBOT_ENABLED)
        assertTrue(android.os.Build.HARDWARE.contains("ranchu") || android.os.Build.HARDWARE.contains("goldfish"))
        var supported = false
        instrumentation.runOnMainSync { supported = BotServices.supportsIsolation() }
        assertTrue("MULTI_PROFILE required", supported)
        val keys = KeyStore.getInstance("PKCS12").apply {
            instrumentation.context.assets.open("woowbot/web-login-tls/server.p12").use { load(it, "synthetic-only".toCharArray()) }
        }
        val managers = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm()).apply {
            init(keys, "synthetic-only".toCharArray())
        }
        val tls = SSLContext.getInstance("TLS").apply { init(managers.keyManagers, null, null) }
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse = MockResponse()
                .setHeader("Content-Type", "text/html; charset=utf-8").setBody(page)
        }
        server.useHttps(tls.socketFactory, false)
        server.start(InetAddress.getByName("0.0.0.0"), 0)
        origin = "https://10.0.2.15:${server.port}"
        services += BotServices.registry(context).add("Fullscreen first", origin)
        services += BotServices.registry(context).add("Fullscreen second", origin)
        scenario = ActivityScenario.launch(BotServiceActivity.intent(context, services[0].id))
        awaitWeb()
        // The activity deliberately covers the website while it checks for the workspace.
        SystemClock.sleep(6000)
    }

    @After fun cleanup() {
        scenario?.close()
        runCatching { server.shutdown() }
        services.forEach { runCatching { BotServices.registry(context).remove(it.id) } }
    }

    private fun findWeb(view: View): WebView? = when (view) {
        is WebView -> view
        is ViewGroup -> (0 until view.childCount).firstNotNullOfOrNull { findWeb(view.getChildAt(it)) }
        else -> null
    }
    private fun web(): WebView? {
        var found: WebView? = null
        scenario?.onActivity { found = findWeb(it.window.decorView) }
        return found
    }
    private fun overlay(): View? {
        var found: View? = null
        scenario?.onActivity { found = it.window.decorView.findViewWithTag(BotWebFullscreen.OVERLAY_TAG) }
        return found
    }
    private fun js(view: WebView, script: String): String? {
        val latch = CountDownLatch(1)
        var result: String? = null
        instrumentation.runOnMainSync { view.evaluateJavascript(script) { result = it; latch.countDown() } }
        assertTrue("JS timed out", latch.await(15, TimeUnit.SECONDS))
        return result
    }
    private fun waitFor(message: String, condition: () -> Boolean) {
        val until = SystemClock.elapsedRealtime() + 35000
        while (SystemClock.elapsedRealtime() < until) { if (condition()) return; SystemClock.sleep(200) }
        throw AssertionError(message)
    }
    private fun awaitWeb(different: WebView? = null): WebView {
        waitFor("fixture page did not load") {
            val view = web()
            view != null && view !== different && js(view, "document.title") == "\"Fullscreen fixture\""
        }
        return web()!!
    }
    private fun show(view: WebView): Pair<WebChromeClient, Callback> {
        val callback = Callback()
        lateinit var chrome: WebChromeClient
        instrumentation.runOnMainSync {
            chrome = view.webChromeClient!!
            chrome.onShowCustomView(View(view.context), callback)
        }
        return chrome to callback
    }
    private fun back() {
        assertTrue(instrumentation.uiAutomation.performGlobalAction(AccessibilityService.GLOBAL_ACTION_BACK))
    }
    private fun findNode(node: AccessibilityNodeInfo?, label: String): AccessibilityNodeInfo? {
        if (node == null) return null
        if (node.text?.toString()?.contains(label) == true || node.contentDescription?.toString()?.contains(label) == true) return node
        for (index in 0 until node.childCount) findNode(node.getChild(index), label)?.let { return it }
        return null
    }
    private fun clickText(text: String): Boolean {
        var node = findNode(instrumentation.uiAutomation.rootInActiveWindow, text)
        while (node != null) {
            if (node.isClickable && node.performAction(AccessibilityNodeInfo.ACTION_CLICK)) return true
            node = node.parent
        }
        return false
    }
    private fun switchToSecond(old: WebView): WebView {
        var label = ""
        scenario!!.onActivity { label = it.getString(R.string.bot_services_switch) }
        waitFor("service switch button missing") { clickText(label) }
        waitFor("second service missing") { clickText("Fullscreen second") }
        val next = awaitWeb(old)
        SystemClock.sleep(6000)
        return next
    }
    private fun tapStart(view: WebView) {
        val json = js(view, "JSON.stringify((()=>{const r=document.querySelector('#start').getBoundingClientRect();return {x:r.x+r.width/2,y:r.y+r.height/2,d:devicePixelRatio}})())")
        val rect = JSONObject(JSONTokener(json).nextValue() as String)
        val xy = IntArray(2)
        instrumentation.runOnMainSync { view.getLocationOnScreen(xy) }
        val x = xy[0] + (rect.getDouble("x") * rect.getDouble("d")).toFloat()
        val y = xy[1] + (rect.getDouble("y") * rect.getDouble("d")).toFloat()
        val now = SystemClock.uptimeMillis()
        assertTrue(instrumentation.uiAutomation.injectInputEvent(MotionEvent.obtain(now, now, MotionEvent.ACTION_DOWN, x, y, 0), true))
        assertTrue(instrumentation.uiAutomation.injectInputEvent(MotionEvent.obtain(now, now + 50, MotionEvent.ACTION_UP, x, y, 0), true))
    }

    @Test fun realWebViewVideoEntersFullscreenAndBackReturnsToThePage() {
        val view = awaitWeb()
        tapStart(view)
        waitFor("video did not enter fullscreen: " + js(view, "window.result")) { overlay() != null }
        assertSame(view, web())
        back()
        waitFor("Back did not close fullscreen") { overlay() == null }
        assertSame(view, web())
        waitFor("page stayed in fullscreen after Back") { js(view, "document.fullscreenElement === null") == "true" }
        assertEquals("\"Fullscreen fixture\"", js(view, "document.title"))
        tapStart(view)
        waitFor("video could not reenter fullscreen after Back") { overlay() != null }
        back()
        waitFor("second Back did not close fullscreen") { overlay() == null }
    }

    @Test fun oldOwnerHideCannotCloseTheNewServiceAndBackIsConsumed() {
        val first = awaitWeb()
        val (oldClient, firstCallback) = show(first)
        assertNotNull("first custom view not shown", overlay())
        back()
        waitFor("first fullscreen did not close") { overlay() == null }
        assertEquals(1, firstCallback.count)
        val second = switchToSecond(first)
        val (_, secondCallback) = show(second)
        assertNotNull("second custom view not shown", overlay())
        instrumentation.runOnMainSync { oldClient.onHideCustomView() }
        assertNotNull("old owner hid new owner", overlay())
        assertEquals(0, secondCallback.count)
        back()
        waitFor("second fullscreen did not close") { overlay() == null }
        assertEquals(1, secondCallback.count)
        assertSame(second, web())
    }

    @Test fun navigationAndActivityRecreationCleanUpFullscreen() {
        val view = awaitWeb()
        val (oldClient, callback) = show(view)
        assertNotNull(overlay())
        instrumentation.runOnMainSync { view.loadUrl("$origin/next") }
        waitFor("navigation did not close fullscreen") { overlay() == null && js(view, "location.pathname") == "\"/next\"" }
        assertEquals(1, callback.count)
        // An overlapping show while the old hide is unresolved must fail closed for this owner.
        val (_, rejected) = show(view)
        assertEquals(1, rejected.count)
        instrumentation.runOnMainSync { oldClient.onHideCustomView() }
        assertNull(overlay())
        val next = switchToSecond(view)
        val (_, active) = show(next)
        assertNotNull(overlay())
        scenario!!.recreate()
        waitFor("recreated activity still contains the custom view") { overlay() == null }
        assertEquals(1, active.count)
        assertEquals(Lifecycle.State.RESUMED, scenario!!.state)
    }

    @Test fun backgroundPauseCompletesFullscreenAndDoesNotKeepTheOverlay() {
        val view = awaitWeb()
        val (_, callback) = show(view)
        assertNotNull(overlay())
        scenario!!.moveToState(Lifecycle.State.STARTED)
        assertNull(overlay())
        assertEquals(1, callback.count)
        scenario!!.moveToState(Lifecycle.State.RESUMED)
        assertSame(view, web())
        assertNull(overlay())
        assertEquals(1, callback.count)
    }
}

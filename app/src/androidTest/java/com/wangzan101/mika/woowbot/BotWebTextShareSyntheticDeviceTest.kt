package com.wangzan101.mika.woowbot

import android.app.Instrumentation
import android.content.Intent
import android.content.IntentFilter
import android.os.SystemClock
import android.view.View
import android.view.ViewGroup
import android.view.accessibility.AccessibilityNodeInfo
import android.webkit.WebResourceResponse
import android.webkit.WebView
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.ByteArrayInputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/** A synthetic verifier is deliberately used; this does not authenticate product document generations. */
@RunWith(AndroidJUnit4::class)
class BotWebTextShareSyntheticDeviceTest {
    private val inst = InstrumentationRegistry.getInstrumentation()
    private val ctx = inst.targetContext
    private val origin = "https://web-entry-fixture.invalid"
    private var service: BotService? = null
    private var scenario: ActivityScenario<BotServiceActivity>? = null
    private var adapter: BotWebTextShareAndroid? = null
    private var monitor: Instrumentation.ActivityMonitor? = null
    private lateinit var view: WebView
    private lateinit var doc: BotWebTextShareController.Document
    private var current: BotWebTextShareController.Document? = null
    private var supplied: BotWebTextShareController.Document? = null
    @Volatile private var callbacks = 0
    @Volatile private var lastMain = false

    @Before fun setup() {
        assertEquals("io.woowtech.agent.pocomediaqa", ctx.packageName)
        var supported = false
        inst.runOnMainSync { supported = BotServices.supportsIsolation() && WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER) }
        assertTrue("MULTI_PROFILE and WEB_MESSAGE_LISTENER required", supported)
        val page = "<!doctype html><title>Share fixture</title>"
        BotServiceActivity.debugWebFixture = { WebResourceResponse("text/html", "UTF-8", ByteArrayInputStream(page.toByteArray())) }
        val created = BotServices.registry(ctx).add("Synthetic share test", origin)
        service = created
        scenario = ActivityScenario.launch(BotServiceActivity.intent(ctx, created.id))
        view = awaitWeb()
        scenario!!.onActivity { activity ->
            doc = BotWebTextShareController.Document(view, created.id, created.profileName, origin, 1)
            current = doc
            supplied = null
            val verifier = object : BotWebTextShareAndroid.Verifier {
                override fun authenticate(source: BotWebTextShareController.Source) = supplied
                override fun isCurrent(document: BotWebTextShareController.Document) = current === document
            }
            adapter = BotWebTextShareAndroid(activity, verifier)
            WebViewCompat.addWebMessageListener(view, "fixtureShare", setOf(origin)) { actual, message, sourceOrigin, main, reply ->
                lastMain = main
                callbacks++
                adapter!!.onPostMessage(actual, message, sourceOrigin, main, reply)
            }
            view.reload()
        }
        awaitTitle()
        monitor = Instrumentation.ActivityMonitor(IntentFilter(Intent.ACTION_CHOOSER), null, true).also { inst.addMonitor(it) }
    }
    @After fun cleanup() {
        monitor?.let(inst::removeMonitor)
        inst.runOnMainSync { adapter?.invalidate() }
        scenario?.close()
        BotServiceActivity.debugWebFixture = null
        service?.let { runCatching { BotServices.registry(ctx).remove(it.id) } }
    }
    private fun find(v: View): WebView? = when (v) {
        is WebView -> v
        is ViewGroup -> (0 until v.childCount).firstNotNullOfOrNull { find(v.getChildAt(it)) }
        else -> null
    }
    private fun js(web: WebView, script: String): String? {
        val latch = CountDownLatch(1); var result: String? = null
        inst.runOnMainSync { web.evaluateJavascript(script) { result = it; latch.countDown() } }
        assertTrue("JS timeout", latch.await(15, TimeUnit.SECONDS)); return result
    }
    private fun awaitWeb(): WebView {
        val end = SystemClock.elapsedRealtime() + 35_000
        while (SystemClock.elapsedRealtime() < end) {
            var found: WebView? = null
            scenario!!.onActivity { found = find(it.window.decorView) }
            val web = found
            if (web != null && js(web, "document.title") == "\"Share fixture\"") return web
            SystemClock.sleep(200)
        }
        throw AssertionError("WebView fixture not ready")
    }
    private fun awaitTitle() {
        val end = SystemClock.elapsedRealtime() + 35_000
        while (SystemClock.elapsedRealtime() < end) {
            if (js(view, "document.title") == "\"Share fixture\"" && js(view, "typeof fixtureShare") == "\"object\"") return
            SystemClock.sleep(200)
        }
        throw AssertionError("Share fixture bridge not ready")
    }
    private fun send(id: String, frame: Boolean = false) {
        val data = """{"v":1,"op":"share","id":"$id","text":"synthetic text","url":"https://example.invalid/path"}"""
        val before = callbacks
        val code = "fixtureShare.postMessage(${JSONObject.quote(data)})"
        if (frame) {
            val html = "<script>$code</script>"
            js(view, "(()=>{const f=document.createElement('iframe'); f.srcdoc=${JSONObject.quote(html)};document.body.appendChild(f)})()")
        } else js(view, code)
        val end = SystemClock.elapsedRealtime() + 10_000
        while (callbacks == before && SystemClock.elapsedRealtime() < end) SystemClock.sleep(50)
        assertEquals("message must reach the native listener", before + 1, callbacks)
        assertEquals("platform frame metadata", !frame, lastMain)
        inst.waitForIdleSync()
    }
    private fun waitForButton(which: String): AccessibilityNodeInfo {
        val end = SystemClock.elapsedRealtime() + 10_000
        while (SystemClock.elapsedRealtime() < end) {
            val node = inst.uiAutomation.rootInActiveWindow?.findAccessibilityNodeInfosByViewId("android:id/$which")?.firstOrNull()
            if (node != null) return node
            SystemClock.sleep(100)
        }
        throw AssertionError("confirmation button $which missing")
    }
    private fun noPrompt() {
        SystemClock.sleep(600)
        assertTrue(inst.uiAutomation.rootInActiveWindow?.findAccessibilityNodeInfosByViewId("android:id/button1").isNullOrEmpty())
        assertEquals(0, monitor!!.hits)
    }

    @Test fun verifiedFixtureNeedsNativeConfirmationAndCancellationNeverLaunches() {
        send("no-proof"); noPrompt()
        inst.runOnMainSync { supplied = doc }
        send("frame", frame = true); noPrompt()
        send("cancel")
        assertTrue(waitForButton("button2").performAction(AccessibilityNodeInfo.ACTION_CLICK))
        inst.waitForIdleSync(); assertEquals(0, monitor!!.hits)
        send("confirm")
        assertTrue(waitForButton("button1").performAction(AccessibilityNodeInfo.ACTION_CLICK))
        inst.waitForIdleSync(); assertEquals(1, monitor!!.hits)
        val intent = BotWebTextShareIntents.send(BotWebTextShareController.Payload("synthetic text", "https://example.invalid/path"))
        assertEquals(Intent.ACTION_SEND, intent.action)
        assertEquals("text/plain", intent.type)
        assertEquals("synthetic text\nhttps://example.invalid/path", intent.getStringExtra(Intent.EXTRA_TEXT))
        assertEquals(0, intent.flags and (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION))
        assertNull(intent.clipData)
    }

    @Test fun invalidationDismissesPromptAndStaleVerifierCannotOpenAnother() {
        inst.runOnMainSync { supplied = doc }
        send("pending")
        waitForButton("button1")
        inst.runOnMainSync {
            adapter!!.invalidate() // Model the required host lifecycle hook; it is not wired into the product.
            current = BotWebTextShareController.Document(view, doc.service, doc.profile, origin, 2)
        }
        noPrompt()
        send("stale") // Fake verifier still reports the old document.
        noPrompt()
    }
}

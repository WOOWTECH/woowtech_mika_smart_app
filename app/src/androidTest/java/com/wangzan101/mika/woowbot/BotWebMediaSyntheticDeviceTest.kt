package com.wangzan101.mika.woowbot

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.hardware.camera2.CameraManager
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.accessibility.AccessibilityNodeInfo
import android.webkit.WebView
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.R
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.FixMethodOrder
import org.junit.Test
import org.junit.runner.RunWith
import org.junit.runners.MethodSorters
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/** Real Activity, WebView and media request; loadDataWithBaseURL is a synthetic document, NOT an HTTPS server or TLS test. */
@RunWith(AndroidJUnit4::class)
@FixMethodOrder(MethodSorters.NAME_ASCENDING)
class BotWebMediaSyntheticDeviceTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context = instrumentation.targetContext
    private val origin = "https://synthetic-media.invalid"
    private val foreign = "https://synthetic-other.invalid"
    private lateinit var service: BotService
    private var scenario: ActivityScenario<BotServiceActivity>? = null
    private lateinit var web: WebView

    @Before fun setUp() {
        var supported = false
        instrumentation.runOnMainSync { supported = BotServices.supportsIsolation() }
        assertTrue("MULTI_PROFILE required", supported)
        service = BotServices.registry(context).add("Synthetic media", origin)
        scenario = ActivityScenario.launch(BotServiceActivity.intent(context, service.id))
        val end = SystemClock.elapsedRealtime() + 30_000
        var found: WebView? = null
        while (found == null && SystemClock.elapsedRealtime() < end) {
            scenario!!.onActivity { found = findWeb(it.window.decorView) }
            if (found == null) SystemClock.sleep(200)
        }
        web = requireNotNull(found) { "Activity did not create a WebView" }
    }

    @After fun tearDown() {
        scenario?.close()
        if (::service.isInitialized) runCatching { BotServices.registry(context).remove(service.id) }
    }

    private fun findWeb(view: View): WebView? = when (view) {
        is WebView -> view
        is ViewGroup -> (0 until view.childCount).firstNotNullOfOrNull { findWeb(view.getChildAt(it)) }
        else -> null
    }

    private fun js(script: String): String? {
        val done = CountDownLatch(1)
        var answer: String? = null
        instrumentation.runOnMainSync { web.evaluateJavascript(script) { answer = it; done.countDown() } }
        assertTrue("JS callback timed out", done.await(15, TimeUnit.SECONDS))
        return answer
    }

    private fun waitFor(label: String, timeout: Long = 20_000, condition: () -> Boolean) {
        val end = SystemClock.elapsedRealtime() + timeout
        while (SystemClock.elapsedRealtime() < end) {
            if (condition()) return
            SystemClock.sleep(200)
        }
        val diagnostic = if (::web.isInitialized) runCatching {
            js("JSON.stringify({title:document.title,url:location.href,body:document.body&&document.body.innerText.slice(0,120),secure:window.isSecureContext,media:typeof navigator.mediaDevices})")
        }.getOrNull() else null
        throw AssertionError("timed out: $label; document=$diagnostic")
    }

    private fun document(base: String = origin, media: String = "video") {
        val constraints = if (media == "video") "{video:true}" else "{audio:true}"
        val html = """
            <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
            <title>Synthetic media fixture</title><input placeholder="test">
            <button id="capture" style="display:block;width:220px;height:100px;margin:30px">Request $media</button>
            <script>
            window.result = 'idle'; window.stream = null;
            document.getElementById('capture').onclick = async () => {
              try { window.stream = await navigator.mediaDevices.getUserMedia($constraints);
                window.result = 'live:' + window.stream.getTracks().map(t => t.kind + ':' + t.readyState).join(',');
              } catch (e) { window.result = 'error:' + e.name; }
            };
            </script>
        """.trimIndent()
        instrumentation.runOnMainSync {
            web.stopLoading()
            web.loadDataWithBaseURL("$base/", html, "text/html", "UTF-8", null)
        }
        waitFor("synthetic document") { js("document.title") == "\"Synthetic media fixture\"" }
        // The activity's transition waits for a recognizable sign-in form or a short page settling period.
        SystemClock.sleep(5_000)
    }

    /** Inject an actual touch into the visible WebView button, not a JavaScript .click(). */
    private fun request() {
        val raw = js("JSON.stringify((()=>{let r=document.querySelector('#capture').getBoundingClientRect();return {x:r.left+r.width/2,y:r.top+r.height/2,d:devicePixelRatio}})())")
        val json = JSONObject(org.json.JSONTokener(raw).nextValue() as String)
        val at = IntArray(2)
        instrumentation.runOnMainSync { web.getLocationOnScreen(at) }
        val x = at[0] + (json.getDouble("x") * json.getDouble("d")).toFloat()
        val y = at[1] + (json.getDouble("y") * json.getDouble("d")).toFloat()
        val now = SystemClock.uptimeMillis()
        assertTrue(instrumentation.uiAutomation.injectInputEvent(MotionEvent.obtain(now, now, MotionEvent.ACTION_DOWN, x, y, 0), true))
        assertTrue(instrumentation.uiAutomation.injectInputEvent(MotionEvent.obtain(now, now + 50, MotionEvent.ACTION_UP, x, y, 0), true))
    }

    private fun nodeByText(text: String): AccessibilityNodeInfo? {
        for (window in instrumentation.uiAutomation.windows) {
            val root = window.root ?: continue
            val matches = root.findAccessibilityNodeInfosByText(text)
            matches.firstOrNull { it.text?.toString() == text }?.let { return it }
        }
        return null
    }

    private fun nodeById(id: String): AccessibilityNodeInfo? {
        for (window in instrumentation.uiAutomation.windows) {
            val root = window.root ?: continue
            root.findAccessibilityNodeInfosByViewId("com.android.permissioncontroller:id/$id").firstOrNull()?.let { return it }
        }
        return null
    }

    private fun press(node: AccessibilityNodeInfo) {
        var item: AccessibilityNodeInfo? = node
        while (item != null) {
            if (item.performAction(AccessibilityNodeInfo.ACTION_CLICK)) return
            item = item.parent
        }
        throw AssertionError("accessibility node could not be clicked")
    }

    private fun siteDialog() = waitFor("website consent dialog") { nodeByText(context.getString(R.string.bot_web_media_title)) != null }
    private fun siteChoice(allow: Boolean) {
        val text = context.getString(if (allow) R.string.bot_web_media_allow else R.string.bot_web_media_deny)
        waitFor("site consent button") { nodeByText(text) != null }
        press(requireNotNull(nodeByText(text)))
    }
    private fun osChoice(allow: Boolean) {
        val ids = if (allow) listOf("permission_allow_foreground_only_button", "permission_allow_button") else listOf("permission_deny_button")
        waitFor("Android OS permission dialog") { ids.any { nodeById(it) != null } }
        press(requireNotNull(ids.firstNotNullOfOrNull { nodeById(it) }))
    }
    private fun resultStarts(prefix: String) = waitFor("media result $prefix") {
        js("window.result")?.startsWith("\"$prefix") == true
    }
    private fun hasPermission(permission: String) = context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

    @Test fun a_siteDenyAndUnrelatedOriginAreRejected() {
        document(); request(); siteDialog(); siteChoice(false); resultStarts("error:")
        assertFalse("site denial must not grant OS permission", hasPermission(Manifest.permission.CAMERA))
        document(foreign); request(); resultStarts("error:")
        assertNull("foreign origin must not get a site consent prompt", nodeByText(context.getString(R.string.bot_web_media_title)))
        assertFalse(hasPermission(Manifest.permission.CAMERA))
    }

    @Test fun b_navigationCancelsPendingConsent() {
        document(); request(); siteDialog()
        document()
        waitFor("old consent dismissed") { nodeByText(context.getString(R.string.bot_web_media_title)) == null }
        assertFalse("navigation must not grant OS permission", hasPermission(Manifest.permission.CAMERA))
        assertEquals("\"idle\"", js("window.result"))
    }

    private fun cameraReleasedAfter(leave: () -> Unit) {
        val camera = context.getSystemService(Context.CAMERA_SERVICE) as CameraManager
        val ids = camera.cameraIdList.toSet()
        assertTrue("emulator did not expose a camera", ids.isNotEmpty())
        val becameAvailable = CountDownLatch(1)
        val wasUnavailable = AtomicBoolean(false)
        val callback = object : CameraManager.AvailabilityCallback() {
            override fun onCameraUnavailable(cameraId: String) { if (cameraId in ids) wasUnavailable.set(true) }
            override fun onCameraAvailable(cameraId: String) { if (cameraId in ids && wasUnavailable.get()) becameAvailable.countDown() }
        }
        camera.registerAvailabilityCallback(callback, Handler(Looper.getMainLooper()))
        try {
            waitFor("camera in use") { wasUnavailable.get() }
            leave()
            assertTrue("camera was not released", becameAvailable.await(20, TimeUnit.SECONDS))
        } finally { camera.unregisterAvailabilityCallback(callback) }
    }

    @Test fun c_osDenyThenAllowAndCameraStopsAfterNavigationAndBackground() {
        assertFalse("test requires initially denied camera permission", hasPermission(Manifest.permission.CAMERA))
        document(); request(); siteDialog(); siteChoice(true); osChoice(false); resultStarts("error:")
        assertFalse(hasPermission(Manifest.permission.CAMERA))

        document(); request(); siteDialog(); siteChoice(true); osChoice(true)
        resultStarts("live:video:live")
        assertTrue(hasPermission(Manifest.permission.CAMERA))
        cameraReleasedAfter { document() }
        request(); siteDialog(); siteChoice(true); resultStarts("live:video:live")
        cameraReleasedAfter { scenario!!.moveToState(androidx.lifecycle.Lifecycle.State.CREATED) }
    }

    @Test fun d_microphoneLiveStreamIsRecordedSeparately() {
        document(media = "audio"); request(); siteDialog(); siteChoice(true)
        if (!hasPermission(Manifest.permission.RECORD_AUDIO)) osChoice(true)
        resultStarts("live:audio:live")
        assertTrue(hasPermission(Manifest.permission.RECORD_AUDIO))
        js("window.stream.getTracks().forEach(t => t.stop())")
    }
}

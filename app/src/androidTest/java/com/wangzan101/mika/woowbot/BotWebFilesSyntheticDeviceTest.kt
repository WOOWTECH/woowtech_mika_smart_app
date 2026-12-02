package com.wangzan101.mika.woowbot

import android.Manifest
import android.app.Activity
import android.app.Instrumentation
import android.content.ContentValues
import android.content.Intent
import android.content.IntentFilter
import android.net.Uri
import android.os.SystemClock
import android.provider.MediaStore
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.webkit.PermissionRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.R
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.ByteArrayInputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/** Synthetic page and files only; the WebView, OS picker and media consent coordinator are real. */
@RunWith(AndroidJUnit4::class)
class BotWebFilesSyntheticDeviceTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context = instrumentation.targetContext
    private val origin = "https://web-entry-fixture.invalid"
    private lateinit var service: BotService
    private var scenario: ActivityScenario<BotServiceActivity>? = null
    private var created: Uri? = null
    private val page = """<!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>File fixture</title><input id="file" type="file" accept="text/plain" style="width:280px;height:80px">
        <textarea id="draft"></textarea><script>
        window.contents='none'; document.querySelector('#file').onchange=async function() {
          window.contents=this.files.length ? await this.files[0].text() : 'empty';
        };</script>""".trimIndent()

    @Before fun setup() {
        var supported = false
        instrumentation.runOnMainSync { supported = BotServices.supportsIsolation() }
        assertTrue("MULTI_PROFILE required", supported)
        BotServiceActivity.debugWebFixture = { WebResourceResponse("text/html", "UTF-8", ByteArrayInputStream(page.toByteArray())) }
        service = BotServices.registry(context).add("Synthetic file picker", origin)
        scenario = ActivityScenario.launch(BotServiceActivity.intent(context, service.id))
        awaitWeb()
        // Let the service transition finish, so an actual touch reaches the input.
        SystemClock.sleep(6000)
    }
    @After fun cleanup() {
        scenario?.close()
        BotServiceActivity.debugWebFixture = null
        if (::service.isInitialized) runCatching { BotServices.registry(context).remove(service.id) }
        created?.let { runCatching { context.contentResolver.delete(it, null, null) } }
    }
    private fun find(view: View): WebView? = when (view) {
        is WebView -> view
        is ViewGroup -> (0 until view.childCount).firstNotNullOfOrNull { find(view.getChildAt(it)) }
        else -> null
    }
    private fun web(): WebView? {
        var result: WebView? = null
        scenario!!.onActivity { result = find(it.window.decorView) }
        return result
    }
    private fun js(view: WebView, script: String): String? {
        val done = CountDownLatch(1)
        var value: String? = null
        instrumentation.runOnMainSync { view.evaluateJavascript(script) { value = it; done.countDown() } }
        assertTrue("JS timeout", done.await(15, TimeUnit.SECONDS))
        return value
    }
    private fun awaitWeb(different: WebView? = null): WebView {
        val end = SystemClock.elapsedRealtime() + 35000
        while (SystemClock.elapsedRealtime() < end) {
            val view = web()
            if (view != null && view !== different && js(view, "document.title") == "\"File fixture\"") return view
            SystemClock.sleep(250)
        }
        throw AssertionError("fixture WebView not ready")
    }
    private fun tapInput(view: WebView) {
        val xy = IntArray(2)
        instrumentation.runOnMainSync { view.getLocationOnScreen(xy) }
        val now = SystemClock.uptimeMillis()
        val x = xy[0] + 50f; val y = xy[1] + 45f
        instrumentation.uiAutomation.injectInputEvent(MotionEvent.obtain(now, now, MotionEvent.ACTION_DOWN, x, y, 0), true)
        instrumentation.uiAutomation.injectInputEvent(MotionEvent.obtain(now, now + 60, MotionEvent.ACTION_UP, x, y, 0), true)
    }
    private fun waitFor(message: String, condition: () -> Boolean) {
        val end = SystemClock.elapsedRealtime() + 15000
        while (SystemClock.elapsedRealtime() < end) { if (condition()) return; SystemClock.sleep(200) }
        throw AssertionError(message)
    }
    private fun response(view: WebView, code: Int, data: Intent?, condition: () -> Boolean) {
        val monitor = instrumentation.addMonitor(IntentFilter(Intent.ACTION_OPEN_DOCUMENT), Instrumentation.ActivityResult(code, data), true)
        try {
            tapInput(view)
            waitFor("file picker was not launched") { monitor.hits > 0 }
            SystemClock.sleep(500)
            waitFor("file picker result did not reach WebView", condition)
        } finally { instrumentation.removeMonitor(monitor) }
    }
    @Test fun actualFileInputAcceptsContentBytesAndRejectsCancellationAndFileUri() {
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, "synthetic-web-picker.txt")
            put(MediaStore.MediaColumns.MIME_TYPE, "text/plain")
        }
        created = context.contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)!!
        context.contentResolver.openOutputStream(created!!)!!.use { it.write("synthetic contents 4815".toByteArray()) }
        val view = awaitWeb()
        response(view, Activity.RESULT_OK, Intent().setData(created)) { js(view, "window.contents") == "\"synthetic contents 4815\"" }
        // Clear the previous value so a cancelled or rejected selection cannot appear successful.
        js(view, "document.querySelector('#file').value=''; window.contents='reset'")
        response(view, Activity.RESULT_CANCELED, null) { js(view, "document.querySelector('#file').files.length") == "0" }
        assertEquals("\"reset\"", js(view, "window.contents"))
        response(view, Activity.RESULT_OK, Intent().setData(Uri.parse("file:///synthetic/private.txt"))) {
            js(view, "document.querySelector('#file').files.length") == "0"
        }
        assertNotEquals("\"synthetic contents 4815\"", js(view, "window.contents"))
    }
    @Test fun cancellingTheSystemPickerWithoutMediaPreservesThePageAndDraft() {
        val view = awaitWeb()
        js(view, "document.querySelector('#draft').value='synthetic draft'")
        tapInput(view)
        waitFor("system picker did not open") {
            instrumentation.uiAutomation.rootInActiveWindow?.packageName?.toString()?.contains("documentsui", true) == true
        }
        instrumentation.uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_BACK)
        val resumed = awaitWeb()
        assertSame(view, resumed)
        assertEquals("\"synthetic draft\"", js(resumed, "document.querySelector('#draft').value"))
        assertEquals("0", js(resumed, "document.querySelector('#file').files.length"))
    }
    @Test fun positivePickerResultAfterNavigationCannotReachTheNewPage() {
        val name = "synthetic-late-result-4815.txt"
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, name)
            put(MediaStore.MediaColumns.MIME_TYPE, "text/plain")
        }
        created = context.contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)!!
        context.contentResolver.openOutputStream(created!!)!!.use { it.write("late synthetic contents".toByteArray()) }
        val view = awaitWeb()
        tapInput(view)
        waitFor("system picker did not open") {
            instrumentation.uiAutomation.rootInActiveWindow?.packageName?.toString()?.contains("documentsui", true) == true
        }
        instrumentation.runOnMainSync { view.loadUrl("$origin/next") }
        waitFor("navigation did not complete") { js(view, "location.pathname") == "\"/next\"" }
        fun click(node: android.view.accessibility.AccessibilityNodeInfo?): Boolean {
            var current = node
            while (current != null) {
                if (current.isClickable && current.performAction(android.view.accessibility.AccessibilityNodeInfo.ACTION_CLICK)) return true
                current = current.parent
            }
            return false
        }
        fun findText(text: String) = instrumentation.uiAutomation.rootInActiveWindow?.findAccessibilityNodeInfosByText(text)?.firstOrNull()
        if (findText(name) == null) {
            val root = instrumentation.uiAutomation.rootInActiveWindow
            val menu = root?.findAccessibilityNodeInfosByText("Show roots")?.firstOrNull()
                ?: root?.findAccessibilityNodeInfosByViewId("com.google.android.documentsui:id/icon_menu")?.firstOrNull()
                ?: root?.findAccessibilityNodeInfosByViewId("com.android.documentsui:id/icon_menu")?.firstOrNull()
            click(menu)
            waitFor("Downloads location not available") { findText("Downloads") != null }
            assertTrue(click(findText("Downloads")))
        }
        waitFor("synthetic file not visible in system picker") { findText(name) != null }
        assertTrue("could not select synthetic file", click(findText(name)))
        waitFor("app did not resume") { instrumentation.uiAutomation.rootInActiveWindow?.packageName?.toString() == context.packageName }
        val current = awaitWeb()
        assertEquals("\"/next\"", js(current, "location.pathname"))
        assertEquals("0", js(current, "document.querySelector('#file').files.length"))
        assertEquals("\"none\"", js(current, "window.contents"))
    }
    @Test fun systemPickerAfterMediaGrantDestroysThePageAndItsDomDraft() {
        instrumentation.uiAutomation.grantRuntimePermission(context.packageName, Manifest.permission.RECORD_AUDIO)
        val view = awaitWeb()
        assertEquals("\"unsaved synthetic draft\"", js(view, "document.querySelector('#draft').value='unsaved synthetic draft'"))
        val settled = CountDownLatch(1)
        val granted = AtomicBoolean(false)
        val request = object : PermissionRequest() {
            override fun getOrigin(): Uri = Uri.parse(this@BotWebFilesSyntheticDeviceTest.origin)
            override fun getResources(): Array<String> = arrayOf(RESOURCE_AUDIO_CAPTURE)
            override fun grant(resources: Array<out String>) { granted.set(true); settled.countDown() }
            override fun deny() { settled.countDown() }
        }
        instrumentation.runOnMainSync { view.webChromeClient!!.onPermissionRequest(request) }
        waitFor("media consent dialog not shown") {
            val button = instrumentation.uiAutomation.rootInActiveWindow?.findAccessibilityNodeInfosByText(context.getString(R.string.bot_web_media_allow))?.firstOrNull()
            button?.performAction(android.view.accessibility.AccessibilityNodeInfo.ACTION_CLICK) == true
        }
        assertTrue("media request not settled", settled.await(10, TimeUnit.SECONDS))
        assertTrue("synthetic media permission request denied", granted.get())
        tapInput(view)
        waitFor("system file picker did not open") {
            instrumentation.uiAutomation.rootInActiveWindow?.packageName?.toString()?.contains("documentsui", ignoreCase = true) == true
        }
        instrumentation.uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_BACK)
        val recreated = awaitWeb(view)
        assertEquals("\"\"", js(recreated, "document.querySelector('#draft').value"))
        assertEquals("0", js(recreated, "document.querySelector('#file').files.length"))
    }
}

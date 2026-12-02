package com.wangzan101.mika.woowbot

import android.Manifest
import android.content.Context
import android.content.Intent
import android.hardware.camera2.CameraManager
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.content.ContentValues
import android.net.Uri
import android.os.SystemClock
import android.provider.MediaStore
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.webkit.WebView
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.R
import com.wangzan101.mika.BuildConfig
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.RecordedRequest
import java.net.InetAddress
import java.security.KeyStore
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/** Synthetic page and files only; the WebView, OS picker and media consent coordinator are real. */
@RunWith(AndroidJUnit4::class)
class BotWebFilesSyntheticDeviceTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context = instrumentation.targetContext
    private lateinit var origin: String
    private val server = MockWebServer()
    private lateinit var service: BotService
    private var scenario: ActivityScenario<BotServiceActivity>? = null
    private var created: Uri? = null
    private val page = """<!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>File fixture</title><input id="file" type="file" accept="text/plain" style="width:280px;height:80px">
        <textarea id="draft"></textarea><button id="camera" style="display:block;width:220px;height:80px">Start camera</button><script>
        document.querySelector('#draft').value=localStorage.getItem('fixture-saved-draft')||'';
        window.capture='idle'; document.querySelector('#camera').onclick=async function() {
          try { window.cameraStream=await navigator.mediaDevices.getUserMedia({video:true}); window.capture='live'; }
          catch(e) { window.capture='error:'+e.name; }
        };
        window.contents='none'; document.querySelector('#file').onchange=async function() {
          window.contents=this.files.length ? await this.files[0].text() : 'empty';
        };</script>""".trimIndent()

    @Before fun setup() {
        assertTrue(BuildConfig.DEBUG && BuildConfig.PLAY_EDITION && BuildConfig.WOOWTECHBOT_ENABLED)
        assertTrue(android.os.Build.HARDWARE.contains("ranchu") || android.os.Build.HARDWARE.contains("goldfish"))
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
        var supported = false
        instrumentation.runOnMainSync { supported = BotServices.supportsIsolation() }
        assertTrue("MULTI_PROFILE required", supported)
        service = BotServices.registry(context).add("Synthetic file picker", origin)
        scenario = ActivityScenario.launch(BotServiceActivity.intent(context, service.id))
        awaitWeb()
        // Let the service transition finish, so an actual touch reaches the input.
        SystemClock.sleep(6000)
    }
    @After fun cleanup() {
        if (instrumentation.uiAutomation.rootInActiveWindow?.packageName?.toString()?.contains("documentsui", true) == true) {
            instrumentation.uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_BACK)
            SystemClock.sleep(500)
        }
        scenario?.close()
        runCatching { server.shutdown() }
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
    private fun pickerOpen() {
        waitFor("system file picker did not open") {
            instrumentation.uiAutomation.rootInActiveWindow?.packageName?.toString()?.contains("documentsui", true) == true
        }
        SystemClock.sleep(800)
    }
    private fun returnedToApp() {
        waitFor("app did not resume after picker") {
            instrumentation.uiAutomation.rootInActiveWindow?.packageName?.toString() == context.packageName &&
                scenario?.state == androidx.lifecycle.Lifecycle.State.RESUMED
        }
    }
    private fun findText(text: String) = instrumentation.uiAutomation.rootInActiveWindow?.findAccessibilityNodeInfosByText(text)?.firstOrNull()
    private fun click(node: android.view.accessibility.AccessibilityNodeInfo?): Boolean {
        var current = node
        while (current != null) {
            if (current.isClickable && current.performAction(android.view.accessibility.AccessibilityNodeInfo.ACTION_CLICK)) return true
            current = current.parent
        }
        return false
    }
    private fun selectPickerFile(name: String) {
        if (findText(name) == null) {
            val root = instrumentation.uiAutomation.rootInActiveWindow
            val menu = root?.findAccessibilityNodeInfosByText("Show roots")?.firstOrNull()
                ?: root?.findAccessibilityNodeInfosByViewId("com.google.android.documentsui:id/icon_menu")?.firstOrNull()
                ?: root?.findAccessibilityNodeInfosByViewId("com.android.documentsui:id/icon_menu")?.firstOrNull()
            assertTrue("picker locations menu unavailable", click(menu))
            waitFor("Downloads location not available") { findText("Downloads") != null }
            assertTrue(click(findText("Downloads")))
        }
        waitFor("synthetic file not visible in system picker") { findText(name) != null }
        assertTrue("could not select synthetic file", click(findText(name)))
        returnedToApp()
    }
    @Test fun actualSystemPickerReturnsSyntheticBytesAndCancellationReturnsNothing() {
        val name = "synthetic-web-picker-4815.txt"
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, name)
            put(MediaStore.MediaColumns.MIME_TYPE, "text/plain")
        }
        created = context.contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)!!
        context.contentResolver.openOutputStream(created!!)!!.use { it.write("synthetic contents 4815".toByteArray()) }
        val view = awaitWeb()
        tapInput(view)
        pickerOpen()
        selectPickerFile(name)
        waitFor("selected file bytes did not reach WebView") { js(view, "window.contents") == "\"synthetic contents 4815\"" }
        js(view, "document.querySelector('#file').value=''; window.contents='reset'")
        tapInput(view)
        pickerOpen()
        instrumentation.uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_BACK)
        returnedToApp()
        assertEquals("0", js(view, "document.querySelector('#file').files.length"))
        assertEquals("\"reset\"", js(view, "window.contents"))
    }
    @Test fun cancellingTheSystemPickerWithoutMediaPreservesThePageAndDraft() {
        val view = awaitWeb()
        js(view, "document.querySelector('#draft').value='synthetic draft'")
        tapInput(view)
        pickerOpen()
        instrumentation.uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_BACK)
        returnedToApp()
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
        pickerOpen()
        instrumentation.runOnMainSync { view.loadUrl("$origin/next") }
        waitFor("navigation did not complete") { js(view, "location.pathname") == "\"/next\"" }
        selectPickerFile(name)
        val current = awaitWeb()
        assertEquals("\"/next\"", js(current, "location.pathname"))
        assertEquals("0", js(current, "document.querySelector('#file').files.length"))
        assertEquals("\"none\"", js(current, "window.contents"))
    }
    @Test fun afterMediaUserCanSaveDraftReloadAndActuallyChooseAFile() {
        instrumentation.uiAutomation.grantRuntimePermission(context.packageName, Manifest.permission.CAMERA)
        val view = awaitWeb()
        assertEquals("\"unsaved synthetic draft\"", js(view, "document.querySelector('#draft').value='unsaved synthetic draft'"))
        tapCamera(view)
        waitFor("camera consent dialog not shown") { click(instrumentation.uiAutomation.rootInActiveWindow?.findAccessibilityNodeInfosByViewId("android:id/button1")?.firstOrNull()) }
        waitFor("real camera stream did not start") { js(view, "window.capture") == "\"live\"" }
        tapInput(view)
        waitFor("save-before-reload warning not shown") {
            instrumentation.uiAutomation.rootInActiveWindow?.findAccessibilityNodeInfosByText(context.getString(R.string.bot_web_file_after_media_title))?.isNotEmpty() == true
        }
        assertSame(view, web())
        assertEquals("\"unsaved synthetic draft\"", js(view, "document.querySelector('#draft').value"))
        assertEquals("\"live\"", js(view, "window.capture"))
        assertTrue(click(instrumentation.uiAutomation.rootInActiveWindow?.findAccessibilityNodeInfosByViewId("android:id/button2")?.firstOrNull()))
        assertSame(view, web())
        assertEquals("\"unsaved synthetic draft\"", js(view, "document.querySelector('#draft').value"))
        // This fixture explicitly saves its own draft; arbitrary websites may not offer this.
        js(view, "localStorage.setItem('fixture-saved-draft', document.querySelector('#draft').value)")
        tapInput(view)
        waitFor("save-before-reload warning not shown again") {
            instrumentation.uiAutomation.rootInActiveWindow?.findAccessibilityNodeInfosByText(context.getString(R.string.bot_web_file_after_media_title))?.isNotEmpty() == true
        }
        assertTrue(click(instrumentation.uiAutomation.rootInActiveWindow?.findAccessibilityNodeInfosByViewId("android:id/button1")?.firstOrNull()))
        val reloaded = awaitWeb(view)
        assertEquals("\"unsaved synthetic draft\"", js(reloaded, "document.querySelector('#draft').value"))
        SystemClock.sleep(6000)
        val name = "synthetic-after-media-4815.txt"
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, name)
            put(MediaStore.MediaColumns.MIME_TYPE, "text/plain")
        }
        created = context.contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)!!
        context.contentResolver.openOutputStream(created!!)!!.use { it.write("synthetic after media".toByteArray()) }
        tapInput(reloaded)
        pickerOpen()
        selectPickerFile(name)
        waitFor("selected bytes did not reach reloaded page") { js(reloaded, "window.contents") == "\"synthetic after media\"" }
        assertEquals("\"unsaved synthetic draft\"", js(reloaded, "document.querySelector('#draft').value"))
    }
    private fun tapCamera(view: WebView) {
        val raw = js(view, "JSON.stringify((()=>{let r=document.querySelector('#camera').getBoundingClientRect();return {x:r.left+r.width/2,y:r.top+r.height/2,d:devicePixelRatio}})())")
        val rect = org.json.JSONObject(org.json.JSONTokener(raw).nextValue() as String)
        val xy = IntArray(2)
        instrumentation.runOnMainSync { view.getLocationOnScreen(xy) }
        val x = xy[0] + (rect.getDouble("x") * rect.getDouble("d")).toFloat()
        val y = xy[1] + (rect.getDouble("y") * rect.getDouble("d")).toFloat()
        val now = SystemClock.uptimeMillis()
        assertTrue(instrumentation.uiAutomation.injectInputEvent(MotionEvent.obtain(now, now, MotionEvent.ACTION_DOWN, x, y, 0), true))
        assertTrue(instrumentation.uiAutomation.injectInputEvent(MotionEvent.obtain(now, now + 50, MotionEvent.ACTION_UP, x, y, 0), true))
    }
    private fun liveCameraStopsWhenLeaving(leave: () -> Unit) {
        instrumentation.uiAutomation.grantRuntimePermission(context.packageName, Manifest.permission.CAMERA)
        val manager = context.getSystemService(Context.CAMERA_SERVICE) as CameraManager
        val ids = manager.cameraIdList.toSet()
        assertTrue("emulator must expose a camera", ids.isNotEmpty())
        val inUse = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()
        val released = CountDownLatch(1)
        val listener = object : CameraManager.AvailabilityCallback() {
            override fun onCameraUnavailable(cameraId: String) { if (cameraId in ids) inUse.add(cameraId) }
            override fun onCameraAvailable(cameraId: String) { if (inUse.contains(cameraId)) released.countDown() }
        }
        manager.registerAvailabilityCallback(listener, Handler(Looper.getMainLooper()))
        try {
            val view = awaitWeb()
            tapCamera(view)
            waitFor("camera site consent not shown") { click(instrumentation.uiAutomation.rootInActiveWindow?.findAccessibilityNodeInfosByViewId("android:id/button1")?.firstOrNull()) }
            waitFor("camera stream did not start") { js(view, "window.capture") == "\"live\"" }
            waitFor("camera was not observed in use") { inUse.isNotEmpty() }
            leave()
            assertTrue("camera remained in use after leaving the app", released.await(20, TimeUnit.SECONDS))
        } finally { manager.unregisterAvailabilityCallback(listener) }
    }
    @Test fun liveCameraStopsWhenUserGoesHome() = liveCameraStopsWhenLeaving {
        assertTrue(instrumentation.uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_HOME))
    }
    @Test fun liveCameraStopsWhenUserSwitchesToSettings() = liveCameraStopsWhenLeaving {
        context.startActivity(Intent(Settings.ACTION_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }
}

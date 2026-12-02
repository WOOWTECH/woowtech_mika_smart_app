package com.wangzan101.mika.woowbot

import android.Manifest
import android.app.Activity
import android.app.Application
import android.os.Bundle
import android.accessibilityservice.AccessibilityServiceInfo
import android.content.Context
import android.content.Intent
import android.provider.Settings
import androidx.lifecycle.Lifecycle
import android.content.pm.PackageManager
import android.hardware.camera2.CameraManager
import android.graphics.Bitmap
import android.net.http.SslError
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.accessibility.AccessibilityNodeInfo
import android.webkit.WebView
import android.webkit.WebViewClient
import android.webkit.WebChromeClient
import android.webkit.PermissionRequest
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebResourceError
import android.webkit.SslErrorHandler
import android.webkit.RenderProcessGoneDetail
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
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger
import java.io.ByteArrayInputStream

/** Real Activity, WebView and media request; a test-only interceptor serves synthetic documents, NOT HTTPS or a TLS test. */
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
    private lateinit var owner: BotServiceActivity
    @Volatile private var fixture = ""
    @Volatile private var foreignFixture = ""
    private var generation = 0
    private val permissionCallbacks = AtomicInteger()
    @Volatile private var permissionDetails = "none"
    private val activityPauses = AtomicInteger()
    private val activityStops = AtomicInteger()
    private val lifecycleCallbacks = object : Application.ActivityLifecycleCallbacks {
        override fun onActivityCreated(activity: Activity, state: Bundle?) = Unit
        override fun onActivityStarted(activity: Activity) = Unit
        override fun onActivityResumed(activity: Activity) = Unit
        override fun onActivityPaused(activity: Activity) {
            if (activity is BotServiceActivity) activityPauses.incrementAndGet()
        }
        override fun onActivityStopped(activity: Activity) {
            if (activity is BotServiceActivity) activityStops.incrementAndGet()
        }
        override fun onActivitySaveInstanceState(activity: Activity, state: Bundle) = Unit
        override fun onActivityDestroyed(activity: Activity) = Unit
    }

    @Before fun setUp() {
        (context.applicationContext as Application).registerActivityLifecycleCallbacks(lifecycleCallbacks)
        // UiAutomation.windows is empty unless interactive-window retrieval is enabled.
        val automation = instrumentation.uiAutomation
        automation.serviceInfo = automation.serviceInfo.apply {
            flags = flags or AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS or AccessibilityServiceInfo.FLAG_REPORT_VIEW_IDS
        }
        var supported = false
        instrumentation.runOnMainSync { supported = BotServices.supportsIsolation() }
        assertTrue("MULTI_PROFILE required", supported)
        service = BotServices.registry(context).add("Synthetic media", origin)
        scenario = ActivityScenario.launch(BotServiceActivity.intent(context, service.id))
        val end = SystemClock.elapsedRealtime() + 30_000
        var found: WebView? = null
        while (found == null && SystemClock.elapsedRealtime() < end) {
            scenario!!.onActivity { owner = it; found = findWeb(it.window.decorView) }
            if (found == null) SystemClock.sleep(200)
        }
        web = requireNotNull(found) { "Activity did not create a WebView" }
        instrumentation.runOnMainSync {
            web.stopLoading()
            val productChrome = requireNotNull(web.webChromeClient)
            web.webChromeClient = object : WebChromeClient() {
                override fun onPermissionRequest(request: PermissionRequest) {
                    permissionDetails = "origin=${request.origin};resources=${request.resources.joinToString()}"
                    permissionCallbacks.incrementAndGet()
                    android.util.Log.i("SyntheticMediaQA", "WebView permission callback $permissionDetails")
                    productChrome.onPermissionRequest(request)
                }
                override fun onPermissionRequestCanceled(request: PermissionRequest) =
                    productChrome.onPermissionRequestCanceled(request)
            }
            val productClient = web.webViewClient
            web.webViewClient = object : WebViewClient() {
                override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) =
                    productClient.shouldOverrideUrlLoading(view, request)
                override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
                    val blocked = productClient.shouldInterceptRequest(view, request)
                    if (blocked != null) return blocked
                    val url = request.url
                    val body = when {
                        url.scheme == "https" && url.host == "synthetic-media.invalid" && url.port == -1 &&
                            url.path?.startsWith("/fixture-") == true -> fixture
                        url.scheme == "https" && url.host == "synthetic-other.invalid" && url.port == -1 &&
                            url.path == "/foreign" && !request.isForMainFrame -> foreignFixture
                        else -> return null
                    }
                    return WebResourceResponse("text/html", "UTF-8", ByteArrayInputStream(body.toByteArray(Charsets.UTF_8)))
                }
                override fun onPageStarted(view: WebView, url: String?, favicon: Bitmap?) = productClient.onPageStarted(view, url, favicon)
                override fun onPageFinished(view: WebView, url: String?) = productClient.onPageFinished(view, url)
                override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) =
                    productClient.onReceivedError(view, request, error)
                override fun onReceivedHttpError(view: WebView, request: WebResourceRequest, response: WebResourceResponse) =
                    productClient.onReceivedHttpError(view, request, response)
                override fun onReceivedSslError(view: WebView, handler: SslErrorHandler, error: SslError) =
                    productClient.onReceivedSslError(view, handler, error)
                override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail) =
                    productClient.onRenderProcessGone(view, detail)
            }
        }
    }

    @After fun tearDown() {
        scenario?.close()
        (context.applicationContext as Application).unregisterActivityLifecycleCallbacks(lifecycleCallbacks)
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
            js("JSON.stringify({title:document.title,url:location.href,body:document.body&&document.body.innerText.slice(0,120),secure:window.isSecureContext,media:typeof navigator.mediaDevices,result:window.result,clicked:window.clicked,trusted:window.trusted})")
        }.getOrNull() else null
        val windows = instrumentation.uiAutomation.windows.joinToString(" | ") { window ->
            val root = window.root
            "type=${window.type},title=${window.title},root=${root?.className},text=${root?.text}"
        }
        throw AssertionError("timed out: $label; document=$diagnostic; permissionCallbacks=${permissionCallbacks.get()}; permissionDetails=$permissionDetails; windows=$windows")
    }

    private fun document(base: String = origin, media: String = "video") {
        val constraints = if (media == "video") "{video:true}" else "{audio:true}"
        val html = """
            <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
            <title>Synthetic media fixture</title><input placeholder="test">
            <button id="capture" style="display:block;width:220px;height:100px;margin:30px">Request $media</button>
            <script>
            window.result = 'idle'; window.stream = null; window.clicked = 0; window.trusted = false;
            document.getElementById('capture').onclick = async (event) => {
              window.clicked++; window.trusted = event.isTrusted; window.result = 'pending';
              try { window.stream = await navigator.mediaDevices.getUserMedia($constraints);
                window.result = 'live:' + window.stream.getTracks().map(t => t.kind + ':' + t.readyState).join(',');
              } catch (e) { window.result = 'error:' + e.name; }
            };
            </script>
        """.trimIndent()
        fixture = if (base == origin) html else """
            <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
            <title>Synthetic media fixture</title><input placeholder="test">
            <iframe id="foreign" src="$foreign/foreign" allow="camera; microphone" style="display:block;width:250px;height:180px;margin:30px"></iframe>
            <script>window.result='idle'; addEventListener('message', e => { if(e.origin === '$foreign') window.result=e.data; });</script>
        """.trimIndent()
        foreignFixture = """
            <!doctype html><button id="capture" style="width:200px;height:100px">Request foreign camera</button>
            <script>document.getElementById('capture').onclick=async()=>{try {
              const stream=await navigator.mediaDevices.getUserMedia({video:true}); stream.getTracks().forEach(t=>t.stop());
              parent.postMessage('live:foreign', '$origin');
            } catch(e) { parent.postMessage('error:'+e.name, '$origin'); }};</script>
        """.trimIndent()
        instrumentation.runOnMainSync {
            web.stopLoading()
            web.loadUrl("$origin/fixture-${++generation}")
        }
        waitFor("synthetic document") { js("document.title") == "\"Synthetic media fixture\"" }
        // The activity's transition waits for a recognizable sign-in form or a short page settling period.
        SystemClock.sleep(5_000)
    }

    /** Inject an actual touch into the visible WebView button, not a JavaScript .click(). */
    private fun request(foreignFrame: Boolean = false) {
        val selector = if (foreignFrame) "#foreign" else "#capture"
        val raw = js("JSON.stringify((()=>{let r=document.querySelector('$selector').getBoundingClientRect();return {x:r.left+r.width/2,y:r.top+50,d:devicePixelRatio}})())")
        val json = JSONObject(org.json.JSONTokener(raw).nextValue() as String)
        val at = IntArray(2)
        instrumentation.runOnMainSync { web.getLocationOnScreen(at) }
        val x = at[0] + (json.getDouble("x") * json.getDouble("d")).toFloat()
        val y = at[1] + (json.getDouble("y") * json.getDouble("d")).toFloat()
        val now = SystemClock.uptimeMillis()
        assertTrue(instrumentation.uiAutomation.injectInputEvent(MotionEvent.obtain(now, now, MotionEvent.ACTION_DOWN, x, y, 0), true))
        assertTrue(instrumentation.uiAutomation.injectInputEvent(MotionEvent.obtain(now, now + 50, MotionEvent.ACTION_UP, x, y, 0), true))
        if (!foreignFrame) {
            waitFor("trusted touch reached the fixture button", 5_000) { js("window.clicked") == "1" }
            assertEquals("page must receive a real user gesture", "true", js("window.trusted"))
        }
    }

    private fun nodeByText(text: String): AccessibilityNodeInfo? {
        val roots = listOfNotNull(instrumentation.uiAutomation.rootInActiveWindow) +
            instrumentation.uiAutomation.windows.mapNotNull { it.root }
        for (root in roots) {
            val matches = root.findAccessibilityNodeInfosByText(text)
            matches.firstOrNull { it.text?.toString()?.equals(text, ignoreCase = true) == true }?.let { return it }
        }
        return null
    }

    private fun nodeByResourceId(id: String): AccessibilityNodeInfo? {
        val roots = listOfNotNull(instrumentation.uiAutomation.rootInActiveWindow) +
            instrumentation.uiAutomation.windows.mapNotNull { it.root }
        for (root in roots) {
            root.findAccessibilityNodeInfosByViewId(id).firstOrNull()?.let { return it }
        }
        return null
    }
    private fun nodeById(id: String) = nodeByResourceId("com.android.permissioncontroller:id/$id")

    private fun press(node: AccessibilityNodeInfo) {
        var item: AccessibilityNodeInfo? = node
        while (item != null) {
            if (item.performAction(AccessibilityNodeInfo.ACTION_CLICK)) return
            item = item.parent
        }
        throw AssertionError("accessibility node could not be clicked")
    }

    private fun activityString(id: Int): String {
        var value = ""
        scenario!!.onActivity { value = it.getString(id) }
        return value
    }
    private fun siteDialog() = waitFor("website consent dialog") { nodeByText(activityString(R.string.bot_web_media_title)) != null }
    private fun siteChoice(allow: Boolean) {
        val text = activityString(if (allow) R.string.bot_web_media_allow else R.string.bot_web_media_deny)
        val id = if (allow) "android:id/button1" else "android:id/button2"
        waitFor("site consent button $id") { nodeByResourceId(id) != null || nodeByText(text) != null }
        press(requireNotNull(nodeByResourceId(id) ?: nodeByText(text)))
    }
    private fun confirmAfterSystemResult(allow: Boolean) {
        val title = activityString(R.string.bot_web_media_reconfirm_title)
        waitFor("fresh website confirmation after OS result") { nodeByText(title) != null }
        assertEquals("the OS result must not grant before fresh website consent", "\"pending\"", js("window.result"))
        val id = if (allow) "android:id/button1" else "android:id/button2"
        val label = activityString(if (allow) R.string.bot_web_media_allow else R.string.bot_web_media_deny)
        waitFor("focused fresh website confirmation and button") {
            val root = instrumentation.uiAutomation.windows.firstOrNull { window ->
                window.isFocused && window.root?.findAccessibilityNodeInfosByText(title)?.any {
                    it.text?.toString()?.equals(title, ignoreCase = true) == true
                } == true
            }?.root
            val button = root?.findAccessibilityNodeInfosByViewId(id)?.firstOrNull()
                ?: root?.findAccessibilityNodeInfosByText(label)?.firstOrNull {
                    it.text?.toString()?.equals(label, ignoreCase = true) == true
                }
            if (button == null) false else { press(button); true }
        }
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
        document(foreign); request(foreignFrame = true); resultStarts("error:")
        assertNull("foreign origin must not get a site consent prompt", nodeByText(activityString(R.string.bot_web_media_title)))
        assertFalse(hasPermission(Manifest.permission.CAMERA))
    }

    @Test fun b_navigationCancelsPendingConsent() {
        document(); request(); siteDialog()
        document()
        waitFor("old consent dismissed") { nodeByText(activityString(R.string.bot_web_media_title)) == null }
        assertFalse("navigation must not grant OS permission", hasPermission(Manifest.permission.CAMERA))
        assertEquals("\"idle\"", js("window.result"))
    }

    private fun cameraReleasedAfter(leave: () -> Unit) {
        val camera = context.getSystemService(Context.CAMERA_SERVICE) as CameraManager
        val ids = camera.cameraIdList.toSet()
        assertTrue("emulator did not expose a camera", ids.isNotEmpty())
        val becameAvailable = CountDownLatch(1)
        val unavailable = ConcurrentHashMap.newKeySet<String>()
        val callback = object : CameraManager.AvailabilityCallback() {
            override fun onCameraUnavailable(cameraId: String) { if (cameraId in ids) unavailable.add(cameraId) }
            override fun onCameraAvailable(cameraId: String) { if (unavailable.remove(cameraId)) becameAvailable.countDown() }
        }
        camera.registerAvailabilityCallback(callback, Handler(Looper.getMainLooper()))
        try {
            waitFor("camera in use") { unavailable.isNotEmpty() }
            leave()
            assertTrue("camera was not released", becameAvailable.await(20, TimeUnit.SECONDS))
        } finally { camera.unregisterAvailabilityCallback(callback) }
    }

    @Test fun c_osDenyThenAllowAndCameraStopsAfterNavigationAndBackground() {
        assertFalse("test requires initially denied camera permission", hasPermission(Manifest.permission.CAMERA))
        document(); request(); siteDialog()
        val beforeDeny = activityPauses.get()
        siteChoice(true)
        waitFor("OS denial prompt pauses Activity") { activityPauses.get() > beforeDeny }
        osChoice(false); resultStarts("error:")
        assertFalse(hasPermission(Manifest.permission.CAMERA))

        document(); request(); siteDialog()
        val beforeAllow = activityPauses.get()
        siteChoice(true)
        waitFor("OS allow prompt pauses Activity") { activityPauses.get() > beforeAllow }
        osChoice(true)
        confirmAfterSystemResult(true)
        resultStarts("live:video:live")
        assertTrue(hasPermission(Manifest.permission.CAMERA))
        cameraReleasedAfter { document() }
        request(); siteDialog(); siteChoice(true); resultStarts("live:video:live")
        cameraReleasedAfter { scenario!!.moveToState(androidx.lifecycle.Lifecycle.State.CREATED) }
    }

    @Test fun d_microphoneLiveStreamIsRecordedSeparately() {
        document(media = "audio"); request(); siteDialog(); siteChoice(true)
        if (!hasPermission(Manifest.permission.RECORD_AUDIO)) {
            osChoice(true)
            confirmAfterSystemResult(true)
        }
        waitFor("Android RECORD_AUDIO grant") { hasPermission(Manifest.permission.RECORD_AUDIO) }
        assertTrue("merged app must have MODIFY_AUDIO_SETTINGS for WebView microphone capture",
            hasPermission(Manifest.permission.MODIFY_AUDIO_SETTINGS))
        resultStarts("live:audio:live")
        assertTrue(hasPermission(Manifest.permission.RECORD_AUDIO))
        js("window.stream.getTracks().forEach(t => t.stop())")
    }

    // Exercise real Activity/task transitions; the fixture and WebView remain the product instances.
    private fun leaveForOtherTask(settings: Boolean) {
        if (settings) {
            instrumentation.uiAutomation.executeShellCommand("am start -a android.settings.SETTINGS").use {
                android.os.ParcelFileDescriptor.AutoCloseInputStream(it).bufferedReader().readText()
            }
        } else {
            assertTrue("Home action failed", instrumentation.uiAutomation.performGlobalAction(
                android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_HOME))
        }
        waitFor("activity stopped after leaving") { scenario!!.state == Lifecycle.State.CREATED }
    }

    private fun returnToSameActivity() {
        context.startActivity(Intent(context, BotServiceActivity::class.java).addFlags(
            Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT))
        waitFor("activity returned to foreground") { scenario!!.state.isAtLeast(Lifecycle.State.STARTED) }
    }

    private fun staleSiteRequestAfterLeaving(settings: Boolean, media: String) {
        document(media = media); request(); siteDialog(); leaveForOtherTask(settings); returnToSameActivity()
        val title = activityString(R.string.bot_web_media_title)
        if (nodeByText(title) != null) {
            // Show whether the stale dialog can actually grant; never report this as a passing result.
            siteChoice(true)
            val permission = if (media == "video") Manifest.permission.CAMERA else Manifest.permission.RECORD_AUDIO
            if (!hasPermission(permission)) osChoice(true)
            resultStarts("live:$media:live")
            fail("stale website consent granted $media after leaving and returning")
        }
        resultStarts("error:")
    }

    private fun staleSystemRequestAfterLeaving(settings: Boolean, media: String) {
        val permission = if (media == "video") Manifest.permission.CAMERA else Manifest.permission.RECORD_AUDIO
        assertFalse("case requires a fresh OS permission", hasPermission(permission))
        document(media = media); request(); siteDialog(); siteChoice(true)
        val ids = listOf("permission_allow_foreground_only_button", "permission_allow_button")
        waitFor("Android permission prompt before leaving") { ids.any { nodeById(it) != null } }
        leaveForOtherTask(settings); returnToSameActivity()
        // Android hides its real prompt when this task is reordered to the front. Exercise the
        // late-result branch deterministically: grant using UiAutomation, then invoke the same
        // product result handler. This is a controlled callback, not an actual OS callback.
        val before = js("window.result").orEmpty()
        assertTrue("unexpected page result before late callback: $before",
            before == "\"pending\"" || before.startsWith("\"error:"))
        instrumentation.uiAutomation.grantRuntimePermission(context.packageName, permission)
        waitFor("Android permission granted for controlled late result") { hasPermission(permission) }
        scenario!!.onActivity { activity ->
            val field = BotServiceActivity::class.java.getDeclaredField("mediaPermissions\$delegate")
            field.isAccessible = true
            val permissions = (field.get(activity) as Lazy<*>).value as BotWebMediaPermissions
            val inFlight = BotWebMediaPermissions::class.java.getDeclaredField("systemPromptInFlight")
            inFlight.isAccessible = true
            assertTrue("controlled result must belong to the launched system prompt", inFlight.getBoolean(permissions))
            permissions.systemResult()
        }
        waitFor("controlled late result settles page") { js("window.result") != "\"pending\"" }
        val result = js("window.result").orEmpty()
        assertTrue("late result granted stale request: $result", result.startsWith("\"error:"))
    }

    @Test fun e_siteConsentHomeRejectsStaleRequest() = staleSiteRequestAfterLeaving(false, "video")
    @Test fun f_siteConsentOtherAppRejectsStaleRequest() = staleSiteRequestAfterLeaving(true, "audio")
    @Test fun g_systemConsentHomeRejectsLateAllow() = staleSystemRequestAfterLeaving(false, "video")
    @Test fun h_systemConsentOtherAppRejectsLateAllow() = staleSystemRequestAfterLeaving(true, "audio")

    /** Real WebView and OS prompt; inject the result while paused and explicitly before onStop. */
    @Test fun i_noOsResultGrantWhilePausedBeforeStop() {
        assertFalse(hasPermission(Manifest.permission.CAMERA))
        document(); request(); siteDialog()
        val pauses = activityPauses.get()
        val stops = activityStops.get()
        siteChoice(true)
        waitFor("real OS prompt and paused owner") {
            activityPauses.get() > pauses &&
                listOf("permission_allow_foreground_only_button", "permission_allow_button").any { nodeById(it) != null }
        }
        assertEquals("this case must run before onStop", stops, activityStops.get())
        assertEquals("the Activity must be paused", Lifecycle.State.STARTED, scenario!!.state)
        instrumentation.uiAutomation.grantRuntimePermission(context.packageName, Manifest.permission.CAMERA)
        waitFor("camera OS permission granted by test") { hasPermission(Manifest.permission.CAMERA) }
        instrumentation.runOnMainSync {
            assertEquals("callback must be injected before onStop", stops, activityStops.get())
            val field = BotServiceActivity::class.java.getDeclaredField("mediaPermissions\$delegate")
            field.isAccessible = true
            val permissions = (field.get(owner) as Lazy<*>).value as BotWebMediaPermissions
            val inFlight = BotWebMediaPermissions::class.java.getDeclaredField("systemPromptInFlight")
            inFlight.isAccessible = true
            assertTrue("real OS prompt must still be in flight", inFlight.getBoolean(permissions))
            permissions.systemResult()
            assertFalse("controlled late OS result granted a paused WebView before onStop",
                permissions.hasGrantedMedia(web))
        }
        returnToSameActivity()
        waitFor("old request denied or fresh website confirmation") {
            js("window.result")?.startsWith("\"error:") == true ||
                nodeByText(activityString(R.string.bot_web_media_reconfirm_title)) != null
        }
        if (js("window.result")?.startsWith("\"error:") != true) {
            confirmAfterSystemResult(false)
            resultStarts("error:")
        }
        instrumentation.runOnMainSync {
            val field = BotServiceActivity::class.java.getDeclaredField("mediaPermissions\$delegate")
            field.isAccessible = true
            val permissions = (field.get(owner) as Lazy<*>).value as BotWebMediaPermissions
            assertFalse("return must not grant the old request", permissions.hasGrantedMedia(web))
        }
    }

    @Test fun j_navigationAfterOsResultCancelsFreshConfirmation() {
        assertFalse(hasPermission(Manifest.permission.RECORD_AUDIO))
        document(media = "audio"); request(); siteDialog(); siteChoice(true); osChoice(true)
        waitFor("fresh website confirmation before navigation") {
            nodeByText(activityString(R.string.bot_web_media_reconfirm_title)) != null
        }
        assertEquals("\"pending\"", js("window.result"))
        document()
        waitFor("navigation dismisses fresh confirmation") {
            nodeByText(activityString(R.string.bot_web_media_reconfirm_title)) == null
        }
        assertEquals("\"idle\"", js("window.result"))
    }
}

package com.wangzan101.mika.woowbot

import android.Manifest
import android.app.Instrumentation
import android.content.pm.PackageManager
import android.content.Intent
import android.os.SystemClock
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.accessibility.AccessibilityNodeInfo
import android.webkit.WebView
import android.webkit.WebChromeClient
import android.webkit.GeolocationPermissions
import android.webkit.PermissionRequest
import android.webkit.ValueCallback
import android.net.Uri
import androidx.lifecycle.Lifecycle
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.R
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
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.UUID
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext

/** Real product WebView and emulator permission UI, with disposable TLS and synthetic emulator fixes. */
@RunWith(AndroidJUnit4::class)
class BotWebGeolocationSyntheticDeviceTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context = instrumentation.targetContext
    private val site = MockWebServer()
    private val events = AtomicInteger()
    private val prompts = AtomicInteger()
    private val replies = java.util.concurrent.CopyOnWriteArrayList<String>()
    private val services = mutableListOf<BotService>()
    private var scenario: ActivityScenario<BotServiceActivity>? = null
    private lateinit var origin: String
    private lateinit var web: WebView
    private lateinit var productChrome: WebChromeClient
    private var pickerMonitor: Instrumentation.ActivityMonitor? = null

    @Before fun setUp() {
        var supported = false
        instrumentation.runOnMainSync { supported = BotServices.supportsIsolation() }
        assertTrue("MULTI_PROFILE required", supported)
        instrumentation.uiAutomation.serviceInfo = instrumentation.uiAutomation.serviceInfo.apply {
            flags = flags or android.accessibilityservice.AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS or
                android.accessibilityservice.AccessibilityServiceInfo.FLAG_REPORT_VIEW_IDS
        }
        val store = KeyStore.getInstance("PKCS12").apply {
            instrumentation.context.assets.open("woowbot/geolocation-tls/server.p12").use { load(it, "synthetic-only".toCharArray()) }
        }
        val keys = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm()).apply {
            init(store, "synthetic-only".toCharArray())
        }
        site.useHttps(SSLContext.getInstance("TLS").apply { init(keys.keyManagers, null, null) }.socketFactory, false)
        site.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                if (request.path?.startsWith("/event") == true) {
                    events.incrementAndGet()
                    return MockResponse().setResponseCode(204)
                }
                return MockResponse().setHeader("Content-Type", "text/html; charset=utf-8").setBody("""
                    <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
                    <title>Synthetic HTTPS geolocation</title><input id="draft" placeholder="test"><input id="file" type="file" style="display:block;width:220px;height:60px">
                    <button id="start" style="display:block;width:220px;height:100px;margin:30px">Start</button>
                    <button id="share" style="display:block;width:220px;height:60px">Share</button>
                    <script>window.result='idle'; window.count=0; window.trusted=false; window.shareResult='idle';
                    document.getElementById('share').onclick=async()=>{
                      try { await navigator.share({text:'Synthetic location draft'}); window.shareResult='shared'; }
                      catch(error) { window.shareResult=error.name; }
                    };
                    document.getElementById('start').onclick=(e)=>{
                      window.trusted=e.isTrusted; window.result='pending';
                      navigator.geolocation.watchPosition(()=>{ window.result='position'; window.count++;
                        fetch('/event',{cache:'no-store'}).catch(()=>{}); },
                        error=>{window.result='error:'+error.code;}, {maximumAge:0,timeout:30000});
                    };</script>
                """.trimIndent())
            }
        }
        site.start(InetAddress.getByName("0.0.0.0"), 0)
        origin = "https://10.0.2.15:${site.port}"
        services += BotServices.registry(context).add("Synthetic geo one", origin)
        services += BotServices.registry(context).add("Synthetic geo two", origin)
        scenario = ActivityScenario.launch(BotServiceActivity.intent(context, services.first().id))
        waitFor("product WebView") {
            var found: WebView? = null
            scenario!!.onActivity { found = findWeb(it.window.decorView) }
            if (found != null) web = found!!
            found != null
        }
        instrumentation.runOnMainSync {
            val product = requireNotNull(web.webChromeClient)
            productChrome = product
            web.webChromeClient = object : WebChromeClient() {
                override fun onGeolocationPermissionsShowPrompt(origin: String, callback: GeolocationPermissions.Callback) {
                    prompts.incrementAndGet()
                    product.onGeolocationPermissionsShowPrompt(origin) { returned, allow, retain ->
                        replies.add("allow=$allow retain=$retain")
                        callback.invoke(returned, allow, retain)
                    }
                }
                override fun onGeolocationPermissionsHidePrompt() = product.onGeolocationPermissionsHidePrompt()
                override fun onPermissionRequest(request: PermissionRequest) = product.onPermissionRequest(request)
                override fun onPermissionRequestCanceled(request: PermissionRequest) = product.onPermissionRequestCanceled(request)
                override fun onShowFileChooser(view: WebView, callback: ValueCallback<Array<Uri>>, params: FileChooserParams) =
                    product.onShowFileChooser(view, callback, params)
            }
        }
        waitFor("real HTTPS page", 70_000) {
            js("document.title") == "\"Synthetic HTTPS geolocation\""
        }
        assertEquals("true", js("window.isSecureContext"))
        // Allow the activity transition overlay to settle before injecting a real touch.
        SystemClock.sleep(5_000)
    }

    @After fun tearDown() {
        var failure: Throwable? = null
        fun attempt(action: () -> Unit) {
            try { action() } catch (error: Throwable) {
                if (failure == null) failure = error else if (failure !== error) failure!!.addSuppressed(error)
            }
        }
        // A failed ordering assertion may leave the real picker open. Cleanup is not a retry.
        attempt {
            if (systemPickerVisible()) {
                assertTrue(instrumentation.uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_BACK))
                waitFor("picker dismissed during cleanup") { !systemPickerVisible() }
            }
        }
        attempt { scenario?.close() }
        services.forEach { service ->
            attempt { instrumentation.runOnMainSync { BotServices.registry(context).remove(service.id) } }
            attempt { assertNull("synthetic service remains registered", BotServices.registry(context).find(service.id)) }
        }
        attempt { site.shutdown() }
        attempt { pickerMonitor?.let { instrumentation.removeMonitor(it) }; pickerMonitor = null }
        // JUnit retains a body failure alongside this @After failure; no registry error is swallowed.
        failure?.let { throw it }
    }

    private fun systemPickerVisible(): Boolean {
        val root = instrumentation.uiAutomation.rootInActiveWindow ?: return false
        return try { root.packageName?.toString() in setOf("com.android.documentsui", "com.google.android.documentsui") }
        finally { root.recycle() }
    }

    private fun syntheticFileParams() = object : WebChromeClient.FileChooserParams() {
        override fun getMode() = MODE_OPEN
        override fun getAcceptTypes() = arrayOf("text/plain")
        override fun isCaptureEnabled() = false
        override fun getTitle(): CharSequence? = null
        override fun getFilenameHint(): String? = null
        override fun createIntent() = Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("text/plain")
    }

    private fun findWeb(view: View): WebView? = when (view) {
        is WebView -> view
        is ViewGroup -> (0 until view.childCount).firstNotNullOfOrNull { findWeb(view.getChildAt(it)) }
        else -> null
    }
    private fun js(script: String): String? {
        val done = CountDownLatch(1)
        var result: String? = null
        instrumentation.runOnMainSync { web.evaluateJavascript(script) { result = it; done.countDown() } }
        assertTrue("JavaScript callback timed out", done.await(15, TimeUnit.SECONDS))
        return result
    }
    private fun waitFor(label: String, timeout: Long = 30_000, condition: () -> Boolean) {
        val end = SystemClock.elapsedRealtime() + timeout
        while (SystemClock.elapsedRealtime() < end) {
            if (condition()) return
            SystemClock.sleep(200)
        }
        val windows = instrumentation.uiAutomation.windows.joinToString(" | ") { "type=${it.type},title=${it.title},root=${it.root?.className}" }
        fun labels(node: AccessibilityNodeInfo): List<String> =
            listOfNotNull(node.text?.toString(), node.contentDescription?.toString()) +
                (0 until node.childCount).flatMap { node.getChild(it)?.let(::labels).orEmpty() }
        val visible = instrumentation.uiAutomation.windows.flatMap { it.root?.let(::labels).orEmpty() }.take(100)
        val page = if (::web.isInitialized) runCatching { js("JSON.stringify({url:location.href,title:document.title,result:window.result,secure:window.isSecureContext})") }.getOrNull() else null
        throw AssertionError("timed out: $label; windows=$windows; labels=$visible; page=$page; requests=${site.requestCount}; geo events=${events.get()}; prompts=${prompts.get()}; replies=$replies")
    }
    private fun node(text: String): AccessibilityNodeInfo? {
        val roots = listOfNotNull(instrumentation.uiAutomation.rootInActiveWindow) + instrumentation.uiAutomation.windows.mapNotNull { it.root }
        return roots.firstNotNullOfOrNull { root -> root.findAccessibilityNodeInfosByText(text).firstOrNull() }
    }
    private fun nodeId(id: String): AccessibilityNodeInfo? {
        val roots = listOfNotNull(instrumentation.uiAutomation.rootInActiveWindow) + instrumentation.uiAutomation.windows.mapNotNull { it.root }
        return roots.firstNotNullOfOrNull { it.findAccessibilityNodeInfosByViewId(id).firstOrNull() }
    }
    private fun nodeDescription(label: String): AccessibilityNodeInfo? {
        fun visit(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
            if (node.contentDescription?.toString() == label) return node
            for (i in 0 until node.childCount) {
                val found = node.getChild(i)?.let(::visit)
                if (found != null) return found
            }
            return null
        }
        val roots = listOfNotNull(instrumentation.uiAutomation.rootInActiveWindow) + instrumentation.uiAutomation.windows.mapNotNull { it.root }
        return roots.firstNotNullOfOrNull(::visit)
    }
    private fun nodeWithLabel(label: String): AccessibilityNodeInfo? {
        fun visit(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
            if (node.text?.toString()?.contains(label) == true || node.contentDescription?.toString()?.contains(label) == true) return node
            for (i in 0 until node.childCount) {
                val found = node.getChild(i)?.let(::visit)
                if (found != null) return found
            }
            return null
        }
        val roots = listOfNotNull(instrumentation.uiAutomation.rootInActiveWindow) + instrumentation.uiAutomation.windows.mapNotNull { it.root }
        return roots.firstNotNullOfOrNull(::visit)
    }
    private fun click(node: AccessibilityNodeInfo) {
        var value: AccessibilityNodeInfo? = node
        while (value != null) {
            if (value.performAction(AccessibilityNodeInfo.ACTION_CLICK)) return
            value = value.parent
        }
        fail("node not clickable")
    }
    private fun string(id: Int) = context.getString(id)
    private fun tap(selector: String) {
        val raw = js("JSON.stringify((()=>{let r=document.querySelector('$selector').getBoundingClientRect();return {x:r.left+r.width/2,y:r.top+r.height/2,d:devicePixelRatio}})())")
        val pos = JSONObject(JSONTokener(raw).nextValue() as String)
        val at = IntArray(2)
        instrumentation.runOnMainSync { web.getLocationOnScreen(at) }
        val x = at[0] + (pos.getDouble("x") * pos.getDouble("d")).toFloat()
        val y = at[1] + (pos.getDouble("y") * pos.getDouble("d")).toFloat()
        val now = SystemClock.uptimeMillis()
        assertTrue(instrumentation.uiAutomation.injectInputEvent(MotionEvent.obtain(now, now, MotionEvent.ACTION_DOWN, x, y, 0), true))
        assertTrue(instrumentation.uiAutomation.injectInputEvent(MotionEvent.obtain(now, now + 50, MotionEvent.ACTION_UP, x, y, 0), true))
    }
    private fun startWatch() {
        tap("#start")
        waitFor("trusted click") { js("window.trusted") == "true" }
    }
    private fun siteDialog() {
        waitFor("site location consent") { node(string(R.string.bot_web_location_title)) != null }
        assertNotNull("site dialog must identify the HTTPS origin", node(origin))
    }
    private fun siteChoice(allow: Boolean) {
        val id = if (allow) "android:id/button1" else "android:id/button2"
        waitFor("site consent button") { nodeId(id) != null }
        click(requireNotNull(nodeId(id)))
    }
    private fun osChoice(allow: Boolean) {
        val names = if (allow) listOf("permission_allow_foreground_only_button", "permission_allow_button") else listOf("permission_deny_button")
        val ids = names.map { "com.android.permissioncontroller:id/$it" }
        waitFor("OS location permission") { ids.any { nodeId(it) != null } }
        click(requireNotNull(ids.firstNotNullOfOrNull { nodeId(it) }))
    }
    private fun granted() = context.checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED
    private fun load(path: String) {
        instrumentation.runOnMainSync { web.loadUrl("$origin/$path") }
        waitFor("fresh HTTPS document") { js("location.pathname") == "\"/$path\"" }
        SystemClock.sleep(1_000)
    }
    private fun startAndGrant() {
        val previous = events.get()
        startWatch(); siteDialog(); siteChoice(true)
        if (!granted()) osChoice(true)
        waitFor("coarse permission") { granted() }
        waitFor("synthetic watch position", 45_000) { events.get() > previous }
    }
    private fun home() {
        assertTrue(instrumentation.uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_HOME))
        waitFor("activity stopped after Home") { runCatching { scenario!!.state == Lifecycle.State.CREATED }.getOrDefault(false) }
    }
    private fun returnToActivity() {
        context.startActivity(Intent(context, BotServiceActivity::class.java).addFlags(
            Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT))
        waitFor("activity returned") { runCatching { scenario!!.state == Lifecycle.State.RESUMED }.getOrDefault(false) }
    }
    private fun noFurtherEvents() {
        SystemClock.sleep(2_000) // allow any request already in flight to settle
        val previous = events.get()
        SystemClock.sleep(8_000)
        assertEquals("old watch continued reporting after leaving", previous, events.get())
    }

    @Test fun siteDenialAndNavigationCancelConsent() {
        assertFalse(granted())
        startWatch(); siteDialog(); siteChoice(false)
        waitFor("website denied") { js("window.result")?.startsWith("\"error:") == true }
        assertFalse("site denial must not request OS location", granted())
        load("second"); startWatch(); siteDialog(); load("third")
        waitFor("old consent dismissed") { node(string(R.string.bot_web_location_title)) == null }
        assertFalse(granted())
        assertEquals("\"idle\"", js("window.result"))
        startWatch(); siteDialog(); home(); returnToActivity()
        waitFor("backgrounded site consent dismissed") { node(string(R.string.bot_web_location_title)) == null }
        waitFor("backgrounded request denied") { js("window.result")?.startsWith("\"error:") == true }
        assertFalse(granted())
    }

    @Test fun systemDenialThenAllowAndBackgroundStopsWatch() {
        assertFalse(granted())
        startWatch(); siteDialog(); siteChoice(true); osChoice(false)
        waitFor("OS denial reaches page") { js("window.result")?.startsWith("\"error:") == true }
        assertFalse(granted())
        assertNull("same-document OS denial must not reopen site consent", node(string(R.string.bot_web_location_title)))
        load("allow"); startAndGrant()
        load("after-navigation"); noFurtherEvents()
        startAndGrant()
        val old = web
        home()
        noFurtherEvents()
        returnToActivity()
        waitFor("new WebView after background") {
            var found: WebView? = null
            scenario!!.onActivity { found = findWeb(it.window.decorView) }
            found != null && found !== old
        }
    }

    @Test fun leavingDuringSystemPromptRejectsLateSystemGrant() {
        assertFalse(granted())
        startWatch(); siteDialog(); siteChoice(true)
        waitFor("system permission prompt") { nodeId("com.android.permissioncontroller:id/permission_allow_foreground_only_button") != null ||
            nodeId("com.android.permissioncontroller:id/permission_allow_button") != null }
        var id = 0L
        var helper: BotWebGeolocationAndroid? = null
        scenario!!.onActivity { activity ->
            val field = BotServiceActivity::class.java.getDeclaredField("locationSystemRequestId")
            field.isAccessible = true
            id = field.get(activity) as Long
            val lazyField = BotServiceActivity::class.java.getDeclaredField("locationPermissions\$delegate")
            lazyField.isAccessible = true
            helper = (lazyField.get(activity) as Lazy<*>).value as BotWebGeolocationAndroid
        }
        home()
        waitFor("original request rejected on leaving") { replies.contains("allow=false retain=false") }
        returnToActivity()
        instrumentation.uiAutomation.grantRuntimePermission(context.packageName, Manifest.permission.ACCESS_COARSE_LOCATION)
        instrumentation.runOnMainSync { requireNotNull(helper).systemResult(id, true) }
        SystemClock.sleep(2_000)
        assertFalse("late result must not grant the original request", replies.any { it == "allow=true retain=false" })
        assertEquals(0, events.get())
    }

    @Test fun serviceSwitchStopsWatchAndRequiresNewSiteConsent() {
        startAndGrant()
        val old = web
        tap("#file")
        waitFor("location picker warning") { node(string(R.string.bot_web_file_after_location_message)) != null }
        assertSame(old, web)
        click(requireNotNull(nodeId("android:id/button2")))
        assertEquals("\"position\"", js("window.result"))
        val switch = string(R.string.bot_services_switch)
        waitFor("service switch button") { nodeDescription(switch) != null }
        click(requireNotNull(nodeDescription(switch)))
        waitFor("second service") { nodeWithLabel("Synthetic geo two") != null }
        click(requireNotNull(nodeWithLabel("Synthetic geo two")))
        waitFor("new service WebView") {
            var found: WebView? = null
            scenario!!.onActivity { found = findWeb(it.window.decorView) }
            if (found != null && found !== old) web = found!!
            found != null && found !== old
        }
        noFurtherEvents()
        waitFor("second HTTPS page") { js("document.title") == "\"Synthetic HTTPS geolocation\"" }
        SystemClock.sleep(5_000)
        startWatch(); siteDialog(); siteChoice(false)
        waitFor("new profile denial") { js("window.result")?.startsWith("\"error:") == true }
    }

    @Test fun grantedLocationSharePreservesDraftBeforeExplicitReload() {
        startAndGrant()
        val old = web
        // Seed synthetic draft; this is not keyboard/IME acceptance.
        js("document.getElementById('draft').value='UNSAVED synthetic location draft'")
        assertEquals("\"function\"", js("typeof navigator.share"))
        tap("#share")
        waitFor("share rejected before chooser") { js("window.shareResult") == "\"NotAllowedError\"" }
        waitFor("save before sharing warning") { node(string(R.string.bot_web_share_after_permission_title)) != null }
        assertEquals("\"UNSAVED synthetic location draft\"", js("document.getElementById('draft').value"))
        assertTrue("no share intermediary", BotWebShareChooser.entries.isEmpty())
        assertEquals(0L, BotWebShareFiles.store(context).reservedBytes())
        siteChoice(false)
        scenario!!.onActivity { assertSame("return preserves document", old, findWeb(it.window.decorView)) }
        assertEquals("\"UNSAVED synthetic location draft\"", js("document.getElementById('draft').value"))
        tap("#share")
        waitFor("second explicit warning") { node(string(R.string.bot_web_share_after_permission_title)) != null }
        siteChoice(true)
        waitFor("explicit reload replaces granted document") {
            var found: WebView? = null
            scenario!!.onActivity { found = findWeb(it.window.decorView) }
            if (found != null && found !== old) web = found!!
            found != null && found !== old
        }
        noFurtherEvents()
        waitFor("new document after reload") { js("document.title") == "\"Synthetic HTTPS geolocation\"" }
        assertEquals("\"\"", js("document.getElementById('draft').value"))
        assertTrue(BotWebShareChooser.entries.isEmpty())
    }

    /** Synthetic ordering of real product callbacks; real OS picker. Not a Web gesture/IME test. */
    @Test fun pendingLocationAndPickerCallbacksRejectEachOther() {
        assertFalse(granted())
        val pickerLaunches = AtomicInteger()
        val monitor = object : Instrumentation.ActivityMonitor() {
            override fun onStartActivity(intent: Intent): Instrumentation.ActivityResult? {
                if (intent.action == Intent.ACTION_OPEN_DOCUMENT) pickerLaunches.incrementAndGet()
                return null
            }
        }
        instrumentation.addMonitor(monitor)
        pickerMonitor = monitor

        // Actual page watch and site consent are pending; native callback must decline once.
        startWatch(); siteDialog()
        assertTrue(replies.isEmpty())
        val deniedFileReplies = AtomicInteger()
        val deniedFileNonNull = AtomicInteger()
        scenario!!.onActivity { activity ->
            assertTrue(activity.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED))
            assertSame(web, findWeb(activity.window.decorView))
            assertTrue(productChrome.onShowFileChooser(web, ValueCallback { value ->
                deniedFileReplies.incrementAndGet()
                if (value != null) deniedFileNonNull.incrementAndGet()
            }, syntheticFileParams()))
            assertEquals("pending consent rejects file callback synchronously", 1, deniedFileReplies.get())
            assertEquals(0, deniedFileNonNull.get())
            assertEquals("no picker was launched", 0, pickerLaunches.get())
        }
        siteDialog()
        assertFalse(systemPickerVisible())
        assertTrue(replies.isEmpty())
        siteChoice(false)
        waitFor("first real consent denied") { js("window.result")?.startsWith("\"error:") == true }
        assertEquals(listOf("allow=false retain=false"), replies.toList())

        // A different document avoids reusing the first document's cached denial.
        val previousTimeOrigin = js("performance.timeOrigin")
        load("picker-ordering")
        assertNotEquals(previousTimeOrigin, js("performance.timeOrigin"))
        assertEquals("\"idle\"", js("window.result"))
        assertFalse(granted())
        val nonce = UUID.randomUUID().toString()
        js("window.orderingNonce='$nonce'; document.getElementById('draft').value='UNSAVED synthetic ordering draft'")
        val document = js("JSON.stringify({nonce:window.orderingNonce,timeOrigin:performance.timeOrigin,draft:document.getElementById('draft').value})")
        assertNotNull(document)
        val old = web
        val fileReplies = AtomicInteger()
        val fileNonNull = AtomicInteger()
        val lateGeoReplies = java.util.concurrent.CopyOnWriteArrayList<String>()
        val mediaDenials = AtomicInteger()
        val mediaGrants = AtomicInteger()
        val requestOrigin = Uri.parse(origin)
        val mediaRequest = object : PermissionRequest() {
            override fun getOrigin(): Uri = requestOrigin
            override fun getResources() = arrayOf(RESOURCE_VIDEO_CAPTURE)
            override fun grant(resources: Array<out String>?) { mediaGrants.incrementAndGet() }
            override fun deny() { mediaDenials.incrementAndGet() }
        }
        val sitePromptCount = prompts.get()
        assertNull(node(string(R.string.bot_web_location_title)))
        assertNull(node(string(R.string.bot_web_media_title)))
        scenario!!.onActivity { activity ->
            assertSame(old, findWeb(activity.window.decorView))
            assertTrue(activity.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED))
            assertTrue(productChrome.onShowFileChooser(web, ValueCallback { value ->
                fileReplies.incrementAndGet()
                if (value != null) fileNonNull.incrementAndGet()
            }, syntheticFileParams()))
            assertEquals("real chooser launched once", 1, pickerLaunches.get())
            assertEquals("picker result not yet delivered", 0, fileReplies.get())
            // Do not yield to the main loop: this proves admission before onPause can cancel.
            assertTrue(activity.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED))
            productChrome.onGeolocationPermissionsShowPrompt(origin) { returnedOrigin, allow, retain ->
                assertEquals(origin, returnedOrigin)
                lateGeoReplies.add("allow=$allow retain=$retain")
            }
            assertEquals("in-flight picker rejects geo synchronously", listOf("allow=false retain=false"), lateGeoReplies.toList())
            assertTrue(activity.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED))
            productChrome.onPermissionRequest(mediaRequest)
            assertEquals("in-flight picker denies media synchronously", 1, mediaDenials.get())
            assertEquals("no media grant", 0, mediaGrants.get())
        }
        waitFor("real system picker after synthetic callback ordering") { systemPickerVisible() }
        assertEquals(0, fileReplies.get())
        assertNull("no site prompt may accompany picker", node(string(R.string.bot_web_location_title)))
        assertNull("no media prompt may accompany picker", node(string(R.string.bot_web_media_title)))
        assertTrue(instrumentation.uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_BACK))
        waitFor("native picker cancellation callback and same host resumed") {
            fileReplies.get() == 1 && scenario!!.state == Lifecycle.State.RESUMED && !systemPickerVisible()
        }
        scenario!!.onActivity { assertSame("cancel preserves WebView", old, findWeb(it.window.decorView)) }
        assertEquals(document, js("JSON.stringify({nonce:window.orderingNonce,timeOrigin:performance.timeOrigin,draft:document.getElementById('draft').value})"))
        assertEquals("0", js("document.getElementById('file').files.length"))
        assertEquals(0, fileNonNull.get())
        assertEquals(1, fileReplies.get())
        assertEquals(1, deniedFileReplies.get())
        assertEquals(0, deniedFileNonNull.get())
        assertEquals(1, pickerLaunches.get())
        assertEquals(sitePromptCount, prompts.get())
        assertEquals(listOf("allow=false retain=false"), lateGeoReplies.toList())
        assertEquals(1, mediaDenials.get())
        assertEquals(0, mediaGrants.get())
        assertNull(node(string(R.string.bot_web_location_title)))
        assertNull(node(string(R.string.bot_web_media_title)))
        assertFalse(granted())
        assertEquals(0, events.get())
    }
}

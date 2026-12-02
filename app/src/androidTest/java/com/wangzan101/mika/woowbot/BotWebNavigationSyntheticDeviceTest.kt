package com.wangzan101.mika.woowbot

import android.app.Instrumentation
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.SystemClock
import android.os.PatternMatcher
import android.net.Uri
import android.webkit.WebResourceRequest
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.State
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.webkit.WebViewCompat
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.BuildConfig
import com.wangzan101.mika.R
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.json.JSONArray
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.net.InetAddress
import java.security.KeyStore
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext

/** Only synthetic, disposable TLS origins on the Android emulator; never a real identity provider. */
@RunWith(AndroidJUnit4::class)
class BotWebNavigationSyntheticDeviceTest {
    @get:Rule val compose = createEmptyComposeRule()
    private val inst = InstrumentationRegistry.getInstrumentation()
    private val ctx = inst.targetContext
    private val site = MockWebServer()
    private val idp = MockWebServer()
    private val idpHits = AtomicInteger()
    private val callbackHits = AtomicInteger()
    private var scenario: ActivityScenario<BotServiceActivity>? = null
    private var service: BotService? = null
    private lateinit var origin: String
    private lateinit var foreign: String

    @Before fun setup() {
        assertTrue(BuildConfig.DEBUG && BuildConfig.PLAY_EDITION && BuildConfig.WOOWTECHBOT_ENABLED)
        assertTrue(Build.HARDWARE.contains("ranchu") || Build.HARDWARE.contains("goldfish"))
        var supported = false
        inst.runOnMainSync { supported = BotServices.supportsIsolation() }
        assertTrue(supported)
        val keys = KeyStore.getInstance("PKCS12").apply {
            inst.context.assets.open("woowbot/web-login-tls/server.p12").use { load(it, "synthetic-only".toCharArray()) }
        }
        val managers = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm()).apply { init(keys, "synthetic-only".toCharArray()) }
        val tls = SSLContext.getInstance("TLS").apply { init(managers.keyManagers, null, null) }
        site.useHttps(tls.socketFactory, false)
        idp.useHttps(tls.socketFactory, false)
        idp.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                idpHits.incrementAndGet()
                return MockResponse().setResponseCode(302).setHeader("Location", "$origin/callback?state=synthetic&code=synthetic")
            }
        }
        idp.start(InetAddress.getByName("0.0.0.0"), 0)
        foreign = "https://10.0.2.15:${idp.port}"
        site.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse = when (request.requestUrl?.encodedPath) {
                "/" -> MockResponse().setHeader("Content-Type", "text/html").setBody("""
                    <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1"><title>Synthetic navigation</title>
                    <form><input aria-label="email" type="email"></form>
                    <p><a id="same" href="/same" target="_blank">Same blank</a></p>
                    <p><a id="foreign" href="$foreign/auth">Foreign</a></p>
                    <p><a id="foreignblank" href="$foreign/auth" target="_blank">Foreign blank</a></p>
                    <p><a id="redirect" href="/start">Redirect</a></p>
                    <p><button type="button" id="popup" onclick="window.open('$foreign/auth','_blank')">Popup</button></p>
                """.trimIndent())
                "/same" -> MockResponse().setHeader("Content-Type", "text/html").setBody("<title>Same origin blank result</title>")
                "/start" -> MockResponse().setResponseCode(302).setHeader("Location", "$foreign/auth")
                "/callback" -> { callbackHits.incrementAndGet(); MockResponse().setHeader("Content-Type", "text/html").addHeader("Set-Cookie", "site_session=browser; Path=/; Secure; SameSite=Lax").setBody("<title>External callback</title>") }
                else -> MockResponse().setResponseCode(404)
            }
        }
        site.start(InetAddress.getByName("0.0.0.0"), 0)
        origin = "https://10.0.2.15:${site.port}"
        service = BotServices.registry(ctx).add("Synthetic navigation", origin)
        scenario = ActivityScenario.launch(BotServiceActivity.intent(ctx, service!!.id))
        page("Synthetic navigation")
        // The title may load while the app transition overlay still covers the WebView.
        compose.waitUntil(35_000) { compose.onAllNodesWithContentDescription(label(R.string.bot_services_switch)).fetchSemanticsNodes().isNotEmpty() }
    }

    @After fun cleanup() {
        scenario?.close()
        service?.let { runCatching { BotServices.registry(ctx).remove(it.id) } }
        runCatching { site.shutdown() }; runCatching { idp.shutdown() }
    }
    private fun findWeb(v: View): WebView? = when (v) {
        is WebView -> v
        is ViewGroup -> (0 until v.childCount).firstNotNullOfOrNull { findWeb(v.getChildAt(it)) }
        else -> null
    }
    private fun web(): WebView? { var v: WebView? = null; scenario?.onActivity { v = findWeb(it.window.decorView) }; return v }
    private fun js(v: WebView, script: String): String? {
        val latch = CountDownLatch(1); var result: String? = null
        inst.runOnMainSync { v.evaluateJavascript(script) { result = it; latch.countDown() } }
        assertTrue(latch.await(15, TimeUnit.SECONDS)); return result
    }
    private fun page(title: String): WebView {
        val until = SystemClock.elapsedRealtime() + 35_000
        while (SystemClock.elapsedRealtime() < until) {
            val v = web()
            if (v != null && js(v, "document.title") == "\"$title\"") return v
            SystemClock.sleep(200)
        }
        throw AssertionError("page not shown: $title")
    }
    @Suppress("DEPRECATION")
    private fun tap(id: String) {
        val v = page("Synthetic navigation")
        js(v, "document.getElementById('$id').addEventListener('pointerdown',()=>sessionStorage.setItem('syntheticTouch','$id'))")
        val bounds = JSONArray(js(v, "(()=>{const r=document.getElementById('$id').getBoundingClientRect();return [r.left+r.width/2,r.top+r.height/2]})()"))
        val location = IntArray(2); var scale = 1f
        inst.runOnMainSync { v.getLocationOnScreen(location); scale = v.scale }
        val x = location[0] + bounds.getDouble(0).toFloat() * scale
        val y = location[1] + bounds.getDouble(1).toFloat() * scale
        val now = SystemClock.uptimeMillis()
        val down = MotionEvent.obtain(now, now, MotionEvent.ACTION_DOWN, x, y, 0)
        val up = MotionEvent.obtain(now, now + 80, MotionEvent.ACTION_UP, x, y, 0)
        inst.sendPointerSync(down); SystemClock.sleep(80); inst.sendPointerSync(up); down.recycle(); up.recycle()
        val until = SystemClock.elapsedRealtime() + 5_000
        while (SystemClock.elapsedRealtime() < until && js(v, "sessionStorage.getItem('syntheticTouch')") != "\"$id\"") SystemClock.sleep(100)
        assertEquals("Actual pointer did not reach the intended website element", "\"$id\"", js(v, "sessionStorage.getItem('syntheticTouch')"))
    }
    private fun label(id: Int) = ctx.getString(id)
    private fun awaitDialog() = compose.waitUntil(15_000) { compose.onAllNodesWithText(label(R.string.bot_services_external)).fetchSemanticsNodes().isNotEmpty() }
    private fun assertNoForeignTraffic() { assertEquals(0, idpHits.get()); assertEquals(0, callbackHits.get()) }

    @Test fun sameOriginTargetBlankLoadsInCurrentWebView() {
        tap("same"); page("Same origin blank result"); assertNoForeignTraffic()
    }
    @Test fun directCrossOriginGestureRequiresConfirmationAndCancelStays() {
        tap("foreign"); awaitDialog(); assertNoForeignTraffic()
        compose.onNodeWithText(label(R.string.bot_services_cancel)).performClick()
        page("Synthetic navigation"); assertNoForeignTraffic()
    }
    @Test fun crossOriginTargetBlankRequiresConfirmation() {
        tap("foreignblank"); awaitDialog(); assertNoForeignTraffic()
        compose.onNodeWithText(label(R.string.bot_services_cancel)).performClick()
        page("Synthetic navigation"); assertNoForeignTraffic()
    }
    @Test fun sameOriginServerRedirectToForeignIsBlocked() {
        tap("redirect")
        compose.waitUntil(15_000) { compose.onAllNodesWithText(label(R.string.bot_services_navigation_blocked)).fetchSemanticsNodes().isNotEmpty() }
        assertNoForeignTraffic()
        compose.onNodeWithText(label(R.string.bot_web_open_service_in_browser)).performClick()
        awaitDialog()
        compose.onNodeWithText(label(R.string.bot_web_external_session_notice)).assertExists()
        compose.onNodeWithText(label(R.string.bot_services_cancel)).performClick()
        assertNoForeignTraffic()
        // Confirming the option dispatches the selected service root, not the interrupted IdP URL.
        val filter = IntentFilter(Intent.ACTION_VIEW).apply {
            addCategory(Intent.CATEGORY_BROWSABLE); addDataScheme("https")
            addDataAuthority("10.0.2.15", site.port.toString()); addDataPath("", PatternMatcher.PATTERN_LITERAL)
        }
        val monitor = Instrumentation.ActivityMonitor(filter, null, true)
        inst.addMonitor(monitor)
        try {
            compose.onNodeWithText(label(R.string.bot_web_open_service_in_browser)).performClick()
            awaitDialog()
            compose.onNodeWithText(label(R.string.bot_services_open)).performClick()
            inst.waitForIdleSync()
            assertEquals("Service root was not dispatched", 1, monitor.hits)
            assertNoForeignTraffic()
        } finally { inst.removeMonitor(monitor) }
    }
    @Test fun gestureWindowOpenDoesNotReachForeignWithoutConfirmation() {
        tap("popup")
        SystemClock.sleep(2_000)
        val dialog = compose.onAllNodesWithText(label(R.string.bot_services_external)).fetchSemanticsNodes().isNotEmpty()
        android.util.Log.i("SyntheticNavigation", "window.open external confirmation=$dialog")
        assertNoForeignTraffic()
        if (dialog) compose.onNodeWithText(label(R.string.bot_services_cancel)).performClick()
        page("Synthetic navigation")
    }
    @Test fun ungesturedCrossOriginNavigationIsBlockedWithoutExternalPrompt() {
        val app = page("Synthetic navigation")
        js(app, "location.href = '$foreign/auth'")
        compose.waitUntil(15_000) { compose.onAllNodesWithText(label(R.string.bot_services_navigation_blocked)).fetchSemanticsNodes().isNotEmpty() }
        assertNoForeignTraffic()
        assertTrue(compose.onAllNodesWithText(label(R.string.bot_services_external)).fetchSemanticsNodes().isEmpty())
    }
    @Test fun externalConfirmationDispatchesBrowserIntentButNoWebViewCallback() {
        val filter = IntentFilter(Intent.ACTION_VIEW).apply { addCategory(Intent.CATEGORY_BROWSABLE); addDataScheme("https") }
        val monitor = Instrumentation.ActivityMonitor(filter, null, true)
        inst.addMonitor(monitor)
        try {
            tap("foreign"); awaitDialog()
            compose.onNodeWithText(label(R.string.bot_web_external_session_notice)).assertExists()
            compose.onNodeWithText(label(R.string.bot_services_open)).performClick()
            inst.waitForIdleSync()
            assertEquals(1, monitor.hits)
            assertNoForeignTraffic()
            page("Synthetic navigation")
        } finally { inst.removeMonitor(monitor) }
    }

    @Test fun syntheticExternalSessionCallbackDoesNotSignInAppProfile() {
        // The second profile models an independent browser cookie jar, not a real browser app.
        // The actual platform intent boundary is separately exercised above.
        val separate = BotServices.registry(ctx).add("Synthetic separate browser-like profile", origin)
        var other: WebView? = null
        try {
            scenario!!.onActivity { activity ->
                other = WebView(activity).also { v ->
                    WebViewCompat.setProfile(v, separate.profileName)
                    v.settings.javaScriptEnabled = true
                    v.webViewClient = WebViewClient()
                    activity.addContentView(v, ViewGroup.LayoutParams(1, 1))
                    v.loadUrl("$foreign/auth")
                }
            }
            val browser = checkNotNull(other)
            val until = SystemClock.elapsedRealtime() + 30_000
            while (SystemClock.elapsedRealtime() < until && js(browser, "document.title") != "\"External callback\"") SystemClock.sleep(200)
            assertEquals("\"External callback\"", js(browser, "document.title"))
            assertEquals(1, idpHits.get()); assertEquals(1, callbackHits.get())
            assertTrue(js(browser, "document.cookie")!!.contains("site_session=browser"))
            val app = page("Synthetic navigation")
            assertFalse(js(app, "document.cookie")!!.contains("site_session=browser"))
        } finally {
            inst.runOnMainSync { other?.let { (it.parent as? ViewGroup)?.removeView(it); it.destroy() } }
            BotServices.registry(ctx).remove(separate.id)
        }
    }

    private fun monitorExternal(): Instrumentation.ActivityMonitor {
        val filter = IntentFilter(Intent.ACTION_VIEW).apply { addCategory(Intent.CATEGORY_BROWSABLE); addDataScheme("https") }
        return Instrumentation.ActivityMonitor(filter, null, true).also { inst.addMonitor(it) }
    }
    private fun noDialog() {
        compose.waitUntil(15_000) { compose.onAllNodesWithText(label(R.string.bot_services_external)).fetchSemanticsNodes().isEmpty() }
    }
    private fun pending(activity: BotServiceActivity): Any {
        val field = activity.javaClass.getDeclaredField("playExternal\$delegate").apply { isAccessible = true }
        return checkNotNull((field.get(activity) as State<*>).value)
    }
    private fun confirmCaptured(activity: BotServiceActivity, old: Any) {
        val method = activity.javaClass.declaredMethods.single { it.name == "confirmPlayExternal" }.apply { isAccessible = true }
        method.invoke(activity, old)
    }
    @Test fun sameDocumentHistoryChangeRevokesExternalConfirmation() {
        val monitor = monitorExternal()
        try {
            tap("foreign"); awaitDialog()
            js(checkNotNull(web()), "history.pushState({}, '', '/other')")
            noDialog(); inst.waitForIdleSync(); assertEquals(0, monitor.hits); assertNoForeignTraffic()
        } finally { inst.removeMonitor(monitor) }
    }
    @Test fun fragmentChangeRevokesExternalConfirmation() {
        val monitor = monitorExternal()
        try {
            tap("foreign"); awaitDialog()
            js(checkNotNull(web()), "location.hash='other'")
            noDialog(); inst.waitForIdleSync(); assertEquals(0, monitor.hits); assertNoForeignTraffic()
        } finally { inst.removeMonitor(monitor) }
    }
    @Test fun staleExternalConfirmationAfterPageChangesIsRevoked() {
        val monitor = monitorExternal()
        try {
            tap("foreign"); awaitDialog()
            val old = checkNotNull(web())
            js(old, "location.href='/same'")
            page("Same origin blank result"); noDialog()
            inst.waitForIdleSync(); assertEquals(0, monitor.hits); assertNoForeignTraffic()
        } finally { inst.removeMonitor(monitor) }
    }
    @Test fun staleExternalConfirmationAfterHomeAndReturnIsRevoked() {
        val monitor = monitorExternal()
        try {
            tap("foreign"); awaitDialog()
            assertTrue(inst.uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_HOME))
            val stopped = SystemClock.elapsedRealtime() + 15_000
            while (SystemClock.elapsedRealtime() < stopped && scenario!!.state != androidx.lifecycle.Lifecycle.State.CREATED) SystemClock.sleep(100)
            assertEquals(androidx.lifecycle.Lifecycle.State.CREATED, scenario!!.state)
            ctx.startActivity(Intent(ctx, BotServiceActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT))
            val returned = SystemClock.elapsedRealtime() + 15_000
            while (SystemClock.elapsedRealtime() < returned && !scenario!!.state.isAtLeast(androidx.lifecycle.Lifecycle.State.STARTED)) SystemClock.sleep(100)
            assertTrue(scenario!!.state.isAtLeast(androidx.lifecycle.Lifecycle.State.STARTED))
            noDialog(); inst.waitForIdleSync(); assertEquals(0, monitor.hits); assertNoForeignTraffic()
        } finally { inst.removeMonitor(monitor) }
    }
    @Test fun staleConfirmationRevalidatesDisabledServiceBeforeRecomposition() {
        val monitor = monitorExternal()
        try {
            tap("foreign"); awaitDialog()
            // Controlled race: invoke the captured confirmation in the same UI turn as the registry change,
            // before Compose can dismiss the dialog. No external activity is allowed to start.
            scenario!!.onActivity { activity ->
                val old = pending(activity)
                BotServices.registry(ctx).setEnabled(service!!.id, false)
                confirmCaptured(activity, old)
            }
            noDialog(); inst.waitForIdleSync(); assertEquals(0, monitor.hits); assertNoForeignTraffic()
        } finally { inst.removeMonitor(monitor) }
    }
    @Test fun staleConfirmationRevalidatesRotatedProfileBeforeRecomposition() {
        val monitor = monitorExternal()
        try {
            tap("foreign"); awaitDialog()
            scenario!!.onActivity { activity ->
                val old = pending(activity)
                BotServices.registry(ctx).logout(service!!.id)
                confirmCaptured(activity, old)
            }
            noDialog(); inst.waitForIdleSync(); assertEquals(0, monitor.hits); assertNoForeignTraffic()
        } finally { inst.removeMonitor(monitor) }
    }
    @Test fun inactiveWebViewCannotCreateExternalConfirmation() {
        val monitor = monitorExternal()
        val second = BotServices.registry(ctx).add("Synthetic other profile", origin)
        try {
            val old = page("Synthetic navigation")
            scenario!!.onActivity { activity ->
                // Controlled stale callback after the selected service changes, before recomposition.
                val field = activity.javaClass.getDeclaredField("selectedService\$delegate").apply { isAccessible = true }
                @Suppress("UNCHECKED_CAST") val selected = field.get(activity) as MutableState<String?>
                selected.value = second.id
                val request = object : WebResourceRequest {
                    override fun getUrl() = Uri.parse("$foreign/auth")
                    override fun isForMainFrame() = true
                    override fun isRedirect() = false
                    override fun hasGesture() = true
                    override fun getMethod() = "GET"
                    override fun getRequestHeaders() = emptyMap<String, String>()
                }
                assertTrue(old.webViewClient.shouldOverrideUrlLoading(old, request))
            }
            noDialog(); inst.waitForIdleSync(); assertEquals(0, monitor.hits); assertNoForeignTraffic()
        } finally {
            inst.removeMonitor(monitor)
            BotServices.registry(ctx).remove(second.id)
        }
    }
}

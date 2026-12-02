package com.wangzan101.mika.woowbot

import android.app.Instrumentation
import android.content.Intent
import android.content.IntentFilter
import android.net.Uri
import android.os.SystemClock
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.State
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.BuildConfig
import com.wangzan101.mika.R
import org.json.JSONArray
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.ByteArrayInputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/** Android WebView with a debug-only in-memory .invalid fixture; no TLS or real provider. */
@RunWith(AndroidJUnit4::class)
class BotWebExternalGuardSyntheticDeviceTest {
    @get:Rule val compose = createEmptyComposeRule()
    private val inst = InstrumentationRegistry.getInstrumentation()
    private val ctx = inst.targetContext
    private val origin = "https://web-entry-fixture.invalid"
    private val foreign = "https://synthetic-external.invalid/auth"
    private lateinit var service: BotService
    private var scenario: ActivityScenario<BotServiceActivity>? = null

    @Before fun setup() {
        assertTrue(BuildConfig.DEBUG && BuildConfig.WOOWTECHBOT_ENABLED)
        var supported = false
        inst.runOnMainSync { supported = BotServices.supportsIsolation() }
        assertTrue(supported)
        BotServiceActivity.debugWebFixture = { url ->
            val body = if (Uri.parse(url).path == "/next") "<title>Next page</title>" else """
                <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1"><title>External guard fixture</title>
                <form><input type="email" aria-label="email"></form>
                <a id="foreign" href="$foreign" style="display:block;width:240px;height:80px">External</a>
            """.trimIndent()
            WebResourceResponse("text/html", "UTF-8", ByteArrayInputStream(body.toByteArray()))
        }
        service = BotServices.registry(ctx).add("Synthetic Direct website", origin)
        scenario = ActivityScenario.launch(BotServiceActivity.intent(ctx, service.id))
        page("External guard fixture")
        compose.waitUntil(35_000) { compose.onAllNodesWithContentDescription(label(R.string.bot_services_switch)).fetchSemanticsNodes().isNotEmpty() }
    }
    @After fun cleanup() {
        scenario?.close(); BotServiceActivity.debugWebFixture = null
        if (::service.isInitialized) runCatching { BotServices.registry(ctx).remove(service.id) }
    }
    private fun label(id: Int) = ctx.getString(id)
    private fun findWeb(v: View): WebView? = when (v) {
        is WebView -> v
        is ViewGroup -> (0 until v.childCount).firstNotNullOfOrNull { findWeb(v.getChildAt(it)) }
        else -> null
    }
    private fun web(): WebView? { var found: WebView? = null; scenario?.onActivity { found = findWeb(it.window.decorView) }; return found }
    private fun js(v: WebView, code: String): String? {
        val latch = CountDownLatch(1); var result: String? = null
        inst.runOnMainSync { v.evaluateJavascript(code) { result = it; latch.countDown() } }
        assertTrue(latch.await(15, TimeUnit.SECONDS)); return result
    }
    private fun page(title: String): WebView {
        val until = SystemClock.elapsedRealtime() + 35_000
        while (SystemClock.elapsedRealtime() < until) {
            val v = web(); if (v != null && js(v, "document.title") == "\"$title\"") return v
            SystemClock.sleep(200)
        }
        throw AssertionError("Fixture page not shown: $title")
    }
    @Suppress("DEPRECATION") private fun tapForeign() {
        val v = page("External guard fixture")
        js(v, "document.querySelector('#foreign').addEventListener('pointerdown',()=>sessionStorage.setItem('touched','yes'))")
        val bounds = JSONArray(js(v, "(()=>{const r=document.querySelector('#foreign').getBoundingClientRect();return [r.left+r.width/2,r.top+r.height/2]})()"))
        val xy = IntArray(2); var scale = 1f
        inst.runOnMainSync { v.getLocationOnScreen(xy); scale = v.scale }
        val x = xy[0] + bounds.getDouble(0).toFloat() * scale
        val y = xy[1] + bounds.getDouble(1).toFloat() * scale
        val now = SystemClock.uptimeMillis()
        val down = MotionEvent.obtain(now, now, MotionEvent.ACTION_DOWN, x, y, 0)
        val up = MotionEvent.obtain(now, now + 80, MotionEvent.ACTION_UP, x, y, 0)
        inst.sendPointerSync(down); SystemClock.sleep(80); inst.sendPointerSync(up); down.recycle(); up.recycle()
        val until = SystemClock.elapsedRealtime() + 5_000
        while (SystemClock.elapsedRealtime() < until && js(v, "sessionStorage.getItem('touched')") != "\"yes\"") SystemClock.sleep(100)
        assertEquals("Pointer did not reach the synthetic link", "\"yes\"", js(v, "sessionStorage.getItem('touched')"))
    }
    private fun dialog() = compose.waitUntil(15_000) { compose.onAllNodesWithText(label(R.string.bot_services_external)).fetchSemanticsNodes().isNotEmpty() }
    private fun noDialog() = compose.waitUntil(15_000) { compose.onAllNodesWithText(label(R.string.bot_services_external)).fetchSemanticsNodes().isEmpty() }
    private fun monitor(): Instrumentation.ActivityMonitor {
        val f = IntentFilter(Intent.ACTION_VIEW).apply { addCategory(Intent.CATEGORY_BROWSABLE); addDataScheme("https"); addDataAuthority("synthetic-external.invalid", null) }
        return Instrumentation.ActivityMonitor(f, null, true).also { inst.addMonitor(it) }
    }
    private fun pending(activity: BotServiceActivity): Any {
        val field = activity.javaClass.getDeclaredField("pendingExternal\$delegate").apply { isAccessible = true }
        return checkNotNull((field.get(activity) as State<*>).value)
    }
    private fun confirmCaptured(activity: BotServiceActivity, old: Any) {
        activity.javaClass.declaredMethods.single { it.name == "confirmExternal" }.apply { isAccessible = true }.invoke(activity, old)
    }
    @Test fun normalGestureCanConfirmExternalIntent() {
        val m = monitor()
        try {
            tapForeign(); dialog(); compose.onNodeWithText(label(R.string.bot_services_open)).performClick()
            inst.waitForIdleSync(); assertEquals(1, m.hits)
        } finally { inst.removeMonitor(m) }
    }
    @Test fun sameDocumentHistoryChangeRevokesConfirmation() {
        val m = monitor()
        try {
            tapForeign(); dialog(); js(checkNotNull(web()), "history.pushState({}, '', '/other')")
            noDialog(); inst.waitForIdleSync(); assertEquals(0, m.hits)
        } finally { inst.removeMonitor(m) }
    }
    @Test fun fragmentChangeRevokesConfirmation() {
        val m = monitor()
        try {
            tapForeign(); dialog(); js(checkNotNull(web()), "location.hash='other'")
            noDialog(); inst.waitForIdleSync(); assertEquals(0, m.hits)
        } finally { inst.removeMonitor(m) }
    }
    @Test fun sameOriginNavigationRevokesConfirmation() {
        val m = monitor()
        try {
            tapForeign(); dialog(); js(checkNotNull(web()), "location.href='/next'")
            page("Next page"); noDialog(); inst.waitForIdleSync(); assertEquals(0, m.hits)
        } finally { inst.removeMonitor(m) }
    }
    @Test fun homeAndReturnRevokesConfirmation() {
        val m = monitor()
        try {
            tapForeign(); dialog()
            assertTrue(inst.uiAutomation.performGlobalAction(android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_HOME))
            val stopped = SystemClock.elapsedRealtime() + 15_000
            while (SystemClock.elapsedRealtime() < stopped && scenario!!.state != androidx.lifecycle.Lifecycle.State.CREATED) SystemClock.sleep(100)
            assertEquals(androidx.lifecycle.Lifecycle.State.CREATED, scenario!!.state)
            ctx.startActivity(Intent(ctx, BotServiceActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT))
            val returned = SystemClock.elapsedRealtime() + 15_000
            while (SystemClock.elapsedRealtime() < returned && !scenario!!.state.isAtLeast(androidx.lifecycle.Lifecycle.State.STARTED)) SystemClock.sleep(100)
            assertTrue(scenario!!.state.isAtLeast(androidx.lifecycle.Lifecycle.State.STARTED))
            noDialog(); inst.waitForIdleSync(); assertEquals(0, m.hits)
        } finally { inst.removeMonitor(m) }
    }
    @Test fun disabledServiceRevalidatesBeforeRecomposition() {
        val m = monitor()
        try {
            tapForeign(); dialog()
            scenario!!.onActivity { activity ->
                val old = pending(activity); BotServices.registry(ctx).setEnabled(service.id, false); confirmCaptured(activity, old)
            }
            noDialog(); inst.waitForIdleSync(); assertEquals(0, m.hits)
        } finally { inst.removeMonitor(m) }
    }
    @Test fun rotatedProfileRevalidatesBeforeRecomposition() {
        val m = monitor()
        try {
            tapForeign(); dialog()
            scenario!!.onActivity { activity ->
                val old = pending(activity); BotServices.registry(ctx).logout(service.id); confirmCaptured(activity, old)
            }
            noDialog(); inst.waitForIdleSync(); assertEquals(0, m.hits)
        } finally { inst.removeMonitor(m) }
    }
    @Test fun inactiveViewCannotCreateConfirmation() {
        val m = monitor(); val second = BotServices.registry(ctx).add("Synthetic Direct second", origin)
        try {
            val old = page("External guard fixture")
            scenario!!.onActivity { activity ->
                val field = activity.javaClass.getDeclaredField("selectedService\$delegate").apply { isAccessible = true }
                @Suppress("UNCHECKED_CAST") val selected = field.get(activity) as MutableState<String?>
                selected.value = second.id
                val request = object : WebResourceRequest {
                    override fun getUrl() = Uri.parse(foreign)
                    override fun isForMainFrame() = true
                    override fun isRedirect() = false
                    override fun hasGesture() = true
                    override fun getMethod() = "GET"
                    override fun getRequestHeaders() = emptyMap<String, String>()
                }
                assertTrue(old.webViewClient.shouldOverrideUrlLoading(old, request))
            }
            noDialog(); inst.waitForIdleSync(); assertEquals(0, m.hits)
        } finally { inst.removeMonitor(m); BotServices.registry(ctx).remove(second.id) }
    }
}

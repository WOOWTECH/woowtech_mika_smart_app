package com.wangzan101.mika.woowbot

import android.content.Intent
import android.os.Bundle
import android.os.SystemClock
import android.view.View
import android.view.ViewGroup
import android.webkit.WebResourceResponse
import android.webkit.WebView
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.BuildConfig
import org.json.JSONObject
import org.json.JSONTokener
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.ByteArrayInputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/** Read-only capability probe using the real service WebView and an in-memory HTTPS fixture. */
@RunWith(AndroidJUnit4::class)
class BotWebShareCapabilityDeviceTest {
    private val inst = InstrumentationRegistry.getInstrumentation()
    private val ctx = inst.targetContext
    private val origin = "https://web-entry-fixture.invalid"
    private var service: BotService? = null
    private var scenario: ActivityScenario<BotServiceActivity>? = null

    @Before fun setup() {
        // Tests create a temporary service; never point them at a normal installation.
        assertTrue("Requires isolated -PdevInstall package", ctx.packageName == "io.woowtech.agent.pocomediaqa")
        assertTrue(BuildConfig.DEBUG && BuildConfig.WOOWTECHBOT_ENABLED)
    }

    @After fun cleanup() {
        scenario?.close()
        BotServiceActivity.debugWebFixture = null
        service?.let { runCatching { BotServices.registry(ctx).remove(it.id) } }
    }

    private fun findWeb(v: View): WebView? = when (v) {
        is WebView -> v
        is ViewGroup -> (0 until v.childCount).firstNotNullOfOrNull { findWeb(v.getChildAt(it)) }
        else -> null
    }

    private fun js(view: WebView, script: String): String? {
        val latch = CountDownLatch(1)
        var result: String? = null
        inst.runOnMainSync { view.evaluateJavascript(script) { result = it; latch.countDown() } }
        assertTrue("JavaScript timed out", latch.await(15, TimeUnit.SECONDS))
        return result
    }

    @Test fun reportWebShareCapabilitiesWithoutOpeningSharesheet() {
        var supported = false
        inst.runOnMainSync { supported = BotServices.supportsIsolation() }
        assertTrue("MULTI_PROFILE required", supported)
        val page = "<!doctype html><title>Share capability fixture</title>"
        BotServiceActivity.debugWebFixture = {
            WebResourceResponse("text/html", "UTF-8", ByteArrayInputStream(page.toByteArray()))
        }
        val created = BotServices.registry(ctx).add("Synthetic share capability", origin)
        service = created
        scenario = ActivityScenario.launch(BotServiceActivity.intent(ctx, created.id))
        var view: WebView? = null
        val end = SystemClock.elapsedRealtime() + 35_000
        while (SystemClock.elapsedRealtime() < end) {
            scenario!!.onActivity { view = findWeb(it.window.decorView) }
            val candidate = view
            if (candidate != null && js(candidate, "document.title") == "\"Share capability fixture\"") break
            view = null
            SystemClock.sleep(200)
        }
        val web = checkNotNull(view) { "Fixture WebView did not load" }
        val script = """(() => {
            const report = { secure: isSecureContext, share: typeof navigator.share,
                canShare: typeof navigator.canShare, probes: {} };
            const samples = {
                text: {text:'synthetic text'},
                url: {url:'https://synthetic-share.invalid/path'},
                image: {files:[new File(['synthetic image'], 'image.png', {type:'image/png'})]},
                file: {files:[new File(['synthetic file'], 'file.txt', {type:'text/plain'})]}
            };
            for (const [name, data] of Object.entries(samples)) {
                try { report.probes[name] = typeof navigator.canShare === 'function' ? navigator.canShare(data) : 'unavailable'; }
                catch (e) { report.probes[name] = 'throws:' + e.name; }
            }
            return JSON.stringify(report);
        })()""".trimIndent()
        val raw = checkNotNull(js(web, script))
        val report = JSONObject(JSONTokener(raw).nextValue() as String)
        assertTrue("Fixture must be a secure context", report.getBoolean("secure"))
        val probes = report.getJSONObject("probes")
        for (name in listOf("text", "url", "image", "file")) assertTrue(probes.has(name))
        var provider = "unknown"
        inst.runOnMainSync { provider = WebView.getCurrentWebViewPackage()?.let { "${it.packageName} ${it.versionName}" } ?: "unknown" }
        inst.sendStatus(2, Bundle().apply {
            putString("webShareCapability", report.toString())
            putString("webViewProvider", provider)
            putString("androidApi", android.os.Build.VERSION.SDK_INT.toString())
        })
    }

    /**
     * Owner 2026-12-25 reversed the earlier "never a share target" rule: other apps can share into the direct edition,
     * but only through BotShareInActivity. No other component of this package may resolve SEND / SEND_MULTIPLE.
     */
    @Test fun onlyShareInActivityIsAndroidShareTarget() {
        val entry = BotShareInActivity::class.java.name
        for (action in listOf(Intent.ACTION_SEND, Intent.ACTION_SEND_MULTIPLE)) {
            for (type in listOf("text/plain", "image/png", "application/pdf", "*/*")) {
                val intent = Intent(action).setType(type).setPackage(ctx.packageName).addCategory(Intent.CATEGORY_DEFAULT)
                @Suppress("DEPRECATION")
                val activities = ctx.packageManager.queryIntentActivities(intent, 0)
                val names = activities.map { it.activityInfo.name }
                assertTrue("Unexpected share target for $action $type: $names", names.all { it == entry })
                // Concrete types are covered by the entry's MIME filters, so the entry itself must be there.
                if (type != "*/*") assertEquals("Share entry missing for $action $type: $names", listOf(entry), names)
            }
        }
    }
}

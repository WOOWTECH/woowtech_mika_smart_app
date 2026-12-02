package com.wangzan101.mika.woowbot

import android.view.View
import android.view.ViewGroup
import android.webkit.WebResourceResponse
import android.webkit.WebView
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.webkit.WebViewCompat
import com.wangzan101.mika.BuildConfig
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.ByteArrayInputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference

/** Synthetic HTML supplied by the debug-only reserved-origin interceptor; no server or HA. */
@RunWith(AndroidJUnit4::class)
class BotWebPairingActivityDeviceTest {
    @Test fun oneShotPairOpensTheChosenProfileAndRecreationDoesNotReplay() {
        assumeTrue(BuildConfig.DEBUG && BuildConfig.WOOWTECHBOT_ENABLED && BotServices.supportsIsolation())
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val context = instrumentation.targetContext
        val registry = BotServices.registry(context)
        val service = registry.add("Synthetic web entry", "https://web-entry-fixture.invalid")
        val other = registry.add("Other account", "https://web-entry-fixture.invalid")
        val pairRequests = AtomicInteger()
        val firstLoad = CountDownLatch(1)
        val rootLoad = CountDownLatch(1)
        val oldSessionHint = BotServices.onSessionMayHaveChanged
        BotServices.onSessionMayHaveChanged = { }
        BotServiceActivity.debugWebFixture = { raw ->
            val uri = android.net.Uri.parse(raw)
            if (uri.path == "/pair") { pairRequests.incrementAndGet(); firstLoad.countDown() }
            else if (uri.path == "/") rootLoad.countDown()
            WebResourceResponse("text/html", "utf-8", ByteArrayInputStream(
                "<html><body><script>window.fixtureCodeSeen = location.hash.startsWith('#code=');</script>fixture</body></html>".toByteArray()))
        }
        try {
            val link = service.origin + "/pair#code=7KQ2M9XDH4TP"
            val ticket = BotWebPairingHandoff.put(service.id, link)
            val intent = BotServiceActivity.intent(context, service.id).putExtra("woowbot.pairTicket", ticket)
            assertFalse(intent.extras.toString().contains(link))
            ActivityScenario.launch<BotServiceActivity>(intent).use { scenario ->
                assertTrue(firstLoad.await(15, TimeUnit.SECONDS))
                val view = AtomicReference<WebView>()
                val deadline = System.currentTimeMillis() + 15_000
                while (view.get() == null && System.currentTimeMillis() < deadline) {
                    scenario.onActivity { activity ->
                        fun find(v: View): WebView? = if (v is WebView) v else if (v is ViewGroup)
                            (0 until v.childCount).firstNotNullOfOrNull { find(v.getChildAt(it)) } else null
                        view.set(find(activity.window.decorView))
                    }
                    if (view.get() == null) Thread.sleep(50)
                }
                assertNotNull(view.get())
                val seen = AtomicReference<String>()
                while (seen.get() != "true" && System.currentTimeMillis() < deadline) {
                    val evaluated = CountDownLatch(1)
                    instrumentation.runOnMainSync { view.get().evaluateJavascript("window.fixtureCodeSeen === true") { value -> seen.set(value); evaluated.countDown() } }
                    assertTrue(evaluated.await(3, TimeUnit.SECONDS))
                    if (seen.get() != "true") Thread.sleep(50)
                }
                assertEquals("true", seen.get())
                instrumentation.runOnMainSync {
                    assertEquals(service.profileName, WebViewCompat.getProfile(view.get()).name)
                    assertNotEquals(other.profileName, WebViewCompat.getProfile(view.get()).name)
                    assertTrue(BotWebSessions.hasPairingHistory(view.get()))
                    BotWebSessions.save(service, view.get())
                    val second = WebView(context)
                    try {
                        WebViewCompat.setProfile(second, service.profileName)
                        assertFalse(BotWebSessions.restore(service, second))
                    } finally { second.destroy() }
                }
                scenario.recreate()
                assertTrue(rootLoad.await(15, TimeUnit.SECONDS))
                assertEquals(1, pairRequests.get())
                scenario.onActivity { activity -> assertFalse(activity.intent.hasExtra("woowbot.pairTicket")) }
            }
            assertEquals(1, pairRequests.get())
        } finally {
            BotServiceActivity.debugWebFixture = null
            BotServices.onSessionMayHaveChanged = oldSessionHint
            BotWebSessions.clear(service.profileName)
            runCatching { registry.remove(service.id) }
            runCatching { registry.remove(other.id) }
        }
    }
}

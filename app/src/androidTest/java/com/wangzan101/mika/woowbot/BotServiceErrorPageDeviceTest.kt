package com.wangzan101.mika.woowbot

import android.os.Build
import android.os.SystemClock
import android.view.View
import android.view.ViewGroup
import android.webkit.WebView
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isRoot
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.printToLog
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.BuildConfig
import com.wangzan101.mika.R
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import okhttp3.mockwebserver.SocketPolicy
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.net.HttpURLConnection
import java.net.InetAddress
import java.net.ServerSocket
import java.net.URL
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference

/**
 * Owner 2026-12-25: a service that cannot open shows the woowtechbot-style error page (BotServiceLoadError) instead of a
 * one-line message. This checks it in the real activity and the real WebView, against disposable websites on the emulator
 * itself (MockWebServer on the guest address 10.0.2.15, the app's explicit LAN HTTP opt-in, as BotWebLoginSyntheticDeviceTest):
 * - an address that does not answer gets the page, with the host only and the three ways on (retry, local assistant, services);
 * - a 503 gets it; Cloudflare's 503 check (cf-mitigated: challenge) and a 404 (a single-page app's deep link) do not;
 * - Retry after the service is back takes the page away and the website loads;
 * - the website's own location.reload of the same address that fails keeps the page up (review 2026-12-27, fifth round).
 *
 * Synthetic data only, disposable emulator only (device test, runs on GitHub emulator CI). Strings come from R.string as the
 * running activity shows them, never hard-coded.
 */
@RunWith(AndroidJUnit4::class)
class BotServiceErrorPageDeviceTest {
    private enum class Mode { OK, UNAVAILABLE, CHALLENGE, NOT_FOUND, DROP }

    @get:Rule val compose = createEmptyComposeRule()
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context = instrumentation.targetContext
    private val server = MockWebServer()
    private val mode = AtomicReference(Mode.OK)
    private val rootRequests = AtomicInteger()
    private val services = mutableListOf<BotService>()
    private var scenario: ActivityScenario<BotServiceActivity>? = null

    @Before fun setUp() {
        // Disposable AOSP emulator only: never a person's phone.
        check(Build.HARDWARE.contains("ranchu") || Build.HARDWARE.contains("goldfish"))
        assertTrue("woowtechbot must be enabled", BuildConfig.WOOWTECHBOT_ENABLED)
        var supported = false
        instrumentation.runOnMainSync { supported = BotServices.supportsIsolation() }
        assertTrue("real WebView must support MULTI_PROFILE", supported)
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse = respond(request)
        }
        server.start(InetAddress.getByName("0.0.0.0"), 0)
        val readyBy = SystemClock.elapsedRealtime() + 30_000
        var ready = false
        while (!ready && SystemClock.elapsedRealtime() < readyBy) {
            ready = runCatching {
                val connection = URL("http://10.0.2.15:${server.port}/__ready").openConnection() as HttpURLConnection
                connection.connectTimeout = 1000; connection.readTimeout = 1000
                try { connection.responseCode == 200 } finally { connection.disconnect() }
            }.getOrDefault(false)
            if (!ready) SystemClock.sleep(250)
        }
        assertTrue("synthetic website is not reachable from the emulator", ready)
    }

    @After fun tearDown() {
        scenario?.close()
        services.forEach { runCatching { BotServices.registry(context).remove(it.id) } }
        runCatching { server.shutdown() }
    }

    private fun html(title: String, code: Int = 200) = MockResponse().setResponseCode(code)
        .setHeader("Content-Type", "text/html; charset=utf-8").setHeader("Cache-Control", "no-store")
        .setBody("<!doctype html><title>$title</title><main id=\"site\">$title</main>")

    private fun respond(request: RecordedRequest): MockResponse {
        val path = request.requestUrl?.encodedPath ?: return MockResponse().setResponseCode(400)
        if (path == "/__ready") return MockResponse().setBody("ready")
        if (path != "/") return MockResponse().setResponseCode(404).setHeader("Cache-Control", "no-store")
        rootRequests.incrementAndGet()
        return when (mode.get()) {
            Mode.OK -> html(OK_TITLE)
            Mode.UNAVAILABLE -> html(UNAVAILABLE_TITLE, 503)
            Mode.CHALLENGE -> html(CHALLENGE_TITLE, 503).setHeader("cf-mitigated", "challenge")
            Mode.NOT_FOUND -> html(NOT_FOUND_TITLE, 404)
            // The connection closes after the request without any answer (net::ERR_EMPTY_RESPONSE).
            Mode.DROP -> MockResponse().setSocketPolicy(SocketPolicy.DISCONNECT_AFTER_REQUEST)
        }
    }

    private fun open(origin: String, name: String) {
        val service = BotServices.registry(context).add(name, origin, allowHttpLan = true)
        services += service
        scenario?.close()
        errorTitle = null
        scenario = ActivityScenario.launch(BotServiceActivity.intent(context, service.id))
    }

    private val siteOrigin get() = "http://$HOST:${server.port}"

    /** A string as the running activity shows it (its language). */
    private fun str(id: Int, vararg args: Any): String {
        var text = ""
        scenario!!.onActivity { text = it.getString(id, *args) }
        return text
    }

    private fun count(text: String) =
        compose.onAllNodesWithText(text, substring = false).fetchSemanticsNodes(atLeastOneRootRequired = false).size

    /** The error page's title as the activity shows it; read once per launch (the language does not change in a test). */
    private var errorTitle: String? = null

    private fun errorShown() = count(errorTitle ?: str(R.string.bot_service_error_title).also { errorTitle = it }) > 0

    private fun awaitErrorPage() = compose.waitUntil(30_000) { errorShown() }

    private fun findWeb(view: View): WebView? = when (view) {
        is WebView -> view
        is ViewGroup -> (0 until view.childCount).firstNotNullOfOrNull { findWeb(view.getChildAt(it)) }
        else -> null
    }

    private fun currentWeb(): WebView? {
        var found: WebView? = null
        scenario?.onActivity { found = findWeb(it.window.decorView) }
        return found
    }

    private fun js(view: WebView, script: String): String? {
        val done = CountDownLatch(1)
        var result: String? = null
        instrumentation.runOnMainSync { view.evaluateJavascript(script) { result = it; done.countDown() } }
        assertTrue("WebView JS callback timed out", done.await(15, TimeUnit.SECONDS))
        return result
    }

    /** Waits until the shown WebView's document has [title]. */
    private fun awaitTitle(title: String): WebView {
        val end = SystemClock.elapsedRealtime() + 35_000
        while (SystemClock.elapsedRealtime() < end) {
            val view = currentWeb()
            if (view != null && js(view, "document.title") == "\"$title\"") return view
            SystemClock.sleep(250)
        }
        throw AssertionError("timed out waiting for the website page $title")
    }

    /** The error page stays (or stays away) for [millis]: checked every 250 ms, so a page that goes early is seen. */
    private fun holds(millis: Long, shown: Boolean, what: String) {
        val end = SystemClock.elapsedRealtime() + millis
        while (SystemClock.elapsedRealtime() < end) {
            assertEquals(what, shown, errorShown())
            SystemClock.sleep(250)
        }
    }

    private fun evidence(block: () -> Unit) {
        try { block() } catch (t: Throwable) {
            runCatching { compose.onAllNodes(isRoot()).printToLog("BotServiceErrorPage") }
            throw t
        }
    }

    @Test fun unreachableServiceShowsTheErrorPageWithTheHostOnlyAndThreeWaysOn() = evidence {
        // A guest port nobody listens on: the connection is refused, nothing answers.
        val closedPort = ServerSocket(0, 1, InetAddress.getByName("0.0.0.0")).use { it.localPort }
        open("http://$HOST:$closedPort", "Synthetic unreachable")
        awaitErrorPage()
        // The host only: no scheme, no port, no path (a pairing link's one-time code can never reach the page).
        val hostLabel = str(R.string.bot_service_error_host_label, HOST)
        assertEquals("the error page names the host", 1, count(hostLabel))
        assertFalse("the error page's host line has no port", hostLabel.contains(":$closedPort"))
        // A LAN service that does not answer (or, without a network, the offline reason); never a status code.
        val reasons = listOf(str(R.string.bot_service_error_lan_unreachable), str(R.string.bot_service_error_offline))
        assertTrue("the reason for a LAN service that does not answer", reasons.any { count(it) == 1 })
        for (label in listOf(str(R.string.bot_services_retry),
            str(R.string.bot_service_error_use_local, str(R.string.app_name)),
            str(R.string.bot_service_error_services))) {
            assertEquals("button $label", 1,
                compose.onAllNodes(hasText(label, substring = false) and hasClickAction()).fetchSemanticsNodes().size)
        }
        holds(2_000, shown = true, what = "an address that does not answer keeps the error page")
    }

    @Test fun serviceUnavailableCoversThePage() = evidence {
        mode.set(Mode.UNAVAILABLE)
        open(siteOrigin, "Synthetic 503")
        awaitErrorPage()
        assertEquals("the reason shows the status code", 1, count(str(R.string.bot_service_error_server, 503)))
        assertEquals(1, count(str(R.string.bot_service_error_host_label, HOST)))
        holds(2_000, shown = true, what = "a 503 keeps the error page")
    }

    @Test fun cloudflareChallengeIsNotCovered() = evidence {
        mode.set(Mode.CHALLENGE)
        open(siteOrigin, "Synthetic challenge")
        awaitTitle(CHALLENGE_TITLE)
        holds(3_000, shown = false, what = "Cloudflare's 503 check (cf-mitigated: challenge) stays visible")
        assertTrue(rootRequests.get() >= 1)
    }

    @Test fun notFoundIsNotCovered() = evidence {
        mode.set(Mode.NOT_FOUND)
        open(siteOrigin, "Synthetic 404")
        awaitTitle(NOT_FOUND_TITLE)
        holds(3_000, shown = false, what = "a 404 (a single-page app's deep link) stays with the website")
    }

    @Test fun retryAfterTheServiceIsBackRemovesTheErrorPage() = evidence {
        mode.set(Mode.UNAVAILABLE)
        open(siteOrigin, "Synthetic retry")
        awaitErrorPage()
        // The opening overlay goes once the error page is up (within a few hundred ms); until then it takes the taps.
        holds(1_500, shown = true, what = "the 503 keeps the error page before Retry")
        val before = rootRequests.get()
        mode.set(Mode.OK)
        compose.onNode(hasText(str(R.string.bot_services_retry), substring = false) and hasClickAction()).performClick()
        awaitTitle(OK_TITLE)
        compose.waitUntil(10_000) { !errorShown() }
        assertTrue("Retry loaded the page again", rootRequests.get() > before)
        holds(3_000, shown = false, what = "the website that loaded after Retry stays visible")
    }

    @Test fun websiteReloadOfTheSameAddressThatFailsKeepsTheErrorPage() = evidence {
        mode.set(Mode.OK)
        open(siteOrigin, "Synthetic reload")
        val view = awaitTitle(OK_TITLE)
        // Let the first document finish completely, so the reload's failure belongs to a load whose start is still to come.
        SystemClock.sleep(1_500)
        assertFalse(errorShown())
        val before = rootRequests.get()
        mode.set(Mode.DROP)
        // The website reloads itself (location.reload, same address); this time nothing answers.
        // Scheduled, so the JS callback returns before the page goes away.
        js(view, "setTimeout(function () { location.reload() }, 100); 'scheduled'")
        awaitErrorPage()
        assertTrue("the reload reached the website", rootRequests.get() > before)
        // WebView's own error document finishes after the failure (under another address); it must not clear the page.
        holds(6_000, shown = true, what = "the failed same-address reload keeps the error page up")
        // And the way out still works: the service is back, Retry shows the website.
        mode.set(Mode.OK)
        compose.onNode(hasText(str(R.string.bot_services_retry), substring = false) and hasClickAction()).performClick()
        awaitTitle(OK_TITLE)
        compose.waitUntil(10_000) { !errorShown() }
    }

    private companion object {
        /** The AOSP emulator's private guest address: not host loopback and not a real service. */
        const val HOST = "10.0.2.15"
        const val OK_TITLE = "Synthetic service"
        const val UNAVAILABLE_TITLE = "Synthetic unavailable"
        const val CHALLENGE_TITLE = "Synthetic challenge"
        const val NOT_FOUND_TITLE = "Synthetic not found"
    }
}

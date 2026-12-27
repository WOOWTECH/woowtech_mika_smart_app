package com.wangzan101.mika.woowbot

import android.os.Build
import android.os.SystemClock
import android.util.Log
import android.view.View
import android.view.ViewGroup
import android.webkit.WebView
import androidx.compose.ui.test.ComposeTimeoutException
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isRoot
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.printToString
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
import java.io.FileNotFoundException
import java.net.InetAddress
import java.net.ServerSocket
import java.net.URL
import java.security.KeyStore
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference

/**
 * Owner 2026-12-25: a service that cannot open shows the woowtechbot-style error page (BotServiceLoadError) instead of a
 * one-line message. This checks it in the real activity and the real WebView, against disposable websites on the emulator
 * itself (MockWebServer over HTTPS on the guest address 10.0.2.15, as BotWebLoginSyntheticDeviceTest):
 * - an address that does not answer gets the page, with the host only and the three ways on (retry, local assistant, services);
 * - a 503 gets it; Cloudflare's 503 check (cf-mitigated: challenge) and a 404 (a single-page app's deep link) do not;
 * - Retry after the service is back takes the page away and the website loads;
 * - the website's own location.reload of the same address that fails keeps the page up (review 2026-12-27, fifth round).
 *
 * The compose test clock only moves while the test synchronises through the compose rule (as BotTabletLayoutDeviceTest
 * notes). The activity's opening overlay goes from a LaunchedEffect loop that waits with delay(200), so it goes only while a
 * compose waitUntil moves the clock; a plain sleep leaves it up, and it takes the taps meant for the error page under it
 * (CI 2026-12-27: Retry was tapped on the overlay, nothing reloaded). Before a tap the test waits for the overlay to go.
 *
 * Synthetic data only, disposable emulator only (device test, runs on GitHub emulator CI). Strings come from R.string as the
 * running activity shows them, never hard-coded.
 *
 * Play port 2026-12-27 (from the direct line's e28431f94): a Play edition takes HTTPS services only (PlayTransportPolicy;
 * BotServiceRegistry.add drops the LAN HTTP opt-in and the network security config refuses cleartext), so the websites here
 * are HTTPS with the disposable fixture identity of .github/scripts/generate-play-web-fixture-tls.sh. Its CA is trusted for
 * 10.0.2.15 only, and only in a woowtechDebug built with -PsyntheticWebLoginTests; that is why this class lives in
 * androidTestWoowtech and runs in .github/workflows/play-service-error-share-device.yml (play-native-pairing-device.py
 * --suite share-error), not in that script's default list.
 * An address that does not answer is a plain HTTPS service here (never the trusted-LAN kind), so its reason is "did not
 * answer", not the LAN one; [httpLanAddressIsRefusedInThePlayEdition] checks the LAN HTTP opt-in does not exist.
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
        assertTrue("this is the Play edition's copy of the test", BuildConfig.PLAY_EDITION)
        var supported = false
        instrumentation.runOnMainSync { supported = BotServices.supportsIsolation() }
        assertTrue("real WebView must support MULTI_PROFILE", supported)
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse = respond(request)
        }
        server.useHttps(fixtureTls().socketFactory, false)
        server.start(InetAddress.getByName("0.0.0.0"), 0)
        // Through the app's own network security config (the test runs in the app's process): reachable and its CA trusted.
        val readyBy = SystemClock.elapsedRealtime() + 30_000
        var ready = false
        var lastError: Throwable? = null
        while (!ready && SystemClock.elapsedRealtime() < readyBy) {
            ready = runCatching {
                val connection = URL("https://$HOST:${server.port}/__ready").openConnection() as HttpsURLConnection
                connection.connectTimeout = 1000; connection.readTimeout = 1000
                try { connection.responseCode == 200 } finally { connection.disconnect() }
            }.onFailure { lastError = it }.getOrDefault(false)
            if (!ready) SystemClock.sleep(250)
        }
        assertTrue("synthetic HTTPS website is not reachable or not trusted from the emulator (built with " +
            "-PsyntheticWebLoginTests?): ${lastError?.javaClass?.simpleName}", ready)
    }

    /** The disposable server identity; only a CI run that generated it (generate-play-web-fixture-tls.sh) has it. */
    private fun fixtureTls(): SSLContext {
        val keyStore = KeyStore.getInstance("PKCS12")
        try {
            instrumentation.context.assets.open("woowbot/web-login-tls/server.p12").use { keyStore.load(it, FIXTURE_PASSWORD) }
        } catch (missing: FileNotFoundException) {
            throw AssertionError("woowbot/web-login-tls/server.p12 is missing: run .github/scripts/generate-play-web-fixture-tls.sh " +
                "before building (play-service-error-share-device.yml does)", missing)
        }
        val keyManagers = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm()).apply { init(keyStore, FIXTURE_PASSWORD) }
        return SSLContext.getInstance("TLS").apply { init(keyManagers.keyManagers, null, null) }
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
        // No LAN HTTP opt-in: the Play edition has none (BotServiceRegistry.add).
        val service = BotServices.registry(context).add(name, origin)
        assertFalse("a Play service is never the trusted-LAN HTTP kind", service.allowHttpLan || service.policy.insecureLan)
        assertTrue(service.origin.startsWith("https://"))
        services += service
        scenario?.close()
        errorTitle = null; overlayLabels = null
        scenario = ActivityScenario.launch(BotServiceActivity.intent(context, service.id))
    }

    private val siteOrigin get() = "https://$HOST:${server.port}"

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
        throw AssertionError("timed out waiting for the website page $title; " + diagnosis())
    }

    /**
     * The top bar's services button is there (it shows once the opening overlay has gone, on the error page too) and no
     * overlay text is left. Until then the overlay takes the taps meant for the page under it.
     */
    private fun overlayGone(): Boolean {
        val labels = overlayLabels ?: (listOf(R.string.bot_services_switch) + OVERLAY_TEXTS).map { str(it) }.also { overlayLabels = it }
        val bar = compose.onAllNodesWithContentDescription(labels.first(), substring = false)
            .fetchSemanticsNodes(atLeastOneRootRequired = false).isNotEmpty()
        return bar && labels.drop(1).none { count(it) > 0 }
    }

    /** The services button's label, then the overlay's texts, as the activity shows them; read once per launch. */
    private var overlayLabels: List<String>? = null

    /** Through compose waitUntil, which moves the test clock, so the activity's transition loop runs on. */
    private fun awaitOverlayGone(what: String) {
        try { compose.waitUntil(20_000) { overlayGone() } }
        catch (timeout: ComposeTimeoutException) { throw AssertionError("$what: the opening overlay is still up; " + diagnosis(), timeout) }
    }

    /** A request for the website's address after [before] (Retry or a reload reached the server); polled, never a fixed sleep. */
    private fun awaitRootRequestAfter(before: Int, what: String) {
        val end = SystemClock.elapsedRealtime() + 20_000
        while (rootRequests.get() <= before) {
            if (SystemClock.elapsedRealtime() >= end) {
                throw AssertionError("$what: no request for the website within 20 s (before=$before); " + diagnosis())
            }
            SystemClock.sleep(100)
        }
    }

    private fun tapRetry() =
        compose.onNode(hasText(str(R.string.bot_services_retry), substring = false) and hasClickAction()).performClick()

    /**
     * What a failed wait saw, so a CI failure tells "no request was sent" from "sent but not shown": the website's request
     * count, the error page and the overlay, and the shown WebView's address (scheme and path only, never host or port) and title.
     */
    private fun diagnosis(): String {
        val view = runCatching { currentWeb() }.getOrNull()
        var address = "-"
        var viewTitle: String? = null
        if (view != null) instrumentation.runOnMainSync {
            address = view.url?.let { url -> android.net.Uri.parse(url).let { (it.scheme ?: "?") + ":" + (it.path ?: "") } } ?: "null"
            viewTitle = view.title
        }
        val documentTitle = view?.let { v -> runCatching { js(v, "document.title") }.getOrElse { "js failed: " + it.javaClass.simpleName } }
        val error = runCatching { errorShown().toString() }.getOrElse { "unknown: " + it.javaClass.simpleName }
        val overlay = runCatching { (!overlayGone()).toString() }.getOrElse { "unknown: " + it.javaClass.simpleName }
        return "rootRequests=${rootRequests.get()} mode=${mode.get()} errorPageShown=$error overlayUp=$overlay " +
            "webViewFound=${view != null} url=$address webView.title=$viewTitle document.title=$documentTitle"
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
            // The whole unmerged tree (the collection's default depth printed the roots only), in lines under logcat's limit.
            runCatching {
                compose.onAllNodes(isRoot(), useUnmergedTree = true).printToString(maxDepth = Int.MAX_VALUE)
                    .lineSequence().chunked(40).forEach { Log.d("BotServiceErrorPage", it.joinToString("\n")) }
            }
            runCatching { Log.d("BotServiceErrorPage", "at failure: " + diagnosis()) }
            throw t
        }
    }

    @Test fun unreachableServiceShowsTheErrorPageWithTheHostOnlyAndThreeWaysOn() = evidence {
        // A guest port nobody listens on: the connection is refused, nothing answers.
        val closedPort = ServerSocket(0, 1, InetAddress.getByName("0.0.0.0")).use { it.localPort }
        open("https://$HOST:$closedPort", "Synthetic unreachable")
        awaitErrorPage()
        // The host only: no scheme, no port, no path (a pairing link's one-time code can never reach the page).
        val hostLabel = str(R.string.bot_service_error_host_label, HOST)
        assertEquals("the error page names the host", 1, count(hostLabel))
        assertFalse("the error page's host line has no port", hostLabel.contains(":$closedPort"))
        // An HTTPS service that does not answer (or, without a network, the offline reason); never a status code. Never the
        // trusted-LAN reason: the Play edition has no LAN HTTP services, a private HTTPS address is an ordinary service.
        val reasons = listOf(str(R.string.bot_service_error_unreachable), str(R.string.bot_service_error_offline))
        assertTrue("the reason for a service that does not answer", reasons.any { count(it) == 1 })
        assertEquals("no trusted-LAN reason in the Play edition", 0, count(str(R.string.bot_service_error_lan_unreachable)))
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
        // The 503 came while the opening overlay was up (the first load). The overlay goes once the activity sees the error
        // page, on its next transition round; under the compose test clock that round comes only while the clock moves.
        awaitOverlayGone("the error page is uncovered before Retry")
        holds(1_500, shown = true, what = "the 503 keeps the error page before Retry")
        val before = rootRequests.get()
        mode.set(Mode.OK)
        tapRetry()
        // First that Retry reached the server at all, then that the website shows.
        awaitRootRequestAfter(before, "Retry loads the page again")
        awaitTitle(OK_TITLE)
        compose.waitUntil(10_000) { !errorShown() }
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
        awaitOverlayGone("the error page is uncovered before Retry")
        val beforeRetry = rootRequests.get()
        mode.set(Mode.OK)
        tapRetry()
        awaitRootRequestAfter(beforeRetry, "Retry loads the page again")
        awaitTitle(OK_TITLE)
        compose.waitUntil(10_000) { !errorShown() }
    }

    /** Play edition: the trusted-LAN HTTP option does not exist, so an http:// LAN address is never saved as a service. */
    @Test fun httpLanAddressIsRefusedInThePlayEdition() {
        val before = BotServices.registry(context).state.value.services.map { it.id }.toSet()
        for (allowHttpLan in listOf(true, false)) {
            try {
                services += BotServices.registry(context).add("Synthetic HTTP", "http://$HOST:${server.port}", allowHttpLan = allowHttpLan)
                fail("an http:// LAN address was saved in the Play edition (allowHttpLan=$allowHttpLan)")
            } catch (expected: IllegalArgumentException) {
            }
        }
        assertEquals(before, BotServices.registry(context).state.value.services.map { it.id }.toSet())
    }

    private companion object {
        /** The AOSP emulator's private guest address: not host loopback and not a real service. */
        const val HOST = "10.0.2.15"
        const val OK_TITLE = "Synthetic service"
        const val UNAVAILABLE_TITLE = "Synthetic unavailable"
        const val CHALLENGE_TITLE = "Synthetic challenge"
        const val NOT_FOUND_TITLE = "Synthetic not found"
        /** generate-play-web-fixture-tls.sh's export password for the disposable identity (synthetic, not a secret). */
        val FIXTURE_PASSWORD = "synthetic-only".toCharArray()
        /** The opening overlay's texts (opening a service lands on its list; the others are reload, chat, resume). */
        val OVERLAY_TEXTS = listOf(R.string.bot_services_opening_list, R.string.bot_services_reloading,
            R.string.bot_services_opening_chat, R.string.bot_services_resuming)
    }
}

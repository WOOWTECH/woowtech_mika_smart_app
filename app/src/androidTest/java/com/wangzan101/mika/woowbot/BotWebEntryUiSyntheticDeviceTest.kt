package com.wangzan101.mika.woowbot

import android.app.Activity
import android.os.Build
import android.os.SystemClock
import android.view.View
import android.view.ViewGroup
import android.webkit.WebView
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assert
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onLast
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.runner.lifecycle.ActivityLifecycleMonitorRegistry
import androidx.test.runner.lifecycle.Stage
import com.wangzan101.mika.BuildConfig
import com.wangzan101.mika.R
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.nio.file.Files
import java.net.InetAddress
import java.net.URLEncoder
import java.security.KeyStore
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext

/** Emulator-only UI tests against a disposable HTTPS website, never a real server or pairing code. */
@RunWith(AndroidJUnit4::class)
class BotWebEntryUiSyntheticDeviceTest {
    @get:Rule val compose = createEmptyComposeRule()
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context = instrumentation.targetContext
    private val site = MockWebServer()
    private val registry by lazy { BotServices.registry(context) }
    private val store by lazy { BotNativeStore(context) }
    private val natives = mutableListOf<BotNativeConnection>()
    private val labels = mutableMapOf<Int, String>()
    private var sheet: ActivityScenario<BotServicesActivity>? = null
    private var seeded: ActivityScenario<BotServiceActivity>? = null
    private lateinit var origin: String
    private var syntheticStage: File? = null
    private lateinit var baseline: Set<String>
    private val pairGets = AtomicInteger()
    private val pairPosts = AtomicInteger()
    private val badAuthorization = AtomicBoolean()
    private val pairUsed = AtomicBoolean()
    private val pairHadOldCookie = AtomicBoolean()
    private val pairHadEmailCookie = AtomicBoolean()
    private val code = "synthetic-ui-once-4815"

    @Before fun setUp() {
        assertTrue(BuildConfig.DEBUG && BuildConfig.PLAY_EDITION && BuildConfig.WOOWTECHBOT_ENABLED)
        assertTrue("disposable emulator only", Build.HARDWARE.contains("ranchu") || Build.HARDWARE.contains("goldfish"))
        var supported = false
        instrumentation.runOnMainSync { supported = BotServices.supportsIsolation() }
        assertTrue("WebView profile isolation required", supported)
        baseline = registry.state.value.services.map { it.id }.toSet()
        PairingExchangeAudit.reset()
        site.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse = respond(request)
        }
        val keys = KeyStore.getInstance("PKCS12").apply {
            instrumentation.context.assets.open("woowbot/web-login-tls/server.p12").use { load(it, "synthetic-only".toCharArray()) }
        }
        val managers = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm()).apply { init(keys, "synthetic-only".toCharArray()) }
        val tls = SSLContext.getInstance("TLS").apply { init(managers.keyManagers, null, null) }
        site.useHttps(tls.socketFactory, false)
        site.start(InetAddress.getByName("0.0.0.0"), 0)
        origin = "https://10.0.2.15:${site.port}"
    }

    private fun html(body: String) = MockResponse().setHeader("Content-Type", "text/html; charset=utf-8").setBody(body)
    private fun redirect(identity: String) = MockResponse().setResponseCode(303).setHeader("Location", "/")
        .addHeader("Set-Cookie", "site_session=$identity; Path=/; HttpOnly; SameSite=Lax; Secure")
    private fun respond(request: RecordedRequest): MockResponse {
        if (request.getHeader("Authorization") != null) badAuthorization.set(true)
        val path = request.requestUrl?.encodedPath ?: return MockResponse().setResponseCode(400)
        val cookie = request.getHeader("Cookie").orEmpty()
        val identity = listOf("old", "email", "paired").firstOrNull { cookie.contains("site_session=$it") }
        return when {
            path == "/" && identity == null -> html("""
                <!doctype html><title>Synthetic sign in</title>
                <form id="email" method="post" action="/email"><input name="email" type="email" value="person@example.invalid">
                <button type="submit">Email</button></form>
                <form id="old" method="post" action="/old"><button type="submit">Old account</button></form>
            """.trimIndent())
            path == "/" -> html("<!doctype html><title>Synthetic workspace $identity</title><main id='workspace'>Workspace</main>")
            path == "/old" && request.method == "POST" -> redirect("old")
            path == "/email" && request.method == "POST" -> {
                if (request.body.readUtf8() == "email=person%40example.invalid") redirect("email") else MockResponse().setResponseCode(400)
            }
            path == "/pair" && request.method == "GET" -> {
                pairGets.incrementAndGet()
                if (cookie.contains("site_session=old")) pairHadOldCookie.set(true)
                if (cookie.contains("site_session=email")) pairHadEmailCookie.set(true)
                if (request.requestUrl?.encodedQuery != null) MockResponse().setResponseCode(400) else html("""
                    <!doctype html><title>Synthetic pair</title>
                    <form id="pair" method="post" action="/pair"><input id="code" name="code" type="hidden"><button type="submit">Pair</button></form>
                    <script>document.querySelector('#code').value = new URLSearchParams(location.hash.substring(1)).get('code') || '';</script>
                """.trimIndent())
            }
            path == "/pair" && request.method == "POST" -> {
                pairPosts.incrementAndGet()
                if (request.body.readUtf8() == "code=$code" && pairUsed.compareAndSet(false, true)) redirect("paired")
                else MockResponse().setResponseCode(403)
            }
            else -> MockResponse().setResponseCode(404)
        }
    }

    @After fun tearDown() {
        instrumentation.runOnMainSync {
            val monitor = ActivityLifecycleMonitorRegistry.getInstance()
            listOf(Stage.RESUMED, Stage.PAUSED, Stage.STOPPED).flatMap { monitor.getActivitiesInStage(it) }
                .filter { it.javaClass.name == "com.wangzan101.mika.woowbot.BotWebEntryActivity" || it is BotNativeActivity || it is BotServiceActivity || it is BotServicesActivity }
                .forEach { it.finish() }
        }
        runCatching { sheet?.close() }
        runCatching { seeded?.close() }
        if (::baseline.isInitialized) registry.state.value.services.filter { it.id !in baseline }.forEach { runCatching { registry.remove(it.id) } }
        syntheticStage?.delete() // This test created only a duplicate of its own synthetic entry.
        natives.forEach { runCatching { store.retire(it.id); store.forgetRetired(it.id) } }
        runCatching { site.shutdown() }
    }

    private fun findWeb(v: View): WebView? = when (v) {
        is WebView -> v
        is ViewGroup -> (0 until v.childCount).firstNotNullOfOrNull { findWeb(v.getChildAt(it)) }
        else -> null
    }
    private fun resumed(): Activity? {
        var activity: Activity? = null
        instrumentation.runOnMainSync { activity = ActivityLifecycleMonitorRegistry.getInstance().getActivitiesInStage(Stage.RESUMED).firstOrNull { it is BotServiceActivity } }
        return activity
    }
    private fun web(): WebView? {
        var view: WebView? = null
        instrumentation.runOnMainSync {
            val activity = ActivityLifecycleMonitorRegistry.getInstance().getActivitiesInStage(Stage.RESUMED).firstOrNull { it is BotServiceActivity }
            view = activity?.let { findWeb(it.window.decorView) }
        }
        return view
    }
    private fun js(view: WebView, script: String): String? {
        val done = CountDownLatch(1)
        var result: String? = null
        instrumentation.runOnMainSync { view.evaluateJavascript(script) { result = it; done.countDown() } }
        assertTrue("WebView callback timed out", done.await(15, TimeUnit.SECONDS))
        return result
    }
    private fun page(title: String): WebView {
        val end = SystemClock.elapsedRealtime() + 35_000
        while (SystemClock.elapsedRealtime() < end) {
            val view = web()
            if (view != null && js(view, "document.title") == "\"$title\"") return view
            SystemClock.sleep(250)
        }
        throw AssertionError("timed out waiting for synthetic page $title")
    }
    private fun launchSheet() {
        sheet = ActivityScenario.launch(BotServicesActivity::class.java)
        val ids = listOf(R.string.bot_services_add, R.string.bot_services_address, R.string.bot_pair_link_placeholder,
            R.string.bot_pair_link_continue, R.string.bot_native_code, R.string.bot_services_pair_confirm,
            R.string.bot_services_cancel, R.string.bot_web_pair_separate, R.string.bot_web_email_open,
            R.string.bot_web_email_new_profile, R.string.bot_web_entry_title, R.string.bot_web_native_notice,
            R.string.bot_native_recovery_review, R.string.bot_native_store_recovery, R.string.bot_native_recovery_archive,
            R.string.bot_services_scan_qr, R.string.bot_services_switch, R.string.bot_web_pair_continue,
            R.string.bot_web_pair_interrupted)
        sheet!!.onActivity { a -> ids.filter { it != R.string.bot_web_native_notice }.forEach { labels[it] = a.getString(it) }; labels[R.string.bot_web_native_notice] = a.getString(R.string.bot_web_native_notice, origin) }
        waitText(R.string.bot_services_add)
    }
    private fun label(id: Int) = labels.getValue(id)
    private fun waitText(id: Int) = compose.waitUntil(15_000) { compose.onAllNodesWithText(label(id)).fetchSemanticsNodes().isNotEmpty() }
    private fun addEntry() {
        compose.onNodeWithText(label(R.string.bot_services_add)).performScrollTo().performClick()
        waitText(R.string.bot_web_entry_title)
    }
    private fun openNative() {
        // The native row is listed before website rows and has the origin as its title.
        compose.onAllNodesWithText(origin).onFirst().performScrollTo().performClick()
        waitText(R.string.bot_web_native_notice)
    }
    private fun waitForEntryWindowFocus() {
        // Compose idleness does not wait for Android to return focus after a dialog window closes.
        compose.waitUntil(15_000) {
            var focused = false
            instrumentation.runOnMainSync {
                focused = ActivityLifecycleMonitorRegistry.getInstance().getActivitiesInStage(Stage.RESUMED)
                    .any { it.javaClass.name == "com.wangzan101.mika.woowbot.BotWebEntryActivity" && it.hasWindowFocus() }
            }
            focused
        }
    }
    private fun pastePairLink() {
        val link = "openmausbot://pair?address=" + URLEncoder.encode(origin, "UTF-8") + "&code=" + code
        waitForEntryWindowFocus()
        val field = compose.onNodeWithContentDescription(label(R.string.bot_pair_link_placeholder))
        field.performScrollTo().performClick().assertIsFocused().performTextInput(link)
        // Inspect only length; never emit the synthetic value into the test logs on failure.
        val length = field.fetchSemanticsNode().config[SemanticsProperties.EditableText].text.length
        assertTrue("Synthetic pairing input length was not accepted", length == link.length)
        compose.onNodeWithText(label(R.string.bot_pair_link_continue)).performScrollTo().assertIsEnabled().performClick()
        waitText(R.string.bot_services_pair_confirm)
    }
    private fun manualPair() {
        compose.onNodeWithContentDescription(label(R.string.bot_services_address)).performScrollTo().performTextInput(origin)
        compose.onNodeWithContentDescription(label(R.string.bot_native_code)).performScrollTo().performTextInput(code)
        compose.onNodeWithText(label(R.string.bot_web_pair_continue)).performScrollTo().performClick()
        waitText(R.string.bot_services_pair_confirm)
        compose.onNodeWithText(label(R.string.bot_web_pair_separate)).performClick()
        val view = page("Synthetic pair")
        assertEquals("\"$code\"", js(view, "document.querySelector('#code').value"))
    }
    private fun recreateCurrentService() {
        val previous = checkNotNull(resumed())
        instrumentation.runOnMainSync { previous.recreate() }
        compose.waitUntil(30_000) { resumed()?.let { it !== previous } == true }
    }
    private fun closeCurrentService() {
        resumed()?.let { current -> instrumentation.runOnMainSync { current.finish() } }
    }
    private fun reopenService(service: BotService, title: String) {
        seeded?.close()
        seeded = ActivityScenario.launch(BotServiceActivity.intent(context, service.id))
        page(title)
    }
    private fun checkNoNativeExchange() {
        assertEquals(0 to 0, PairingExchangeAudit.counts())
        assertFalse("fixture received an Authorization header", badAuthorization.get())
    }
    private fun seedOldAccount(): Pair<BotNativeConnection, BotService> {
        val native = store.add(origin, BotPairingSession("synthetic-native-bearer", "{}"))
        natives += native
        val old = registry.webForNative(native.id, origin)
        seeded = ActivityScenario.launch(BotServiceActivity.intent(context, old.id))
        val view = page("Synthetic sign in")
        js(view, "document.querySelector('#old button').click()")
        page("Synthetic workspace old")
        seeded!!.close(); seeded = null
        return native to old
    }

    private fun stageSyntheticDuplicate(): Pair<File, ByteArray> {
        val native = store.add(origin, BotPairingSession("synthetic-recovery-bearer", "{}"))
        natives += native
        val base = File(context.noBackupFilesDir, "woowbot-native-connections.enc")
        val stage = File(context.noBackupFilesDir, base.name + ".staging")
        check(!stage.exists())
        val original = base.readBytes()
        Files.copy(base.toPath(), stage.toPath())
        syntheticStage = stage
        return base to original
    }
    private fun reviewRecovery(base: File, original: ByteArray) {
        waitText(R.string.bot_native_store_recovery)
        compose.onNodeWithText(label(R.string.bot_services_scan_qr)).assertDoesNotExist()
        compose.onNodeWithContentDescription(label(R.string.bot_pair_link_placeholder)).assertDoesNotExist()
        compose.onNodeWithContentDescription(label(R.string.bot_native_code)).assertDoesNotExist()
        compose.onNodeWithText(label(R.string.bot_native_recovery_review)).performScrollTo().performClick()
        waitText(R.string.bot_native_recovery_archive)
        compose.onNodeWithText(label(R.string.bot_services_cancel)).performClick()
        assertTrue(syntheticStage!!.exists())
        assertArrayEquals(original, base.readBytes())
        checkNoNativeExchange()
    }
    @Test fun recoveryFromServicesSheetCannotOpenNativePairing() {
        val (base, original) = stageSyntheticDuplicate()
        launchSheet()
        waitText(R.string.bot_native_recovery_review)
        compose.onNodeWithText(label(R.string.bot_native_recovery_review)).performScrollTo().performClick()
        reviewRecovery(base, original)
    }
    @Test fun recoveryFromWebsiteSwitcherCannotOpenNativePairing() {
        // Obtain localized labels before opening the existing website and switcher.
        launchSheet(); sheet!!.close(); sheet = null
        val service = registry.add("Recovery fixture", origin)
        seeded = ActivityScenario.launch(BotServiceActivity.intent(context, service.id))
        page("Synthetic sign in")
        compose.waitUntil(30_000) { compose.onAllNodesWithContentDescription(label(R.string.bot_services_switch)).fetchSemanticsNodes().isNotEmpty() }
        val (base, original) = stageSyntheticDuplicate()
        compose.onNodeWithContentDescription(label(R.string.bot_services_switch)).performClick()
        waitText(R.string.bot_native_recovery_review)
        compose.onNodeWithText(label(R.string.bot_native_recovery_review)).performScrollTo().performClick()
        reviewRecovery(base, original)
    }

    @Test fun addPairCancelThenConfirmAndMaskInputs() {
        launchSheet(); addEntry()
        val password = SemanticsMatcher.keyIsDefined(SemanticsProperties.Password)
        compose.onNodeWithContentDescription(label(R.string.bot_services_address)).assert(!password)
        compose.onNodeWithContentDescription(label(R.string.bot_pair_link_placeholder)).performScrollTo().assert(password)
        compose.onNodeWithContentDescription(label(R.string.bot_native_code)).performScrollTo().assert(password)
        // Repeated cancellation exercises the actual dialog/window focus transition without sending a code.
        repeat(5) {
            pastePairLink()
            compose.onAllNodesWithText(label(R.string.bot_services_cancel)).onLast().performClick()
            compose.waitUntil(15_000) { compose.onAllNodesWithText(label(R.string.bot_services_pair_confirm)).fetchSemanticsNodes().isEmpty() }
            waitForEntryWindowFocus()
            val field = compose.onNodeWithContentDescription(label(R.string.bot_pair_link_placeholder))
            val length = field.fetchSemanticsNode().config[SemanticsProperties.EditableText].text.length
            assertTrue("Cancelled pairing input was not cleared", length == 0)
            assertEquals(0, pairGets.get()); assertEquals(0, pairPosts.get())
            assertEquals(baseline, registry.state.value.services.map { it.id }.toSet())
        }
        pastePairLink()
        compose.onNodeWithText(label(R.string.bot_web_pair_separate)).performClick()
        val view = page("Synthetic pair")
        assertEquals("\"$code\"", js(view, "document.querySelector('#code').value"))
        js(view, "document.querySelector('#pair button').click()")
        page("Synthetic workspace paired")
        assertEquals(1, pairGets.get()); assertEquals(1, pairPosts.get())
        checkNoNativeExchange()
    }

    @Test fun addEmailOpensWebsiteAndWebsiteHandlesSignIn() {
        launchSheet(); addEntry()
        compose.onNodeWithContentDescription(label(R.string.bot_services_address)).performScrollTo().performTextInput(origin)
        compose.onNodeWithText(label(R.string.bot_web_email_open)).performScrollTo().performClick()
        val view = page("Synthetic sign in")
        js(view, "document.querySelector('#email button').click()")
        page("Synthetic workspace email")
        assertEquals(0, pairGets.get()); assertEquals(0, pairPosts.get())
        checkNoNativeExchange()
    }

    @Test fun confirmPairInExplicitExistingProfileDoesNotCrossAccounts() {
        val (native, old) = seedOldAccount()
        val other = registry.add("Synthetic second account", origin)
        seeded = ActivityScenario.launch(BotServiceActivity.intent(context, other.id))
        val otherSignIn = page("Synthetic sign in")
        js(otherSignIn, "document.querySelector('#email button').click()")
        page("Synthetic workspace email")
        seeded!!.close(); seeded = null
        val beforeIds = registry.state.value.services.map { it.id }.toSet()
        launchSheet(); openNative(); pastePairLink()
        // The same label is also visible behind the dialog; select its dialog occurrence.
        compose.onAllNodesWithText(old.id.takeLast(8) + " · " + old.name).onLast().performClick()
        val pairView = page("Synthetic pair")
        assertEquals("\"$code\"", js(pairView, "document.querySelector('#code').value"))
        assertTrue("pair page did not use explicitly chosen old account", pairHadOldCookie.get())
        assertFalse("pair page used the other account", pairHadEmailCookie.get())
        assertEquals(beforeIds, registry.state.value.services.map { it.id }.toSet())
        assertEquals(old, registry.find(old.id)); assertEquals(other, registry.find(other.id))
        assertEquals(native, store.all().single { it.id == native.id })
        // Do not submit the pairing form: both existing accounts must stay intact.
        closeCurrentService()
        reopenService(old, "Synthetic workspace old")
        reopenService(other, "Synthetic workspace email")
        assertEquals(1, pairGets.get()); assertEquals(0, pairPosts.get())
        checkNoNativeExchange()
    }

    @Test fun manualCodeSubmittedByWebsiteIsNotReplayedAfterRecreation() {
        launchSheet(); addEntry(); manualPair()
        val view = checkNotNull(web())
        js(view, "document.querySelector('#pair button').click()")
        page("Synthetic workspace paired")
        assertEquals(1, pairGets.get()); assertEquals(1, pairPosts.get())
        recreateCurrentService()
        page("Synthetic workspace paired")
        compose.waitForIdle()
        assertEquals(1, pairGets.get()); assertEquals(1, pairPosts.get())
        checkNoNativeExchange()
    }

    @Test fun manualCodeInProgressIsNotReplayedOnRecreation() {
        launchSheet(); addEntry(); manualPair()
        assertEquals(1, pairGets.get()); assertEquals(0, pairPosts.get())
        recreateCurrentService()
        page("Synthetic sign in")
        waitText(R.string.bot_web_pair_interrupted)
        compose.waitForIdle()
        assertEquals(1, pairGets.get()); assertEquals(0, pairPosts.get())
        checkNoNativeExchange()
    }

    @Test fun nativeEmailChoiceCreatesANewIndependentWebsiteProfile() {
        val (native, old) = seedOldAccount()
        val beforeIds = registry.state.value.services.map { it.id }.toSet()
        launchSheet(); openNative()
        compose.onNodeWithText(label(R.string.bot_web_email_new_profile)).performScrollTo().performClick()
        val view = page("Synthetic sign in")
        val added = registry.state.value.services.single { it.id !in beforeIds }
        assertNotEquals(old.id, added.id); assertNotEquals(old.profileId, added.profileId)
        assertEquals(old, registry.find(old.id)); assertEquals(native, store.all().single { it.id == native.id })
        js(view, "document.querySelector('#email button').click()")
        page("Synthetic workspace email")
        closeCurrentService()
        reopenService(old, "Synthetic workspace old")
        reopenService(added, "Synthetic workspace email")
        assertEquals(old, registry.find(old.id)); assertEquals(native, store.all().single { it.id == native.id })
        assertEquals(0, pairGets.get()); assertEquals(0, pairPosts.get())
        checkNoNativeExchange()
    }

    @Test fun nativeCounterpartNewPairProfileAndExistingAccountRemainDistinct() {
        val (native, old) = seedOldAccount()
        launchSheet(); openNative(); pastePairLink()
        compose.onNodeWithText(label(R.string.bot_web_pair_separate)).performClick()
        val view = page("Synthetic pair")
        val newService = registry.state.value.services.single { it.id != old.id && it.id !in baseline }
        assertNotEquals(old.profileId, newService.profileId)
        assertEquals(old, registry.find(old.id)); assertEquals(native, store.all().single { it.id == native.id })
        assertEquals("\"$code\"", js(view, "document.querySelector('#code').value"))
        js(view, "document.querySelector('#pair button').click()")
        page("Synthetic workspace paired")
        resumed()?.let { current -> instrumentation.runOnMainSync { current.finish() } }
        // Return through the native row and explicitly select the pre-existing website account.
        sheet?.close(); sheet = null
        launchSheet(); openNative()
        compose.onNodeWithText(old.id.takeLast(8) + " · " + old.name).performScrollTo().performClick()
        page("Synthetic workspace old")
        assertEquals(old, registry.find(old.id)); assertEquals(native, store.all().single { it.id == native.id })
        assertEquals(1, pairGets.get()); assertEquals(1, pairPosts.get())
        checkNoNativeExchange()
    }
}

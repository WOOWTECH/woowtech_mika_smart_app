package com.wangzan101.mika.woowbot

import android.accessibilityservice.AccessibilityService
import android.content.Intent
import android.graphics.Rect
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.view.accessibility.AccessibilityNodeInfo
import android.webkit.WebResourceResponse
import android.webkit.WebView
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.R
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.ByteArrayInputStream
import java.security.MessageDigest

/** Four independent ACTION_CLICK experiments on one shared asset, never a focus fallback. */
@RunWith(AndroidJUnit4::class)
class BotWebFocusHostControlDeviceTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context = instrumentation.targetContext
    private val testContext = instrumentation.context
    private val prefix = "FOCUS_PROBE:"
    private val origin = "https://web-entry-fixture.invalid"
    private var scenario: ActivityScenario<BotServiceActivity>? = null
    private var service: BotService? = null
    private var controlStarted = false
    private lateinit var fixture: ByteArray

    @Before fun setUp() {
        instrumentation.uiAutomation
        fixture = testContext.assets.open("web-focus-control/fixture.html").use { it.readBytes() }
    }

    @After fun tearDown() {
        scenario?.close()
        BotServiceActivity.debugWebFixture = null
        service?.let { runCatching { BotServices.registry(context).remove(it.id) } }
        if (controlStarted) {
            // The first Back can dismiss the IME; a second closes the plain test activity.
            instrumentation.uiAutomation.performGlobalAction(AccessibilityService.GLOBAL_ACTION_BACK)
            SystemClock.sleep(300)
            if (instrumentation.uiAutomation.rootInActiveWindow?.packageName?.toString() == testContext.packageName) {
                instrumentation.uiAutomation.performGlobalAction(AccessibilityService.GLOBAL_ACTION_BACK)
            }
        }
    }

    private fun waitFor(message: String, condition: () -> Boolean) {
        val until = SystemClock.elapsedRealtime() + 35_000
        while (SystemClock.elapsedRealtime() < until) {
            if (condition()) return
            SystemClock.sleep(200)
        }
        throw AssertionError(message)
    }

    private fun findNode(root: AccessibilityNodeInfo?, matches: (AccessibilityNodeInfo) -> Boolean): AccessibilityNodeInfo? {
        if (root == null) return null
        if (matches(root)) return root
        for (i in 0 until root.childCount) findNode(root.getChild(i), matches)?.let { return it }
        return null
    }
    private fun root() = instrumentation.uiAutomation.rootInActiveWindow
    private fun editable(label: String) = findNode(root()) {
        it.isEditable && (it.text?.toString() == label || it.contentDescription?.toString() == label || it.hintText?.toString() == label)
    }
    private fun named(label: String) = findNode(root()) {
        it.text?.toString() == label || it.contentDescription?.toString() == label
    }
    private fun probe(): JSONObject? {
        val n = findNode(root()) {
            it.text?.toString()?.startsWith(prefix) == true || it.contentDescription?.toString()?.startsWith(prefix) == true
        } ?: return null
        val value = listOfNotNull(n.text?.toString(), n.contentDescription?.toString()).first { it.startsWith(prefix) }
        return runCatching { JSONObject(value.removePrefix(prefix)) }.getOrNull()
    }
    private fun state(label: String): JSONObject {
        val element = editable(label)
        val web = findNode(root()) { it.className?.toString() == "android.webkit.WebView" }
        val bounds = Rect()
        element?.getBoundsInScreen(bounds)
        return JSONObject().put("rootPackage", root()?.packageName?.toString())
            .put("nodePresent", element != null).put("nodeVisible", element?.isVisibleToUser)
            .put("nodeFocused", element?.isFocused).put("nodeClickable", element?.isClickable)
            .put("nodeBounds", bounds.toShortString()).put("nodeActions", element?.actionList?.toString())
            .put("webViewNodePresent", web != null).put("webViewNodeFocused", web?.isFocused)
            .put("webViewNodeVisible", web?.isVisibleToUser)
            .put("dom", probe() ?: JSONObject.NULL)
    }
    private fun launchProduct() {
        var supported = false
        instrumentation.runOnMainSync { supported = BotServices.supportsIsolation() }
        assertTrue("product WebView MULTI_PROFILE is required", supported)
        BotServiceActivity.debugWebFixture = { WebResourceResponse("text/html", "UTF-8", ByteArrayInputStream(fixture)) }
        val created = BotServices.registry(context).add("Focus host comparison", origin)
        service = created
        scenario = ActivityScenario.launch(BotServiceActivity.intent(context, created.id))
        val switch = context.getString(R.string.bot_services_switch)
        waitFor("product host did not reveal website") { named(switch)?.isVisibleToUser == true }
    }
    private fun launchVanilla() {
        val intent = Intent().setClassName(testContext.packageName, VanillaWebFocusControlActivity::class.java.name)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        testContext.startActivity(intent)
        controlStarted = true
    }
    private fun compare(host: String, label: String, id: String) {
        if (host == "product") launchProduct() else launchVanilla()
        val expectedPackage = if (host == "product") context.packageName else testContext.packageName
        waitFor("$host fixture or visible editable node did not appear") {
            root()?.packageName?.toString() == expectedPackage && editable(label)?.isVisibleToUser == true && probe() != null
        }
        val before = state(label)
        val beforeDom = before.getJSONObject("dom")
        assertNotEquals("target was already active: $before", id, beforeDom.optString("active"))
        assertEquals("initial DOM trace is not empty: $before", 0, beforeDom.getJSONArray("trace").length())
        val element = editable(label) ?: throw AssertionError("editable node vanished: $before")
        val accepted = element.performAction(AccessibilityNodeInfo.ACTION_CLICK)
        val until = SystemClock.elapsedRealtime() + 8_000
        var after = state(label)
        fun focused(s: JSONObject) = s.optJSONObject("dom")?.optString("active") == id
        while (SystemClock.elapsedRealtime() < until && !focused(after)) {
            SystemClock.sleep(200)
            after = state(label)
        }
        val provider = WebView.getCurrentWebViewPackage()
        val hash = MessageDigest.getInstance("SHA-256").digest(fixture).joinToString("") { "%02x".format(it.toInt() and 0xff) }
        val observation = JSONObject().put("host", host).put("field", id).put("action", "ACTION_CLICK")
            .put("accepted", accepted).put("api", Build.VERSION.SDK_INT)
            .put("webviewPackage", provider?.packageName).put("webviewVersion", provider?.versionName)
            .put("fixtureSha256", hash).put("before", before).put("after", after)
        instrumentation.sendStatus(2, Bundle().apply { putString("host_control_observation", observation.toString()) })
        assertTrue("accessibility action rejected: $observation", accepted)
        assertTrue("editable did not receive DOM focus: $observation", focused(after))
        val trace = after.getJSONObject("dom").getJSONArray("trace")
        assertTrue("target focusin missing: $observation", (0 until trace.length()).any {
            trace.getJSONObject(it).optString("type") == "focusin" && trace.getJSONObject(it).optString("id") == id
        })
    }

    @Test fun productTextareaActionClick() = compare("product", "訊息輸入", "composer")
    @Test fun productEditorActionClick() = compare("product", "富文字輸入", "editor")
    @Test fun vanillaTextareaActionClick() = compare("vanilla", "訊息輸入", "composer")
    @Test fun vanillaEditorActionClick() = compare("vanilla", "富文字輸入", "editor")
}

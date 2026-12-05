package com.wangzan101.mika.woowbot

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.AccessibilityServiceInfo
import android.content.Intent
import android.graphics.Rect
import android.os.Build
import android.os.Bundle
import android.os.Parcel
import android.os.SystemClock
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityManager
import android.view.accessibility.AccessibilityNodeInfo
import android.webkit.WebResourceResponse
import android.webkit.WebView
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.R
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.ByteArrayInputStream
import java.security.MessageDigest

/** Independent ACTION_CLICK experiments on one shared asset, never a test-side focus fallback. */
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
    private var originalServiceInfo: AccessibilityServiceInfo? = null

    @Before fun setUp() {
        val automation = instrumentation.uiAutomation
        originalServiceInfo = copyServiceInfo(automation.serviceInfo)
        val serviceInfo = automation.serviceInfo
        serviceInfo.flags = serviceInfo.flags or AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS
        automation.serviceInfo = serviceInfo
        fixture = testContext.assets.open("web-focus-control/fixture.html").use { it.readBytes() }
    }

    @After fun tearDown() {
        try {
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
        } finally {
            originalServiceInfo?.let { instrumentation.uiAutomation.serviceInfo = it }
        }
    }

    private fun copyServiceInfo(info: AccessibilityServiceInfo): AccessibilityServiceInfo {
        val parcel = Parcel.obtain()
        return try {
            info.writeToParcel(parcel, 0)
            parcel.setDataPosition(0)
            AccessibilityServiceInfo.CREATOR.createFromParcel(parcel)
        } finally { parcel.recycle() }
    }

    private fun serviceState(): JSONObject {
        fun describe(info: AccessibilityServiceInfo) = JSONObject()
            .put("id", info.id).put("eventTypes", info.eventTypes).put("feedbackType", info.feedbackType)
            .put("flags", info.flags).put("capabilities", info.capabilities)
        val manager = context.getSystemService(AccessibilityManager::class.java)
        val enabled = JSONArray()
        manager.getEnabledAccessibilityServiceList(AccessibilityServiceInfo.FEEDBACK_ALL_MASK)
            .forEach { enabled.put(describe(it)) }
        return JSONObject().put("uiAutomation", describe(instrumentation.uiAutomation.serviceInfo))
            .put("managerEnabled", manager.isEnabled).put("touchExploration", manager.isTouchExplorationEnabled)
            .put("enabledServicesVisibleToApp", enabled)
    }

    private fun configureScreenReaderLike() {
        // Public UiAutomation configuration, not TalkBack. Chromium 133 classifies screen
        // readers by selected/scrolled/announcement events, not spoken feedback alone.
        // Do not request touch exploration: that changes gesture interpretation and requires
        // a separately declared capability. See the pinned primary sources in the diagnosis.
        val info = copyServiceInfo(instrumentation.uiAutomation.serviceInfo)
        info.eventTypes = AccessibilityEvent.TYPES_ALL_MASK
        info.feedbackType = AccessibilityServiceInfo.FEEDBACK_SPOKEN
        info.flags = info.flags or AccessibilityServiceInfo.FLAG_INCLUDE_NOT_IMPORTANT_VIEWS or
            AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS
        instrumentation.uiAutomation.serviceInfo = info
        val readback = instrumentation.uiAutomation.serviceInfo
        assertEquals("UiAutomation event configuration was not applied", info.eventTypes, readback.eventTypes)
        assertEquals("UiAutomation spoken feedback was not applied", info.feedbackType, readback.feedbackType)
        assertEquals("UiAutomation flags were not applied", info.flags, readback.flags)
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
    private fun editable(label: String, tree: AccessibilityNodeInfo? = root()) = findNode(tree) {
        it.isEditable && (it.text?.toString() == label || it.contentDescription?.toString() == label || it.hintText?.toString() == label)
    }
    private fun named(label: String) = findNode(root()) {
        it.text?.toString() == label || it.contentDescription?.toString() == label
    }
    private fun probe(tree: AccessibilityNodeInfo? = root()): JSONObject? {
        val n = findNode(tree) {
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
            // Clear only this test activity's dedicated task so each control starts fresh.
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
        testContext.startActivity(intent)
        controlStarted = true
    }

    private fun diagnosticTree(tree: AccessibilityNodeInfo?): JSONArray {
        val nodes = JSONArray()
        fun marker(value: CharSequence?): String? {
            val text = value?.toString() ?: return null
            return when {
                text == "訊息輸入" || text == "富文字輸入" -> text
                text.startsWith(prefix) -> text.take(1000) // Synthetic fixture data only.
                else -> "<redacted:${text.length}>"
            }
        }
        fun visit(node: AccessibilityNodeInfo?, depth: Int) {
            if (node == null || depth > 10 || nodes.length() >= 120) return
            val bounds = Rect()
            node.getBoundsInScreen(bounds)
            nodes.put(JSONObject().put("depth", depth).put("class", node.className?.toString())
                .put("package", node.packageName?.toString()).put("visible", node.isVisibleToUser)
                .put("editable", node.isEditable).put("focused", node.isFocused).put("bounds", bounds.toShortString())
                .put("text", marker(node.text)).put("description", marker(node.contentDescription))
                .put("hint", marker(node.hintText)).put("children", node.childCount))
            for (i in 0 until node.childCount) visit(node.getChild(i), depth + 1)
        }
        visit(tree, 0)
        return nodes
    }

    private fun waitForFixture(host: String, label: String, expectedPackage: String) {
        val started = SystemClock.elapsedRealtime()
        val history = JSONArray()
        var previous = ""
        while (SystemClock.elapsedRealtime() - started < 35_000) {
            // All three readiness predicates must describe the same accessibility snapshot.
            val tree = root()
            val field = editable(label, tree)
            val dom = probe(tree)
            val current = JSONObject().put("rootPackage", tree?.packageName?.toString() ?: "<none>")
                .put("rootClass", tree?.className?.toString() ?: "<none>")
                .put("fieldPresent", field != null).put("fieldVisible", field?.isVisibleToUser ?: false)
                .put("probePresent", dom != null)
            val signature = current.toString()
            if (signature != previous && history.length() < 30) {
                history.put(current.put("elapsedMs", SystemClock.elapsedRealtime() - started))
                previous = signature
            }
            if (tree?.packageName?.toString() == expectedPackage && field?.isVisibleToUser == true && dom != null) return
            SystemClock.sleep(200)
        }
        val windows = JSONArray()
        runCatching {
            instrumentation.uiAutomation.windows.forEach { window ->
                windows.put(JSONObject().put("id", window.id).put("type", window.type).put("active", window.isActive)
                    .put("focused", window.isFocused).put("package", window.root?.packageName?.toString()))
            }
        }.onFailure { windows.put("unavailable: ${it.javaClass.simpleName}") }
        val diagnostic = JSONObject().put("host", host).put("label", label).put("expectedPackage", expectedPackage)
            .put("history", history).put("windows", windows).put("tree", diagnosticTree(root()))
        instrumentation.sendStatus(2, Bundle().apply { putString("host_control_readiness_timeout", diagnostic.toString()) })
        throw AssertionError("$host fixture or visible editable node did not appear: $diagnostic")
    }

    private fun compare(host: String, label: String, id: String, screenReaderLike: Boolean = false) {
        val beforeMode = serviceState()
        if (screenReaderLike) configureScreenReaderLike()
        val mode = if (screenReaderLike) "screen-reader-like-ui-automation" else "default-ui-automation"
        instrumentation.sendStatus(2, Bundle().apply {
            putString("host_control_service_configuration", JSONObject().put("mode", mode)
                .put("before", beforeMode).put("configured", serviceState()).toString())
        })
        if (host == "product") launchProduct() else launchVanilla()
        val expectedPackage = if (host == "product") context.packageName else testContext.packageName
        waitForFixture(host, label, expectedPackage)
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
            .put("serviceMode", mode).put("serviceState", serviceState())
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
    internal fun screenReaderLikeVanilla(label: String, id: String) = compare("vanilla", label, id, true)
}

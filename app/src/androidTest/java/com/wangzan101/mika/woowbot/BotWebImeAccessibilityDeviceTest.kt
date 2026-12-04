package com.wangzan101.mika.woowbot

import android.graphics.Rect
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.content.ComponentName
import android.provider.Settings
import android.view.InputDevice
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.accessibility.AccessibilityNodeInfo
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputMethodManager
import android.webkit.WebResourceResponse
import android.webkit.WebView
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.R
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

/** Product website host, real WebView, and a disposable local document; no live website. */
@RunWith(AndroidJUnit4::class)
class BotWebImeAccessibilityDeviceTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    internal var automationFlags: Int = 0 // Historical tests retain default suppression.
    internal var expectedWebViewClass: Class<out WebView> = BotAccessibleWebView::class.java
    internal var usePlatformWebViewForFixture: Boolean = false
    internal var readinessFailureProbe: ((android.app.UiAutomation, WebView?, String) -> Unit)? = null
    // Only isolated lifecycle diagnostics may borrow an outer-owned synthetic entry.
    internal var borrowedSyntheticServiceIdForLifecycle: String? = null
    private var borrowedServiceAtSetup: BotService? = null
    private val automation get() = instrumentation.getUiAutomation(automationFlags)
    private val context = instrumentation.targetContext
    private val services = mutableListOf<BotService>()
    private var scenario: ActivityScenario<BotServiceActivity>? = null
    private val failedEditableDomChildProbe = FailedEditableDomChildProbe()
    private companion object {
        // Process-wide: an unreturned shell Binder call must not accumulate workers
        // when JUnit creates a new fixture for the following method.
        val imeProbeInFlight = java.util.concurrent.atomic.AtomicBoolean(false)
    }
    private val page = """<!doctype html><html lang="zh-Hant"><head>
        <meta name="viewport" content="width=device-width,initial-scale=1"><title>輸入測試</title></head><body>
        <label for="composer">訊息輸入</label><textarea id="composer" rows="3"></textarea>
        <div id="editor" role="textbox" contenteditable="true" aria-label="富文字輸入" style="min-height:48px;border:1px solid black"></div>
        <button id="send" disabled>傳送訊息</button><div id="status" role="status" aria-live="polite">尚未傳送</div>
        <button id="plainButton">控制按鈕</button>
        <script>
        window.events=[]; window.focusTrace=[]; window.submitCount=0; window.buttonCount=0;
        const composer=document.querySelector('#composer');
        for (const type of ['pointerdown','click','focusin','focusout'])
          document.addEventListener(type, e => window.focusTrace.push({type:type,id:e.target.id || e.target.tagName}), true);
        for (const element of [composer, document.querySelector('#editor')]) {
          for (const type of ['compositionstart','compositionupdate','compositionend','input'])
            element.addEventListener(type, e => { window.events.push({id:element.id,type:type,composing:!!e.isComposing});
              document.querySelector('#send').disabled = !composer.value; });
        }
        document.querySelector('#send').addEventListener('click', () => {
          window.submitCount++;
          document.querySelector('#status').textContent='已傳送：'+composer.value;
        });
        document.querySelector('#plainButton').addEventListener('click', () => window.buttonCount++);
        </script></body></html>""".trimIndent()

    @Before fun setUp() {
        // Explicit opt-in for the separate same-host control; ordinary cases keep the product host.
        BotServiceActivity.debugUsePlatformWebViewForFixture = usePlatformWebViewForFixture
        // Connect UiAutomation before WebView creation so Chromium enables its accessibility tree.
        automation
        var supported = false
        instrumentation.runOnMainSync { supported = BotServices.supportsIsolation() }
        assertTrue("MULTI_PROFILE is required", supported)
        BotServiceActivity.debugWebFixture = { WebResourceResponse("text/html", "UTF-8", ByteArrayInputStream(page.toByteArray(Charsets.UTF_8))) }
        val registry = BotServices.registry(context)
        val borrowed = borrowedSyntheticServiceIdForLifecycle?.let { id ->
            val args = InstrumentationRegistry.getArguments()
            check(com.wangzan101.mika.BuildConfig.DEBUG && android.os.Build.VERSION.SDK_INT == 35 &&
                android.os.Build.HARDWARE in setOf("ranchu", "goldfish"))
            check(context.packageName == "io.woowtech.agent.pocomediaqa" &&
                args.getString("enableHostLifecycleDiagnostic") == "true" &&
                args.getString("enableReaderLikeService") == "true" &&
                args.getString("expectedProductWebView") == "preserving" &&
                args.getString("class") in setOf(
                    BotWebHostLifecycleDeviceTest::class.java.name + "#textareaActionFocusAfterTwelveSameProfileHosts",
                    BotWebHostLifecycleDeviceTest::class.java.name + "#textareaActionFocusAfterTwelveNativeHosts",
                    BotWebHostLifecycleDeviceTest::class.java.name + "#textareaAfterTwelveHostsWithNativeFocusSham",
                    BotWebHostLifecycleDeviceTest::class.java.name + "#textareaAfterTwelveHostsWithNativeFocusRequest",
                    BotWebHostLifecycleDeviceTest::class.java.name + "#textareaAfterTwelveHostsWithTitleSham",
                    BotWebHostLifecycleDeviceTest::class.java.name + "#textareaAfterTwelveHostsWithTitleUpdate"))
            check(automationFlags == ReaderLikeServiceFixture.AUTOMATION_FLAGS &&
                expectedWebViewClass == BotInputPreservingWebView::class.java && !usePlatformWebViewForFixture)
            checkNotNull(registry.find(id)).also { service ->
                check(service.enabled && service.name == "IME fixture" &&
                    service.origin == "https://web-entry-fixture.invalid" && !service.allowHttpLan &&
                    service.nativeConnectionId == null && service.profileName !in registry.state.value.retiredProfiles)
                borrowedServiceAtSetup = service // Snapshot ownership before launching; never infer it at cleanup.
            }
        }
        services += borrowed ?: registry.add("IME fixture", "https://web-entry-fixture.invalid")
        scenario = ActivityScenario.launch(BotServiceActivity.intent(context, services.single().id))
        waitFor("website did not load") { web()?.let { jsString(it, "document.title") == "輸入測試" } == true }
        // Editable virtual nodes can appear behind the host's startup overlay. The native
        // switch button is only composed after the fixture has actually been revealed.
        val switchLabel = context.getString(R.string.bot_services_switch)
        waitFor("host did not reveal the website") {
            node(switchLabel)?.isVisibleToUser == true && webReady()
        }
    }

    @After fun tearDown() {
        var primary: Throwable? = null
        fun attempt(action: () -> Unit) {
            try { action() } catch (failure: Throwable) {
                val original = primary
                if (original == null) primary = failure
                else if (original !== failure) original.addSuppressed(failure)
            }
        }
        // Preserve close's original exception while still attempting every later cleanup.
        attempt { scenario?.close() }
        attempt { BotServiceActivity.debugUsePlatformWebViewForFixture = false }
        attempt { BotServiceActivity.debugWebFixture = null }
        services.forEach { service ->
            if (service.id == borrowedServiceAtSetup?.id) {
                attempt { assertEquals("borrowed fixture entry changed during cycle",
                    borrowedServiceAtSetup, BotServices.registry(context).find(service.id)) }
            } else {
                attempt { BotServices.registry(context).remove(service.id) }
                attempt {
                    // Registry absence does not prove deletion of the retired WebView profile.
                    assertNull("fixture registry entry retained after cleanup",
                        BotServices.registry(context).find(service.id))
                }
            }
        }
        borrowedSyntheticServiceIdForLifecycle = null
        borrowedServiceAtSetup = null
        primary?.let { throw it }
    }

    private fun waitFor(message: String, condition: () -> Boolean) {
        val deadline = SystemClock.elapsedRealtime() + 35_000
        while (SystemClock.elapsedRealtime() < deadline) {
            if (condition()) return
            SystemClock.sleep(200)
        }
        throw AssertionError(message)
    }

    private fun findWeb(view: View): WebView? = when (view) {
        is WebView -> view
        is ViewGroup -> (0 until view.childCount).firstNotNullOfOrNull { findWeb(view.getChildAt(it)) }
        else -> null
    }
    private fun web(): WebView? {
        var result: WebView? = null
        scenario?.onActivity { result = findWeb(it.window.decorView) }
        return result
    }
    private fun webReady(): Boolean {
        var ready = false
        scenario?.onActivity { activity ->
            val view = findWeb(activity.window.decorView)
            ready = view != null && view.isAttachedToWindow && view.isShown && view.hasWindowFocus() &&
                view.width > 0 && view.height > 0
        }
        return ready
    }
    private fun js(view: WebView, script: String): String? {
        val done = CountDownLatch(1)
        var result: String? = null
        instrumentation.runOnMainSync { view.evaluateJavascript(script) { result = it; done.countDown() } }
        assertTrue("JavaScript callback timed out", done.await(15, TimeUnit.SECONDS))
        return result
    }
    private fun jsString(view: WebView, script: String): String? =
        js(view, script)?.let { JSONTokener(it).nextValue() as? String }
    private fun findNode(root: AccessibilityNodeInfo?, label: String, editable: Boolean): AccessibilityNodeInfo? {
        if (root == null) return null
        if ((!editable || root.isEditable) && WebFocusNodeLabels.matches(root, label)) return root
        for (i in 0 until root.childCount) findNode(root.getChild(i), label, editable)?.let { return it }
        return null
    }
    private fun node(label: String, editable: Boolean = false) = findNode(automation.rootInActiveWindow, label, editable)

    private fun focusDiagnostics(view: WebView, label: String): String {
        var nativeState = "unavailable"
        instrumentation.runOnMainSync {
            val visible = Rect()
            val globalVisible = view.getGlobalVisibleRect(visible)
            nativeState = "attached=${view.isAttachedToWindow},shown=${view.isShown}," +
                "windowFocus=${view.hasWindowFocus()},viewFocus=${view.hasFocus()}," +
                "visible=$globalVisible:$visible,size=${view.width}x${view.height}"
        }
        val field = node(label, editable = true)
        val bounds = Rect()
        field?.getBoundsInScreen(bounds)
        val nodeState = "present=${field != null},visible=${field?.isVisibleToUser}," +
            "focused=${field?.isFocused},clickable=${field?.isClickable},bounds=$bounds,actions=${field?.actionList}"
        val dom = js(view, "JSON.stringify({active:document.activeElement && (document.activeElement.id || document.activeElement.tagName)," +
            "hasFocus:document.hasFocus(),visibility:document.visibilityState,trace:window.focusTrace})")
        return "native=[$nativeState], node=[$nodeState], dom=$dom"
    }

    private fun awaitEditable(label: String) {
        try {
            waitFor("visible editable node $label or focused host window missing") {
                webReady() && node(label, editable = true)?.isVisibleToUser == true
            }
        } catch (failure: AssertionError) {
            readinessFailureProbe?.let { probe ->
                // Independent fixed-count diagnostic: retain the original timeout and skip
                // the legacy cache/Assist/structural probes in this explicit cohort only.
                try { probe(automation, web(), label) } catch (diagnostic: Throwable) {
                    failure.addSuppressed(diagnostic)
                }
                throw failure
            }
            var failedWeb: WebView? = null
            val observation = JSONObject().put("label", label)
                .put("state", runCatching { web()?.also { failedWeb = it }?.let { focusDiagnostics(it, label) } }.getOrElse { it.toString() })
                .put("tree", runCatching { WebFocusTreeDiagnostics.afterFailure(automation, web()) }.getOrElse { it.toString() })
            instrumentation.sendStatus(2, Bundle().apply { putString("editable_readiness_failure", observation.toString()) })
            // Opt-in mutation only AFTER the original timeout and all existing observations.
            // Its receipt cannot repair, retry, or replace the original failed assertion.
            runCatching { failedEditableDomChildProbe.recordAfterFailure(automation, failedWeb, label) }
            throw AssertionError("${failure.message}; $observation", failure)
        }
    }

    /** Independent positive control for the failure-only Assist probe, never an input fallback. */
    internal fun assertSyntheticAssistSnapshot() {
        awaitEditable("訊息輸入")
        val observation = WebFocusTreeDiagnostics.collectSyntheticAssist(web()!!)
        instrumentation.sendStatus(2, Bundle().apply {
            putString("synthetic_assist_positive_control", observation.toString())
        })
        assertEquals("Assist did not complete: $observation", "completed", observation.getString("status"))
        val snapshot = observation.getJSONObject("snapshot")
        assertTrue("Assist callbacks did not finish: $observation", snapshot.getBoolean("completed"))
        assertEquals("Assist has pending callbacks", 0, snapshot.getInt("pendingAsync"))
        assertFalse("Assist exceeded the diagnostic bound", snapshot.getBoolean("truncated"))
        assertTrue("Assist has no virtual children: $observation", snapshot.getInt("nodeCount") > 1)
        val controls = snapshot.getJSONObject("controls")
        assertTrue("Assist omitted the two editable controls: $observation", controls.getInt("editable") >= 2)
        assertTrue("Assist omitted the two buttons: $observation", controls.getInt("button") >= 2)
        // Observe retained Chromium service-state logs only after the independent Assist
        // assertions. Unknown/missing logs are not an assertion pass or renderer-mode proof.
        val serviceState = WebFocusTreeDiagnostics.collectChromiumServiceState(web())
        instrumentation.sendStatus(2, Bundle().apply {
            putString("synthetic_chromium_service_state", serviceState.toString())
        })
        val reader = ReaderLikeRootProbe.collect(web()!!)
        instrumentation.sendStatus(2, Bundle().apply {
            putString("synthetic_bound_reader_control", reader.toString())
        })
        assertEquals("Bound reader did not return a complete root: $reader", "observed", reader.getString("status"))
        assertFalse("Bound reader was truncated: $reader", reader.getBoolean("truncated"))
        assertTrue("Bound reader omitted WebView editables: $reader", reader.getInt("webEditables") >= 2)
        assertTrue("Bound reader omitted WebView buttons: $reader", reader.getInt("webButtons") >= 2)
    }

    private fun focusField(label: String, id: String, touch: Boolean): WebView {
        awaitEditable(label)
        val view = web()!!
        val field = node(label, editable = true)!!
        // Independent touch cases never replace a failed accessibility click.
        val accepted = if (touch) touchNode(view, field) else field.performAction(AccessibilityNodeInfo.ACTION_CLICK)
        if (!accepted) throw AssertionError("accessibility click failed for $label; ${focusDiagnostics(view, label)}")
        val deadline = SystemClock.elapsedRealtime() + 35_000
        while (SystemClock.elapsedRealtime() < deadline && jsString(view, "document.activeElement.id") != id) {
            SystemClock.sleep(200)
        }
        if (jsString(view, "document.activeElement.id") != id) {
            throw AssertionError("$id did not receive focus; ${focusDiagnostics(view, label)}")
        }
        return view
    }

    private fun focusAndConnect(label: String, id: String, touch: Boolean = false): Pair<WebView, InputConnection> {
        val view = focusField(label, id, touch)
        var connection: InputConnection? = null
        waitFor("no WebView input connection for $id") {
            instrumentation.runOnMainSync { connection = view.onCreateInputConnection(EditorInfo()) }
            connection != null
        }
        return view to connection!!
    }
    private fun ime(action: () -> Boolean) {
        var accepted = false
        instrumentation.runOnMainSync { accepted = action() }
        assertTrue("WebView rejected IME operation", accepted)
    }
    private fun composeChinese(connection: InputConnection) {
        ime { connection.setComposingText("ㄋ", 1) }
        ime { connection.setComposingText("你好", 1) }
        ime { connection.commitText("你好", 1) }
        ime { connection.finishComposingText() }
    }
    private fun assertComposition(view: WebView, id: String) {
        waitFor("composition and input events missing for $id") {
            js(view, "(()=>{const e=window.events.filter(e=>e.id==='$id').map(e=>e.type);const start=e.indexOf('compositionstart');return start>=0 && e.indexOf('compositionend',start+1)>start && e.includes('input')})()") == "true"
        }
    }

    private enum class FocusMethod { TOUCH, ACTION_FOCUS, ACTION_CLICK }

    private fun focusSnapshot(view: WebView, label: String): JSONObject {
        val dom = js(view, "JSON.stringify({active:document.activeElement && (document.activeElement.id || document.activeElement.tagName)," +
            "hasFocus:document.hasFocus(),visibility:document.visibilityState,trace:window.focusTrace})")
        val field = node(label, editable = true)
        val bounds = Rect()
        field?.getBoundsInScreen(bounds)
        var windowFocus = false
        var viewFocus = false
        instrumentation.runOnMainSync { windowFocus = view.hasWindowFocus(); viewFocus = view.hasFocus() }
        return JSONObject().put("dom", JSONObject(JSONTokener(dom).nextValue() as String))
            .put("windowFocus", windowFocus).put("viewFocus", viewFocus)
            .put("nodePresent", field != null).put("nodeVisible", field?.isVisibleToUser)
            .put("nodeFocused", field?.isFocused).put("nodeClickable", field?.isClickable)
            .put("nodeBounds", bounds.toShortString())
    }

    private fun touchNode(view: WebView, field: AccessibilityNodeInfo): Boolean {
        val target = Rect()
        field.getBoundsInScreen(target)
        var visible = Rect()
        var isVisible = false
        instrumentation.runOnMainSync { isVisible = view.getGlobalVisibleRect(visible) }
        assertTrue("editable node has no visible area in WebView: $target / $visible", isVisible && target.intersect(visible) && !target.isEmpty)
        val now = SystemClock.uptimeMillis()
        val down = MotionEvent.obtain(now, now, MotionEvent.ACTION_DOWN, target.exactCenterX(), target.exactCenterY(), 0)
        val up = MotionEvent.obtain(now, now + 50, MotionEvent.ACTION_UP, target.exactCenterX(), target.exactCenterY(), 0)
        down.source = InputDevice.SOURCE_TOUCHSCREEN
        up.source = InputDevice.SOURCE_TOUCHSCREEN
        return try {
            val downAccepted = automation.injectInputEvent(down, true)
            val upAccepted = automation.injectInputEvent(up, true)
            downAccepted && upAccepted
        } finally { down.recycle(); up.recycle() }
    }

    /** Each JUnit method gets a new activity, page and service profile; no focus method is a fallback for another. */
    private fun compareFocusMethod(label: String, id: String, method: FocusMethod) {
        awaitEditable(label)
        val view = web()!!
        val before = focusSnapshot(view, label)
        val beforeDom = before.getJSONObject("dom")
        assertNotEquals("fixture starts with the target focused: $before", id, beforeDom.optString("active"))
        assertEquals("fixture starts with focus events: $before", 0, beforeDom.getJSONArray("trace").length())
        val field = node(label, editable = true) ?: throw AssertionError("editable node disappeared: $before")
        val accepted = when (method) {
            FocusMethod.TOUCH -> touchNode(view, field)
            FocusMethod.ACTION_FOCUS -> field.performAction(AccessibilityNodeInfo.ACTION_FOCUS)
            FocusMethod.ACTION_CLICK -> field.performAction(AccessibilityNodeInfo.ACTION_CLICK)
        }
        val deadline = SystemClock.elapsedRealtime() + 8_000
        var after = focusSnapshot(view, label)
        fun hasEvent(snapshot: JSONObject, event: String): Boolean {
            val events = snapshot.getJSONObject("dom").getJSONArray("trace")
            return (0 until events.length()).any { events.getJSONObject(it).optString("type") == event && events.getJSONObject(it).optString("id") == id }
        }
        // Android accessibility activation of an editable node can focus without a DOM click.
        // Keep the click in the observation, but require focus for both accessibility actions.
        val expectedEvents = if (method == FocusMethod.TOUCH) listOf("pointerdown", "click", "focusin")
            else listOf("focusin")
        while (SystemClock.elapsedRealtime() < deadline &&
            (after.getJSONObject("dom").optString("active") != id || expectedEvents.any { !hasEvent(after, it) })) {
            SystemClock.sleep(200)
            after = focusSnapshot(view, label)
        }
        val observation = JSONObject().put("method", method.name).put("field", id).put("accepted", accepted)
            .put("before", before).put("after", after)
        // AndroidJUnitRunner streams this even for passing tests; the CI artifact keeps the comparison evidence.
        instrumentation.sendStatus(2, Bundle().apply { putString("focus_observation", observation.toString()) })
        assertTrue("action was rejected: $observation", accepted)
        assertEquals("target did not receive DOM focus: $observation", id, after.getJSONObject("dom").optString("active"))
        assertTrue("missing expected DOM events $expectedEvents: $observation", expectedEvents.all { hasEvent(after, it) })
    }

    @Test fun contrastTextareaTouch() = compareFocusMethod("訊息輸入", "composer", FocusMethod.TOUCH)
    @Test fun contrastTextareaActionFocus() = compareFocusMethod("訊息輸入", "composer", FocusMethod.ACTION_FOCUS)
    @Test fun contrastTextareaActionClick() = compareFocusMethod("訊息輸入", "composer", FocusMethod.ACTION_CLICK)
    @Test fun contrastEditorTouch() = compareFocusMethod("富文字輸入", "editor", FocusMethod.TOUCH)
    @Test fun contrastEditorActionFocus() = compareFocusMethod("富文字輸入", "editor", FocusMethod.ACTION_FOCUS)
    @Test fun contrastEditorActionClick() = compareFocusMethod("富文字輸入", "editor", FocusMethod.ACTION_CLICK)

    @Test fun chineseCompositionAndReplacementReachTextarea() = checkChineseTextarea(false)
    @Test fun touchChineseCompositionAndReplacementReachTextarea() = checkChineseTextarea(true)
    private fun checkChineseTextarea(touch: Boolean) {
        val (view, connection) = focusAndConnect("訊息輸入", "composer", touch)
        composeChinese(connection)
        waitFor("committed Chinese text missing") { jsString(view, "document.querySelector('#composer').value") == "你好" }
        assertComposition(view, "composer")
        ime { connection.setSelection(0, 2) }
        ime { connection.commitText("繁體中文🙂", 1) }
        waitFor("replacement or supplementary character lost") { jsString(view, "document.querySelector('#composer').value") == "繁體中文🙂" }
        assertEquals("false", js(view, "document.querySelector('#send').disabled"))
    }

    @Test fun chineseCompositionReachesContentEditable() = checkChineseEditor(false)
    @Test fun touchChineseCompositionReachesContentEditable() = checkChineseEditor(true)
    private fun checkChineseEditor(touch: Boolean) {
        val (view, connection) = focusAndConnect("富文字輸入", "editor", touch)
        composeChinese(connection)
        waitFor("contenteditable lost committed text") { jsString(view, "document.querySelector('#editor').textContent") == "你好" }
        assertComposition(view, "editor")
    }

    @Test fun accessibleControlsExposeStateAndCanSubmitChineseText() {
        val (view, connection) = focusAndConnect("訊息輸入", "composer")
        waitFor("send button missing or unexpectedly enabled") { node("傳送訊息")?.let { !it.isEnabled } == true }
        ime { connection.commitText("無障礙測試", 1) }
        waitFor("send button was not exposed as enabled") { node("傳送訊息")?.let { it.isEnabled && it.isClickable } == true }
        assertTrue("accessibility button click failed", node("傳送訊息")!!.performAction(AccessibilityNodeInfo.ACTION_CLICK))
        waitFor("accessible submit did not reach the website") { jsString(view, "document.querySelector('#status').textContent") == "已傳送：無障礙測試" }
        waitFor("updated status missing from accessibility tree") { node("已傳送：無障礙測試") != null }
        SystemClock.sleep(750)
        assertEquals("one accessibility activation must submit once", "1", js(view, "window.submitCount"))
        assertEquals("send DOM click must not be duplicated", "1",
            js(view, "window.focusTrace.filter(e=>e.id==='send'&&e.type==='click').length"))
    }

    internal fun requireExpectedHost() = requireExpectedHost(web()!!)

    private fun requireExpectedHost(view: WebView) {
        assertEquals("unexpected product WebView implementation", expectedWebViewClass, view.javaClass)
    }

    /** Still sends ACTION_CLICK from UiAutomation; no focus fallback or JS activation. */
    internal fun repeatedActivationDuringComposition(label: String, id: String) =
        compositionActivationExperiment(label, id, activate = true, awaitStartedIme = false)

    private fun inputViewStates(): JSONObject {
        if (!imeProbeInFlight.compareAndSet(false, true)) return JSONObject().put("status", "busy")
        val accepting = java.util.concurrent.atomic.AtomicBoolean(true)
        val descriptor = java.util.concurrent.atomic.AtomicReference<ParcelFileDescriptor>()
        val result = java.util.concurrent.atomic.AtomicReference<JSONObject>()
        val done = CountDownLatch(1)
        val capturedAutomation = try { automation } catch (failure: Throwable) {
            imeProbeInFlight.set(false)
            return JSONObject().put("status", "unknown").put("stage", "acquire")
                .put("errorType", failure.javaClass.simpleName)
                .put("frames", org.json.JSONArray(failure.stackTrace.take(4).map { "${it.className}.${it.methodName}:${it.lineNumber}" }))
        }
        val worker = Thread({
            var stage = "request"
            var observedChars = 0
            try {
                val pfd = capturedAutomation.executeShellCommand("dumpsys input_method")
                descriptor.set(pfd)
                if (!accepting.get()) { pfd.close(); return@Thread }
                stage = "read"
                val dump = ParcelFileDescriptor.AutoCloseInputStream(pfd).bufferedReader().use { reader ->
                    val text = StringBuilder()
                    val buffer = CharArray(4096)
                    while (accepting.get()) {
                        val n = reader.read(buffer)
                        if (n < 0) break
                        observedChars = text.length + n
                        if (observedChars > 2097152) {
                            result.set(JSONObject().put("status", "too_large").put("observedChars", observedChars))
                            return@Thread
                        }
                        text.append(buffer, 0, n)
                    }
                    text.toString()
                }
                stage = "parse"
                val states = Regex("\\bmInputViewStarted=(true|false)\\b").findAll(dump).map { it.groupValues[1] }.toList()
                result.set(JSONObject().put("status", if (states.size == 1) "observed" else "unknown")
                    .put("states", org.json.JSONArray(states)).put("observedChars", observedChars))
            } catch (failure: Throwable) {
                result.set(JSONObject().put("status", "unknown").put("errorType", failure.javaClass.simpleName)
                    .put("stage", stage).put("observedChars", observedChars)
                    .put("frames", org.json.JSONArray(failure.stackTrace.take(4).map { "${it.className}.${it.methodName}:${it.lineNumber}" })))
            } finally { imeProbeInFlight.set(false); done.countDown() }
        }, "ime-lifecycle-observation").apply { isDaemon = true }
        try {
            worker.start()
            return if (done.await(1200, TimeUnit.MILLISECONDS)) result.get() ?: JSONObject().put("status", "unknown")
                else JSONObject().put("status", "timeout")
        } finally {
            accepting.set(false)
            try { descriptor.get()?.close() } catch (_: Exception) { }
            if (worker.state == Thread.State.NEW) imeProbeInFlight.set(false)
        }
    }

    /** Separate controls, never substituted for the original repeat-click regression. */
    internal fun compositionActivationExperiment(label: String, id: String, activate: Boolean, awaitStartedIme: Boolean) {
        val (view, connection) = focusAndConnect(label, id)
        requireExpectedHost(view)
        val value = if (id == "composer") "document.getElementById('$id').value" else "document.getElementById('$id').textContent"
        fun imeVisible(): Boolean {
            var result = false
            instrumentation.runOnMainSync { result = view.rootWindowInsets?.isVisible(WindowInsets.Type.ime()) == true }
            return result
        }
        fun compositionState(): JSONObject = JSONObject(requireNotNull(jsString(view,
            "JSON.stringify({starts:window.events.filter(e=>e.id==='$id'&&e.type==='compositionstart').length," +
                "updates:window.events.filter(e=>e.id==='$id'&&e.type==='compositionupdate').length," +
                "ends:window.events.filter(e=>e.id==='$id'&&e.type==='compositionend').length," +
                "inputs:window.events.filter(e=>e.id==='$id'&&e.type==='input').length," +
                "focusout:window.focusTrace.filter(e=>e.id==='$id'&&e.type==='focusout').length," +
                "active:document.activeElement.id,value:$value," +
                "events:window.events.filter(e=>e.id==='$id')})")))
        fun observe(phase: String): JSONObject {
            val started = SystemClock.elapsedRealtime()
            val state = try { compositionState().put("status", "observed") }
                catch (failure: Throwable) { JSONObject().put("status", "unknown").put("errorType", failure.javaClass.simpleName) }
            val out = JSONObject().put("phase", phase).put("field", id).put("activate", activate)
                .put("awaitStartedIme", awaitStartedIme).put("startElapsedMs", started)
                .put("composition", state)
            try {
                out.put("imeVisible", imeVisible()).put("inputViewStartedSamples", inputViewStates())
                    .put("selectedIme", Settings.Secure.getString(context.contentResolver, Settings.Secure.DEFAULT_INPUT_METHOD))
            } catch (failure: Throwable) { out.put("diagnosticErrorType", failure.javaClass.simpleName) }
            out.put("endElapsedMs", SystemClock.elapsedRealtime())
            instrumentation.sendStatus(2, Bundle().apply { putString("composition_activation_phase", out.toString()) })
            return state
        }
        if (awaitStartedIme) {
            // Observe startup; do not show/hide the keyboard or change any service.
            // Started/visible is NOT proof that every IME/renderer callback has drained.
            waitFor("initial IME must be visible before controlled composition") { imeVisible() }
            waitFor("initial input-view lifecycle has not started") {
                val observation = inputViewStates()
                observation.optString("status") == "observed" && observation.optJSONArray("states")?.optString(0) == "true"
            }
            val done = CountDownLatch(1)
            var textAvailable = false
            var inputFailure: Throwable? = null
            val handler = connection.handler ?: Handler(Looper.getMainLooper())
            assertTrue("input handler rejected startup observation", handler.post {
                try { textAvailable = connection.getTextBeforeCursor(32, 0) != null }
                catch (failure: Throwable) { inputFailure = failure }
                finally { done.countDown() }
            })
            assertTrue("initial input observation timed out", done.await(15, TimeUnit.SECONDS))
            inputFailure?.let { throw AssertionError("initial input observation failed", it) }
            assertTrue("initial input observation unavailable", textAvailable)
        }
        observe("before-injection")
        ime { connection.setComposingText("ㄋ", 1) }
        observe("after-injection")
        waitFor("initial composition missing") {
            jsString(view, value) == "ㄋ" && js(view, "window.events.some(e=>e.id==='$id'&&e.type==='compositionstart')") == "true"
        }
        waitFor("focused editable not reflected by provider") { node(label, editable = true)?.isFocused == true }
        val before = focusSnapshot(view, label)
        val preComposition = observe("before-action-or-idle")
        val preVisible = imeVisible()
        instrumentation.sendStatus(2, Bundle().apply {
            putString("composition_activation_precondition", JSONObject().put("field", id)
                .put("activate", activate).put("awaitStartedIme", awaitStartedIme)
                .put("imeVisible", preVisible).put("composition", preComposition).toString())
        })
        // Preserve old acceptance assertions below even if it was already ended here.
        // That earlier boundary must not be attributed to the subsequent click.
        if (awaitStartedIme || !activate) {
            assertEquals("control precondition: composition observation unavailable", "observed", preComposition.optString("status"))
            assertEquals("control precondition: composition must have started exactly once", 1, preComposition.getInt("starts"))
            assertEquals("control precondition: composition already ended; no reinjection", 0, preComposition.getInt("ends"))
        }
        val repeatTarget = node(label, editable = true)!! // Same query even for NO_ACTION.
        val accepted = if (activate) repeatTarget.performAction(AccessibilityNodeInfo.ACTION_CLICK) else null
        // Allow queued renderer events to arrive; acceptance alone must not pass this test.
        SystemClock.sleep(750)
        val postComposition = observe("after-wait")
        val after = focusSnapshot(view, label)
        instrumentation.sendStatus(2, Bundle().apply {
            putString("repeat_activation_observation", JSONObject().put("field", id).put("accepted", accepted)
                .put("activate", activate).put("awaitStartedIme", awaitStartedIme)
                .put("beforeComposition", preComposition).put("beforeImeVisible", preVisible)
                .put("afterComposition", postComposition).put("afterImeVisible", imeVisible())
                .put("before", before).put("after", after)
                .put("imeEvents", jsString(view, "JSON.stringify(window.events)"))
                .put("value", jsString(view, value)).toString())
        })
        if (activate) assertTrue("repeat ACTION_CLICK rejected: $after", accepted == true)
        assertEquals("repeat activation lost DOM focus: $after", id, jsString(view, "document.activeElement.id"))
        assertEquals("repeat activation changed composing text", "ㄋ", jsString(view, value))
        assertEquals("repeat activation ended composition", "0",
            js(view, "window.events.filter(e=>e.id==='$id'&&e.type==='compositionend').length"))
        assertEquals("repeat activation blurred the editable: $after", "0",
            js(view, "window.focusTrace.filter(e=>e.id==='$id'&&e.type==='focusout').length"))
        ime { connection.setComposingText("你好", 1) }
        ime { connection.commitText("你好", 1) }
        ime { connection.finishComposingText() }
        waitFor("composition did not commit exactly once") { jsString(view, value) == "你好" }
        assertComposition(view, id)
        assertEquals("duplicate composition start", "1",
            js(view, "window.events.filter(e=>e.id==='$id'&&e.type==='compositionstart').length"))
        assertEquals("duplicate composition end", "1",
            js(view, "window.events.filter(e=>e.id==='$id'&&e.type==='compositionend').length"))
        assertEquals("composition or activation submitted a message", "0", js(view, "window.submitCount"))
    }

    /** Single label-query contrast. Both arms use the same manually-created connection;
     * visible/started Gboard does not prove that it owns that connection. No activation,
     * shell dump, polling or focus snapshot runs inside the measured interval.
     */
    internal fun editorCompositionLabelQueryControl(queryLabel: Boolean) {
        val (view, connection) = focusAndConnect("富文字輸入", "editor")
        requireExpectedHost(view)
        waitFor("initial IME must be visible") {
            var visible = false
            instrumentation.runOnMainSync { visible = view.rootWindowInsets?.isVisible(WindowInsets.Type.ime()) == true }
            visible
        }
        var startup = JSONObject()
        waitFor("initial input-view lifecycle has not started") {
            startup = inputViewStates()
            startup.optString("status") == "observed" && startup.optJSONArray("states")?.optString(0) == "true"
        }
        val done = CountDownLatch(1)
        var textAvailable = false
        var inputFailure: Throwable? = null
        val handler = connection.handler ?: Handler(Looper.getMainLooper())
        assertTrue("input handler rejected startup observation", handler.post {
            try { textAvailable = connection.getTextBeforeCursor(32, 0) != null }
            catch (failure: Throwable) { inputFailure = failure }
            finally { done.countDown() }
        })
        assertTrue("initial input observation timed out", done.await(15, TimeUnit.SECONDS))
        inputFailure?.let { throw AssertionError("initial input observation failed", it) }
        assertTrue("initial input observation unavailable", textAvailable)
        fun snapshot(): JSONObject = JSONObject(requireNotNull(jsString(view,
            "JSON.stringify({at:performance.now(),active:document.activeElement.id," +
                "value:document.getElementById('editor').textContent," +
                "starts:window.events.filter(e=>e.id==='editor'&&e.type==='compositionstart').length," +
                "ends:window.events.filter(e=>e.id==='editor'&&e.type==='compositionend').length," +
                "focusout:window.focusTrace.filter(e=>e.id==='editor'&&e.type==='focusout').length," +
                "submitCount:window.submitCount,events:window.events.filter(e=>e.id==='editor')})")))
        val evidence = JSONObject().put("queryLabel", queryLabel).put("intervalMs", 750)
            .put("startup", startup).put("injectedConnections", 1).put("activationCount", 0)
        var primaryFailure: Throwable? = null
        try {
            ime { connection.setComposingText("ㄋ", 1) }
            // One atomic admission snapshot, no wait/reinjection to obtain a passing state.
            val before = snapshot()
            evidence.put("before", before)
            assertEquals("admission must be focused", "editor", before.getString("active"))
            assertEquals("admission composing value missing", "ㄋ", before.getString("value"))
            assertEquals("admission composition must start once", 1, before.getInt("starts"))
            assertEquals("admission already ended; no reinjection", 0, before.getInt("ends"))
            val start = SystemClock.elapsedRealtime()
            evidence.put("intervalStarted", true)
            val target = if (queryLabel) node("富文字輸入", editable = true) else null
            val queriedAt = SystemClock.elapsedRealtime()
            SystemClock.sleep((750 - (queriedAt - start)).coerceAtLeast(0))
            // Endpoint DOM snapshot MUST precede all diagnostics/AX/insets checks.
            val after = snapshot()
            val end = SystemClock.elapsedRealtime()
            evidence.put("after", after).put("elapsedMs", end - start)
                .put("queryMs", if (queryLabel) queriedAt - start else 0)
                .put("queryReturnedNode", if (queryLabel) target != null else JSONObject.NULL)
            assertTrue("query exceeded fixed interval; contrast invalid", queriedAt - start <= 750)
            if (queryLabel) assertNotNull("label-query arm did not find editable", target)
            assertEquals("idle/query lost focus", "editor", after.getString("active"))
            assertEquals("idle/query changed value", "ㄋ", after.getString("value"))
            assertEquals("idle/query started another composition", 1, after.getInt("starts"))
            assertEquals("idle/query ended composition", 0, after.getInt("ends"))
            assertEquals("idle/query blurred editable", before.getInt("focusout"), after.getInt("focusout"))
            assertEquals("idle/query submitted", 0, after.getInt("submitCount"))
        } catch (failure: Throwable) {
            primaryFailure = failure
            throw failure
        } finally {
            try {
                instrumentation.sendStatus(2, Bundle().apply {
                    putString("composition_label_query_control", evidence.toString())
                })
            } catch (failure: Throwable) {
                val primary = primaryFailure
                if (primary == null) throw failure else primary.addSuppressed(failure)
            }
        }
    }

    /** Only an explicitly selected test-APK IME on the disposable emulator accepts this
     * DUMP-protected control. It never receives arbitrary text or a production editor.
     */
    private fun compositionImeCommand(operation: String, generation: Int? = null, allowStarting: Boolean = false): JSONObject {
        require(operation in setOf("status", "compose", "commit"))
        require(!allowStarting || operation == "status")
        val packageName = instrumentation.context.packageName
        require(packageName == "io.woowtech.agent.pocomediaqa.test")
        val command = "am broadcast --receiver-foreground -a io.woowtech.testing.COMPOSITION_IME_CONTROL -p $packageName --es operation $operation" +
            (generation?.let { require(it >= 0); " --ei generation $it" } ?: "")
        val capturedAutomation = automation
        val done = CountDownLatch(1)
        val accepting = java.util.concurrent.atomic.AtomicBoolean(true)
        val descriptor = java.util.concurrent.atomic.AtomicReference<ParcelFileDescriptor>()
        val output = java.util.concurrent.atomic.AtomicReference<String>()
        val failure = java.util.concurrent.atomic.AtomicReference<Throwable>()
        val worker = Thread({
            try {
                val pfd = capturedAutomation.executeShellCommand(command)
                descriptor.set(pfd)
                if (!accepting.get()) { pfd.close(); return@Thread }
                val bytes = ParcelFileDescriptor.AutoCloseInputStream(pfd).use { it.readNBytes(65537) }
                require(bytes.size <= 65536) { "IME control response too large" }
                output.set(String(bytes, Charsets.UTF_8))
            } catch (error: Throwable) { failure.set(error) }
            finally { done.countDown() }
        }, "test-ime-control").apply { isDaemon = true }
        try {
            worker.start()
            assertTrue("test IME command timed out; no retry", done.await(10, TimeUnit.SECONDS))
            failure.get()?.let { throw AssertionError("test IME command failed", it) }
            val raw = output.get() ?: ""
            val encoded = Regex("data=\"([A-Za-z0-9+/=]+)\"").find(raw)?.groupValues?.get(1)
            if (allowStarting && encoded == null && raw.lineSequence().any { it.trim() == "Broadcast completed: result=0" }) {
                return JSONObject().put("ok", false).put("ready", false).put("reason", "receiver_not_ready")
            }
            assertNotNull("test IME did not return structured result", encoded)
            val result = JSONObject(String(android.util.Base64.decode(encoded!!, android.util.Base64.DEFAULT), Charsets.UTF_8))
            assertEquals("unexpected test IME schema", 1, result.getInt("schema"))
            assertEquals("unexpected test IME operation", operation, result.getString("operation"))
            return result
        } finally {
            accepting.set(false)
            try { descriptor.get()?.close() } catch (_: Exception) { }
        }
    }

    /** Dedicated synthetic IME, NO_ACTION: manual app IC versus actual bound IME IC.
     * No call to onCreateInputConnection is made in the current-IME arm.
     */
    internal fun editorCompositionTestImeControl(useCurrentIme: Boolean) {
        assertEquals("explicit disposable test-IME opt-in required", "true",
            InstrumentationRegistry.getArguments().getString("testCompositionIme"))
        val component = ComponentName(instrumentation.context.packageName,
            "com.wangzan101.mika.woowbot.TestCompositionInputMethodService")
        assertEquals("unexpected selected keyboard", component, ComponentName.unflattenFromString(
            Settings.Secure.getString(context.contentResolver, Settings.Secure.DEFAULT_INPUT_METHOD)))
        val view = focusField("富文字輸入", "editor", false)
        requireExpectedHost(view)
        var manual: InputConnection? = null
        if (!useCurrentIme) {
            instrumentation.runOnMainSync { manual = view.onCreateInputConnection(EditorInfo()) }
            assertNotNull("manual input connection missing", manual)
        }
        var startup = JSONObject()
        var startupMisses = 0
        waitFor("test IME start-input-view did not complete") {
            startup = compositionImeCommand("status", allowStarting = true)
            if (startup.optString("reason") == "receiver_not_ready") startupMisses++
            startup.optBoolean("ok") && startup.optBoolean("ready") && startup.optBoolean("matchesQa")
        }
        waitFor("test IME not visible") {
            var visible = false
            instrumentation.runOnMainSync { visible = view.rootWindowInsets?.isVisible(WindowInsets.Type.ime()) == true }
            visible
        }
        val generation = startup.getInt("generation")
        val createdAt = startup.getLong("createdAtElapsedMs")
        fun snapshot() = JSONObject(requireNotNull(jsString(view,
            "JSON.stringify({at:performance.now(),active:document.activeElement.id," +
                "value:document.getElementById('editor').textContent," +
                "starts:window.events.filter(e=>e.id==='editor'&&e.type==='compositionstart').length," +
                "ends:window.events.filter(e=>e.id==='editor'&&e.type==='compositionend').length," +
                "focusout:window.focusTrace.filter(e=>e.id==='editor'&&e.type==='focusout').length," +
                "submitCount:window.submitCount,events:window.events.filter(e=>e.id==='editor')})")))
        val evidence = JSONObject().put("useCurrentIme", useCurrentIme).put("startup", startup)
            .put("startupReceiverMisses", startupMisses)
            .put("manualConnections", if (useCurrentIme) 0 else 1).put("activationCount", 0).put("intervalMs", 750)
        var primaryFailure: Throwable? = null
        try {
            if (useCurrentIme) {
                val injected = compositionImeCommand("compose", generation)
                evidence.put("injection", injected)
                assertTrue("bound IME injection rejected", injected.getBoolean("ok"))
                assertEquals("IME restarted before injection", createdAt, injected.getLong("createdAtElapsedMs"))
                assertEquals("IME generation changed before injection", generation, injected.getInt("generation"))
            } else ime { manual!!.setComposingText("ㄋ", 1) }
            // OS-bound calls cross processes. Await this single injection's delivery,
            // never re-inject. An already-ended composition still fails admission below.
            waitFor("single injection did not reach renderer") {
                jsString(view, "document.getElementById('editor').textContent") == "ㄋ"
            }
            val before = snapshot()
            evidence.put("before", before)
            assertEquals("admission lost focus", "editor", before.getString("active"))
            assertEquals("admission composing value missing", "ㄋ", before.getString("value"))
            assertEquals("admission composition must start once", 1, before.getInt("starts"))
            assertEquals("admission already ended; no reinjection", 0, before.getInt("ends"))
            val start = SystemClock.elapsedRealtime()
            SystemClock.sleep(750)
            val after = snapshot() // Before any other shell/AX/insets diagnostic.
            evidence.put("after", after).put("elapsedMs", SystemClock.elapsedRealtime() - start)
            val current = compositionImeCommand("status")
            evidence.put("afterIme", current)
            assertTrue("test IME session ended", current.getBoolean("ready"))
            assertEquals("test IME service restarted", createdAt, current.getLong("createdAtElapsedMs"))
            assertEquals("test IME generation changed", generation, current.getInt("generation"))
            assertEquals("idle lost focus", "editor", after.getString("active"))
            assertEquals("idle changed composing value", "ㄋ", after.getString("value"))
            assertEquals("idle started another composition", 1, after.getInt("starts"))
            assertEquals("idle ended composition", 0, after.getInt("ends"))
            assertEquals("idle blurred editor", before.getInt("focusout"), after.getInt("focusout"))
            assertEquals("idle submitted", 0, after.getInt("submitCount"))
            val commit = compositionImeCommand("commit", generation)
            evidence.put("commit", commit)
            assertTrue("test IME commit rejected", commit.getBoolean("ok"))
            assertEquals("IME restarted before commit", createdAt, commit.getLong("createdAtElapsedMs"))
            assertEquals("IME generation changed before commit", generation, commit.getInt("generation"))
            waitFor("test IME commit missing") { jsString(view, "document.getElementById('editor').textContent") == "你好" }
            val committed = snapshot()
            evidence.put("committed", committed)
            assertEquals("commit must end composition once", 1, committed.getInt("ends"))
            assertEquals("commit must not submit", 0, committed.getInt("submitCount"))
        } catch (failure: Throwable) {
            primaryFailure = failure
            throw failure
        } finally {
            try {
                instrumentation.sendStatus(2, Bundle().apply {
                    putString("composition_test_ime_control", evidence.toString())
                })
            } catch (failure: Throwable) {
                val primary = primaryFailure
                if (primary == null) throw failure else primary.addSuppressed(failure)
            }
        }
    }

    /** Independent candidates: all composition commands use the test IME's actual binding.
     * No manually-created IC, focus fallback, JS mutation or command retry is used here.
     * Reopen preserves a committed draft, not a hidden live composition across IME finish.
     */
    internal fun boundImeActivationRegression(label: String, id: String, reopen: Boolean) {
        require(id == "composer" || id == "editor")
        val evidence = JSONObject().put("field", id).put("reopen", reopen)
            .put("manualConnections", 0).put("phase", "admission")
        var primaryFailure: Throwable? = null
        try {
            assertEquals("explicit disposable test-IME opt-in required", "true",
                InstrumentationRegistry.getArguments().getString("testCompositionIme"))
            val component = ComponentName(instrumentation.context.packageName,
                "com.wangzan101.mika.woowbot.TestCompositionInputMethodService")
            assertEquals("unexpected selected keyboard", component, ComponentName.unflattenFromString(
                Settings.Secure.getString(context.contentResolver, Settings.Secure.DEFAULT_INPUT_METHOD)))
            val view = focusField(label, id, false) // Deliberately NOT focusAndConnect.
            requireExpectedHost(view)
            val value = if (id == "composer") "document.getElementById('$id').value"
                else "document.getElementById('$id').textContent"
            fun visible(): Boolean {
                var result = false
                instrumentation.runOnMainSync { result = view.rootWindowInsets?.isVisible(WindowInsets.Type.ime()) == true }
                return result
            }
            fun snapshot(): JSONObject = JSONObject(requireNotNull(jsString(view,
                "JSON.stringify({at:performance.now(),active:document.activeElement.id,value:$value," +
                    "starts:window.events.filter(e=>e.id==='$id'&&e.type==='compositionstart').length," +
                    "ends:window.events.filter(e=>e.id==='$id'&&e.type==='compositionend').length," +
                    "focusout:window.focusTrace.filter(e=>e.id==='$id'&&e.type==='focusout').length," +
                    "focus:window.focusTrace.filter(e=>e.id==='$id'&&['focusin','focusout'].includes(e.type))," +
                    "submitCount:window.submitCount,events:window.events.filter(e=>e.id==='$id')})")))
            fun awaitValue(expected: String) {
                // Wait for delivery of the ONE issued command; never issue another to recover.
                waitFor("bound IME command did not deliver expected value") {
                    val observed = jsString(view, value)
                    evidence.put("lastValueDelivery", JSONObject().put("expected", expected)
                        .put("observed", observed ?: JSONObject.NULL))
                    observed == expected
                }
            }
            var startup = JSONObject()
            var misses = 0
            evidence.put("phase", "initial-ime-ready")
            waitFor("bound IME start-input-view did not complete") {
                startup = compositionImeCommand("status", allowStarting = true)
                if (startup.optString("reason") == "receiver_not_ready") misses++
                evidence.put("startup", startup).put("startupReceiverMisses", misses)
                startup.optBoolean("ok") && startup.optBoolean("ready") && startup.optBoolean("matchesQa")
            }
            val createdAt = startup.getLong("createdAtElapsedMs")
            val initialGeneration = startup.getInt("generation")
            fun checkLifetime(state: JSONObject) {
                assertTrue("test IME operation rejected: $state", state.getBoolean("ok"))
                assertEquals("test IME service restarted", createdAt, state.getLong("createdAtElapsedMs"))
            }
            fun checkSession(state: JSONObject, generation: Int) {
                checkLifetime(state)
                assertEquals("test IME generation changed", generation, state.getInt("generation"))
                assertTrue("test IME is not bound to QA", state.getBoolean("matchesQa"))
                assertTrue("test IME input is not ready", state.getBoolean("ready"))
                assertTrue("test IME input is not started", state.getBoolean("started"))
                assertTrue("test IME input is not bound", state.getBoolean("bound"))
            }
            fun command(operation: String, generation: Int, key: String): JSONObject {
                evidence.put("phase", key)
                val state = compositionImeCommand(operation, generation)
                evidence.put(key, state)
                checkSession(state, generation)
                return state
            }
            waitFor("initial bound IME window not visible") { visible() }
            val initialIme = command("status", initialGeneration, "initialIme")
            val initial = snapshot()
            evidence.put("initial", initial).put("initialImeVisible", visible())
            val initialFocus = initial.getJSONArray("focus").toString()
            fun assertDom(state: JSONObject, expected: String, starts: Int, ends: Int) {
                assertEquals("bound IME lost DOM focus: $state", id, state.getString("active"))
                assertEquals("bound IME changed draft: $state", expected, state.getString("value"))
                assertEquals("unexpected composition starts: $state", starts, state.getInt("starts"))
                assertEquals("unexpected composition ends: $state", ends, state.getInt("ends"))
                assertEquals("bound IME blurred the field: $state", 0, state.getInt("focusout"))
                assertEquals("bound IME blurred/refocused the field: $state", initialFocus, state.getJSONArray("focus").toString())
                assertEquals("bound IME submitted a message: $state", 0, state.getInt("submitCount"))
            }
            fun focusedTarget(): AccessibilityNodeInfo {
                val target = requireNotNull(node(label, editable = true)) { "focused editable missing before ACTION_CLICK" }
                assertTrue("AX target must remain input focused", target.isFocused)
                assertTrue("AX target must remain visible", target.isVisibleToUser)
                return target
            }
            assertDom(initial, "", 0, 0)
            var activeGeneration = initialGeneration
            val composingValue: String
            val committedValue: String
            if (reopen) {
                // No composition before hiding: finish-view may legitimately finish composition.
                command("commit", initialGeneration, "draftCommit")
                awaitValue("你好")
                val draft = snapshot()
                evidence.put("draft", draft)
                assertDom(draft, "你好", 0, 0)
                evidence.put("phase", "hide-ime")
                var hideAccepted = false
                instrumentation.runOnMainSync {
                    hideAccepted = context.getSystemService(InputMethodManager::class.java)
                        .hideSoftInputFromWindow(view.windowToken, 0)
                }
                evidence.put("hideRequestAccepted", hideAccepted)
                waitFor("bound IME window did not hide") { !visible() }
                evidence.put("hiddenImeVisible", visible())
                var hiddenIme = JSONObject()
                waitFor("bound IME finish-view not observed") {
                    hiddenIme = compositionImeCommand("status")
                    evidence.put("hiddenIme", hiddenIme)
                    checkLifetime(hiddenIme)
                    !hiddenIme.getBoolean("ready") && !hiddenIme.getBoolean("viewStarted") &&
                        hiddenIme.getInt("finishViewCount") > initialIme.getInt("finishViewCount") &&
                        hiddenIme.getInt("generation") > initialGeneration
                }
                val target = focusedTarget()
                assertFalse("IME became visible before repeat ACTION_CLICK", visible())
                val hidden = snapshot()
                evidence.put("hidden", hidden)
                assertDom(hidden, "你好", 0, 0)
                evidence.put("phase", "reopen-action-click")
                val accepted = target.performAction(AccessibilityNodeInfo.ACTION_CLICK)
                evidence.put("actionAccepted", accepted)
                assertTrue("same-field ACTION_CLICK rejected", accepted)
                waitFor("same-field ACTION_CLICK did not reopen IME window") { visible() }
                evidence.put("reopenedImeVisible", visible())
                var resumed = JSONObject()
                waitFor("bound IME did not become ready in a new generation") {
                    resumed = compositionImeCommand("status")
                    evidence.put("resumedIme", resumed)
                    checkLifetime(resumed)
                    resumed.getBoolean("ready") && resumed.getInt("generation") > initialGeneration &&
                        resumed.getInt("generation") >= hiddenIme.getInt("generation")
                }
                activeGeneration = resumed.getInt("generation")
                checkSession(resumed, activeGeneration)
                val reopened = snapshot()
                evidence.put("reopened", reopened)
                assertDom(reopened, "你好", 0, 0)
                composingValue = "你好ㄋ"
                committedValue = "你好你好"
            } else {
                composingValue = "ㄋ"
                committedValue = "你好"
            }
            command("compose", activeGeneration, "composition")
            awaitValue(composingValue)
            // Query the target BEFORE the final atomic admission; a pre-action end still fails.
            val repeatTarget = if (reopen) null else focusedTarget()
            assertTrue("bound IME window hidden before composition admission", visible())
            val before = snapshot()
            evidence.put("beforeCompositionAction", before)
            assertDom(before, composingValue, 1, 0)
            if (!reopen) {
                evidence.put("phase", "live-repeat-action-click")
                val accepted = requireNotNull(repeatTarget).performAction(AccessibilityNodeInfo.ACTION_CLICK)
                val start = SystemClock.elapsedRealtime()
                evidence.put("actionAccepted", accepted)
                SystemClock.sleep(750)
                val after = snapshot() // DOM endpoint first; no shell/AX polling during the wait.
                evidence.put("afterCompositionAction", after).put("intervalElapsedMs", SystemClock.elapsedRealtime() - start)
                evidence.put("afterImeVisible", visible())
                command("status", activeGeneration, "afterRepeatIme")
                assertTrue("repeat ACTION_CLICK rejected", accepted)
                assertTrue("repeat ACTION_CLICK hid the IME window", visible())
                assertDom(after, composingValue, 1, 0)
            }
            command("commit", activeGeneration, "finalCommit")
            awaitValue(committedValue)
            val committed = snapshot()
            evidence.put("committed", committed)
            assertDom(committed, committedValue, 1, 1)
            val finalIme = command("status", activeGeneration, "finalIme")
            val expectedCommits = if (reopen) 2 else 1
            assertEquals("bound IME compose must be issued once", initialIme.getInt("composeCount") + 1, finalIme.getInt("composeCount"))
            assertEquals("bound IME commit count", initialIme.getInt("commitCount") + expectedCommits, finalIme.getInt("commitCount"))
            assertEquals("one terminal finish per commit", initialIme.getInt("terminalFinishCount") + expectedCommits,
                finalIme.getInt("terminalFinishCount"))
            evidence.put("phase", "complete")
        } catch (failure: Throwable) {
            primaryFailure = failure
            try { evidence.put("failureType", failure.javaClass.simpleName) }
            catch (secondary: Throwable) { failure.addSuppressed(secondary) }
            throw failure
        } finally {
            try {
                instrumentation.sendStatus(2, Bundle().apply {
                    putString("bound_ime_activation_regression", evidence.toString())
                })
            } catch (failure: Throwable) {
                val primary = primaryFailure
                if (primary == null) throw failure else primary.addSuppressed(failure)
            }
        }
    }

    /** Keyboard exposure only. No key selector, keyboard action, manual IC or typing claim.
     * Freshness is a runner attestation, additionally restricted here to the API35 emulator.
     */
    internal fun gboardKeyboardExposureOnSyntheticEditor() {
        val gboard = "com.google.android.inputmethod.latin"
        val selected = ComponentName(gboard, "com.android.inputmethod.latin.LatinIME")
        val maxNodes = 256
        val maxDepth = 32
        val maxStringChars = 256
        val maxNodeBytes = 128 * 1024
        val maxReceiptBytes = 160 * 1024
        val nodes = org.json.JSONArray()
        val evidence = JSONObject().put("schema", 1).put("phase", "admission")
            .put("observationOnly", true).put("typingAttempted", false)
            .put("keyboardActions", 0).put("manualConnections", 0).put("truncated", false)
            .put("limits", JSONObject().put("nodes", maxNodes).put("depth", maxDepth)
                .put("stringChars", maxStringChars).put("nodeBytes", maxNodeBytes)
                .put("receiptBytes", maxReceiptBytes).put("windows", 16)
                .put("actionsPerNode", 32).put("extrasPerNode", 16).put("treeQueryMs", 12_000))
            .put("nodes", nodes)
        val restoration = JSONObject().put("attempted", false).put("verified", false)
        evidence.put("automationRestore", restoration)
        var captured: android.app.UiAutomation? = null
        var savedInfo: android.accessibilityservice.AccessibilityServiceInfo? = null
        var infoWriteAttempted = false
        var focusedView: WebView? = null
        var primary: Throwable? = null
        var nodeBytes = 2
        fun failBound(kind: String): Nothing {
            evidence.put("truncated", true).put("cap", kind)
            throw AssertionError("Gboard exposure exceeded fixed bound: $kind")
        }
        fun bounded(value: CharSequence?): Any {
            if (value == null) return JSONObject.NULL
            if (value.length > maxStringChars) failBound("string")
            return value.toString()
        }
        fun rect(value: Rect) = org.json.JSONArray(listOf(value.left, value.top, value.right, value.bottom))
        fun snapshot(view: WebView): JSONObject = JSONObject(requireNotNull(jsString(view,
            "JSON.stringify({activeEditor:document.activeElement===document.getElementById('editor')," +
                "documentFocused:document.hasFocus(),valueEmpty:document.getElementById('editor').textContent===''," +
                "valueLength:document.getElementById('editor').textContent.length," +
                "textareaEmpty:document.getElementById('composer').value===''," +
                "starts:window.events.filter(e=>e.type==='compositionstart').length," +
                "updates:window.events.filter(e=>e.type==='compositionupdate').length," +
                "ends:window.events.filter(e=>e.type==='compositionend').length," +
                "inputs:window.events.filter(e=>e.type==='input').length," +
                "focusout:window.focusTrace.filter(e=>e.type==='focusout').length," +
                "submitCount:window.submitCount,buttonCount:window.buttonCount})")))
            .put("elapsedRealtimeMs", SystemClock.elapsedRealtime())
        fun assertEmptyFocused(value: JSONObject) {
            assertTrue("synthetic editor lost focus", value.getBoolean("activeEditor") && value.getBoolean("documentFocused"))
            assertTrue("observation changed synthetic text", value.getBoolean("valueEmpty") && value.getBoolean("textareaEmpty"))
            for (key in listOf("valueLength", "starts", "updates", "ends", "inputs", "focusout", "submitCount", "buttonCount"))
                assertEquals("observation changed $key", 0, value.getInt(key))
        }
        fun rememberFailure(failure: Throwable, secondaryPhase: String) {
            if (primary == null) {
                primary = failure
                evidence.put("failurePhase", secondaryPhase).put("failureType", failure.javaClass.simpleName)
            } else {
                primary!!.addSuppressed(failure)
                evidence.put(secondaryPhase + "ErrorType", failure.javaClass.simpleName)
            }
        }
        try {
            val args = InstrumentationRegistry.getArguments()
            assertEquals("explicit Gboard observation opt-in required", "true", args.getString("observeGboardKeyboard"))
            assertEquals("runner must attest a fresh synthetic emulator", "true", args.getString("gboardProbeFreshEmulator"))
            assertEquals("API35 only", 35, android.os.Build.VERSION.SDK_INT)
            assertTrue("emulator hardware required", android.os.Build.HARDWARE in setOf("ranchu", "goldfish"))
            assertTrue("isolated QA package required", context.packageName in
                setOf("io.woowtech.agent.pocomediaqa", "io.woowtech.assistant.dev"))
            assertEquals("unexpected instrumentation package", context.packageName + ".test", instrumentation.context.packageName)
            assertTrue("debug QA only", context.applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE != 0)
            assertNotNull("synthetic fixture must be installed", BotServiceActivity.debugWebFixture)
            assertNotEquals("test IME cohort cannot run this probe", "true", args.getString("testCompositionIme"))
            assertTrue("must retain real TalkBack", automationFlags and android.app.UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES != 0)
            assertTrue("tree queries cannot run on main thread", Looper.myLooper() != Looper.getMainLooper())
            assertEquals("stock Gboard must already be selected", selected, ComponentName.unflattenFromString(
                Settings.Secure.getString(context.contentResolver, Settings.Secure.DEFAULT_INPUT_METHOD)))
            // App-visible enabledInputMethodList is filtered; absence cannot prove disabled.
            // The runner attests its exact test-component negative check using adb ime list -s.
            assertEquals("runner must verify synthetic test IME remains disabled", "true",
                args.getString("gboardProbeSyntheticImeDisabled"))
            evidence.put("selectedIME", selected.flattenToString()).put("freshEmulatorAttested", true)
                .put("syntheticImeDisabled", true)
                .put("syntheticImeDisabledVerification", "runner_ime_list_attestation")
            // Package visibility may hide metadata; the runner independently records the version.
            val versionResult = runCatching { context.packageManager.getPackageInfo(gboard, 0) }
            val version = versionResult.getOrNull()
            evidence.put("gboardVersion", if (version == null) JSONObject().put("status", "unknown").apply {
                versionResult.exceptionOrNull()?.let { put("errorType", it.javaClass.simpleName) }
            } else JSONObject().put("status", "observed").put("name", bounded(version.versionName))
                .put("code", version.longVersionCode))

            evidence.put("phase", "automation-windows-flag")
            val auto = instrumentation.getUiAutomation(automationFlags)
            captured = auto
            val original = requireNotNull(auto.serviceInfo)
            savedInfo = original
            restoration.put("flagsBefore", original.flags)
            val windowFlag = android.accessibilityservice.AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS
            if (original.flags and windowFlag == 0) {
                val parcel = android.os.Parcel.obtain()
                val modified = try {
                    original.writeToParcel(parcel, 0)
                    parcel.setDataPosition(0)
                    android.accessibilityservice.AccessibilityServiceInfo.CREATOR.createFromParcel(parcel)
                } finally { parcel.recycle() }
                modified.flags = original.flags or windowFlag
                infoWriteAttempted = true // Even a failing setter must be followed by restoration.
                auto.serviceInfo = modified
            }
            assertEquals("UiAutomation did not accept interactive-window retrieval", original.flags or windowFlag,
                requireNotNull(auto.serviceInfo).flags)
            evidence.put("phase", "focus-synthetic-editor")
            val view = focusField("富文字輸入", "editor", false) // No focusAndConnect/manual IC.
            focusedView = view
            requireExpectedHost(view)
            waitFor("stock Gboard IME window did not become visible") {
                var visible = false
                instrumentation.runOnMainSync { visible = view.rootWindowInsets?.isVisible(WindowInsets.Type.ime()) == true }
                visible
            }
            // Nullable system metadata, not proof of Gboard's internal language/layout.
            // This getter does not call IMM.checkFocus. Never use isActive/isAcceptingText.
            val subtypeResult = runCatching { context.getSystemService(InputMethodManager::class.java).currentInputMethodSubtype }
            val subtype = subtypeResult.getOrNull()
            evidence.put("subtype", if (subtype == null) JSONObject().put("status", "unknown").apply {
                subtypeResult.exceptionOrNull()?.let { put("errorType", it.javaClass.simpleName) }
            } else JSONObject().put("status", "observed").put("locale", bounded(subtype.locale))
                .put("languageTag", bounded(subtype.languageTag)).put("mode", bounded(subtype.mode))
                .put("asciiCapable", subtype.isAsciiCapable).put("auxiliary", subtype.isAuxiliary))
            val before = snapshot(view)
            evidence.put("domBefore", before)
            assertEmptyFocused(before)
            evidence.put("phase", "input-method-window-tree")
            val queryStart = SystemClock.elapsedRealtime()
            val deadline = queryStart + 12_000
            fun checkTime() { if (SystemClock.elapsedRealtime() >= deadline) failBound("treeQueryTime") }
            fun visit(node: AccessibilityNodeInfo, depth: Int, parent: Int, expectedWindow: Int) {
                checkTime()
                if (depth > maxDepth) failBound("depth")
                if (nodes.length() >= maxNodes) failBound("nodes")
                // No foreign-package node strings are inspected or emitted.
                assertTrue("IME subtree package changed", node.packageName?.toString() == gboard)
                assertEquals("IME subtree changed windows", expectedWindow, node.windowId)
                val index = nodes.length()
                val bounds = Rect().also { node.getBoundsInScreen(it) }
                val item = JSONObject().put("index", index).put("parent", parent).put("depth", depth)
                    .put("text", bounded(node.text)).put("contentDescription", bounded(node.contentDescription))
                    .put("hint", bounded(node.hintText)).put("resource", bounded(node.viewIdResourceName))
                    .put("class", bounded(node.className)).put("bounds", rect(bounds))
                    .put("visible", node.isVisibleToUser).put("enabled", node.isEnabled)
                    .put("clickable", node.isClickable).put("focusable", node.isFocusable)
                    .put("focused", node.isFocused).put("accessibilityFocused", node.isAccessibilityFocused)
                    .put("editable", node.isEditable).put("childCount", node.childCount)
                val actions = node.actionList
                if (actions.size > 32) failBound("actions")
                item.put("actions", org.json.JSONArray().apply {
                    for (action in actions) put(JSONObject().put("id", action.id).put("label", bounded(action.label)))
                })
                val extras = node.extras
                val keys = extras.keySet()
                if (keys.size > 16) failBound("extras")
                item.put("extras", org.json.JSONArray().apply {
                    for (key in keys.sorted()) {
                        val entry = JSONObject().put("key", bounded(key))
                        when (val value = extras.get(key)) {
                            null -> entry.put("value", JSONObject.NULL)
                            is CharSequence -> entry.put("value", bounded(value))
                            is Boolean, is Byte, is Short, is Int, is Long -> entry.put("value", value)
                            is Float -> if (value.isFinite()) entry.put("value", value) else entry.put("status", "unsupported")
                            is Double -> if (value.isFinite()) entry.put("value", value) else entry.put("status", "unsupported")
                            else -> entry.put("status", "not_serialized") // No Parcelable/array/object toString.
                        }
                        put(entry)
                    }
                })
                val itemBytes = item.toString().toByteArray(Charsets.UTF_8).size + 1
                if (nodeBytes + itemBytes > maxNodeBytes) failBound("nodeBytes")
                nodeBytes += itemBytes
                nodes.put(item)
                for (childIndex in 0 until node.childCount) {
                    checkTime()
                    if (depth == maxDepth) failBound("depth")
                    if (nodes.length() >= maxNodes) failBound("nodes")
                    val child = node.getChild(childIndex)
                    assertNotNull("IME child disappeared during bounded snapshot", child)
                    try { visit(child!!, depth + 1, index, expectedWindow) } finally { child?.recycle() }
                }
            }
            val windows = auto.windows
            try {
                checkTime()
                if (windows.size > 16) failBound("windows")
                var matching = 0
                for (window in windows) {
                    checkTime()
                    // Never obtain roots/metadata/text from non-IME windows.
                    if (window.type != android.view.accessibility.AccessibilityWindowInfo.TYPE_INPUT_METHOD) continue
                    val root = window.root ?: continue
                    try {
                        if (root.packageName?.toString() != gboard) continue
                        matching++
                        assertEquals("multiple Gboard IME windows; no arbitrary selection", 1, matching)
                        assertTrue("IME window has no valid identity", window.id >= 0)
                        val bounds = Rect().also { window.getBoundsInScreen(it) }
                        evidence.put("window", JSONObject().put("id", window.id).put("displayId", window.displayId)
                            .put("bounds", rect(bounds)).put("type", window.type))
                        visit(root, 0, -1, window.id)
                    } finally { root.recycle() }
                }
                assertEquals("no exact Gboard TYPE_INPUT_METHOD root exposed", 1, matching)
                checkTime()
            } finally {
                windows.forEach { it.recycle() }
                evidence.put("treeQueryElapsedMs", SystemClock.elapsedRealtime() - queryStart)
            }
            evidence.put("phase", "complete")
        } catch (failure: Throwable) {
            rememberFailure(failure, evidence.getString("phase"))
        } finally {
            focusedView?.let { view ->
                try {
                    val after = snapshot(view)
                    var imeVisible = false
                    instrumentation.runOnMainSync { imeVisible = view.rootWindowInsets?.isVisible(WindowInsets.Type.ime()) == true }
                    evidence.put("domAfter", after).put("imeVisibleAfter", imeVisible)
                    assertEmptyFocused(after)
                    assertTrue("observation hid IME", imeVisible)
                } catch (failure: Throwable) { rememberFailure(failure, "endpoint") }
            }
            val original = savedInfo
            val auto = captured
            if (original != null && auto != null) {
                restoration.put("attempted", infoWriteAttempted)
                try { if (infoWriteAttempted) auto.serviceInfo = original }
                catch (failure: Throwable) { rememberFailure(failure, "restore") }
                // Verify independently even if the restoration setter threw.
                try {
                    val restored = requireNotNull(auto.serviceInfo)
                    restoration.put("flagsAfter", restored.flags)
                    val equal = restored.flags == original.flags && restored.eventTypes == original.eventTypes &&
                        restored.feedbackType == original.feedbackType && restored.notificationTimeout == original.notificationTimeout &&
                        restored.packageNames?.toList() == original.packageNames?.toList()
                    restoration.put("verified", equal)
                    assertTrue("UiAutomation serviceInfo was not restored", equal)
                } catch (failure: Throwable) { rememberFailure(failure, "restoreVerification") }
            }
            try {
                assertEquals("probe changed selected IME", selected, ComponentName.unflattenFromString(
                    Settings.Secure.getString(context.contentResolver, Settings.Secure.DEFAULT_INPUT_METHOD)))
            } catch (failure: Throwable) { rememberFailure(failure, "selectedImeVerification") }
            evidence.put("nodeCount", nodes.length()).put("nodeBytes", nodeBytes)
                .put("status", if (primary == null) "observed" else "failed")
            var receipt = evidence.toString()
            if (receipt.toByteArray(Charsets.UTF_8).size > maxReceiptBytes) {
                evidence.remove("nodes")
                evidence.put("truncated", true).put("cap", "receiptBytes").put("nodesOmitted", true).put("status", "failed")
                rememberFailure(AssertionError("Gboard receipt exceeded byte bound"), "receipt")
                receipt = evidence.toString()
            }
            try {
                check(receipt.toByteArray(Charsets.UTF_8).size <= maxReceiptBytes)
                instrumentation.sendStatus(2, Bundle().apply { putString("gboard_keyboard_exposure", receipt) })
            } catch (failure: Throwable) { rememberFailure(failure, "sendStatus") }
        }
        primary?.let { throw it }
    }

    /** Separate actual-key candidate. Required selectors come from a completed inventory,
     * never a guessed label/default, and no existing observation/test calls these helpers.
     */
    internal fun gboardSingleCharacterReachesSyntheticEditor() {
        val lookup = JSONObject().put("complete", false).put("truncated", false)
            .put("visitedNodes", 0).put("matchingNodes", 0)
        val evidence = JSONObject().put("schema", 1).put("phase", "admission")
            .put("observationOnly", false).put("typingAttempted", false)
            .put("keyboardActionAttempts", 0).put("keyboardActionAccepted", JSONObject.NULL)
            .put("manualConnections", 0).put("inputInjection", false).put("fallbackUsed", false)
            .put("keyLookup", lookup).put("receiptLimitBytes", 16 * 1024)
            .put("automationRestore", JSONObject().put("attempted", false).put("verified", false))
        var primary: Throwable? = null
        try {
            val spec = requireGboardKeyInputAdmission(evidence)
            withGboardKeyWindowAccess(evidence) { auto ->
                evidence.put("phase", "focus-synthetic-editor")
                val view = focusField("富文字輸入", "editor", false)
                requireExpectedHost(view)
                var bodyFailure: Throwable? = null
                try {
                    waitFor("stock Gboard IME window did not become visible") { gboardKeyImeVisible(view) }
                    evidence.put("phase", "key-lookup")
                    withUniqueGboardKey(auto, spec.description, lookup) { key ->
                        evidence.put("phase", "dom-admission")
                        // The atomic DOM admission is AFTER the complete uniqueness query.
                        val before = gboardKeyDomSnapshot(view)
                        evidence.put("domBefore", before)
                        assertGboardKeyDom(before, "")
                        assertEquals("input event before the sole key action", 0, before.getInt("inputs"))
                        assertTrue("IME hidden before keyboard action", gboardKeyImeVisible(view))
                        evidence.put("phase", "single-key-action-click")
                            .put("keyboardActionAttempts", 1).put("typingAttempted", true)
                            .put("actionElapsedRealtimeMs", SystemClock.elapsedRealtime())
                        // One attempt, including a throw/false return. Never reacquire and retry.
                        val accepted = key.performAction(AccessibilityNodeInfo.ACTION_CLICK)
                        evidence.put("keyboardActionAccepted", accepted)
                        assertTrue("Gboard key ACTION_CLICK rejected", accepted)
                        evidence.put("phase", "dom-delivery")
                        val deliveryStart = SystemClock.elapsedRealtime()
                        val deadline = deliveryStart + 5_000
                        var delivered: JSONObject? = null
                        var samples = 0
                        while (SystemClock.elapsedRealtime() < deadline) {
                            val sample = gboardKeyDomSnapshot(view)
                            samples++
                            evidence.put("domLastDelivery", sample).put("deliverySamples", samples)
                                .put("deliveryElapsedMs", SystemClock.elapsedRealtime() - deliveryStart)
                            assertTrue("DOM delivery snapshot exceeded deadline", SystemClock.elapsedRealtime() <= deadline)
                            val value = sample.getString("value")
                            // A different nonempty value is a failure, not a transient to retry away.
                            assertGboardKeyDom(sample, if (value.isEmpty()) "" else spec.character)
                            if (value == spec.character) { delivered = sample; break }
                            SystemClock.sleep(100)
                        }
                        assertNotNull("single Gboard key did not deliver the expected character", delivered)
                        evidence.put("domDelivery", delivered)
                            .put("deliveryElapsedMs", SystemClock.elapsedRealtime() - deliveryStart)
                        assertTrue("keyboard delivery did not emit an input event", delivered!!.getInt("inputs") > 0)
                        // No further keyboard/app AX actions, IC calls or dumpsys during settling.
                        evidence.put("phase", "dom-endpoint")
                        val settleStart = SystemClock.elapsedRealtime()
                        SystemClock.sleep(750)
                        val endpoint = gboardKeyDomSnapshot(view)
                        evidence.put("domEndpoint", endpoint)
                            .put("endpointSettleElapsedMs", SystemClock.elapsedRealtime() - settleStart)
                        assertGboardKeyDom(endpoint, spec.character)
                        assertTrue("endpoint input event missing", endpoint.getInt("inputs") > 0)
                        assertTrue("keyboard input hid the IME", gboardKeyImeVisible(view))
                        // starts/updates/ends are observations, not test-IME composition assertions.
                        evidence.put("phase", "complete")
                    }
                } catch (failure: Throwable) {
                    bodyFailure = failure
                    throw failure
                } finally {
                    // Capture a failure endpoint too, before restoring UiAutomation flags.
                    try {
                        if (!evidence.has("domEndpoint")) evidence.put("domEndpoint", gboardKeyDomSnapshot(view))
                        val visible = gboardKeyImeVisible(view)
                        evidence.put("imeVisibleAfter", visible)
                        assertTrue("keyboard input hid the IME", visible)
                    } catch (failure: Throwable) {
                        evidence.put("endpointErrorType", failure.javaClass.simpleName)
                        val original = bodyFailure
                        if (original == null) throw failure else original.addSuppressed(failure)
                    }
                }
            }
        } catch (failure: Throwable) {
            primary = failure
            evidence.put("failurePhase", evidence.getString("phase"))
                .put("failureType", failure.javaClass.simpleName)
        } finally {
            evidence.put("truncated", lookup.optBoolean("truncated"))
                .put("status", if (primary == null) "passed" else "failed")
            var receipt = evidence.toString()
            if (receipt.toByteArray(Charsets.UTF_8).size > 16 * 1024) {
                val failure = AssertionError("single-key receipt exceeded byte bound")
                val original = primary
                if (original == null) primary = failure else original.addSuppressed(failure)
                // Never print an oversized receipt or silently turn truncation into a pass.
                receipt = JSONObject().put("schema", 1).put("status", "failed")
                    .put("phase", evidence.getString("phase")).put("truncated", true).put("cap", "receiptBytes")
                    .put("failureType", primary!!.javaClass.simpleName)
                    .put("keyboardActionAttempts", evidence.getInt("keyboardActionAttempts"))
                    .put("keyboardActionAccepted", evidence.get("keyboardActionAccepted"))
                    .put("manualConnections", 0).put("inputInjection", false).put("fallbackUsed", false)
                    .put("automationRestore", evidence.optJSONObject("automationRestore") ?: JSONObject.NULL).toString()
            }
            try {
                check(receipt.toByteArray(Charsets.UTF_8).size <= 16 * 1024)
                instrumentation.sendStatus(2, Bundle().apply { putString("gboard_single_character", receipt) })
            } catch (failure: Throwable) {
                val original = primary
                if (original == null) primary = failure else original.addSuppressed(failure)
            }
        }
        primary?.let { throw it }
    }

    private data class GboardKeyInputSpec(val description: String, val character: String)

    private fun requireGboardKeyInputAdmission(evidence: JSONObject): GboardKeyInputSpec {
        val args = InstrumentationRegistry.getArguments()
        assertEquals("explicit Gboard opt-in required", "true", args.getString("observeGboardKeyboard"))
        assertEquals("runner must attest fresh emulator", "true", args.getString("gboardProbeFreshEmulator"))
        assertEquals("runner must verify test IME disabled", "true", args.getString("gboardProbeSyntheticImeDisabled"))
        assertEquals("API35 only", 35, android.os.Build.VERSION.SDK_INT)
        assertTrue("emulator required", android.os.Build.HARDWARE in setOf("ranchu", "goldfish"))
        assertTrue("isolated QA required", context.packageName in
            setOf("io.woowtech.agent.pocomediaqa", "io.woowtech.assistant.dev"))
        assertEquals("unexpected test package", context.packageName + ".test", instrumentation.context.packageName)
        assertTrue("debug QA required", context.applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE != 0)
        assertNotNull("synthetic fixture required", BotServiceActivity.debugWebFixture)
        assertNotEquals("test IME must not be selected", "true", args.getString("testCompositionIme"))
        assertTrue("DONT_SUPPRESS required", automationFlags and android.app.UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES != 0)
        assertTrue("main-thread key query forbidden", Looper.myLooper() != Looper.getMainLooper())
        assertGboardKeySelected()
        val description = requireNotNull(args.getString("expectedGboardKeyDescription")) { "exact inventory key description required" }
        val character = requireNotNull(args.getString("expectedGboardCharacter")) { "expected single character required" }
        assertTrue("bounded nonempty description required", description.isNotBlank() && description.length <= 256)
        assertEquals("exactly one Unicode code point required", 1, character.codePointCount(0, character.length))
        val codePoint = character.codePointAt(0)
        assertTrue("printable non-whitespace scalar required", codePoint !in 0xD800..0xDFFF &&
            !Character.isISOControl(codePoint) && !Character.isWhitespace(codePoint))
        evidence.put("selector", JSONObject().put("contentDescription", description).put("expectedCharacter", character))
            .put("selectedIME", "com.google.android.inputmethod.latin/com.android.inputmethod.latin.LatinIME")
            .put("freshEmulatorAttested", true).put("syntheticImeDisabled", true)
            .put("syntheticImeDisabledVerification", "runner_ime_list_attestation")
        return GboardKeyInputSpec(description, character)
    }

    private fun assertGboardKeySelected() {
        assertEquals("stock Gboard must remain selected",
            ComponentName("com.google.android.inputmethod.latin", "com.android.inputmethod.latin.LatinIME"),
            ComponentName.unflattenFromString(Settings.Secure.getString(context.contentResolver, Settings.Secure.DEFAULT_INPUT_METHOD)))
    }

    private fun gboardKeyImeVisible(view: WebView): Boolean {
        var visible = false
        instrumentation.runOnMainSync { visible = view.rootWindowInsets?.isVisible(WindowInsets.Type.ime()) == true }
        return visible
    }

    private fun gboardKeyDomSnapshot(view: WebView): JSONObject = JSONObject(requireNotNull(jsString(view,
        "JSON.stringify({activeEditor:document.activeElement===document.getElementById('editor')," +
            "documentFocused:document.hasFocus(),value:document.getElementById('editor').textContent.slice(0,32)," +
            "valueLength:document.getElementById('editor').textContent.length," +
            "valueTruncated:document.getElementById('editor').textContent.length>32," +
            "textareaEmpty:document.getElementById('composer').value===''," +
            "starts:window.events.filter(e=>e.id==='editor'&&e.type==='compositionstart').length," +
            "updates:window.events.filter(e=>e.id==='editor'&&e.type==='compositionupdate').length," +
            "ends:window.events.filter(e=>e.id==='editor'&&e.type==='compositionend').length," +
            "inputs:window.events.filter(e=>e.id==='editor'&&e.type==='input').length," +
            "focusout:window.focusTrace.filter(e=>e.type==='focusout').length," +
            "submitCount:window.submitCount,buttonCount:window.buttonCount})")))
        .put("elapsedRealtimeMs", SystemClock.elapsedRealtime())

    private fun assertGboardKeyDom(snapshot: JSONObject, expected: String) {
        assertFalse("synthetic value exceeded bound", snapshot.getBoolean("valueTruncated"))
        assertTrue("synthetic editor lost focus", snapshot.getBoolean("activeEditor") && snapshot.getBoolean("documentFocused"))
        assertTrue("unrelated field changed", snapshot.getBoolean("textareaEmpty"))
        assertEquals("unexpected synthetic value", expected, snapshot.getString("value"))
        assertEquals("unexpected synthetic value length", expected.length, snapshot.getInt("valueLength"))
        for (name in listOf("focusout", "submitCount", "buttonCount"))
            assertEquals("keyboard action changed $name", 0, snapshot.getInt(name))
    }

    private fun withGboardKeyWindowAccess(evidence: JSONObject, action: (android.app.UiAutomation) -> Unit) {
        val restore = JSONObject().put("attempted", false).put("verified", false)
        evidence.put("automationRestore", restore).put("phase", "automation-windows-flag")
        var auto: android.app.UiAutomation? = null
        var saved: android.accessibilityservice.AccessibilityServiceInfo? = null
        var writeAttempted = false
        var primary: Throwable? = null
        try {
            val captured = instrumentation.getUiAutomation(automationFlags)
            auto = captured
            val original = requireNotNull(captured.serviceInfo)
            saved = original
            restore.put("flagsBefore", original.flags)
            val flags = original.flags or android.accessibilityservice.AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS
            if (flags != original.flags) {
                val parcel = android.os.Parcel.obtain()
                val modified = try {
                    original.writeToParcel(parcel, 0)
                    parcel.setDataPosition(0)
                    android.accessibilityservice.AccessibilityServiceInfo.CREATOR.createFromParcel(parcel)
                } finally { parcel.recycle() }
                modified.flags = flags
                writeAttempted = true
                captured.serviceInfo = modified
            }
            assertEquals("interactive-window flag missing", flags, requireNotNull(captured.serviceInfo).flags)
            action(captured)
        } catch (failure: Throwable) {
            primary = failure
            throw failure
        } finally {
            var cleanupFailure: Throwable? = null
            fun attempt(name: String, operation: () -> Unit) {
                try { operation() } catch (failure: Throwable) {
                    restore.put(name + "ErrorType", failure.javaClass.simpleName)
                    val original = primary ?: cleanupFailure
                    if (original == null) cleanupFailure = failure else original.addSuppressed(failure)
                }
            }
            val original = saved
            val captured = auto
            if (original != null && captured != null) {
                restore.put("attempted", writeAttempted)
                attempt("restore") { if (writeAttempted) captured.serviceInfo = original }
                attempt("verification") {
                    val current = requireNotNull(captured.serviceInfo)
                    val equal = current.flags == original.flags && current.eventTypes == original.eventTypes &&
                        current.feedbackType == original.feedbackType && current.notificationTimeout == original.notificationTimeout &&
                        current.packageNames?.toList() == original.packageNames?.toList()
                    restore.put("flagsAfter", current.flags).put("verified", equal)
                    assertTrue("UiAutomation serviceInfo restoration failed", equal)
                }
            }
            attempt("selectedIme") { assertGboardKeySelected() }
            cleanupFailure?.let {
                evidence.put("phase", "automation-restore")
                throw it
            }
        }
    }

    private fun withUniqueGboardKey(auto: android.app.UiAutomation, description: String,
        observation: JSONObject, action: (AccessibilityNodeInfo) -> Unit) {
        val gboard = "com.google.android.inputmethod.latin"
        val start = SystemClock.elapsedRealtime()
        val deadline = start + 12_000
        var visited = 0
        var matches = 0
        var candidate: AccessibilityNodeInfo? = null
        observation.put("limits", JSONObject().put("nodes", 256).put("depth", 32)
            .put("windows", 16).put("stringChars", 256).put("queryMs", 12_000))
        fun cap(name: String): Nothing {
            observation.put("truncated", true).put("cap", name)
            throw AssertionError("Gboard key lookup exceeded $name")
        }
        fun checkTime() { if (SystemClock.elapsedRealtime() >= deadline) cap("time") }
        fun bounded(value: CharSequence?): Any {
            if (value == null) return JSONObject.NULL
            if (value.length > 256) cap("string")
            return value.toString()
        }
        fun visit(node: AccessibilityNodeInfo, depth: Int, windowId: Int) {
            checkTime()
            if (depth > 32) cap("depth")
            if (visited >= 256) cap("nodes")
            visited++
            assertTrue("foreign IME subtree package", node.packageName?.toString() == gboard)
            assertEquals("IME subtree window changed", windowId, node.windowId)
            val label = bounded(node.contentDescription)
            if (label == description) {
                matches++
                if (candidate == null) candidate = AccessibilityNodeInfo.obtain(node)
            }
            for (index in 0 until node.childCount) {
                checkTime()
                if (depth == 32) cap("depth")
                if (visited >= 256) cap("nodes")
                val child = node.getChild(index)
                assertNotNull("IME node disappeared during lookup", child)
                try { visit(child!!, depth + 1, windowId) } finally { child?.recycle() }
            }
        }
        try {
            var windowPolls = 0
            var missingRootPolls = 0
            observation.put("missingRootPolls", 0)
            // Insets may precede root publication. Poll only until one complete IME root lookup;
            // a published tree with missing/duplicate keys is never retried.
            while (true) {
                checkTime()
                observation.put("windowPolls", ++windowPolls)
                val windows = auto.windows
                var publishedRoot: AccessibilityNodeInfo? = null
                var matchingWindows = 0
                var nullImeRoots = 0
                val typeCounts = JSONObject()
                observation.put("windowTypeCounts", typeCounts).put("matchingWindows", 0)
                try {
                    checkTime()
                    if (windows.size > 16) cap("windows")
                    for (window in windows) {
                        checkTime()
                        val type = window.type
                        typeCounts.put(type.toString(), typeCounts.optInt(type.toString()) + 1)
                        if (type != android.view.accessibility.AccessibilityWindowInfo.TYPE_INPUT_METHOD) continue
                        val root = window.root
                        if (root == null) { nullImeRoots++; continue }
                        try {
                            checkTime()
                            if (root.packageName?.toString() != gboard) continue
                            matchingWindows++
                            observation.put("matchingWindows", matchingWindows)
                            assertEquals("ambiguous Gboard windows", 1, matchingWindows)
                            assertTrue("invalid IME window identity", window.id >= 0)
                            assertEquals("IME root window changed", window.id, root.windowId)
                            observation.put("windowId", window.id).put("displayId", window.displayId)
                            publishedRoot = AccessibilityNodeInfo.obtain(root)
                        } finally { root.recycle() }
                    }
                    checkTime()
                    // A null additional IME root cannot establish uniqueness yet.
                    if (matchingWindows == 1 && nullImeRoots == 0) {
                        val root = requireNotNull(publishedRoot)
                        visit(root, 0, root.windowId)
                        checkTime()
                        observation.put("complete", true)
                        break
                    }
                    observation.put("missingRootPolls", ++missingRootPolls)
                } finally {
                    publishedRoot?.recycle()
                    windows.forEach { it.recycle() }
                    observation.put("visitedNodes", visited).put("matchingNodes", matches)
                        .put("nullImeRoots", nullImeRoots).put("queryElapsedMs", SystemClock.elapsedRealtime() - start)
                }
                checkTime()
                SystemClock.sleep(minOf(100L, (deadline - SystemClock.elapsedRealtime()).coerceAtLeast(0)))
            }
            assertEquals("exact key description must have one match in the complete tree", 1, matches)
            val key = requireNotNull(candidate)
            val actions = key.actionList
            if (actions.size > 32) cap("actions")
            val bounds = Rect().also { key.getBoundsInScreen(it) }
            observation.put("matchingNode", JSONObject().put("contentDescription", bounded(key.contentDescription))
                .put("resource", bounded(key.viewIdResourceName)).put("class", bounded(key.className))
                .put("windowId", key.windowId).put("packageMatchesGboard", key.packageName?.toString() == gboard)
                .put("visible", key.isVisibleToUser).put("enabled", key.isEnabled).put("clickable", key.isClickable)
                .put("bounds", org.json.JSONArray(listOf(bounds.left, bounds.top, bounds.right, bounds.bottom)))
                .put("actions", org.json.JSONArray(actions.map { it.id })))
            assertTrue("matching key is not visible/enabled", key.isVisibleToUser && key.isEnabled)
            assertTrue("matching key lacks ACTION_CLICK", actions.any { it.id == AccessibilityNodeInfo.ACTION_CLICK })
            checkTime()
            action(key)
        } finally { candidate?.recycle() }
    }

    internal enum class GboardChineseTarget(val id: String, val kind: String, val label: String,
        val valueProperty: String, val otherId: String, val otherValueProperty: String) {
        EDITOR("editor", "contenteditable", "富文字輸入", "textContent", "composer", "value"),
        TEXTAREA("composer", "textarea", "訊息輸入", "value", "editor", "textContent")
    }

    /** Fresh emulator only; the optional Chinese flow changes disposable Gboard preferences. */
    internal fun gboardLanguageSettingsInventory(chinese: Boolean = false,
        target: GboardChineseTarget = GboardChineseTarget.EDITOR, editing: Boolean = false) {
        val evidence = JSONObject().put("schema", 1).put("phase", "admission")
            .put("typingAttempts", 0).put("manualConnections", 0)
            .put("settingsKeyActions", 0).put("languageChangeActions", 0)
            .put("languageSelectionVerified", false)
        var primary: Throwable? = null
        try {
            require(chinese || target == GboardChineseTarget.EDITOR)
            require(!editing || (chinese && InstrumentationRegistry.getArguments()
                .getString("gboardEditingDisposable") == "true"))
            if (chinese) evidence.put("fieldId", target.id).put("fieldKind", target.kind)
            requireGboardKeyInputAdmission(evidence)
            assertEquals("explicit settings-only probe required", "true",
                InstrumentationRegistry.getArguments().getString("gboardLanguageInventory"))
            withGboardKeyWindowAccess(evidence) { auto ->
                evidence.put("phase", "focus-empty-${target.id}")
                val view = focusField(target.label, target.id, false)
                requireExpectedHost(view)
                waitFor("stock Gboard IME missing") { gboardKeyImeVisible(view) }
                val before = if (chinese) gboardChineseSnapshot(view, target) else gboardKeyDomSnapshot(view)
                evidence.put("domBefore", before)
                if (chinese) {
                    assertGboardChineseField(before)
                    assertEquals("unexpected synthetic value", "", before.getString("value"))
                    assertEquals("unexpected synthetic value length", 0, before.getInt("valueLength"))
                    for (name in listOf("focusout", "documentFocusout"))
                        assertEquals("keyboard action changed $name", 0, before.getInt(name))
                } else assertGboardKeyDom(before, "")
                val originalDocument = js(view, "performance.timeOrigin")
                assertNotNull("missing original document identity", originalDocument)
                evidence.put("phase", "settings-key")
                val lookup = JSONObject()
                evidence.put("settingsKeyLookup", lookup)
                withUniqueGboardKey(auto, "Settings", lookup) { key ->
                    evidence.put("settingsKeyActions", 1)
                    val accepted = key.performAction(AccessibilityNodeInfo.ACTION_CLICK)
                    evidence.put("settingsKeyAccepted", accepted)
                    assertTrue("settings navigation rejected", accepted)
                }
                var navigationFailure: Throwable? = null
                try {
                    evidence.put("phase", "settings-pages")
                    GboardLanguageInventory.collect(auto, evidence)
                    if (chinese) GboardChineseKeyboard(auto, evidence).configureTraditionalZhuyin()
                    evidence.put("phase", "complete")
                } catch (failure: Throwable) {
                    navigationFailure = failure
                    throw failure
                } finally {
                    try {
                      // Normal task return, not page reload/recreation or direct field focus.
                      // The same synthetic Activity/WebView must still exist, with no input.
                      // Use the exact existing service Activity, not the launcher/new service.
                      val returnIntent = BotServiceActivity.intent(context, services.single().id).apply {
                          addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK or android.content.Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)
                        }
                      context.startActivity(returnIntent)
                      waitFor("synthetic host did not return") { webReady() }
                      assertSame("settings navigation recreated WebView", view, web())
                      assertEquals("settings navigation reloaded document", originalDocument, js(view, "performance.timeOrigin"))
                      evidence.put("sameWebViewAndDocumentAfterReturn", true)
                      val after = if (chinese) gboardChineseSnapshot(view, target) else gboardKeyDomSnapshot(view)
                      evidence.put("domAfterReturn", after)
                      assertEquals("settings observation typed content", "", after.getString("value"))
                      assertTrue("settings observation changed other field",
                          after.getBoolean(if (chinese) "otherFieldEmpty" else "textareaEmpty"))
                      if (chinese) assertEquals("settings observation sent events to other field", 0,
                          after.getInt("otherFieldEvents"))
                      for (name in listOf("starts", "updates", "ends", "inputs", "submitCount", "buttonCount"))
                          assertEquals("settings observation changed $name", 0, after.getInt(name))
                      } catch (failure: Throwable) {
                      evidence.put("returnFailureType", failure.javaClass.simpleName)
                      if (navigationFailure != null) navigationFailure!!.addSuppressed(failure) else throw failure
                    }
                }
                if (chinese) actualTraditionalChineseKeys(auto, view, evidence, target)
                if (editing) actualTraditionalChineseEditing(auto, view, evidence, target)
            }
        } catch (failure: Throwable) {
            primary = failure
            evidence.put("failurePhase", evidence.getString("phase")).put("failureType", failure.javaClass.simpleName)
        } finally {
            evidence.put("status", if (primary == null) "observed" else "failed")
            var output = evidence.toString()
            if (output.toByteArray(Charsets.UTF_8).size > 440 * 1024) {
                evidence.remove("screens")
                evidence.put("status", "failed").put("screensOmitted", true)
                val failure = AssertionError("settings receipt cap exceeded")
                if (primary == null) primary = failure else primary!!.addSuppressed(failure)
                output = evidence.toString()
            }
            try { instrumentation.sendStatus(2, Bundle().apply { putString(if (chinese) "gboard_traditional_chinese" else "gboard_language_inventory", output) }) }
            catch (failure: Throwable) { if (primary == null) primary = failure else primary!!.addSuppressed(failure) }
        }
        primary?.let { throw it }
    }

    private fun actualTraditionalChineseKeys(auto: android.app.UiAutomation, view: WebView, evidence: JSONObject,
        target: GboardChineseTarget) {
        val keyboard = GboardChineseKeyboard(auto, evidence)
        evidence.put("phase", "refocus-after-settings")
        val focused = focusField(target.label, target.id, false)
        assertSame("settings return must preserve product WebView", view, focused)
        waitFor("configured Gboard did not return") { gboardKeyImeVisible(view) }
        val states = org.json.JSONArray()
        evidence.put("chineseStates", states).put("manualConnections", 0).put("webTextInjection", false)
        fun snapshot(name: String): JSONObject {
            val state = gboardChineseSnapshot(view, target)
            states.put(JSONObject().put("name", name).put("dom", state))
            assertGboardChineseField(state)
            return state
        }
        fun unchanged(before: JSONObject, after: JSONObject) {
            for (key in listOf("value", "valueLength", "starts", "updates", "ends", "inputs", "focusout", "documentFocusout", "submitCount", "buttonCount"))
                assertEquals("keyboard activation changed $key", before.get(key), after.get(key))
        }
        evidence.put("selector", JSONObject().put("phoneticKeys", org.json.JSONArray(listOf("ㄋ", "ㄧ", "ˇ")))
            .put("candidate", "你"))
        val beforeLanguageSwitch = snapshot("beforeLanguageSwitch")
        assertEquals("must start with an empty document", "", beforeLanguageSwitch.getString("value"))
        keyboard.activateConfiguredZhuyin()
        unchanged(beforeLanguageSwitch, snapshot("beforeKeys"))
        for (symbol in listOf("ㄋ", "ㄧ", "ˇ")) {
            keyboard.key(symbol)
            snapshot("afterKey_$symbol")
        }
        val composing = snapshot("beforeRepeatClick")
        evidence.put("domCompositionObserved", composing.getInt("starts") > composing.getInt("ends"))
        withFocusedGboardChineseField(auto, view, evidence, target) { field ->
            val before = snapshot("immediatelyBeforeRepeatClick")
            evidence.put("repeatClickAttempts", 1)
            assertTrue("repeat field click refused", field.performAction(AccessibilityNodeInfo.ACTION_CLICK))
            SystemClock.sleep(750)
            unchanged(before, snapshot("afterRepeatClick"))
        }
        keyboard.commitNi()
        waitFor("actual candidate did not reach WebView") {
            jsString(view, "document.getElementById('${target.id}').${target.valueProperty}") == "你"
        }
        val committed = snapshot("candidateCommitted")
        assertEquals("actual candidate mismatch", "你", committed.getString("value"))
        assertTrue("actual candidate caused no DOM input", committed.getInt("inputs") > 0)
        assertEquals("candidate left DOM composition open", committed.getInt("starts"), committed.getInt("ends"))
        evidence.put("committedChineseVerified", true).put("languageSelectionVerified", true)
            .put("phase", "keyboard-reopen")
        instrumentation.runOnMainSync {
            val manager = context.getSystemService(InputMethodManager::class.java)
            evidence.put("hideRequested", manager.hideSoftInputFromWindow(view.windowToken, 0))
        }
        waitFor("configured keyboard did not hide") { !gboardKeyImeVisible(view) }
        val hidden = snapshot("hiddenCommittedDraft")
        assertEquals("hide changed committed draft", "你", hidden.getString("value"))
        unchanged(committed, hidden)
        withFocusedGboardChineseField(auto, view, evidence, target) { field ->
            evidence.put("reopenClickAttempts", 1)
            assertTrue("reopen field click refused", field.performAction(AccessibilityNodeInfo.ACTION_CLICK))
            waitFor("configured keyboard did not reopen") { gboardKeyImeVisible(view) }
            unchanged(hidden, snapshot("reopenedCommittedDraft"))
        }
        evidence.put("committedDraftReopenVerified", true).put("phase", "complete")
    }

    /** Fresh disposable emulator only. Paste is an AX action, replacement uses real Gboard keys.
     * No JS text writes, manual InputConnection, key injection, menu/coordinate guesses or retries.
     */
    private fun actualTraditionalChineseEditing(auto: android.app.UiAutomation, view: WebView,
        evidence: JSONObject, target: GboardChineseTarget) {
        val edit = JSONObject().put("schema", 1).put("fieldId", target.id).put("fieldKind", target.kind)
            .put("status", "started").put("clipboardWritten", false).put("clipboardCleared", false)
        evidence.put("editing", edit).put("phase", "chinese-selection-paste-replacement")
        val states = org.json.JSONArray()
        val selections = org.json.JSONArray()
        edit.put("states", states).put("selectionActions", selections)
        val manager = context.getSystemService(android.content.ClipboardManager::class.java)
        val originalDocument = js(view, "performance.timeOrigin")
        assertNotNull(originalDocument)
        val clipboardLabel = "WOOW synthetic editing"
        val pastedText = "您好🙂"
        var wroteClipboard = false
        var primary: Throwable? = null
        fun state(name: String): JSONObject {
            val dom = gboardChineseSnapshot(view, target)
            states.put(JSONObject().put("name", name).put("dom", dom))
            assertGboardChineseField(dom)
            assertSame("editing recreated WebView", view, web())
            assertEquals("editing reloaded document", originalDocument, js(view, "performance.timeOrigin"))
            return dom
        }
        fun equalEvents(before: JSONObject, after: JSONObject) {
            for (key in listOf("value", "valueLength", "starts", "updates", "ends", "inputs", "focusout",
                "documentFocusout", "submitCount", "buttonCount", "selectionStart", "selectionEnd"))
                assertEquals("editing changed $key unexpectedly", before.get(key), after.get(key))
        }
        fun selectFirstCharacter() {
            val record = JSONObject().put("start", 0).put("end", 1).put("attempts", 1)
            selections.put(record)
            withFocusedGboardChineseField(auto, view, evidence, target) { field ->
                assertTrue("selection action unavailable", field.actionList.any { it.id == AccessibilityNodeInfo.ACTION_SET_SELECTION })
                val accepted = field.performAction(AccessibilityNodeInfo.ACTION_SET_SELECTION, Bundle().apply {
                    putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_START_INT, 0)
                    putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_END_INT, 1)
                })
                record.put("accepted", accepted)
                assertTrue("single selection refused", accepted)
            }
            waitFor("selection did not reach selected DOM field") {
                val s = gboardChineseSnapshot(view, target)
                s.getInt("selectionStart") == 0 && s.getInt("selectionEnd") == 1
            }
            val s = gboardChineseSnapshot(view, target)
            record.put("domStart", s.getInt("selectionStart")).put("domEnd", s.getInt("selectionEnd"))
        }
        try {
            instrumentation.runOnMainSync {
                edit.put("clipboardInitiallyEmpty", !manager.hasPrimaryClip())
            }
            assertTrue("fresh emulator clipboard must be empty; leave unknown content untouched", edit.getBoolean("clipboardInitiallyEmpty"))
            assertEquals("actual Gboard starting draft missing", "你", gboardChineseSnapshot(view, target).getString("value"))
            selectFirstCharacter()
            val before = state("beforePaste")
            instrumentation.runOnMainSync {
                // Mark ownership before the system call, so cleanup runs even after partial failure.
                wroteClipboard = true
                manager.setPrimaryClip(android.content.ClipData.newPlainText(clipboardLabel, pastedText))
                edit.put("clipboardWritten", true)
            }
            withFocusedGboardChineseField(auto, view, evidence, target) { field ->
                assertTrue("paste action unavailable", field.actionList.any { it.id == AccessibilityNodeInfo.ACTION_PASTE })
                edit.put("pasteActions", 1)
                val accepted = field.performAction(AccessibilityNodeInfo.ACTION_PASTE)
                edit.put("pasteAccepted", accepted)
                assertTrue("single paste refused", accepted)
            }
            waitFor("paste did not reach WebView") {
                jsString(view, "document.getElementById('${target.id}').${target.valueProperty}") == pastedText
            }
            val pasted = state("pasted")
            assertEquals("UTF16 emoji boundary", 4, pasted.getInt("valueLength"))
            assertEquals(4, pasted.getInt("selectionStart")); assertEquals(4, pasted.getInt("selectionEnd"))
            assertTrue("paste delivered no input event", pasted.getInt("inputs") > before.getInt("inputs"))
            assertEquals(pasted.getInt("starts"), pasted.getInt("ends"))
            selectFirstCharacter()
            val selected = state("selectedForReplacement")
            // Selection changes range only, never text or input/composition counters.
            equalEvents(JSONObject(pasted.toString()).put("selectionStart", 0).put("selectionEnd", 1), selected)
            val phoneticBefore = evidence.getInt("phoneticKeyActions")
            val candidateBefore = evidence.getInt("candidateActions")
            val keyboard = GboardChineseKeyboard(auto, evidence)
            for (symbol in listOf("ㄋ", "ㄧ", "ˇ")) keyboard.key(symbol)
            keyboard.commitNi()
            edit.put("replacementPhoneticActions", evidence.getInt("phoneticKeyActions") - phoneticBefore)
                .put("replacementCandidateActions", evidence.getInt("candidateActions") - candidateBefore)
            waitFor("real Gboard did not replace selected Chinese character") {
                jsString(view, "document.getElementById('${target.id}').${target.valueProperty}") == "你好🙂"
            }
            val replaced = state("replaced")
            assertEquals(4, replaced.getInt("valueLength"))
            assertEquals(1, replaced.getInt("selectionStart")); assertEquals(1, replaced.getInt("selectionEnd"))
            assertTrue("replacement delivered no input event", replaced.getInt("inputs") > selected.getInt("inputs"))
            assertEquals("replacement left composition open", replaced.getInt("starts"), replaced.getInt("ends"))
            for (key in listOf("focusout", "documentFocusout"))
                assertEquals("replacement blurred field", before.getInt(key), replaced.getInt(key))
            instrumentation.runOnMainSync {
                context.getSystemService(InputMethodManager::class.java).hideSoftInputFromWindow(view.windowToken, 0)
            }
            waitFor("editing keyboard did not hide") { !gboardKeyImeVisible(view) }
            equalEvents(replaced, state("hidden"))
            withFocusedGboardChineseField(auto, view, evidence, target) { field ->
                assertTrue("editing reopen click refused", field.performAction(AccessibilityNodeInfo.ACTION_CLICK))
                waitFor("editing keyboard did not reopen") { gboardKeyImeVisible(view) }
            }
            equalEvents(replaced, state("reopened"))
            edit.put("sameDocument", true).put("status", "passed")
        } catch (failure: Throwable) {
            primary = failure
            edit.put("status", "failed").put("failureType", failure.javaClass.simpleName)
        } finally {
            if (wroteClipboard) try {
                instrumentation.runOnMainSync {
                    val clip = manager.primaryClip
                    // Never erase an unrecognized concurrent clipboard change or record its contents.
                    check(clip == null || (clip.itemCount == 1 && clip.description.label?.toString() == clipboardLabel &&
                        clip.getItemAt(0).text?.toString() == pastedText)) { "Synthetic clipboard ownership changed" }
                    manager.clearPrimaryClip()
                    edit.put("clipboardCleared", true).put("clipboardEmptyAfter", !manager.hasPrimaryClip())
                    check(edit.getBoolean("clipboardEmptyAfter")) { "Synthetic clipboard not cleared" }
                }
            } catch (failure: Throwable) {
                edit.put("status", "failed").put("cleanupFailureType", failure.javaClass.simpleName)
                if (primary == null) primary = failure else primary!!.addSuppressed(failure)
            }
        }
        primary?.let { throw it }
        evidence.put("phase", "complete")
    }

    /** Actual stock-IME panels; unlike the prior AX paste case, the clipboard tile
     * must deliver the value. Fresh disposable API35 only, no user clipboard/history.
     */
    internal fun gboardPanelInput(emoji: Boolean, target: GboardChineseTarget = GboardChineseTarget.EDITOR,
        verifyOwnedHistory: Boolean = true, onboardingButton: Boolean = false) {
        val panel = if (emoji) "emoji" else if (verifyOwnedHistory) "clipboard" else "clipboard-draft"
        val evidence = JSONObject().put("schema", 1).put("panel", panel)
            .put("fieldId", target.id).put("fieldKind", target.kind).put("phase", "admission")
            .put("manualConnections", 0).put("webTextInjection", false).put("axPasteUsed", false)
            .put("disposableAvdRequired", true).put("privatePreferencesRestored", false)
            .put("clipboardWritten", false).put("states", org.json.JSONArray())
        if (!emoji) evidence.put("historyCleanupRequested", verifyOwnedHistory)
        if (onboardingButton) evidence.put("clipboardEnableControl", "onboarding-button")
        val expected = if (emoji) "😀" else "面板測試🙂"
        val clipboardLabel = "WOOW synthetic panel"
        val manager = context.getSystemService(android.content.ClipboardManager::class.java)
        var wroteClipboard = false
        var primary: Throwable? = null
        try {
            if (onboardingButton) {
                check(!emoji && !verifyOwnedHistory)
                val method = when (target) {
                    GboardChineseTarget.EDITOR -> "actualGboardEditorClipboardDraftViaOnboardingButton"
                    GboardChineseTarget.TEXTAREA -> "actualGboardTextareaClipboardDraftViaOnboardingButton"
                }
                val args = InstrumentationRegistry.getArguments()
                check(args.getString("gboardClipboardOnboardingButton") == "true")
                check(args.getString("class") == "com.wangzan101.mika.woowbot.BotWebExistingTalkBackDeviceTest#$method")
                check(args.getString("gboardPanelEventTrace") == null)
            }
            assertEquals("explicit panel opt-in required", "true",
                InstrumentationRegistry.getArguments().getString("gboardPanelsDisposable"))
            requireGboardKeyInputAdmission(evidence)
            withGboardKeyWindowAccess(evidence) { auto ->
                val view = focusField(target.label, target.id, false)
                requireExpectedHost(view)
                waitFor("stock keyboard missing") { gboardKeyImeVisible(view) }
                val document = js(view, "performance.timeOrigin")
                assertNotNull(document)
                fun snapshot(name: String, value: String): JSONObject {
                    val state = gboardChineseSnapshot(view, target)
                    evidence.getJSONArray("states").put(JSONObject().put("name", name).put("dom", state))
                    assertSame("panel recreated WebView", view, web())
                    assertEquals("panel reloaded document", document, js(view, "performance.timeOrigin"))
                    assertGboardChineseField(state)
                    assertEquals("panel text mismatch", value, state.getString("value"))
                    assertEquals("panel UTF16 mismatch", value.length, state.getInt("valueLength"))
                    assertEquals("panel left composition open", state.getInt("starts"), state.getInt("ends"))
                    assertEquals("panel blurred field", 0, state.getInt("focusout"))
                    assertEquals("panel blurred document field", 0, state.getInt("documentFocusout"))
                    return state
                }
                val before = snapshot("before", "")
                for (key in listOf("inputs", "starts", "updates", "ends"))
                    assertEquals("unexpected input before panel", 0, before.getInt(key))
                val controls = GboardPanelControls(auto, evidence)
                if (emoji) {
                    // abb123's actual stock keyboard exposes this dedicated control.
                    // Its Sticker Keyboard toolbar did not expose the expected emoji tab.
                    controls.action("open_emoji_panel", setOf("Emoji button"))
                    controls.emojiReady()
                    assertEquals("panel navigation typed text", 0, snapshot("panelReady", "").getInt("inputs"))
                    controls.action("insert_emoji", setOf("grinning face", "😀"))
                } else {
                    instrumentation.runOnMainSync { evidence.put("clipboardInitiallyEmpty", !manager.hasPrimaryClip()) }
                    assertTrue("unknown clipboard must remain untouched", evidence.getBoolean("clipboardInitiallyEmpty"))
                    controls.action("open_clipboard_panel", setOf("Clipboard"))
                    controls.enableClipboard(onboardingButton)
                    assertEquals("panel navigation typed text", 0, snapshot("panelReady", "").getInt("inputs"))
                    instrumentation.runOnMainSync {
                        wroteClipboard = true
                        manager.setPrimaryClip(android.content.ClipData.newPlainText(clipboardLabel, expected))
                        evidence.put("clipboardWritten", true)
                    }
                    controls.action("paste_clipboard_tile", setOf(expected), inClipboard = true)
                }
                evidence.put("phase", "panel_delivery")
                waitFor("single panel action did not deliver text") {
                    jsString(view, "document.getElementById('${target.id}').${target.valueProperty}") == expected
                }
                val delivered = snapshot("delivered", expected)
                assertTrue("no panel input event", delivered.getInt("inputs") > before.getInt("inputs"))
                assertEquals(expected.length, delivered.getInt("selectionStart"))
                assertEquals(expected.length, delivered.getInt("selectionEnd"))
                evidence.put("singlePanelDeliveryVerified", true)
                if (!emoji && verifyOwnedHistory) {
                    // Observe whether the public panel stayed open or returned to keys.
                    // Reopen only in the latter state; a suggestion strip is not the panel.
                    controls.prepareClipboardCleanup(expected)
                    val cleanupStates = org.json.JSONArray()
                    evidence.put("cleanupDomStates", cleanupStates)
                    controls.inspectClipboardEdit(expected) { name ->
                        // Record before asserting so changed DOM survives a failed cleanup probe.
                        val state = gboardChineseSnapshot(view, target)
                        cleanupStates.put(JSONObject().put("name", name).put("dom", state))
                        assertSame("clipboard edit recreated WebView", view, web())
                        assertEquals("clipboard edit reloaded document", document, js(view, "performance.timeOrigin"))
                        assertGboardChineseField(state)
                        for (key in listOf("fieldId", "fieldKind", "value", "valueLength", "valueTruncated",
                            "inputs", "starts", "updates", "ends", "lastInputIsComposing", "lastCompositionBoundary",
                            "selectionStart", "selectionEnd", "activeField", "documentFocused", "focusout",
                            "documentFocusout", "otherFieldEmpty", "otherFieldEvents", "submitCount", "buttonCount"))
                            assertEquals("clipboard edit changed $key", delivered.get(key), state.get(key))
                    }
                    // The current inventory-only candidate always throws above. Keep the
                    // success gate: neither accepted navigation nor clipboard clearing proves deletion.
                    assertTrue("owned history removal unverified", evidence.optBoolean("ownedHistoryTileRemoved", false))
                    // Removing a history item must not remove or repeat the pasted text.
                    evidence.put("phase", "panel_deletion_dom")
                    val afterDelete = gboardChineseSnapshot(view, target)
                    assertEquals(expected, afterDelete.getString("value"))
                    assertEquals(delivered.getInt("inputs"), afterDelete.getInt("inputs"))
                }
                evidence.put("phase", "panel_hide")
                instrumentation.runOnMainSync {
                    context.getSystemService(InputMethodManager::class.java).hideSoftInputFromWindow(view.windowToken, 0)
                }
                waitFor("panel keyboard did not hide") { !gboardKeyImeVisible(view) }
                val hidden = snapshot("hidden", expected)
                evidence.put("phase", "panel_reopen")
                withFocusedGboardChineseField(auto, view, evidence, target) { field ->
                    evidence.put("reopenActions", 1)
                    assertTrue("panel reopen refused", field.performAction(AccessibilityNodeInfo.ACTION_CLICK))
                    waitFor("panel keyboard did not reopen") { gboardKeyImeVisible(view) }
                }
                val reopened = snapshot("reopened", expected)
                for (state in listOf(hidden, reopened)) for (key in listOf("starts", "updates", "ends", "inputs",
                    "selectionStart", "selectionEnd", "focusout", "documentFocusout"))
                    assertEquals("panel reopen changed $key", delivered.get(key), state.get(key))
                evidence.put("sameDocument", true).put("draftReopenVerified", true).put("phase", "complete")
            }
        } catch (failure: Throwable) {
            primary = failure
            evidence.put("failurePhase", evidence.getString("phase")).put("failureType", failure.javaClass.simpleName)
        } finally {
            if (wroteClipboard) try {
                instrumentation.runOnMainSync {
                    val clip = manager.primaryClip
                    check(clip == null || (clip.itemCount == 1 && clip.description.label?.toString() == clipboardLabel &&
                        clip.getItemAt(0).text?.toString() == expected)) { "Clipboard ownership changed" }
                    manager.clearPrimaryClip()
                    evidence.put("clipboardCleared", true).put("clipboardEmptyAfter", !manager.hasPrimaryClip())
                    check(evidence.getBoolean("clipboardEmptyAfter"))
                }
            } catch (failure: Throwable) {
                evidence.put("cleanupFailureType", failure.javaClass.simpleName)
                if (primary == null) primary = failure else primary!!.addSuppressed(failure)
            }
            evidence.put("status", if (primary == null) "passed" else "failed")
            try {
                val output = evidence.toString()
                check(output.toByteArray(Charsets.UTF_8).size <= 32 * 1024)
                instrumentation.sendStatus(2, Bundle().apply { putString("gboard_panel_result", output) })
            } catch (failure: Throwable) {
                if (primary == null) primary = failure else primary!!.addSuppressed(failure)
            }
        }
        primary?.let { throw it }
    }

    /** Read only; field counts are scoped by id; documentFocusout retains the legacy whole-page guard. */
    private fun gboardChineseSnapshot(view: WebView, target: GboardChineseTarget): JSONObject {
        val state = JSONObject(requireNotNull(jsString(view, """
            (()=>{const field=document.getElementById('${target.id}'), value=field.${target.valueProperty};
            const e=window.events.filter(e=>e.id==='${target.id}'), c=t=>e.filter(x=>x.type===t).length;
            const input=e.filter(x=>x.type==='input').slice(-1)[0],
            boundary=e.filter(x=>x.type==='compositionstart'||x.type==='compositionend').slice(-1)[0];
            const sel=window.getSelection();
            const offset=(node,offset)=>{if(!node||!field.contains(node))return -1;
              const r=document.createRange();r.selectNodeContents(field);r.setEnd(node,offset);return r.toString().length;};
            const range=sel&&sel.rangeCount===1?sel.getRangeAt(0):null;
            return JSON.stringify({fieldId:'${target.id}',fieldKind:'${target.kind}',
            selectionStart:field.tagName==='TEXTAREA'?field.selectionStart:range?offset(range.startContainer,range.startOffset):-1,
            selectionEnd:field.tagName==='TEXTAREA'?field.selectionEnd:range?offset(range.endContainer,range.endOffset):-1,
            activeField:document.activeElement===field,documentFocused:document.hasFocus(),
            value:value.slice(0,32),valueLength:value.length,valueTruncated:value.length>32,
            otherFieldEmpty:document.getElementById('${target.otherId}').${target.otherValueProperty}==='',
            otherFieldEvents:window.events.filter(e=>e.id==='${target.otherId}').length,
            starts:c('compositionstart'),updates:c('compositionupdate'),ends:c('compositionend'),inputs:c('input'),
            lastInputIsComposing:input?input.composing:null,lastCompositionBoundary:boundary?boundary.type:null,
            focusout:window.focusTrace.filter(e=>e.id==='${target.id}'&&e.type==='focusout').length,
            documentFocusout:window.focusTrace.filter(e=>e.type==='focusout').length,
            submitCount:window.submitCount,buttonCount:window.buttonCount});})()
        """))).put("elapsedRealtimeMs", SystemClock.elapsedRealtime())
        // These legacy names describe the editor only; never label the textarea itself as empty.
        if (target == GboardChineseTarget.EDITOR) state
            .put("activeEditor", state.getBoolean("activeField"))
            .put("textareaEmpty", state.getBoolean("otherFieldEmpty"))
        return state
    }

    private fun assertGboardChineseField(state: JSONObject) {
        assertTrue("other field changed", state.getBoolean("otherFieldEmpty"))
        assertEquals("other field received input/composition events", 0, state.getInt("otherFieldEvents"))
        assertFalse("text bound exceeded", state.getBoolean("valueTruncated"))
        assertTrue("selected field not active", state.getBoolean("activeField") && state.getBoolean("documentFocused"))
        assertEquals("unexpected submit", 0, state.getInt("submitCount"))
        assertEquals("unexpected button", 0, state.getInt("buttonCount"))
    }

    /** Chinese-only locator; English activation helpers and their receipts stay unchanged. */
    private fun withFocusedGboardChineseField(auto: android.app.UiAutomation, view: WebView, evidence: JSONObject,
        target: GboardChineseTarget, action: (AccessibilityNodeInfo) -> Unit) {
        val start = SystemClock.elapsedRealtime()
        val deadline = start + 12_000
        val lookup = JSONObject().put("complete", false).put("truncated", false)
            .put("fieldId", target.id).put("fieldKind", target.kind)
            .put("limits", JSONObject().put("nodes", 256).put("depth", 32).put("queryMs", 12_000))
        evidence.put("fieldLookup", lookup)
        if (target == GboardChineseTarget.EDITOR) evidence.put("editorLookup", lookup)
        var visited = 0
        var matching = 0
        var candidate: AccessibilityNodeInfo? = null
        fun bounded(within: Boolean) {
            if (!within) { lookup.put("truncated", true); throw AssertionError("field lookup exceeded bound") }
        }
        var windowId = -1
        instrumentation.runOnMainSync {
            val source = AccessibilityNodeInfo(view)
            try { windowId = source.windowId } finally { source.recycle() }
        }
        fun visit(node: AccessibilityNodeInfo, depth: Int) {
            bounded(SystemClock.elapsedRealtime() < deadline && depth <= 32 && visited < 256)
            visited++
            assertEquals("app subtree window mismatch", windowId, node.windowId)
            if (node.packageName?.toString() == context.packageName && node.isEditable && node.isFocused &&
                node.isVisibleToUser && node.isEnabled && WebFocusNodeLabels.ownLabel(node, target.label) &&
                node.actionList.any { it.id == AccessibilityNodeInfo.ACTION_CLICK }) {
                matching++
                if (candidate == null) candidate = AccessibilityNodeInfo.obtain(node)
            }
            for (index in 0 until node.childCount) {
                bounded(depth < 32 && visited < 256 && SystemClock.elapsedRealtime() < deadline)
                val child = requireNotNull(node.getChild(index)) { "app subtree child missing" }
                try { visit(child, depth + 1) } finally { child.recycle() }
            }
        }
        assertTrue("native app window missing", windowId >= 0)
        bounded(SystemClock.elapsedRealtime() < deadline)
        val windows = auto.windows
        try {
            bounded(windows.size <= 16 && SystemClock.elapsedRealtime() < deadline)
            val matches = windows.filter { it.id == windowId &&
                it.type == android.view.accessibility.AccessibilityWindowInfo.TYPE_APPLICATION }
            assertEquals("expected one native app window", 1, matches.size)
            val root = requireNotNull(matches.single().root)
            try {
                visit(root, 0)
                bounded(SystemClock.elapsedRealtime() < deadline)
                lookup.put("complete", true).put("queryElapsedMs", SystemClock.elapsedRealtime() - start)
                assertEquals("expected exactly one focused selected field", 1, matching)
                val field = requireNotNull(candidate)
                evidence.put("fieldWindowId", field.windowId).put("nativeWindowId", windowId)
                if (target == GboardChineseTarget.EDITOR) evidence.put("editorWindowId", field.windowId)
                action(field)
            } finally { root.recycle() }
        } finally {
            candidate?.recycle()
            windows.forEach { it.recycle() }
            lookup.put("visitedNodes", visited).put("matchingNodes", matching)
            if (!lookup.has("queryElapsedMs")) lookup.put("queryElapsedMs", SystemClock.elapsedRealtime() - start)
        }
    }

    /** Independent actual-Gboard candidates; The observed '.' key's commit semantics are assertions to test. */
    internal fun actualGboardEditorActivation(reopen: Boolean) {
        val method = "com.wangzan101.mika.woowbot.BotWebExistingTalkBackDeviceTest#" +
            if (reopen) "actualGboardEditorCommittedDraftReopens" else "actualGboardEditorRepeatPreservesComposition"
        val prerequisite = JSONObject().put("receiptKey", "gboard_single_character").put("completed", false)
        val evidence = JSONObject().put("schema", 1).put("method", method).put("phase", "admission")
            .put("mode", if (reopen) "committed_reopen" else "live_repeat").put("prerequisite", prerequisite)
            .put("manualConnections", 0).put("inputInjection", false).put("fallbackUsed", false)
            .put("commitKeyActionAttempts", 0).put("editorActionAttempts", 0).put("truncated", false)
            .put("commitKeyActionAccepted", JSONObject.NULL).put("editorActionAccepted", JSONObject.NULL)
            .put("receiptLimitBytes", 16 * 1024)
            .put("automationRestore", JSONObject().put("attempted", false).put("verified", false))
        var primary: Throwable? = null
        fun composition(snapshot: JSONObject, committed: Boolean) {
            assertGboardKeyDom(snapshot, if (committed) "N." else "N")
            assertEquals("one composition start required", 1, snapshot.getInt("starts"))
            assertEquals("unexpected composition end", if (committed) 1 else 0, snapshot.getInt("ends"))
            assertEquals("unexpected last composition boundary", if (committed) "compositionend" else "compositionstart",
                snapshot.getString("lastCompositionBoundary"))
            if (!committed) assertTrue("last input must still compose", snapshot.getBoolean("lastInputIsComposing"))
        }
        try {
            val spec = requireGboardKeyInputAdmission(evidence)
            assertEquals("fixed observed key required", "N", spec.description)
            assertEquals("fixed expected character required", "N", spec.character)
            evidence.put("phase", "single-character-prerequisite")
            gboardSingleCharacterReachesSyntheticEditor() // Its original receipt remains separate and unchanged.
            prerequisite.put("completed", true)
            withGboardKeyWindowAccess(evidence) { auto ->
                val view = requireNotNull(web())
                fun snapshot(name: String) = gboardActivationSnapshot(view).also { evidence.put(name, it) }
                try {
                    if (reopen) {
                        evidence.put("phase", "commit-key-lookup")
                        val lookup = JSONObject().put("complete", false).put("truncated", false)
                        evidence.put("commitKeyLookup", lookup).put("commitKeySelector", ".")
                        withUniqueGboardKey(auto, ".", lookup) { key ->
                            evidence.put("phase", "commit-key-admission")
                            assertTrue("IME hidden before commit key", gboardKeyImeVisible(view))
                            composition(snapshot("beforeCommitKey"), false)
                            evidence.put("phase", "commit-key-action").put("commitKeyActionAttempts", 1)
                            val accepted = key.performAction(AccessibilityNodeInfo.ACTION_CLICK)
                            evidence.put("commitKeyActionAccepted", accepted)
                            assertTrue("commit-key ACTION_CLICK rejected", accepted)
                        }
                        evidence.put("phase", "commit-delivery-admission")
                        val deadline = SystemClock.elapsedRealtime() + 5_000
                        while (true) {
                            val sample = snapshot("commitDelivery")
                            assertGboardKeyDom(sample, if (sample.getString("value") == "N") "N" else "N.")
                            assertEquals("commit key restarted composition", 1, sample.getInt("starts"))
                            assertTrue("commit key ended composition more than once", sample.getInt("ends") in 0..1)
                            assertTrue("commit-key delivery timed out", SystemClock.elapsedRealtime() <= deadline)
                            if (sample.getString("value") == "N." && sample.getInt("ends") == 1) {
                                composition(sample, true)
                                break
                            }
                            SystemClock.sleep(100)
                        }
                        // No hide unless the real key produced this exact committed draft.
                        evidence.put("phase", "hide-ime")
                        assertTrue("IME already hidden before hide request", gboardKeyImeVisible(view))
                        instrumentation.runOnMainSync {
                            evidence.put("hideAccepted", context.getSystemService(InputMethodManager::class.java)
                                .hideSoftInputFromWindow(view.windowToken, 0))
                        }
                        waitFor("Gboard IME did not hide") { !gboardKeyImeVisible(view) }
                        evidence.put("hiddenImeVisible", false)
                    }
                    evidence.put("phase", "focused-editor-lookup")
                    withFocusedGboardEditor(auto, view, evidence) { editor ->
                        evidence.put("phase", "editor-admission")
                        assertEquals("unexpected IME state before editor click", !reopen, gboardKeyImeVisible(view))
                        val before = snapshot("beforeEditorClick")
                        composition(before, reopen) // After the app-window query, immediately before ACTION_CLICK.
                        evidence.put("phase", "editor-action").put("editorActionAttempts", 1)
                        val accepted = editor.performAction(AccessibilityNodeInfo.ACTION_CLICK)
                        evidence.put("editorActionAccepted", accepted)
                        assertTrue("focused editor ACTION_CLICK rejected", accepted)
                        evidence.put("phase", if (reopen) "reopen-ime" else "repeat-interval")
                        val actionEnd = SystemClock.elapsedRealtime()
                        if (reopen) waitFor("Gboard IME did not reopen") { gboardKeyImeVisible(view) }
                        else SystemClock.sleep(750) // No AX/DOM/IME queries during this interval.
                        val endpoint = snapshot("endpoint")
                        evidence.put("actionToEndpointMs", SystemClock.elapsedRealtime() - actionEnd)
                        composition(endpoint, reopen)
                        for (name in listOf("starts", "updates", "ends", "inputs"))
                            assertEquals("editor activation changed $name", before.getInt(name), endpoint.getInt(name))
                        val visible = gboardKeyImeVisible(view)
                        evidence.put("endpointImeVisible", visible)
                        assertTrue("Gboard IME must be visible at endpoint", visible)
                        evidence.put("phase", "complete")
                    }
                } catch (failure: Throwable) {
                    try { snapshot("failureDom") } catch (secondary: Throwable) {
                        evidence.put("failureDomErrorType", secondary.javaClass.simpleName)
                        failure.addSuppressed(secondary)
                    }
                    throw failure
                }
            }
        } catch (failure: Throwable) {
            primary = failure
            evidence.put("failurePhase", evidence.getString("phase")).put("failureType", failure.javaClass.simpleName)
        } finally {
            evidence.put("status", if (primary == null) "passed" else "failed")
                .put("truncated", evidence.optJSONObject("commitKeyLookup")?.optBoolean("truncated") == true ||
                    evidence.optJSONObject("editorLookup")?.optBoolean("truncated") == true)
            var receipt = evidence.toString()
            if (receipt.toByteArray(Charsets.UTF_8).size > 16 * 1024) {
                val failure = AssertionError("Gboard activation receipt exceeded byte bound")
                primary?.addSuppressed(failure) ?: run { primary = failure }
                receipt = JSONObject().put("schema", 1).put("method", method).put("status", "failed")
                    .put("truncated", true).put("cap", "receiptBytes").put("phase", evidence.getString("phase"))
                    .put("automationRestore", evidence.getJSONObject("automationRestore")).toString()
            }
            try { instrumentation.sendStatus(2, Bundle().apply { putString("gboard_editor_activation", receipt) }) }
            catch (failure: Throwable) { primary?.addSuppressed(failure) ?: run { primary = failure } }
        }
        primary?.let { throw it }
    }

    private fun withFocusedGboardEditor(auto: android.app.UiAutomation, view: WebView, evidence: JSONObject,
        action: (AccessibilityNodeInfo) -> Unit) {
        val start = SystemClock.elapsedRealtime()
        val deadline = start + 12_000
        val lookup = JSONObject().put("complete", false).put("truncated", false)
            .put("limits", JSONObject().put("nodes", 256).put("depth", 32).put("queryMs", 12_000))
        evidence.put("editorLookup", lookup)
        var visited = 0
        var matching = 0
        var candidate: AccessibilityNodeInfo? = null
        fun bounded(within: Boolean) {
            if (!within) { lookup.put("truncated", true); throw AssertionError("editor lookup exceeded bound") }
        }
        var windowId = -1
        instrumentation.runOnMainSync {
            val source = AccessibilityNodeInfo(view)
            try { windowId = source.windowId } finally { source.recycle() }
        }
        fun visit(node: AccessibilityNodeInfo, depth: Int) {
            bounded(SystemClock.elapsedRealtime() < deadline && depth <= 32 && visited < 256)
            visited++
            assertEquals("app subtree window mismatch", windowId, node.windowId)
            // Traverse native containers, but inspect content only on this exact QA package.
            if (node.packageName?.toString() == context.packageName && node.isEditable && node.isFocused &&
                node.isVisibleToUser && node.isEnabled && WebFocusNodeLabels.ownLabel(node, "富文字輸入") &&
                node.actionList.any { it.id == AccessibilityNodeInfo.ACTION_CLICK }) {
                matching++
                if (candidate == null) candidate = AccessibilityNodeInfo.obtain(node)
            }
            for (index in 0 until node.childCount) {
                bounded(depth < 32 && visited < 256 && SystemClock.elapsedRealtime() < deadline)
                val child = requireNotNull(node.getChild(index)) { "app subtree child missing" }
                try { visit(child, depth + 1) } finally { child.recycle() }
            }
        }
        assertTrue("native app window missing", windowId >= 0)
        bounded(SystemClock.elapsedRealtime() < deadline)
        val windows = auto.windows
        try {
            bounded(windows.size <= 16 && SystemClock.elapsedRealtime() < deadline)
            val matches = windows.filter { it.id == windowId &&
                it.type == android.view.accessibility.AccessibilityWindowInfo.TYPE_APPLICATION }
            assertEquals("expected one native app window", 1, matches.size)
            val root = requireNotNull(matches.single().root)
            try {
                visit(root, 0)
                bounded(SystemClock.elapsedRealtime() < deadline)
                lookup.put("complete", true).put("queryElapsedMs", SystemClock.elapsedRealtime() - start)
                assertEquals("expected exactly one focused editable editor", 1, matching)
                val editor = requireNotNull(candidate)
                evidence.put("editorWindowId", editor.windowId).put("nativeWindowId", windowId)
                action(editor)
            } finally { root.recycle() }
        } finally {
            candidate?.recycle()
            windows.forEach { it.recycle() }
            lookup.put("visitedNodes", visited).put("matchingNodes", matching)
            if (!lookup.has("queryElapsedMs")) lookup.put("queryElapsedMs", SystemClock.elapsedRealtime() - start)
        }
    }

    private fun gboardActivationSnapshot(view: WebView): JSONObject = JSONObject(requireNotNull(jsString(view, """
        (()=>{const e=window.events.filter(e=>e.id==='editor'), c=t=>e.filter(x=>x.type===t).length;
        const input=e.filter(x=>x.type==='input').slice(-1)[0], boundary=e.filter(x=>x.type==='compositionstart'||x.type==='compositionend').slice(-1)[0];
        const editor=document.getElementById('editor'), value=editor.textContent;
        return JSON.stringify({activeEditor:document.activeElement===editor,documentFocused:document.hasFocus(),
        value:value.slice(0,32),valueLength:value.length,valueTruncated:value.length>32,
        textareaEmpty:document.getElementById('composer').value==='',starts:c('compositionstart'),updates:c('compositionupdate'),
        ends:c('compositionend'),inputs:c('input'),lastInputIsComposing:input?input.composing:null,
        lastCompositionBoundary:boundary?boundary.type:null,focusout:window.focusTrace.filter(e=>e.type==='focusout').length,
        submitCount:window.submitCount,buttonCount:window.buttonCount});})()
    """))).put("elapsedRealtimeMs", SystemClock.elapsedRealtime())

    internal fun independentButtonActivation(touch: Boolean) {
        val view = web()!!
        requireExpectedHost(view)
        waitFor("visible enabled plain button missing") { node("控制按鈕")?.let { it.isVisibleToUser && it.isEnabled && it.isClickable } == true }
        val button = node("控制按鈕")!!
        assertFalse("button must not match the editable workaround", button.isEditable)
        assertEquals("button fixture already activated", "0", js(view, "window.buttonCount"))
        val accepted = if (touch) touchNode(view, button) else button.performAction(AccessibilityNodeInfo.ACTION_CLICK)
        val until = SystemClock.elapsedRealtime() + 8_000
        while (SystemClock.elapsedRealtime() < until && js(view, "window.buttonCount") == "0") SystemClock.sleep(200)
        SystemClock.sleep(750)
        val observation = JSONObject().put("method", if (touch) "TOUCH" else "ACTION_CLICK")
            .put("accepted", accepted).put("buttonCount", js(view, "window.buttonCount"))
            .put("trace", jsString(view, "JSON.stringify(window.focusTrace)"))
        instrumentation.sendStatus(2, Bundle().apply { putString("button_activation_observation", observation.toString()) })
        assertTrue("button activation rejected: $observation", accepted)
        assertEquals("button must activate exactly once: $observation", "1", js(view, "window.buttonCount"))
        assertEquals("button DOM click must occur exactly once: $observation", "1",
            js(view, "window.focusTrace.filter(e=>e.id==='plainButton'&&e.type==='click').length"))
        assertEquals("plain button must not submit a message", "0", js(view, "window.submitCount"))
    }

    /** Real LatinIME hide/show with a committed draft, followed by a new composition.
     * Kept separate from the stricter hidden externally-injected composition stress case.
     */
    internal fun committedDraftSurvivesImeReopen(label: String, id: String) {
        val (view, connection) = focusAndConnect(label, id)
        requireExpectedHost(view)
        val value = if (id == "composer") "document.getElementById('$id').value" else "document.getElementById('$id').textContent"
        fun visible(): Boolean {
            var result = false
            instrumentation.runOnMainSync { result = view.rootWindowInsets?.isVisible(WindowInsets.Type.ime()) == true }
            return result
        }
        waitFor("initial IME not visible") { visible() }
        ime { connection.commitText("保留草稿", 1) }
        waitFor("committed draft missing") { jsString(view, value) == "保留草稿" }
        instrumentation.runOnMainSync {
            context.getSystemService(InputMethodManager::class.java).hideSoftInputFromWindow(view.windowToken, 0)
        }
        waitFor("IME did not hide") { !visible() }
        assertEquals(id, jsString(view, "document.activeElement.id"))
        val trace = jsString(view, "JSON.stringify(window.focusTrace)")
        assertTrue("repeat AX click rejected", node(label, editable = true)!!.performAction(AccessibilityNodeInfo.ACTION_CLICK))
        waitFor("IME did not reopen") { visible() }
        // Wait for the real IME's show callbacks before a new externally-driven composition.
        SystemClock.sleep(750)
        assertEquals("draft changed across hide/show", "保留草稿", jsString(view, value))
        assertEquals("hide/show blurred or refocused", trace, jsString(view, "JSON.stringify(window.focusTrace)"))
        var resumed: InputConnection? = null
        instrumentation.runOnMainSync { resumed = view.onCreateInputConnection(EditorInfo()) }
        val current = requireNotNull(resumed) { "No input connection after IME reopening" }
        ime { current.setSelection(0, 4) }
        composeChinese(current)
        waitFor("post-reopen Chinese replacement missing") { jsString(view, value) == "你好" }
        assertComposition(view, id)
        assertEquals("reopening submitted a message", "0", js(view, "window.submitCount"))
        instrumentation.sendStatus(2, Bundle().apply {
            putString("committed_draft_reopen", focusSnapshot(view, label).put("imeVisible", visible())
                .put("value", jsString(view, value)).put("events", jsString(view, "JSON.stringify(window.events)")).toString())
        })
    }

    /** Reopen by the SAME AX click, without blur, focus fallback, or test-side showSoftInput. */
    internal fun focusedActionClickReopensIme(label: String, id: String) {
        val (view, connection) = focusAndConnect(label, id)
        requireExpectedHost(view)
        fun visible(): Boolean {
            var result = false
            instrumentation.runOnMainSync { result = view.rootWindowInsets?.isVisible(WindowInsets.Type.ime()) == true }
            return result
        }
        fun awaitVisibility(expected: Boolean, phase: String) {
            val until = SystemClock.elapsedRealtime() + 10_000
            while (SystemClock.elapsedRealtime() < until && visible() != expected) SystemClock.sleep(100)
            val observation = focusSnapshot(view, label).put("phase", phase).put("imeVisible", visible())
                .put("imeEvents", jsString(view, "JSON.stringify(window.events)"))
            instrumentation.sendStatus(2, Bundle().apply { putString("ime_reopen_observation", observation.toString()) })
            assertEquals("IME visibility mismatch: $observation", expected, visible())
            assertEquals("lost DOM focus: $observation", id, jsString(view, "document.activeElement.id"))
        }
        awaitVisibility(true, "initial-action-click")
        instrumentation.runOnMainSync {
            context.getSystemService(InputMethodManager::class.java).hideSoftInputFromWindow(view.windowToken, 0)
        }
        awaitVisibility(false, "hidden-without-blur")
        awaitLatinImeInputViewStopped(connection)
        // Begin composition while hidden so the repeat click, not keyboard dismissal, is
        // what must preserve it. Existing regressions separately cover repeat clicks while shown.
        val value = if (id == "composer") "document.getElementById('$id').value" else "document.getElementById('$id').textContent"
        ime { connection.setComposingText("ㄋ", 1) }
        waitFor("hidden field composition missing") { jsString(view, value) == "ㄋ" }
        assertFalse("composition unexpectedly reopened the IME before ACTION_CLICK", visible())
        waitFor("focused editable not reflected by provider") { node(label, editable = true)?.isFocused == true }
        val compositionBoundaries = "JSON.stringify(window.events.filter(e=>e.id==='$id'&&['compositionstart','compositionend'].includes(e.type)))"
        val focusBoundaries = "JSON.stringify(window.focusTrace.filter(e=>e.id==='$id'&&['focusin','focusout'].includes(e.type)))"
        val before = JSONObject(requireNotNull(jsString(view,
            "JSON.stringify({value:$value,boundaries:window.events.filter(e=>e.id==='$id'&&['compositionstart','compositionend'].includes(e.type))," +
                "focus:window.focusTrace.filter(e=>e.id==='$id'&&['focusin','focusout'].includes(e.type))," +
                "starts:window.events.filter(e=>e.id==='$id'&&e.type==='compositionstart').length," +
                "ends:window.events.filter(e=>e.id==='$id'&&e.type==='compositionend').length})")))
        val eventsBefore = before.getJSONArray("boundaries").toString()
        val traceBefore = before.getJSONArray("focus").toString()
        instrumentation.sendStatus(2, Bundle().apply {
            putString("hidden_composition_before_activation", before.put("field", id).toString())
        })
        // Value alone is insufficient: a late keyboard-dismiss callback can already have
        // committed it. Never attribute that earlier finish to the upcoming AX click.
        assertEquals("hidden composition text before ACTION_CLICK", "ㄋ", before.getString("value"))
        assertEquals("hidden composition must still be active before ACTION_CLICK", 1, before.getInt("starts"))
        assertEquals("composition already ended before ACTION_CLICK", 0, before.getInt("ends"))
        assertTrue("repeat ACTION_CLICK rejected", node(label, editable = true)!!.performAction(AccessibilityNodeInfo.ACTION_CLICK))
        awaitVisibility(true, "same-field-action-click")
        SystemClock.sleep(750)
        assertEquals("repeat click restarted/ended composition", eventsBefore, jsString(view, compositionBoundaries))
        assertEquals("repeat click blurred/refocused the field", traceBefore, jsString(view, focusBoundaries))
        assertEquals("repeat click lost composing text", "ㄋ", jsString(view, value))
        ime { connection.setComposingText("你好", 1) }
        ime { connection.commitText("你好", 1) }
        ime { connection.finishComposingText() }
        try {
            waitFor("reopened IME did not commit exactly once") { jsString(view, value) == "你好" }
        } finally {
            instrumentation.sendStatus(2, Bundle().apply {
                putString("hidden_composition_commit", focusSnapshot(view, label).put("value", jsString(view, value))
                    .put("events", jsString(view, "JSON.stringify(window.events)")).toString())
            })
        }
        assertComposition(view, id)
        assertEquals("reopening submitted a message", "0", js(view, "window.submitCount"))
    }

    private fun awaitLatinImeInputViewStopped(connection: InputConnection) {
        // WindowInsets=false is a visibility observation, not completion of the IME's
        // onFinishInputView. AOSP's callback sends finishComposingText. Wait for that
        // lifecycle boundary before injecting a NEW hidden composition. No test retry,
        // replacement IME, JS focus, composition repair or product change is involved.
        val selected = Settings.Secure.getString(context.contentResolver, Settings.Secure.DEFAULT_INPUT_METHOD)
        assertEquals("requires actual AOSP LatinIME lifecycle",
            ComponentName("com.android.inputmethod.latin", "com.android.inputmethod.latin.LatinIME"),
            ComponentName.unflattenFromString(selected.orEmpty()))
        var states = emptyList<String>()
        waitFor("LatinIME input-view finish not observed") {
            val dump = ParcelFileDescriptor.AutoCloseInputStream(
                automation.executeShellCommand("dumpsys input_method")
            ).bufferedReader().use { it.readText() }
            states = Regex("\\bmInputViewStarted=(true|false)\\b").findAll(dump).map { it.groupValues[1] }.toList()
            states == listOf("false")
        }
        // Drain pending app input operations on the connection's own handler and request
        // the renderer's current text state. This does not finish or rewrite composition.
        val done = CountDownLatch(1)
        var failure: Throwable? = null
        var currentText: String? = null
        val handler = connection.handler ?: Handler(Looper.getMainLooper())
        assertTrue("input handler rejected lifecycle barrier", handler.post {
            try { currentText = connection.getTextBeforeCursor(32, 0)?.toString() } catch (error: Throwable) { failure = error }
            finally { done.countDown() }
        })
        assertTrue("input lifecycle barrier timed out", done.await(15, TimeUnit.SECONDS))
        failure?.let { throw AssertionError("input lifecycle barrier failed", it) }
        assertNotNull("input lifecycle query failed or was cancelled", currentText)
        instrumentation.sendStatus(2, Bundle().apply {
            putString("hidden_ime_lifecycle", JSONObject().put("inputViewStarted", states.single())
                .put("connectionHandler", handler.looper.thread.name).toString())
        })
    }
}

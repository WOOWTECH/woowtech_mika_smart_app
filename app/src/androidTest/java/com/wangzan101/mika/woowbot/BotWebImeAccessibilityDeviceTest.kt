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
    internal var observeClipboardSetupReadiness: Boolean = false
    private var setupReadiness: SetupReadiness? = null

    /** Fixed last-predicate metadata. No extra lookup, native callback, JS or failure recovery. */
    internal class SetupReadiness {
        internal data class Sample(
            val startedMs: Long = 0, val returnedMs: Long? = null,
            val labelFound: Boolean? = null, val labelVisible: Boolean? = null,
            val webReadyEvaluated: Boolean = false, val nativeViewFound: Boolean? = null,
            val attached: Boolean? = null, val shown: Boolean? = null, val windowFocus: Boolean? = null,
            val width: Int? = null, val height: Int? = null,
            val webReadyResult: Boolean? = null, val predicateResult: Boolean? = null)
        private val started = SystemClock.elapsedRealtime()
        private var polls = 0
        private var last = Sample()
        private var ended: Long? = null
        private var ready = false
        @Synchronized fun begin() {
            if (ended == null) { polls++; last = Sample(startedMs = SystemClock.elapsedRealtime() - started) }
        }
        @Synchronized fun record(change: (Sample) -> Sample) {
            if (ended == null) last = change(last)
        }
        @Synchronized fun returned(value: Boolean) {
            if (ended == null) last = last.copy(returnedMs = SystemClock.elapsedRealtime() - started,
                predicateResult = value)
        }
        @Synchronized fun finish(value: Boolean) {
            if (ended == null) { ended = SystemClock.elapsedRealtime() - started; ready = value }
        }
        @Synchronized fun summary(): JSONObject {
            fun value(v: Any?) = v ?: JSONObject.NULL
            return JSONObject().put("schema", 1).put("invoked", true).put("diagnosticOnly", true)
                .put("status", if (ended == null) "incomplete" else if (ready) "ready" else "failed")
                .put("frozen", ended != null).put("waitBudgetMs", 35_000).put("pollIntervalMs", 200)
                .put("polls", polls).put("elapsedMs", value(ended))
                .put("last", JSONObject().put("startedMs", last.startedMs).put("returnedMs", value(last.returnedMs))
                    .put("labelFound", value(last.labelFound)).put("labelVisible", value(last.labelVisible))
                    .put("webReadyEvaluated", last.webReadyEvaluated).put("nativeViewFound", value(last.nativeViewFound))
                    .put("attached", value(last.attached)).put("shown", value(last.shown))
                    .put("windowFocus", value(last.windowFocus)).put("width", value(last.width)).put("height", value(last.height))
                    .put("webReadyResult", value(last.webReadyResult)).put("predicateResult", value(last.predicateResult)))
                .also { check(it.toString().toByteArray(Charsets.UTF_8).size <= 2048) }
        }
    }

    internal fun clipboardSetupReadinessSummary(): JSONObject = setupReadiness?.summary()
        ?: JSONObject().put("schema", 1).put("invoked", false).put("diagnosticOnly", true).put("status", "notInvoked")
    private val automation get() = instrumentation.getUiAutomation(automationFlags)
    private val context = instrumentation.targetContext
    private val services = mutableListOf<BotService>()
    private var scenario: ActivityScenario<BotServiceActivity>? = null
    private val failedEditableDomChildProbe = FailedEditableDomChildProbe()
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
        services += BotServices.registry(context).add("IME fixture", "https://web-entry-fixture.invalid")
        scenario = ActivityScenario.launch(BotServiceActivity.intent(context, services.single().id))
        waitFor("website did not load") { web()?.let { jsString(it, "document.title") == "輸入測試" } == true }
        // Editable virtual nodes can appear behind the host's startup overlay. The native
        // switch button is only composed after the fixture has actually been revealed.
        val switchLabel = context.getString(R.string.bot_services_switch)
        try {
            waitForHostReveal(switchLabel)
        } catch (failure: Throwable) {
            // The original predicate has finished/frozen; this cannot make setup ready.
            if (observeClipboardSetupReadiness) ClipboardSetupFailureObservation.rethrow(failure) {
                ClipboardSetupFailureObservation.record(instrumentation, { automation }, scenario,
                    expectedWebViewClass, switchLabel)
            }
            throw failure
        }
    }

    private fun waitForHostReveal(switchLabel: String) {
        val observation = if (observeClipboardSetupReadiness) SetupReadiness() else null
        setupReadiness = observation
        var ready = false
        try {
            waitFor("host did not reveal the website") {
                if (observation == null) node(switchLabel)?.isVisibleToUser == true && webReady()
                else {
                    observation.begin()
                    val found = node(switchLabel)
                    val visible = found?.isVisibleToUser
                    observation.record { it.copy(labelFound = found != null, labelVisible = visible) }
                    // Preserve the original short circuit and read each native value only once.
                    val result = visible == true && webReady(observation)
                    observation.returned(result)
                    result
                }
            }
            ready = true
        } finally {
            // No diagnostic decision replaces the original wait result/exception.
            observation?.finish(ready)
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
            attempt { BotServices.registry(context).remove(service.id) }
            attempt {
                // Registry absence does not prove deletion of the retired WebView profile.
                assertNull("fixture registry entry retained after cleanup",
                    BotServices.registry(context).find(service.id))
            }
        }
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

    /** Portrait-only notice reachability/cancel regression, with a synthetic seeded draft. */
    internal fun playLoginNoticeScrollAndCancelPreservesDraft(requireScroll: Boolean = true) {
        val view = checkNotNull(web())
        PlayNoticeViewportProbe(instrumentation, automation, view, requireScroll,
            sameView = { web() === view }, evaluate = { script -> js(view, script) },
            activateTextarea = { assertSame(view, focusField("訊息輸入", "composer", false)) }).run()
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
    private fun webReady(observation: SetupReadiness? = null): Boolean {
        var ready = false
        observation?.record { it.copy(webReadyEvaluated = true) }
        scenario?.onActivity { activity ->
            val view = findWeb(activity.window.decorView)
            observation?.record { it.copy(nativeViewFound = view != null) }
            ready = view != null &&
                view.isAttachedToWindow.also { value -> observation?.record { it.copy(attached = value) } } &&
                view.isShown.also { value -> observation?.record { it.copy(shown = value) } } &&
                view.hasWindowFocus().also { value -> observation?.record { it.copy(windowFocus = value) } } &&
                view.width.also { value -> observation?.record { it.copy(width = value) } } > 0 &&
                view.height.also { value -> observation?.record { it.copy(height = value) } } > 0
        }
        observation?.record { it.copy(webReadyResult = ready) }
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

    private var hardwareGestureWeb: WebView? = null

    /** Read-only, fixed synthetic document metadata; no activation or input connection. */
    internal fun hardwareGestureButtonSnapshot(): JSONObject {
        val active = java.util.concurrent.atomic.AtomicBoolean(true)
        val result = java.util.concurrent.atomic.AtomicReference<JSONObject?>()
        val done = CountDownLatch(1)
        Handler(Looper.getMainLooper()).post {
            if (!active.get()) return@post
            try {
                scenario?.onActivity { activity ->
                    val view = requireNotNull(findWeb(activity.window.decorView))
                    if (!view.isAttachedToWindow) {
                        result.set(JSONObject().put("status", "notReady").put("generation", 2).put("attached", false))
                        done.countDown(); return@onActivity
                    }
                    if (hardwareGestureWeb == null) hardwareGestureWeb = view
                    val display = android.graphics.Point().also { view.display.getRealSize(it) }
                    val info = AccessibilityNodeInfo(view)
                    val window = try { info.windowId } finally { @Suppress("DEPRECATION") info.recycle() }
                    val native = JSONObject().put("sameWebView", hardwareGestureWeb === view)
                        .put("generation", 2).put("scaledTouchSlopPx", NativeTalkBackGestureActivity.readScaledTouchSlop(view))
                        .put("productClass", view.javaClass == BotInputPreservingWebView::class.java)
                        .put("attached", view.isAttachedToWindow).put("shown", view.isShown)
                        .put("windowFocus", view.hasWindowFocus()).put("windowId", window)
                        .put("displayId", view.display.displayId).put("width", display.x).put("height", display.y)
                    view.evaluateJavascript("""JSON.stringify({fixture:location.href==='https://web-entry-fixture.invalid/'&&document.title==='輸入測試',
                        ready:document.readyState==='complete',timeOrigin:performance.timeOrigin,buttonCount:window.buttonCount,
                        clickCount:window.focusTrace.filter(e=>e.id==='plainButton'&&e.type==='click').length,
                        submitCount:window.submitCount,inputCount:window.events.length,
                        composerEmpty:document.querySelector('#composer').value==='',editorEmpty:document.querySelector('#editor').textContent===''})""".trimIndent()) { raw ->
                        if (active.get()) {
                            try {
                                val text = JSONTokener(raw).nextValue() as String
                                check(text.toByteArray(Charsets.UTF_8).size <= 2048)
                                native.put("dom", JSONObject(text)).put("status", "observed")
                                result.set(native)
                            } catch (failure: Throwable) {
                                result.set(JSONObject().put("status", "unavailable").put("errorType", failure.javaClass.simpleName))
                            } finally { done.countDown() }
                        }
                    }
                } ?: error("Synthetic host absent")
            } catch (failure: Throwable) {
                if (active.get()) result.set(JSONObject().put("status", "unavailable").put("errorType", failure.javaClass.simpleName))
                done.countDown()
            }
        }
        try {
            check(done.await(2, TimeUnit.SECONDS)) { "Read-only hardware snapshot timeout" }
            return requireNotNull(result.get()).also { check(it.getString("status") == "observed") }
        } finally { active.set(false) }
    }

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
    internal fun repeatedActivationDuringComposition(label: String, id: String) {
        val (view, connection) = focusAndConnect(label, id)
        requireExpectedHost(view)
        val value = if (id == "composer") "document.getElementById('$id').value" else "document.getElementById('$id').textContent"
        ime { connection.setComposingText("ㄋ", 1) }
        waitFor("initial composition missing") {
            jsString(view, value) == "ㄋ" && js(view, "window.events.some(e=>e.id==='$id'&&e.type==='compositionstart')") == "true"
        }
        waitFor("focused editable not reflected by provider") { node(label, editable = true)?.isFocused == true }
        val before = focusSnapshot(view, label)
        val accepted = node(label, editable = true)!!.performAction(AccessibilityNodeInfo.ACTION_CLICK)
        // Allow queued renderer events to arrive; acceptance alone must not pass this test.
        SystemClock.sleep(750)
        val after = focusSnapshot(view, label)
        instrumentation.sendStatus(2, Bundle().apply {
            putString("repeat_activation_observation", JSONObject().put("field", id).put("accepted", accepted)
                .put("before", before).put("after", after)
                .put("imeEvents", jsString(view, "JSON.stringify(window.events)"))
                .put("value", jsString(view, value)).toString())
        })
        assertTrue("repeat ACTION_CLICK rejected: $after", accepted)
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

    /** Fixed textarea integration case; disposable Gboard preferences are not restored. */
    internal fun gboardTraditionalChineseTextareaEditing() {
        val target = GboardChineseTarget.TEXTAREA
        val evidence = JSONObject().put("schema", 1).put("phase", "admission")
            .put("typingAttempts", 0).put("manualConnections", 0)
            .put("settingsKeyActions", 0).put("languageChangeActions", 0)
            .put("languageSelectionVerified", false)
        var primary: Throwable? = null
        try {
            val args = InstrumentationRegistry.getArguments()
            require(args.getString("class") == "com.wangzan101.mika.woowbot.BotWebExistingTalkBackDeviceTest#actualGboardTraditionalChineseTextareaEditing")
            require(args.getString("gboardEditingDisposable") == "true")
            evidence.put("fieldId", target.id).put("fieldKind", target.kind)
            requireGboardKeyInputAdmission(evidence)
            assertEquals("explicit settings-only probe required", "true",
                InstrumentationRegistry.getArguments().getString("gboardLanguageInventory"))
            withGboardKeyWindowAccess(evidence) { auto ->
                evidence.put("phase", "focus-empty-${target.id}")
                val view = focusField(target.label, target.id, false)
                requireExpectedHost(view)
                waitFor("stock Gboard IME missing") { gboardKeyImeVisible(view) }
                val before = gboardChineseSnapshot(view, target)
                evidence.put("domBefore", before)
                run {
                    assertGboardChineseField(before)
                    assertEquals("unexpected synthetic value", "", before.getString("value"))
                    assertEquals("unexpected synthetic value length", 0, before.getInt("valueLength"))
                    for (name in listOf("focusout", "documentFocusout"))
                        assertEquals("keyboard action changed $name", 0, before.getInt(name))
                }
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
                    GboardChineseKeyboard(auto, evidence).configureTraditionalZhuyin()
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
                      val after = gboardChineseSnapshot(view, target)
                      evidence.put("domAfterReturn", after)
                      assertEquals("settings observation typed content", "", after.getString("value"))
                      assertTrue("settings observation changed other field",
                          after.getBoolean("otherFieldEmpty"))
                      assertEquals("settings observation sent events to other field", 0,
                          after.getInt("otherFieldEvents"))
                      for (name in listOf("starts", "updates", "ends", "inputs", "submitCount", "buttonCount"))
                          assertEquals("settings observation changed $name", 0, after.getInt(name))
                      } catch (failure: Throwable) {
                      evidence.put("returnFailureType", failure.javaClass.simpleName)
                      if (navigationFailure != null) navigationFailure!!.addSuppressed(failure) else throw failure
                    }
                }
                actualTraditionalChineseKeys(auto, view, evidence, target)
                actualTraditionalChineseEditing(auto, view, evidence, target)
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
            try { instrumentation.sendStatus(2, Bundle().apply { putString("gboard_traditional_chinese", output) }) }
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
        val timeline = GboardFocusTimeline()
        var timelinePrimary: Throwable? = null
        fun mark(mark: GboardFocusTimeline.Mark) {
            try { instrumentation.runOnMainSync { timeline.mark(mark) } }
            catch (failure: Throwable) { timeline.unavailable(failure) }
        }
        try {
            try { requireNotNull(scenario).onActivity { timeline.start(it, view) } }
            catch (failure: Throwable) { timeline.unavailable(failure) }
            val beforeLanguageSwitch = snapshot("beforeLanguageSwitch")
            assertEquals("must start with an empty document", "", beforeLanguageSwitch.getString("value"))
            mark(GboardFocusTimeline.Mark.BEFORE_LANGUAGE_SWITCH)
            keyboard.activateConfiguredZhuyin()
            mark(GboardFocusTimeline.Mark.AFTER_LANGUAGE_SWITCH)
            unchanged(beforeLanguageSwitch, snapshot("beforeKeys"))
            for (symbol in listOf("ㄋ", "ㄧ", "ˇ")) {
                keyboard.key(symbol) {
                    mark(GboardFocusTimeline.Mark.BEFORE_FIRST_KEY)
                    recordFirstPhoneticBoundary(view, evidence, target)
                }
                if (symbol == "ㄋ") mark(GboardFocusTimeline.Mark.AFTER_FIRST_KEY)
                snapshot("afterKey_$symbol")
                if (symbol == "ㄋ") mark(GboardFocusTimeline.Mark.AFTER_FIRST_KEY_ASSERTION)
            }
        } catch (failure: Throwable) {
            timelinePrimary = failure
        } finally {
            // Disable recording first; every removal is attempted even after failed installation.
            timeline.stopRecording()
            fun finish(action: () -> Unit) {
                try { action() } catch (failure: Throwable) {
                    val original = timelinePrimary
                    if (original == null) timelinePrimary = failure
                    else if (original !== failure) original.addSuppressed(failure)
                }
            }
            finish {
                var removalFailure: Throwable? = null
                instrumentation.runOnMainSync {
                    // Never let cleanup exceptions escape onto the product's main thread.
                    try { timeline.close() } catch (failure: Throwable) { removalFailure = failure }
                }
                removalFailure?.let { throw it }
            }
            finish { evidence.put("focusTimeline", timeline.receipt()) }
        }
        timelinePrimary?.let { throw it }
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

    /** Read only, after language quiet admission and before the first key's action/counters.
     * DOM and native samples are sequential, not atomic. No focus or power-state repair.
     * Unknown/failed diagnostics do not replace the existing afterKey assertions.
     */
    private fun recordFirstPhoneticBoundary(view: WebView, evidence: JSONObject, target: GboardChineseTarget) {
        val start = SystemClock.elapsedRealtime()
        val boundary = JSONObject().put("schema", 1).put("fieldId", target.id).put("fieldKind", target.kind)
            .put("status", "unknown").put("atomic", false).put("sampleOrder", "dom_then_native")
            .put("typingAttempts", evidence.optInt("typingAttempts", -1)).put("startedElapsedRealtimeMs", start)
            .put("quietAdmissionCompleted", evidence.optJSONObject("languageDownloadAdmission")
                ?.optBoolean("quietUiObserved", false) == true)
        fun sample(name: String, operation: () -> Unit) {
            try { operation() } catch (failure: Throwable) {
                boundary.put(name + "ErrorType", failure.javaClass.simpleName)
            }
        }
        try {
            // jsString waits for a WebView callback; never run that wait on the UI thread.
            check(Looper.myLooper() != Looper.getMainLooper())
            check(evidence.optInt("typingAttempts", -1) == 0)
            check(BotServiceActivity.debugWebFixture != null &&
                services.single().origin == "https://web-entry-fixture.invalid")
            sample("dom") { boundary.put("dom", gboardChineseSnapshot(view, target)) }
            sample("native") {
                instrumentation.runOnMainSync {
                    try {
                        val power = requireNotNull(context.getSystemService(android.os.PowerManager::class.java))
                        val keyguard = requireNotNull(context.getSystemService(android.app.KeyguardManager::class.java))
                        val source = AccessibilityNodeInfo(view)
                        try {
                            val insets = view.rootWindowInsets
                            boundary.put("native", JSONObject().put("windowId", source.windowId)
                                .put("attached", view.isAttachedToWindow).put("shown", view.isShown)
                                .put("windowFocus", view.hasWindowFocus()).put("viewFocus", view.hasFocus())
                                .put("isFocused", view.isFocused).put("imeKnown", insets != null)
                                .put("imeVisible", insets?.isVisible(WindowInsets.Type.ime()) ?: JSONObject.NULL)
                                .put("isInteractive", power.isInteractive).put("isDeviceLocked", keyguard.isDeviceLocked)
                                .put("isKeyguardLocked", keyguard.isKeyguardLocked)
                                .put("elapsedRealtimeMs", SystemClock.elapsedRealtime()))
                        } finally { source.recycle() }
                    } catch (failure: Throwable) {
                        boundary.put("nativeErrorType", failure.javaClass.simpleName)
                    }
                }
            }
            if (boundary.has("dom") && boundary.has("native")) boundary.put("status", "observed")
        } catch (failure: Throwable) {
            boundary.put("errorType", failure.javaClass.simpleName)
        } finally {
            boundary.put("elapsedMs", SystemClock.elapsedRealtime() - start)
            if (boundary.toString().toByteArray(Charsets.UTF_8).size > 8 * 1024) {
                boundary.remove("dom"); boundary.remove("native")
                boundary.put("status", "capped").put("truncated", true)
            }
            evidence.put("firstPhoneticBoundary", boundary)
        }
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

    /** 37b body-onboarding candidate on the 9f Play product. Exactly one real tile
     * paste, no history management, no toolbar fallback. Fresh disposable API35 only.
     */
    internal fun gboardTextareaClipboardOnboardingDraft(enableObservation: GboardEnableObservation? = null,
        enableRefreshArm: GboardPanelControls.EnableRefreshArm? = null, focusedPaste: Boolean = false) {
        val target = GboardChineseTarget.TEXTAREA
        val panel = "clipboard-draft"
        val evidence = JSONObject().put("schema", 1).put("panel", panel)
            .put("fieldId", target.id).put("fieldKind", target.kind).put("phase", "admission")
            .put("manualConnections", 0).put("webTextInjection", false).put("axPasteUsed", false)
            .put("disposableAvdRequired", true).put("privatePreferencesRestored", false)
            .put("clipboardWritten", false).put("states", org.json.JSONArray())
        evidence.put("historyCleanupRequested", false)
        evidence.put("clipboardEnableControl", "onboarding-button")
        val expected = "面板測試🙂"
        val clipboardLabel = "WOOW synthetic panel"
        val manager = context.getSystemService(android.content.ClipboardManager::class.java)
        var wroteClipboard = false
        var primary: Throwable? = null
        try {
            val args = InstrumentationRegistry.getArguments()
            check(args.getString("gboardClipboardOnboardingButton") == "true")
            check(args.getString("focusedClipboardPaste") == if (focusedPaste) "true" else null)
            val selected = if (focusedPaste) {
                check(enableRefreshArm == null && enableObservation?.host in setOf("product", "platform"))
                evidence.put("focusedPasteRevision", 1)
                "com.wangzan101.mika.woowbot.GboardClipboardHostComparisonDeviceTest#" +
                    requireNotNull(enableObservation).host + "FocusedClipboardPaste"
            } else if (enableRefreshArm != null) {
                check(enableObservation?.host == "platform" && usePlatformWebViewForFixture)
                check(args.getString("observeClipboardRefresh") == "true")
                check(args.getString("clipboardEnableRefreshArm") == enableRefreshArm.wire)
                evidence.put("refreshComparison", enableRefreshArm.receipt())
                val identity = enableRefreshArm == GboardPanelControls.EnableRefreshArm.IDENTITY_REFRESH
                check(args.getString("observeClipboardFocusIdentity") == if (identity) "true" else null)
                if (identity) evidence.put("focusIdentityRevision", 1)
                "com.wangzan101.mika.woowbot.GboardClipboardHostComparisonDeviceTest#" + enableRefreshArm.method
            } else if (enableObservation == null)
                "com.wangzan101.mika.woowbot.BotWebExistingTalkBackDeviceTest#actualGboardTextareaClipboardDraftViaOnboardingButton"
            else when (enableObservation.host) {
                "product" -> "com.wangzan101.mika.woowbot.GboardClipboardHostComparisonDeviceTest#productTextareaBodyOnboarding"
                "platform" -> "com.wangzan101.mika.woowbot.GboardClipboardHostComparisonDeviceTest#platformTextareaBodyOnboarding"
                else -> error("Only a preselected WebView host may use this fixture")
            }
            check(args.getString("class") == selected)
            if (enableObservation != null) {
                check(args.getString("observeClipboardEnable") == "true")
                check(args.getString("clipboardHost") == enableObservation.host)
                check(usePlatformWebViewForFixture == (enableObservation.host == "platform"))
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
                evidence.put("pasteObservationSchema", 1)
                enableObservation?.bindWeb(view, requireNotNull(document))
                val controls = GboardPanelControls(auto, evidence, view, document, enableObservation, enableRefreshArm)
                instrumentation.runOnMainSync { evidence.put("clipboardInitiallyEmpty", !manager.hasPrimaryClip()) }
                assertTrue("unknown clipboard must remain untouched", evidence.getBoolean("clipboardInitiallyEmpty"))
                controls.action("open_clipboard_panel", setOf("Clipboard"))
                controls.enableClipboard(onboardingButton = true)
                assertEquals("panel navigation typed text", 0, snapshot("panelReady", "").getInt("inputs"))
                instrumentation.runOnMainSync {
                    wroteClipboard = true
                    manager.setPrimaryClip(android.content.ClipData.newPlainText(clipboardLabel, expected))
                    evidence.put("clipboardWritten", true)
                }
                if (focusedPaste) controls.focusedPaste(setOf(expected))
                else controls.action("paste_clipboard_tile", setOf(expected), inClipboard = true)
                evidence.put("phase", "panel_delivery")
                waitFor("single panel action did not deliver text") {
                    jsString(view, "document.getElementById('${target.id}').${target.valueProperty}") == expected
                }
                val delivered = snapshot("delivered", expected)
                assertTrue("no panel input event", delivered.getInt("inputs") > before.getInt("inputs"))
                if (focusedPaste) assertEquals("focused paste must deliver exactly one input", 1, delivered.getInt("inputs"))
                assertEquals(expected.length, delivered.getInt("selectionStart"))
                assertEquals(expected.length, delivered.getInt("selectionEnd"))
                evidence.put("singlePanelDeliveryVerified", true)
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

    /** Exact runtime class proof for the separately selected same-Activity control. */
    internal fun clipboardWebViewIdentity(): JSONObject {
        var identity: JSONObject? = null
        requireNotNull(scenario).onActivity { activity ->
            check(activity.javaClass == BotServiceActivity::class.java)
            val view = requireNotNull(findWeb(activity.window.decorView))
            requireExpectedHost(view)
            check(BotServiceActivity.debugUsePlatformWebViewForFixture == usePlatformWebViewForFixture)
            check((view.javaClass == WebView::class.java) == usePlatformWebViewForFixture)
            identity = JSONObject().put("activityClass", activity.javaClass.name)
                .put("webViewClass", view.javaClass.name)
                .put("platformOverride", usePlatformWebViewForFixture)
        }
        return requireNotNull(identity)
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

}

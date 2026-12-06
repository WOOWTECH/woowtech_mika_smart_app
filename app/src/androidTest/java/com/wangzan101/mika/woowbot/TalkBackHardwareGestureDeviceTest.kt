package com.wangzan101.mika.woowbot

import android.app.UiAutomation
import android.content.ComponentName
import android.content.Intent
import android.graphics.Rect
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.os.ResultReceiver
import android.os.SystemClock
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.BuildConfig
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Test
import org.junit.runner.RunWith
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/** Hardware is driven only by the external runner after each status2 stage.
 * This class observes official TalkBack exploration/focus and exact button effects.
 * It never performs AX actions, injects MotionEvents, or establishes speech/editing coverage.
 */
@RunWith(AndroidJUnit4::class)
class TalkBackHardwareGestureDeviceTest {
    private val inst = InstrumentationRegistry.getInstrumentation()
    private val context = inst.targetContext
    private val reader = ExistingTalkBackFixture()
    private val fixture = BotWebImeAccessibilityDeviceTest().apply {
        automationFlags = ExistingTalkBackFixture.AUTOMATION_FLAGS
        expectedWebViewClass = BotInputPreservingWebView::class.java
    }
    private val evidence = JSONObject().put("schema", 1).put("status", "failed")
        .put("scope", "hardware TalkBack exploration and double tap; synthetic buttons")
        .put("spokenOutputVerified", false).put("chineseEditingVerified", false).put("pocoVerified", false)
    private val cleanup = JSONObject().put("listenerRemoved", false).put("nativeClosed", false)
        .put("productClosed", false).put("settingsUnchanged", false)
    private var phase = "admission"
    private var target: Target? = null
    private val eventLock = Any()
    private var eventFault: String? = null
    private var publishedStages = 0

    private class Target(val node: AccessibilityNodeInfo, val generation: Int, val packageName: String,
                         val window: Int, val bounds: Rect, val width: Int, val height: Int) {
        var armedUptime = Long.MAX_VALUE
        var explorationStart = false
        var explorationEnd = false
        var focusEvent = false
        var startTime = -1L
        var endTime = -1L
        var focusTime = -1L
        var matchingEvents = 0
        fun summary() = JSONObject().put("generation", generation).put("windowId", window)
            .put("explorationStart", explorationStart).put("explorationEnd", explorationEnd)
            .put("focusEventMatched", focusEvent).put("matchingEventCount", matchingEvents)
            .put("explorationStartEventUptimeMs", startTime).put("explorationEndEventUptimeMs", endTime)
            .put("focusEventUptimeMs", focusTime)
            .put("gestureEventBinding", "stage_generation_and_time; start/end can lack source/window")
    }

    @Test fun hardwareExploreAndDoubleTap() {
        var primary: Throwable? = null
        var readerStarted = false
        var productStarted = false
        var listenerInstalled = false
        var auto: UiAutomation? = null
        val native = NativeClient()
        fun attempt(key: String, action: () -> Unit) {
            try { action(); cleanup.put(key, true) }
            catch (failure: Throwable) {
                cleanup.put(key, false).put(key + "ErrorType", failure.javaClass.simpleName)
                if (primary == null) primary = failure else if (primary !== failure) primary!!.addSuppressed(failure)
            }
        }
        try {
            val args = InstrumentationRegistry.getArguments()
            check(args.getString("enableTalkBackHardwareGesture") == "true")
            check(args.getString("talkBackHardwareFreshEmulator") == "true")
            check(BuildConfig.DEBUG && BuildConfig.WOOWTECHBOT_ENABLED && BuildConfig.PLAY_EDITION)
            check(context.packageName == "io.woowtech.assistant.dev" && Build.VERSION.SDK_INT == 35)
            check(Build.HARDWARE in setOf("ranchu", "goldfish"))
            readerStarted = true
            reader.setUp("before-hardware")
            auto = inst.getUiAutomation(ExistingTalkBackFixture.AUTOMATION_FLAGS)
            val observed = auto
            val wanted = AccessibilityEvent.TYPE_TOUCH_EXPLORATION_GESTURE_START or
                AccessibilityEvent.TYPE_TOUCH_EXPLORATION_GESTURE_END or AccessibilityEvent.TYPE_VIEW_ACCESSIBILITY_FOCUSED
            check(observed.serviceInfo.eventTypes and wanted == wanted) { "Required events not configured" }
            // This dedicated method calls no executeAndWaitForEvent or other listener writer.
            observed.setOnAccessibilityEventListener { event ->
                try { receive(event) }
                catch (failure: Throwable) { synchronized(eventLock) { eventFault = failure.javaClass.simpleName } }
            }
            listenerInstalled = true
            phase = "native-create"
            native.launch()
            val nativeBefore = awaitState { native.state().takeIf { hostReady(it) } }
            check(nativeBefore.getInt("clickCount") == 0)
            reader.assertReady("native-ready")
            runHost(observed, "native", 1, inst.context.packageName, NativeTalkBackGestureActivity.LABEL,
                nativeBefore, { native.state() }, { it.getInt("clickCount") })
            phase = "native-close"
            native.close(); cleanup.put("nativeClosed", true)
            releaseTarget()

            phase = "product-setup"
            productStarted = true
            fixture.setUp()
            fixture.requireExpectedHost()
            val productBefore = fixture.hardwareGestureButtonSnapshot()
            validateProduct(productBefore, null, 0)
            reader.assertReady("product-ready")
            runHost(observed, "product", 2, context.packageName, "控制按鈕", productBefore,
                { fixture.hardwareGestureButtonSnapshot() }, { it.getJSONObject("dom").getInt("buttonCount") })
            phase = "complete"
            evidence.put("status", "passed")
        } catch (failure: Throwable) {
            primary = failure
            evidence.put("failurePhase", phase).put("errorType", failure.javaClass.simpleName)
        } finally {
            // The listener is detached before retained nodes are recycled, under the same lock
            // used by callbacks, so a late event cannot access a recycled target.
            if (listenerInstalled) attempt("listenerRemoved") { auto!!.setOnAccessibilityEventListener(null) }
            attempt("targetReleased") { releaseTarget() }
            if (!native.closed && native.launched) attempt("nativeClosed") { native.close() }
            if (productStarted) attempt("productClosed") { fixture.tearDown() }
            if (readerStarted) {
                attempt("finalServiceReady") { reader.assertReady("after-host-cleanup") }
                attempt("settingsUnchanged") { reader.verifyUnchanged() }
            }
            evidence.put("stageCount", publishedStages).put("cleanup", cleanup)
            if (primary != null) evidence.put("status", "failed")
            try { emit("talkback_hardware_result", evidence, 16 * 1024) }
            catch (failure: Throwable) {
                if (primary == null) primary = failure else primary!!.addSuppressed(failure)
            }
        }
        primary?.let { throw it }
    }

    private fun hostReady(state: JSONObject) = state.getString("status") == "observed" &&
        state.getBoolean("attached") && state.getBoolean("shown") && state.getBoolean("windowFocus") &&
        state.getInt("windowId") >= 0 && state.getInt("displayId") == 0 &&
        state.getInt("width") > 0 && state.getInt("height") > 0

    private fun validateProduct(state: JSONObject, before: JSONObject?, clicks: Int) {
        check(hostReady(state) && state.getBoolean("sameWebView") && state.getBoolean("productClass"))
        val dom = state.getJSONObject("dom")
        check(dom.getBoolean("fixture") && dom.getBoolean("ready"))
        check(dom.getInt("buttonCount") == clicks && dom.getInt("clickCount") == clicks)
        check(dom.getInt("submitCount") == 0 && dom.getInt("inputCount") == 0)
        check(dom.getBoolean("composerEmpty") && dom.getBoolean("editorEmpty"))
        if (before != null) {
            check(state.getInt("windowId") == before.getInt("windowId"))
            check(dom.getDouble("timeOrigin") == before.getJSONObject("dom").getDouble("timeOrigin"))
        }
    }

    private fun runHost(auto: UiAutomation, host: String, generation: Int, pkg: String, label: String,
                        before: JSONObject, read: () -> JSONObject, count: (JSONObject) -> Int) {
        phase = "$host-node-readiness"
        val located = awaitState {
            findTarget(auto, pkg, label, before.getInt("windowId"), generation,
                before.getInt("width"), before.getInt("height"))
        }
        synchronized(eventLock) { check(target == null); target = located }
        val out = JSONObject().put("generation", generation).put("clickCount", 0)
            .put("initialAccessibilityFocused", located.node.isAccessibilityFocused)
        evidence.put(host, out)
        check(!out.getBoolean("initialAccessibilityFocused")) { "Target already accessibility focused; no new exploration focus can be attributed" }
        phase = "$host-exploration"
        synchronized(eventLock) { located.armedUptime = SystemClock.uptimeMillis() }
        stage(host + "_ready", located)
        val end = SystemClock.elapsedRealtime() + 20_000
        var focused = false
        while (SystemClock.elapsedRealtime() < end) {
            val eventsReady = synchronized(eventLock) {
                check(eventFault == null) { "Accessibility listener unavailable" }
                located.explorationStart && located.explorationEnd && located.focusEvent
            }
            if (eventsReady) {
                val current = findTarget(auto, pkg, label, located.window, generation, located.width, located.height)
                if (current != null) try {
                    check(current.node == located.node) { "Target identity changed after exploration" }
                    check(current.bounds == located.bounds) { "Target geometry changed after exploration" }
                    focused = current.node.isAccessibilityFocused
                } finally { @Suppress("DEPRECATION") current.node.recycle() }
                if (focused) break
            }
            SystemClock.sleep(100)
        }
        synchronized(eventLock) {
            out.put("events", located.summary()).put("explorationStart", located.explorationStart)
                .put("explorationEnd", located.explorationEnd).put("focusEventMatched", located.focusEvent)
                .put("targetAccessibilityFocused", focused)
            check(focused && located.explorationStart && located.explorationEnd && located.focusEvent) { "Hardware exploration/focus not observed" }
        }
        val explored = read()
        check(hostReady(explored) && count(explored) == 0)
        if (host == "product") validateProduct(explored, before, 0)
        phase = "$host-double-tap"
        stage(host + "_explored", located)
        val delivered = awaitState {
            read().also { check(hostReady(it)); check(count(it) in 0..1) }.takeIf { count(it) == 1 }
        }
        if (host == "product") validateProduct(delivered, before, 1)
        else check(delivered.getInt("windowId") == located.window)
        out.put("clickCount", count(delivered)).put("sameWindow", true)
        if (host == "product") out.put("sameDocument", true).put("sameWebView", true)
    }

    private fun stage(name: String, t: Target) {
        val r = t.bounds
        check(r.width() > 0 && r.height() > 0 && r.left >= 0 && r.top >= 0 && r.right <= t.width && r.bottom <= t.height)
        val out = JSONObject().put("schema", 1).put("stage", name).put("generation", t.generation)
            .put("windowId", t.window).put("x", r.centerX()).put("y", r.centerY())
            .put("bounds", JSONArray(listOf(r.left, r.top, r.right, r.bottom)))
            .put("width", t.width).put("height", t.height)
        emit("talkback_hardware_stage", out, 2048)
        publishedStages++
    }

    private fun receive(event: AccessibilityEvent) = synchronized(eventLock) {
        val t = target ?: return@synchronized
        val now = SystemClock.uptimeMillis()
        if (event.eventTime < t.armedUptime || event.eventTime > now || now - event.eventTime > 20_000) return@synchronized
        when (event.eventType) {
            AccessibilityEvent.TYPE_TOUCH_EXPLORATION_GESTURE_START -> {
                t.explorationStart = true; t.startTime = event.eventTime; t.matchingEvents++
            }
            AccessibilityEvent.TYPE_TOUCH_EXPLORATION_GESTURE_END -> {
                if (t.explorationStart && event.eventTime >= t.startTime) {
                    t.explorationEnd = true; t.endTime = event.eventTime; t.matchingEvents++
                }
            }
            AccessibilityEvent.TYPE_VIEW_ACCESSIBILITY_FOCUSED -> {
                if (!t.explorationStart || event.eventTime < t.startTime) return@synchronized
                if (event.windowId != t.window || event.packageName?.toString() != t.packageName) return@synchronized
                val source = event.source ?: return@synchronized
                try {
                    if (source == t.node) { t.focusEvent = true; t.focusTime = event.eventTime; t.matchingEvents++ }
                } finally { @Suppress("DEPRECATION") source.recycle() }
            }
        }
        check(t.matchingEvents <= 64) { "Hardware event observation cap" }
    }

    private fun findTarget(auto: UiAutomation, pkg: String, label: String, window: Int, generation: Int,
                           width: Int, height: Int): Target? {
        val root = auto.rootInActiveWindow ?: return null
        var retained: AccessibilityNodeInfo? = null
        var matches = 0; var visited = 0
        val deadline = SystemClock.elapsedRealtime() + 2000
        fun visit(node: AccessibilityNodeInfo, depth: Int) {
            check(++visited <= 256 && depth <= 32 && SystemClock.elapsedRealtime() < deadline) { "Read-only AX tree limit" }
            check(node.windowId == window && node.packageName?.toString() == pkg) { "Target window/package changed" }
            if (node.isVisibleToUser && node.isEnabled && node.isClickable && !node.isEditable &&
                node.actionList.any { it.id == AccessibilityNodeInfo.ACTION_CLICK } &&
                (node.text?.toString() == label || node.contentDescription?.toString() == label)) {
                matches++; check(matches == 1) { "Duplicate synthetic button" }
                @Suppress("DEPRECATION")
                retained = AccessibilityNodeInfo.obtain(node)
            }
            for (i in 0 until node.childCount) {
                val child = requireNotNull(node.getChild(i)) { "Incomplete AX tree" }
                try { visit(child, depth + 1) } finally { @Suppress("DEPRECATION") child.recycle() }
            }
        }
        try {
            if (root.windowId != window || root.packageName?.toString() != pkg) return null
            visit(root, 0)
            val selected = retained ?: return null
            val bounds = Rect().also { selected.getBoundsInScreen(it) }
            retained = null
            return Target(selected, generation, pkg, window, bounds, width, height)
        } finally {
            @Suppress("DEPRECATION") root.recycle()
            @Suppress("DEPRECATION") retained?.recycle()
        }
    }

    private fun releaseTarget() = synchronized(eventLock) {
        @Suppress("DEPRECATION") target?.node?.recycle()
        target = null
    }

    private fun <T : Any> awaitState(read: () -> T?): T {
        val end = SystemClock.elapsedRealtime() + 20_000
        do { read()?.let { return it }; SystemClock.sleep(100) } while (SystemClock.elapsedRealtime() < end)
        throw AssertionError("Hardware stage bounded wait expired: $phase")
    }

    private fun emit(key: String, value: JSONObject, cap: Int) {
        val raw = value.toString(); check(raw.toByteArray(Charsets.UTF_8).size <= cap)
        inst.sendStatus(2, Bundle().apply { putString(key, raw) })
    }

    private inner class NativeClient {
        private val nonce = UUID.randomUUID().toString()
        private var instance: String? = null
        private var commands: ResultReceiver? = null
        private var pid = -1
        private var uid = -1
        var launched = false; private set
        var closed = false; private set
        fun launch() {
            val latch = CountDownLatch(1); val result = AtomicReference<Bundle?>(); val active = AtomicBoolean(true)
            val reply = object : ResultReceiver(Handler(Looper.getMainLooper())) {
                override fun onReceiveResult(code: Int, data: Bundle?) {
                    if (active.get() && code == 0 && data?.getString("nonce") == nonce &&
                        data.getString("request") == "created" && result.compareAndSet(null, data)) latch.countDown()
                }
            }
            launched = true
            context.startActivity(Intent(NativeTalkBackGestureActivity.ACTION)
                .setComponent(ComponentName(inst.context.packageName, NativeTalkBackGestureActivity::class.java.name))
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK).putExtra("nonce", nonce)
                .putExtra("created", NativeTalkBackGestureActivity.frameworkReceiver(reply)))
            try { check(latch.await(3, TimeUnit.SECONDS)) { "Native create ACK absent" } }
            finally { active.set(false) }
            val data = requireNotNull(result.get())
            check(data.getBoolean("savedStateNull") && data.getInt("generation") == 1)
            instance = requireNotNull(data.getString("instance")); check(instance!!.length == 36)
            pid = data.getInt("pid"); uid = data.getInt("uid")
            check(pid > 0 && pid != Process.myPid() && uid != Process.myUid())
            check(uid == context.packageManager.getApplicationInfo(inst.context.packageName, 0).uid)
            commands = requireNotNull(data.getParcelable("commands", ResultReceiver::class.java))
            check(commands!!.javaClass == ResultReceiver::class.java)
            evidence.put("nativeIdentity", JSONObject().put("pid", pid).put("uid", uid).put("instance", instance)
                .put("generation", 1).put("savedStateNull", true).put("separateProcess", true))
        }
        private fun command(code: Int): Bundle {
            check(Looper.myLooper() != Looper.getMainLooper())
            val request = UUID.randomUUID().toString(); val deadline = SystemClock.elapsedRealtime() + 2500
            val latch = CountDownLatch(1); val result = AtomicReference<Bundle?>(); val active = AtomicBoolean(true)
            val reply = object : ResultReceiver(Handler(Looper.getMainLooper())) {
                override fun onReceiveResult(actual: Int, data: Bundle?) {
                    if (!active.get() || SystemClock.elapsedRealtime() >= deadline || data == null) return
                    if (actual == code && data.getString("nonce") == nonce && data.getString("instance") == instance &&
                        data.getString("request") == request && data.getInt("pid") == pid && data.getInt("uid") == uid &&
                        data.getInt("generation") == 1 && result.compareAndSet(null, data)) latch.countDown()
                }
            }
            requireNotNull(commands).send(code, Bundle().apply {
                putString("nonce", nonce); putString("instance", instance); putString("request", request)
                putLong("deadline", deadline); putParcelable("reply", NativeTalkBackGestureActivity.frameworkReceiver(reply))
            })
            try { check(latch.await(2500, TimeUnit.MILLISECONDS)) { "Native response unknown" }; return requireNotNull(result.get()) }
            finally { active.set(false) }
        }
        fun state(): JSONObject {
            val raw = requireNotNull(command(1).getString("state")); check(raw.toByteArray(Charsets.UTF_8).size <= 2048)
            return JSONObject(raw).also { check(it.getString("status") == "observed" && it.getInt("generation") == 1) }
        }
        fun close() {
            val reply = command(2)
            for (key in listOf("destroyed", "detached", "cleared", "superDone")) {
                check(reply.getBoolean(key)); cleanup.put("native" + key.replaceFirstChar { it.uppercase() }, true)
            }
            closed = true
        }
    }
}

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
    @Volatile private var phase = "admission"
    private var target: Target? = null
    private val eventLock = Any()
    private var eventFault: String? = null
    private var publishedStages = 0
    private val axObservations = ArrayList<AxObservation>(32)
    private val axReceived = IntArray(5)
    private var axSubscriptions: List<Boolean>? = null
    private var axDropped = 0
    private var axObservationClosed = false
    private var nativeMotionObservation = JSONObject().put("status", "notInvoked")

    private data class AxObservation(val type: Int, val eventUptimeMs: Long, val receivedUptimeMs: Long,
        val phase: String, val generation: Int, val armedUptimeMs: Long?, val windowId: Int, val reason: String) {
        fun json() = JSONObject().put("type", type).put("eventUptimeMs", eventUptimeMs)
            .put("receivedUptimeMs", receivedUptimeMs).put("phase", phase).put("generation", generation)
            .put("armedUptimeMs", armedUptimeMs ?: JSONObject.NULL).put("windowId", windowId).put("reason", reason)
    }

    private class Target(val node: AccessibilityNodeInfo, val generation: Int, val packageName: String,
                         val window: Int, val bounds: Rect, val width: Int, val height: Int) {
        var displayId = -1
        var scaledTouchSlopPx = 0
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
            val passiveMask = observed.serviceInfo.eventTypes
            axSubscriptions = listOf(AccessibilityEvent.TYPE_TOUCH_EXPLORATION_GESTURE_START,
                AccessibilityEvent.TYPE_TOUCH_EXPLORATION_GESTURE_END, AccessibilityEvent.TYPE_VIEW_ACCESSIBILITY_FOCUSED,
                AccessibilityEvent.TYPE_TOUCH_INTERACTION_START, AccessibilityEvent.TYPE_TOUCH_INTERACTION_END)
                .map { passiveMask and it == it }
            check(axSubscriptions!!.drop(3).all { it }) { "Interaction events not configured" }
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
            val callbacks = try { callbackObservation() } catch (_: Throwable) {
                synchronized(eventLock) { axObservationClosed = true }
                JSONObject().put("status", "unknown").put("reason", "snapshot_unavailable")
            }
            val failureFocus = try {
                if (primary != null) failureFocusObservation(auto) else JSONObject().put("status", "notInvoked")
            } catch (_: Throwable) { JSONObject().put("status", "unknown").put("reason", "snapshot_unavailable") }
            attempt("targetReleased") { releaseTarget() }
            if (!native.closed && native.launched) attempt("nativeClosed") { native.close() }
            if (productStarted) attempt("productClosed") { fixture.tearDown() }
            if (readerStarted) {
                attempt("finalServiceReady") { reader.assertReady("after-host-cleanup") }
                attempt("settingsUnchanged") { reader.verifyUnchanged() }
            }
            evidence.put("stageCount", publishedStages).put("cleanup", cleanup)
            if (primary != null) evidence.put("status", "failed")
            try {
                emit("talkback_hardware_observation", JSONObject().put("schema", 2).put("metadataCap", 64)
                    .put("scope", "passive metadata; no event delivery or functional pass claim")
                    .put("axCallbacks", callbacks).put("nativeMotion", nativeMotionObservation)
                    .put("failureTargetFocus", failureFocus), 32 * 1024)
            } catch (failure: Throwable) {
                if (primary == null) primary = failure else if (primary !== failure) primary!!.addSuppressed(failure)
            }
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
        bindTouchSlop(before, located)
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

    private fun bindTouchSlop(state: JSONObject, t: Target) {
        check(state.get("generation") == t.generation && state.get("windowId") == t.window)
        check(state.get("displayId") == 0 && state.get("width") == t.width && state.get("height") == t.height)
        val slop = state.get("scaledTouchSlopPx")
        check(slop is Int && slop > 0 && slop <= Int.MAX_VALUE / 2) { "Unknown host touch slop" }
        t.displayId = 0
        t.scaledTouchSlopPx = slop
    }

    private fun stage(name: String, t: Target) {
        val r = t.bounds
        check(r.width() > 0 && r.height() > 0 && r.left >= 0 && r.top >= 0 && r.right <= t.width && r.bottom <= t.height)
        val out = JSONObject().put("schema", 1).put("stage", name).put("generation", t.generation)
            .put("windowId", t.window).put("x", r.centerX()).put("y", r.centerY())
            .put("bounds", JSONArray(listOf(r.left, r.top, r.right, r.bottom)))
            .put("width", t.width).put("height", t.height)
            .put("displayId", t.displayId).put("scaledTouchSlopPx", t.scaledTouchSlopPx)
        emit("talkback_hardware_stage", out, 2048)
        publishedStages++
    }

    private fun receive(event: AccessibilityEvent) = synchronized(eventLock) {
        if (axObservationClosed) return@synchronized
        val type = event.eventType
        val index = when (type) {
            AccessibilityEvent.TYPE_TOUCH_EXPLORATION_GESTURE_START -> 0
            AccessibilityEvent.TYPE_TOUCH_EXPLORATION_GESTURE_END -> 1
            AccessibilityEvent.TYPE_VIEW_ACCESSIBILITY_FOCUSED -> 2
            AccessibilityEvent.TYPE_TOUCH_INTERACTION_START -> 3
            AccessibilityEvent.TYPE_TOUCH_INTERACTION_END -> 4
            else -> return@synchronized
        }
        if (axReceived[index] < Int.MAX_VALUE) axReceived[index]++
        val t = target
        val now = SystemClock.uptimeMillis()
        val stamp = event.eventTime
        var reason = "callback_error"
        try {
            if (t == null) { reason = "no_target"; return@synchronized }
            if (stamp < t.armedUptime) { reason = "before_arm"; return@synchronized }
            if (stamp > now) { reason = "future_time"; return@synchronized }
            if (now - stamp > 20_000) { reason = "expired"; return@synchronized }
            when (type) {
            AccessibilityEvent.TYPE_TOUCH_INTERACTION_START, AccessibilityEvent.TYPE_TOUCH_INTERACTION_END -> {
                // Passive only: these events never satisfy exploration/focus or access a source.
                reason = "interaction_metadata"; return@synchronized
            }
            AccessibilityEvent.TYPE_TOUCH_EXPLORATION_GESTURE_START -> {
                t.explorationStart = true; t.startTime = stamp; t.matchingEvents++
            }
            AccessibilityEvent.TYPE_TOUCH_EXPLORATION_GESTURE_END -> {
                if (t.explorationStart && stamp >= t.startTime) {
                    t.explorationEnd = true; t.endTime = stamp; t.matchingEvents++
                } else {
                    reason = if (t.explorationStart) "end_before_start" else "awaiting_start"
                    return@synchronized
                }
            }
            AccessibilityEvent.TYPE_VIEW_ACCESSIBILITY_FOCUSED -> {
                if (!t.explorationStart || stamp < t.startTime) { reason = "awaiting_start"; return@synchronized }
                if (event.windowId != t.window) { reason = "window_mismatch"; return@synchronized }
                if (event.packageName?.toString() != t.packageName) { reason = "package_mismatch"; return@synchronized }
                val source = event.source ?: run { reason = "source_missing"; return@synchronized }
                try {
                    if (source == t.node) { t.focusEvent = true; t.focusTime = stamp; t.matchingEvents++ }
                    else { reason = "identity_mismatch"; return@synchronized }
                } finally { @Suppress("DEPRECATION") source.recycle() }
            }
            }
            reason = if (t.matchingEvents <= 64) "accepted" else "event_cap"
            check(t.matchingEvents <= 64) { "Hardware event observation cap" }
        } finally {
            if (axObservations.size < 32) axObservations.add(AxObservation(type, stamp, now, phase,
                t?.generation ?: 0, t?.armedUptime?.takeUnless { it == Long.MAX_VALUE }, event.windowId, reason))
            else if (axDropped < Int.MAX_VALUE) axDropped++
        }
    }

    private fun callbackObservation() = synchronized(eventLock) {
        axObservationClosed = true
        JSONObject().put("status", if (eventFault == null) "observed" else "partial").put("cap", 32)
            .put("typeOrder", JSONArray(listOf(AccessibilityEvent.TYPE_TOUCH_EXPLORATION_GESTURE_START,
                AccessibilityEvent.TYPE_TOUCH_EXPLORATION_GESTURE_END, AccessibilityEvent.TYPE_VIEW_ACCESSIBILITY_FOCUSED,
                AccessibilityEvent.TYPE_TOUCH_INTERACTION_START, AccessibilityEvent.TYPE_TOUCH_INTERACTION_END)))
            .put("receivedByType", JSONArray(axReceived.toList())).put("dropped", axDropped)
            .put("subscribedByType", axSubscriptions?.let { JSONArray(it) } ?: JSONObject.NULL)
            .put("truncated", axDropped > 0).put("closed", true)
            .put("events", JSONArray(axObservations.map { it.json() }))
    }

    private fun failureFocusObservation(auto: UiAutomation?): JSONObject {
        val out = JSONObject().put("status", "notInvoked").put("readMode", "uia_snapshot_no_cache_clear")
            .put("nonAtomic", true).put("cachedPossible", true).put("queryBudgetMs", 2000)
            .put("ipcHardDeadline", false)
        val t = synchronized(eventLock) { target } ?: return out
        if (auto == null) return out.put("status", "unknown").put("reason", "automation_unavailable")
        out.put("requestedUptimeMs", SystemClock.uptimeMillis()).put("generation", t.generation)
        return try {
            val node = findTarget(auto, t.packageName,
                if (t.generation == 1) NativeTalkBackGestureActivity.LABEL else "控制按鈕",
                t.window, t.generation, t.width, t.height)
            if (node == null) out.put("status", "missing").put("accessibilityFocused", JSONObject.NULL)
            else try {
                val same = node.node == t.node && node.bounds == t.bounds
                out.put("status", if (same) "observed" else "unknown").put("sameTarget", same)
                    .put("windowId", node.window)
                    .put("accessibilityFocused", if (same) node.node.isAccessibilityFocused else JSONObject.NULL)
            } finally { @Suppress("DEPRECATION") node.node.recycle() }
        } catch (_: Throwable) {
            out.put("status", "unknown").put("reason", "query_unavailable").put("accessibilityFocused", JSONObject.NULL)
        } finally { out.put("returnedUptimeMs", SystemClock.uptimeMillis()) }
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
        private fun command(code: Int, timeoutMs: Long = 2500): Bundle {
            check(Looper.myLooper() != Looper.getMainLooper())
            val request = UUID.randomUUID().toString(); val deadline = SystemClock.elapsedRealtime() + timeoutMs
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
            try { check(latch.await(timeoutMs, TimeUnit.MILLISECONDS)) { "Native response unknown" }; return requireNotNull(result.get()) }
            finally { active.set(false) }
        }
        fun state(): JSONObject {
            val raw = requireNotNull(command(1).getString("state")); check(raw.toByteArray(Charsets.UTF_8).size <= 2048)
            return JSONObject(raw).also {
                if (it.get("status") == "notReady") {
                    check(it.length() == 3 && it.get("generation") == 1 && it.get("attached") == false)
                } else {
                    check(it.getString("status") == "observed" && it.getInt("generation") == 1)
                }
            }
        }
        fun close() {
            nativeMotionObservation = JSONObject().put("status", "unknown").put("reason", "close_ack_pending")
            val reply = command(2, 10_000)
            nativeMotionObservation = try {
                val raw = requireNotNull(reply.getString("motionObservation"))
                check(raw.toByteArray(Charsets.UTF_8).size <= 16 * 1024)
                JSONObject(raw)
            } catch (_: Throwable) { JSONObject().put("status", "unknown").put("reason", "close_metadata_unavailable") }
            for (key in listOf("destroyed", "detached", "cleared", "superDone")) {
                check(reply.getBoolean(key)); cleanup.put("native" + key.replaceFirstChar { it.uppercase() }, true)
            }
            closed = true
        }
    }
}

package com.wangzan101.mika.woowbot

import android.accessibilityservice.AccessibilityServiceInfo
import android.app.UiAutomation
import android.content.ComponentName
import android.content.ContextWrapper
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.WindowInsets
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityManager
import android.view.accessibility.AccessibilityNodeInfo
import android.webkit.WebView
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.BuildConfig
import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference

/** One failure-only native focus contrast. Never repairs the original assertion or proves AX mode/cache state. */
internal class FailedEditableNativeFocusProbe(private val arm: Arm) {
    enum class Arm { SHAM, REQUEST_FOCUS }
    private val attempted = AtomicBoolean(false)
    private val focusAttempts = AtomicInteger(0)
    private val last = AtomicReference(base().put("status", "notInvoked").put("reason", "no_readiness_failure"))

    fun summary(): JSONObject = runtime(JSONObject(last.get().toString())).apply { remove("before"); remove("after") }

    fun assertQuiescent() {
        check(!inFlight.get() && !uncertainWork.get()) { "Native focus probe work uncertain; stop further trials" }
    }

    fun recordAfterFailure(auto: UiAutomation, web: WebView?, label: String) {
        check(attempted.compareAndSet(false, true)) { "Readiness probe called more than once" }
        val receipt = try {
            requireEnvironment()
            check(label == "訊息輸入" && web != null) { "Textarea fixture required" }
            check(Looper.myLooper() != Looper.getMainLooper()) { "Background probe required" }
            // Never acquire a default-flags automation connection from the worker.
            check(auto === InstrumentationRegistry.getInstrumentation().getUiAutomation(ReaderLikeServiceFixture.AUTOMATION_FLAGS))
            requireService(auto)
            collect(auto, web)
        } catch (failure: Throwable) {
            base().put("status", "probeError").put("errorType", failure.javaClass.simpleName)
        }
        runtime(receipt)
        var output = receipt.toString()
        if (output.toByteArray(Charsets.UTF_8).size > 192 * 1024) {
            receipt.remove("before"); receipt.remove("after")
            receipt.put("status", "probeError").put("reason", "receipt_cap").put("truncated", true)
            output = receipt.toString()
        }
        last.set(JSONObject(receipt.toString()))
        // The existing failure hook attaches a reporting exception to the ORIGINAL assertion.
        InstrumentationRegistry.getInstrumentation().sendStatus(2, Bundle().apply {
            putString("failed_editable_native_focus_probe", output)
        })
    }

    private fun base() = JSONObject().put("schema", 1)
        .put("arm", if (arm == Arm.SHAM) "sham" else "request_focus")
        .put("eligible", false).put("originalFailureRetained", attempted.get())
        .put("nativeFocusAttempts", focusAttempts.get()).put("requestedDelayMs", 500)
        .put("scope", "synthetic_non_atomic_failure_only").put("rendererModeKnown", false)
        .put("readerEvidence", "same_window_aggregate_counts").put("readerRootChildrenKnown", false)
        .put("nativeLeafCacheHitProven", false)

    private fun runtime(value: JSONObject) = value.put("nativeFocusAttempts", focusAttempts.get())
        .put("inFlight", inFlight.get()).put("uncertainWork", uncertainWork.get())

    private data class Sample(val data: JSONObject, val root: AccessibilityNodeInfo?) : AutoCloseable {
        override fun close() { root?.recycle() }
    }

    private fun collect(auto: UiAutomation, web: WebView): JSONObject {
        check(!uncertainWork.get() && inFlight.compareAndSet(false, true)) { "Another or uncertain probe is in flight" }
        val active = AtomicBoolean(true)
        val done = CountDownLatch(1)
        val published = AtomicReference(base().put("status", "collecting"))
        val deadline = SystemClock.elapsedRealtime() + 20_000
        val worker = Thread({
            val out = base()
            fun publish() { published.set(JSONObject(out.toString())) }
            fun step(name: String, operation: () -> JSONObject): JSONObject {
                out.put("phase", name); publish()
                check(active.get() && SystemClock.elapsedRealtime() < deadline) { "Probe deadline" }
                val start = SystemClock.elapsedRealtime()
                return operation().also {
                    it.put("startElapsedRealtimeMs", start).put("endElapsedRealtimeMs", SystemClock.elapsedRealtime())
                    out.put(name, it); publish()
                }
            }
            fun sample(name: String): Sample {
                var retained: AccessibilityNodeInfo? = null
                try {
                    val data = step(name) {
                        val dom = inspect(web, false, active, deadline)
                        val window = dom.getInt("nativeWindowId")
                        check(dom.getJSONObject("state").getString("status") == "observed" && window >= 0)
                        val tree = tree(auto, window, active, deadline)
                        retained = tree.root
                        check(active.get() && SystemClock.elapsedRealtime() < deadline)
                        val reader = ReaderLikeRootProbe.collect(web)
                        check(active.get() && SystemClock.elapsedRealtime() < deadline)
                        JSONObject().put("dom", dom).put("automation", tree.data).put("reader", reader)
                            .put("sameWindow", tree.data.optInt("windowId", -1) == window &&
                                reader.optInt("windowId", -1) == window && reader.optBoolean("sameNativeWindowBeforeAfter"))
                    }
                    return Sample(data, retained)
                } catch (failure: Throwable) { retained?.recycle(); throw failure }
            }
            try {
                sample("before").use { before ->
                    val dom = before.data.getJSONObject("dom")
                    val ui = before.data.getJSONObject("automation")
                    val reader = before.data.getJSONObject("reader")
                    val state = dom.getJSONObject("state")
                    val eligible = before.data.optBoolean("sameWindow") && nativeEligible(dom) && emptyBody(state) &&
                        ui.optBoolean("complete") && ui.optInt("webNodes") == 2 && ui.optInt("documentRoots") == 1 &&
                        before.root != null && before.root.childCount == 0 && before.root.isVisibleToUser &&
                        ui.optString("rootTitle") == "original" && ui.optInt("visibleWebEditables") == 0 &&
                        ui.optInt("visibleWebButtons") == 0 && reader.optString("status") == "observed" &&
                        !reader.optBoolean("truncated", true) && reader.optInt("webNodes") == 2 &&
                        reader.optInt("webEditables") == 0 && reader.optInt("webButtons") == 0 &&
                        reader.optInt("nodes", -1) == ui.optInt("nodeCount", -2)
                    out.put("eligible", eligible)
                    if (!eligible) {
                        out.put("status", "notEligible").put("reason", "unfocused_empty_body_hidden_ime_same_window_childless_required")
                    } else {
                        requireService(auto)
                        val origin = state.getDouble("timeOrigin")
                        val window = dom.getInt("nativeWindowId")
                        step("operation") { inspect(web, true, active, deadline, window, origin) }
                        // No DOM, native, UIA or reader queries during the identical quiet interval.
                        val start = SystemClock.elapsedRealtime()
                        check(active.get() && deadline - start > 500) { "No sampling time remains" }
                        Thread.sleep(500)
                        out.put("actualDelayMs", SystemClock.elapsedRealtime() - start)
                        sample("after").use { after ->
                            val post = after.data.getJSONObject("dom")
                            val tree = after.data.getJSONObject("automation")
                            val sameDocument = post.getJSONObject("state").getDouble("timeOrigin") == origin &&
                                post.getInt("webViewIdentity") == dom.getInt("webViewIdentity")
                            val sameWindow = after.data.optBoolean("sameWindow") && post.getInt("nativeWindowId") == window
                            out.put("sameDocument", sameDocument).put("sameWindowAcrossSamples", sameWindow)
                                .put("sameVirtualRoot", before.root != null && after.root != null && before.root == after.root)
                            val complete = sameDocument && sameWindow && tree.optBoolean("complete") &&
                                tree.optInt("documentRoots") == 1 && after.data.getJSONObject("reader").let {
                                    it.optString("status") == "observed" && !it.optBoolean("truncated", true)
                                }
                            requireService(auto)
                            out.put("status", if (complete) "observed" else "inconclusive")
                            if (complete) out.put("controlsVisibleAfter", tree.getInt("visibleWebEditables") == 2 &&
                                tree.getInt("visibleWebButtons") == 2 && after.data.getJSONObject("reader").let {
                                    it.getInt("webEditables") == 2 && it.getInt("webButtons") == 2
                                })
                        }
                    }
                }
            } catch (failure: Throwable) {
                out.put("status", "probeError").put("errorType", failure.javaClass.simpleName)
            } finally {
                try { publish() } finally { inFlight.set(false); done.countDown() }
            }
        }, "failed-editable-native-focus-probe").apply { isDaemon = true }
        try {
            worker.start()
            if (!done.await(20_000, TimeUnit.MILLISECONDS)) {
                uncertainWork.set(true)
                return JSONObject(published.get().toString()).put("status", "probeTimeout")
            }
            return published.get()
        } catch (failure: Throwable) {
            if (worker.state == Thread.State.NEW) inFlight.set(false) else uncertainWork.set(true)
            throw failure
        } finally { active.set(false) }
    }

    /** Runs on main; no provider getter, view mutation, IME call, or arbitrary data returned. */
    private fun native(web: WebView, expectedWindow: Int): JSONObject {
        check(Looper.myLooper() == Looper.getMainLooper())
        check(BotServiceActivity.debugWebFixture != null)
        var context = web.context
        repeat(8) { if (context !is BotServiceActivity) context = (context as? ContextWrapper)?.baseContext ?: context }
        val host = context as? BotServiceActivity
        check(host != null && !host.isFinishing && !host.isDestroyed)
        val uri = Uri.parse(web.url ?: "")
        check(uri.scheme == "https" && uri.authority == "web-entry-fixture.invalid" &&
            uri.path in listOf("", "/") && uri.query == null && uri.fragment == null)
        val source = AccessibilityNodeInfo(web)
        return try {
            check(source.windowId >= 0 && (expectedWindow < 0 || source.windowId == expectedWindow))
            val insets = web.rootWindowInsets
            JSONObject().put("nativeWindowId", source.windowId).put("webViewIdentity", System.identityHashCode(web))
                .put("attached", web.isAttachedToWindow).put("shown", web.isShown).put("windowFocus", web.hasWindowFocus())
                .put("viewFocus", web.hasFocus()).put("isFocused", web.isFocused)
                .put("imeKnown", insets != null).put("imeVisible", insets?.isVisible(WindowInsets.Type.ime()) ?: JSONObject.NULL)
                .put("sampledAtElapsedRealtimeMs", SystemClock.elapsedRealtime())
        } finally { source.recycle() }
    }

    private fun nativeEligible(n: JSONObject) = n.optBoolean("attached") && n.optBoolean("shown") &&
        n.optBoolean("windowFocus") && !n.optBoolean("viewFocus", true) && !n.optBoolean("isFocused", true) &&
        n.optBoolean("imeKnown") && n.opt("imeVisible") == false

    private fun emptyBody(s: JSONObject) = s.optString("status") == "observed" && s.optString("active") == "BODY" &&
        !s.optBoolean("hasFocus", true) &&
        s.optString("readyState") == "complete" && s.optString("visibility") == "visible" &&
        s.optBoolean("composerEmpty") && s.optBoolean("editorEmpty") && s.optInt("eventCount", -1) == 0 &&
        s.optInt("focusTraceCount", -1) == 0 && s.optInt("submitCount", -1) == 0 && s.optInt("buttonCount", -1) == 0

    /** Both arms re-read the same synthetic document before any operation; only REQUEST_FOCUS mutates native focus. */
    private fun inspect(web: WebView, operation: Boolean, active: AtomicBoolean, deadline: Long,
        expectedWindow: Int = -1, expectedOrigin: Double? = null): JSONObject {
        val done = CountDownLatch(1)
        val accepting = AtomicBoolean(true)
        val operationAllowed = AtomicBoolean(true)
        val result = AtomicReference<JSONObject>()
        val handler = Handler(Looper.getMainLooper())
        val until = minOf(deadline, SystemClock.elapsedRealtime() + 1_500)
        fun live() = accepting.get() && active.get() && SystemClock.elapsedRealtime() < until
        val request = Runnable {
            if (!live()) return@Runnable
            try {
                val initial = native(web, expectedWindow)
                val expiry = System.currentTimeMillis() + (until - SystemClock.elapsedRealtime()).coerceAtLeast(0)
                val script = DOM.replace("__EXPIRY__", expiry.toString()).replace("__ORIGIN__", expectedOrigin?.toString() ?: "null")
                web.evaluateJavascript(script) { raw ->
                    try {
                        if (live()) {
                            check(raw.length <= 16_384)
                            val state = JSONObject(JSONTokener(raw).nextValue() as String)
                            check(state.getString("status") == "observed")
                            val current = native(web, initial.getInt("nativeWindowId")).put("state", state)
                            if (operation) {
                                check(nativeEligible(current) && emptyBody(state)) { "Operation precondition changed" }
                                check(operationAllowed.compareAndSet(true, false) && live()) { "Operation expired" }
                                current.put("operation", if (arm == Arm.SHAM) "sham" else "request_focus")
                                if (arm == Arm.REQUEST_FOCUS) {
                                    check(focusAttempts.compareAndSet(0, 1)) { "Duplicate native focus operation" }
                                    current.put("requestFocusReturned", web.requestFocus())
                                }
                                current.put("immediateAfterNative", native(web, expectedWindow))
                            }
                            if (live()) result.set(current.put("callbackElapsedRealtimeMs", SystemClock.elapsedRealtime()))
                        }
                    } catch (failure: Throwable) {
                        if (accepting.get() && active.get()) result.set(JSONObject().put("status", "error").put("errorType", failure.javaClass.simpleName))
                    } finally { done.countDown() }
                }
            } catch (failure: Throwable) {
                if (accepting.get() && active.get()) result.set(JSONObject().put("status", "error").put("errorType", failure.javaClass.simpleName))
                done.countDown()
            }
        }
        try {
            check(handler.post(request)) { "Main handler rejected" }
            val remaining = until - SystemClock.elapsedRealtime()
            if (remaining <= 0 || !done.await(remaining, TimeUnit.MILLISECONDS)) {
                uncertainWork.set(true)
                error("Main/DOM callback timeout")
            }
            return checkNotNull(result.get()).also { check(it.has("state")) { "Main/DOM observation failed" } }
        } finally { operationAllowed.set(false); accepting.set(false); handler.removeCallbacks(request) }
    }

    private fun tree(auto: UiAutomation, window: Int, active: AtomicBoolean, deadline: Long): Sample {
        val target = InstrumentationRegistry.getInstrumentation().targetContext.packageName
        val start = SystemClock.elapsedRealtime()
        val until = minOf(deadline, start + 3_000)
        val items = JSONArray()
        var roots = 0; var webNodes = 0; var editables = 0; var buttons = 0; var bytes = 0
        var document: AccessibilityNodeInfo? = null
        var title = "unavailable"
        val root = auto.rootInActiveWindow ?: return Sample(JSONObject().put("complete", false)
            .put("status", "root_unavailable").put("windowId", -1).put("truncated", false), null)
        fun receipt(complete: Boolean) = JSONObject().put("complete", complete).put("truncated", !complete)
            .put("windowId", root.windowId).put("nodes", items).put("nodeCount", items.length()).put("webNodes", webNodes)
            .put("documentRoots", roots).put("rootTitle", title).put("rootChildren", document?.childCount ?: -1)
            .put("visibleWebEditables", editables).put("visibleWebButtons", buttons)
            .put("startElapsedRealtimeMs", start).put("endElapsedRealtimeMs", SystemClock.elapsedRealtime())
        try {
            check(root.windowId == window)
            fun visit(node: AccessibilityNodeInfo, depth: Int, parent: Int, parentWebView: Boolean, inWeb: Boolean) {
                check(active.get() && SystemClock.elapsedRealtime() < until && items.length() < 256 && depth <= 32) { "Tree cap" }
                check(node.windowId == window && node.packageName?.toString() == target) { "Foreign tree" }
                val isWebView = node.className?.toString() == "android.webkit.WebView"
                val web = inWeb || isWebView
                val button = web && node.className?.toString() == "android.widget.Button"
                if (isWebView) webNodes++
                if (web && node.isVisibleToUser && node.isEditable) editables++
                if (button && node.isVisibleToUser) buttons++
                if (isWebView && parentWebView) {
                    roots++
                    if (document == null) document = AccessibilityNodeInfo.obtain(node)
                    title = if (node.text?.toString() == "輸入測試") "original" else "other"
                }
                val index = items.length()
                val row = JSONObject().put("index", index).put("parent", parent).put("depth", depth)
                    .put("windowId", node.windowId).put("children", node.childCount).put("visible", node.isVisibleToUser)
                    .put("enabled", node.isEnabled).put("editable", node.isEditable).put("inputFocused", node.isFocused)
                    .put("kind", if (isWebView) "webview" else if (button) "button" else if (web && node.isEditable) "editable" else "other")
                bytes += row.toString().toByteArray(Charsets.UTF_8).size
                check(bytes <= 64 * 1024) { "Tree byte cap" }
                items.put(row)
                for (i in 0 until node.childCount) {
                    val child = checkNotNull(node.getChild(i)) { "Incomplete tree" }
                    try { visit(child, depth + 1, index, isWebView, web) } finally { child.recycle() }
                }
            }
            visit(root, 0, -1, false, false)
            check(active.get() && SystemClock.elapsedRealtime() < until)
            return Sample(receipt(true), document)
        } catch (failure: Throwable) {
            val incomplete = receipt(false).put("status", "incomplete").put("errorType", failure.javaClass.simpleName)
            document?.recycle()
            return Sample(incomplete, null)
        } finally { root.recycle() }
    }

    private fun requireEnvironment() {
        val inst = InstrumentationRegistry.getInstrumentation()
        val args = InstrumentationRegistry.getArguments()
        check(args.getString("enableFailedEditableNativeFocusProbe") == "true" && args.getString("enableReaderLikeService") == "true")
        check(BuildConfig.DEBUG && Build.VERSION.SDK_INT == 35 && Build.HARDWARE in setOf("ranchu", "goldfish"))
        check(inst.targetContext.packageName in setOf("io.woowtech.agent.pocomediaqa", "io.woowtech.assistant.dev"))
        check(inst.context.packageName == inst.targetContext.packageName + ".test")
        val method = if (arm == Arm.SHAM) "textareaAfterTwelveHostsWithNativeFocusSham" else "textareaAfterTwelveHostsWithNativeFocusRequest"
        check(args.getString("class") == "com.wangzan101.mika.woowbot.BotWebHostLifecycleDeviceTest#" + method)
        check(args.getString("expectedProductWebView") == "preserving")
        check(BotServiceActivity.debugInitialNavigationForFixture == null && !BotServiceActivity.debugUsePlatformWebViewForFixture)
    }

    companion object {
        private val inFlight = AtomicBoolean(false)
        // Process-wide poison: an uncertain late callback must not admit another helper instance.
        private val uncertainWork = AtomicBoolean(false)

        private fun requireService(auto: UiAutomation) {
            val inst = InstrumentationRegistry.getInstrumentation()
            val required = AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS or AccessibilityServiceInfo.FLAG_INCLUDE_NOT_IMPORTANT_VIEWS
            check(auto.serviceInfo.flags and required == required)
            val manager = inst.targetContext.getSystemService(AccessibilityManager::class.java)
            val component = ComponentName(inst.context.packageName, ReaderLikeAccessibilityService::class.java.name)
            val events = AccessibilityEvent.TYPE_VIEW_SELECTED or AccessibilityEvent.TYPE_VIEW_SCROLLED or AccessibilityEvent.TYPE_ANNOUNCEMENT
            check(manager.isEnabled && manager.getEnabledAccessibilityServiceList(AccessibilityServiceInfo.FEEDBACK_ALL_MASK).any {
                ComponentName.unflattenFromString(it.id) == component && it.eventTypes and events == events &&
                    it.feedbackType and AccessibilityServiceInfo.FEEDBACK_SPOKEN != 0 &&
                    it.capabilities and AccessibilityServiceInfo.CAPABILITY_CAN_RETRIEVE_WINDOW_CONTENT != 0
            })
        }

        // Read only. Return fixed classifications/counts, never page text, URLs, or arbitrary labels.
        private val DOM = """
            (() => {
              const fail=()=>JSON.stringify({status:'fixture_mismatch'}), expectedOrigin=__ORIGIN__;
              if(Date.now()>__EXPIRY__) return JSON.stringify({status:'expired'});
              if(location.href!=='https://web-entry-fixture.invalid/' && location.href!=='https://web-entry-fixture.invalid') return fail();
              const c=document.getElementById('composer'), e=document.getElementById('editor'), body=document.body;
              if(document.title!=='輸入測試' || !body || c?.tagName!=='TEXTAREA' || e?.getAttribute('contenteditable')!=='true' ||
                 !document.getElementById('send') || !document.getElementById('plainButton') ||
                 !Array.isArray(window.events) || !Array.isArray(window.focusTrace) ||
                 window.events.length>1000 || window.focusTrace.length>1000 ||
                 !Number.isFinite(performance.timeOrigin) || performance.timeOrigin<=0 ||
                 (expectedOrigin!==null && performance.timeOrigin!==expectedOrigin)) return fail();
              const counts=id=>{const a=window.events.filter(x=>x.id===id);return {
                starts:a.filter(x=>x.type==='compositionstart').length,updates:a.filter(x=>x.type==='compositionupdate').length,
                ends:a.filter(x=>x.type==='compositionend').length,inputs:a.filter(x=>x.type==='input').length};};
              const active=document.activeElement;
              return JSON.stringify({status:'observed',timeOrigin:performance.timeOrigin,readyState:document.readyState,
                visibility:document.visibilityState,active:active===c?'composer':active===e?'editor':active===body?'BODY':'other',
                hasFocus:document.hasFocus(),composerEmpty:c.value==='',editorEmpty:e.textContent==='',
                eventCount:window.events.length,focusTraceCount:window.focusTrace.length,
                composition:{composer:counts('composer'),editor:counts('editor')},
                focusin:window.focusTrace.filter(x=>x.type==='focusin').length,focusout:window.focusTrace.filter(x=>x.type==='focusout').length,
                submitCount:Number.isSafeInteger(window.submitCount)?window.submitCount:null,
                buttonCount:Number.isSafeInteger(window.buttonCount)?window.buttonCount:null});
            })()
        """.trimIndent()
    }
}

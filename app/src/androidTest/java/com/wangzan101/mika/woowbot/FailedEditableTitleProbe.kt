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
import java.util.concurrent.atomic.AtomicReference

/** After an ORIGINAL readiness failure only; never retries an action or repairs its verdict.
 * 124.0.6367.219: cached native node updates change bounds only (web_contents_accessibility_android.cc:739).
 * Root title changes use DOCUMENT_TITLE_CHANGED (ax_event_generator.cc:533,804), whereas the explicit
 * leaf-cache reset is CHILDREN_CHANGED (browser_accessibility_manager_android.cc:241). Coalesced AX
 * updates remain a confounder: a new title on the SAME virtual root is not evidence of a leaf-cache hit.
 */
internal class FailedEditableTitleProbe(private val arm: Arm, private val pair: Int, private val position: Int) {
    enum class Arm { SHAM, TITLE_ONLY }
    private val attempted = AtomicBoolean(false)
    private val last = AtomicReference(base().put("status", "notInvoked").put("reason", "no_readiness_failure")
        .put("originalFailureRetained", false))

    fun summary(): JSONObject = runtime(JSONObject(last.get().toString())).apply { remove("before"); remove("after") }

    fun assertQuiescent() {
        check(!inFlight.get() && !uncertainWork.get()) { "Title probe work did not finish; stop further trials" }
    }

    fun recordAfterFailure(auto: UiAutomation, web: WebView?, label: String) {
        check(attempted.compareAndSet(false, true)) { "Readiness probe called more than once" }
        val receipt = try {
            requireEnvironment()
            requireInvocation(label)
            check(web != null) { "Synthetic WebView required" }
            assertQuiescent()
            check(Looper.myLooper() != Looper.getMainLooper()) { "Background probe required" }
            // Acquire/check on the instrumentation thread, never reconnect UiAutomation from the worker.
            check(auto === InstrumentationRegistry.getInstrumentation().getUiAutomation(ReaderLikeServiceFixture.AUTOMATION_FLAGS))
            requireService(auto)
            collect(auto, web)
        } catch (failure: Throwable) {
            base().put("status", "probeError").put("errorType", failure.javaClass.simpleName)
        }
        runtime(receipt)
        // The fixture hook attaches any reporting error to the original AssertionError.
        var output = receipt.toString()
        if (output.toByteArray(Charsets.UTF_8).size > 192 * 1024) {
            receipt.remove("before"); receipt.remove("after")
            receipt.put("status", "probeError").put("reason", "receipt_cap").put("truncated", true)
            output = receipt.toString()
        }
        last.set(JSONObject(receipt.toString()))
        InstrumentationRegistry.getInstrumentation().sendStatus(2, Bundle().apply {
            putString("failed_editable_title_probe", output)
        })
    }

    private fun base() = JSONObject().put("schema", 1).put("pair", pair).put("position", position)
        .put("arm", if (arm == Arm.SHAM) "sham" else "title_only").put("eligible", false).put("eligibility", "notEligible")
        .put("originalFailureRetained", attempted.get()).put("nativeLeafCacheHitProven", false)
        .put("scope", "synthetic_non_atomic_failure_only").put("requestedDelayMs", 500)

    private fun runtime(value: JSONObject) = value.put("inFlight", inFlight.get()).put("uncertainWork", uncertainWork.get())

    private fun requireInvocation(label: String) {
        val selector = InstrumentationRegistry.getArguments().getString("class")
        when (selector) {
            EDITOR_SELECTOR, TEXTAREA_SELECTOR -> {
                val expected = if (selector == EDITOR_SELECTOR) "富文字輸入" else "訊息輸入"
                check(label == expected && pair in 0..3 && position in 0..1) { "Original trial selector/label mismatch" }
                val expectedArm = if ((pair + position) % 2 == 0) Arm.SHAM else Arm.TITLE_ONLY
                check(arm == expectedArm) { "Original AB/BA trial order required" }
            }
            HOST_SHAM_SELECTOR, HOST_TITLE_SELECTOR -> {
                val expectedArm = if (selector == HOST_SHAM_SELECTOR) Arm.SHAM else Arm.TITLE_ONLY
                check(label == "訊息輸入" && pair == 0 && position == 0 && arm == expectedArm) { "Host textarea selector/arm mismatch" }
            }
            else -> error("Exact title probe selector required")
        }
    }

    private data class Sample(val data: JSONObject, val root: AccessibilityNodeInfo?) : AutoCloseable {
        override fun close() { root?.recycle() }
    }

    private fun collect(auto: UiAutomation, web: WebView): JSONObject {
        check(!uncertainWork.get() && inFlight.compareAndSet(false, true)) { "Another or uncertain title probe is in flight" }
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
                        val dom = dom(web, "read", active, deadline)
                        val window = dom.optInt("nativeWindowId", -1)
                        check(dom.optJSONObject("state")?.optString("status") == "observed" && window >= 0) {
                            "Synthetic document identity unavailable"
                        }
                        val tree = tree(auto, window, active, deadline)
                        retained = tree.root
                        check(active.get() && SystemClock.elapsedRealtime() < deadline) { "Probe deadline" }
                        val reader = ReaderLikeRootProbe.collect(web)
                        JSONObject().put("dom", dom).put("automation", tree.data).put("reader", reader)
                            .put("sameWindow", tree.data.optInt("windowId", -1) == window &&
                                reader.optInt("windowId", -1) == window && reader.optBoolean("sameNativeWindowBeforeAfter"))
                    }
                    return Sample(data, retained)
                } catch (failure: Throwable) { retained?.recycle(); throw failure }
            }
            try {
                sample("before").use { before ->
                    val ui = before.data.getJSONObject("automation")
                    val reader = before.data.getJSONObject("reader")
                    val native = before.data.getJSONObject("dom")
                    val state = native.getJSONObject("state")
                    val eligible = before.data.optBoolean("sameWindow") && ui.optBoolean("complete") &&
                        nativeEligible(native) && emptyBody(state) &&
                        ui.optInt("documentRoots") == 1 && before.root != null && before.root.childCount == 0 &&
                        before.root.isVisibleToUser && before.root.isEnabled && ui.optInt("webNodes", -1) == 2 &&
                        ui.optInt("visibleWebEditables", -1) == 0 && ui.optInt("visibleWebButtons", -1) == 0 &&
                        ui.optString("rootTitle") == "original" && state.optString("title") == "original" &&
                        reader.optString("status") == "observed" && !reader.optBoolean("truncated", true) &&
                        reader.optInt("webNodes", -1) == 2 && reader.optInt("webEditables", -1) == 0 && reader.optInt("webButtons", -1) == 0 &&
                        reader.optInt("nodes", -1) == ui.getInt("nodeCount")
                    out.put("eligible", eligible).put("eligibility", if (eligible) "eligible" else "notEligible")
                    if (!eligible) {
                        out.put("status", "notEligible").put("reason", "complete_same_window_childless_observation_required")
                    } else {
                        requireService(auto)
                        val origin = state.getDouble("timeOrigin")
                        val window = before.data.getJSONObject("dom").getInt("nativeWindowId")
                        val operation = step("operation") {
                            dom(web, if (arm == Arm.SHAM) "sham" else "title", active, deadline, window, origin)
                        }
                        val change = operation.optJSONObject("state")
                        check(change?.optString("status") == "observed" && change.optBoolean("sameBodyDuringEval") &&
                            nativeEligible(operation) && emptyBody(change) && change.optBoolean("sameTitleNode") &&
                            change.optBoolean("titleWrite") == (arm == Arm.TITLE_ONLY) &&
                            change.optString("title") == (if (arm == Arm.SHAM) "original" else "marker")) {
                            "One-shot title operation unconfirmed"
                        }
                        // No DOM polling, AX queries or reader collection in this interval.
                        val intervalStart = SystemClock.elapsedRealtime()
                        check(active.get() && deadline - intervalStart > 500) { "No sampling time remains" }
                        Thread.sleep(500)
                        out.put("actualDelayMs", SystemClock.elapsedRealtime() - intervalStart)
                        sample("after").use { after ->
                            val post = after.data.getJSONObject("automation")
                            val postState = after.data.getJSONObject("dom").getJSONObject("state")
                            val sameDocument = postState.getDouble("timeOrigin") == origin &&
                                after.data.getJSONObject("dom").getInt("webViewIdentity") == native.getInt("webViewIdentity") &&
                                after.data.getJSONObject("dom").getInt("nativeWindowId") == window
                            val sameRoot = before.root != null && after.root != null && before.root == after.root
                            out.put("sameDocument", sameDocument).put("sameVirtualRoot", sameRoot)
                                .put("sameWindowAcrossSamples", after.data.optBoolean("sameWindow") && sameDocument)
                                .put("newTitleOnSameVirtualRoot", sameRoot && post.optString("rootTitle") == "marker")
                            val complete = sameDocument && sameRoot && after.data.optBoolean("sameWindow") &&
                                post.optBoolean("complete") && post.optInt("documentRoots") == 1 && after.data.getJSONObject("reader").let {
                                    it.optString("status") == "observed" && !it.optBoolean("truncated", true)
                                }
                            out.put("status", if (complete) "observed" else "inconclusive")
                            if (complete) out.put("controlsVisibleAfter", post.getInt("visibleWebEditables") == 2 &&
                                post.getInt("visibleWebButtons") == 2 && after.data.getJSONObject("reader").let {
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
        }, "failed-editable-title-probe").apply { isDaemon = true }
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

    /** Public, read-only View state; never obtains a WebView provider or changes focus/IME. */
    private fun native(web: WebView, expectedWindow: Int): JSONObject {
        check(Looper.myLooper() == Looper.getMainLooper() && BotServiceActivity.debugWebFixture != null)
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
            JSONObject().put("nativeWindowId", source.windowId).put("attached", web.isAttachedToWindow)
                .put("shown", web.isShown).put("windowFocus", web.hasWindowFocus()).put("viewFocus", web.hasFocus())
                .put("isFocused", web.isFocused).put("imeKnown", insets != null)
                .put("imeVisible", insets?.isVisible(WindowInsets.Type.ime()) ?: JSONObject.NULL)
                .put("webViewIdentity", System.identityHashCode(web)).put("sampledAtElapsedRealtimeMs", SystemClock.elapsedRealtime())
        } finally { source.recycle() }
    }

    private fun nativeEligible(n: JSONObject) = n.optBoolean("attached") && n.optBoolean("shown") &&
        n.optBoolean("windowFocus") && !n.optBoolean("viewFocus", true) && !n.optBoolean("isFocused", true) &&
        n.optBoolean("imeKnown") && n.opt("imeVisible") == false

    private fun emptyBody(s: JSONObject) = s.optString("status") == "observed" && s.optString("active") == "BODY" &&
        !s.optBoolean("hasFocus", true) && s.optString("readyState") == "complete" && s.optString("visibility") == "visible" &&
        s.optBoolean("composerEmpty") && s.optBoolean("editorEmpty") && s.optInt("eventCount", -1) == 0 &&
        s.optInt("focusTraceCount", -1) == 0 && s.optInt("submitCount", -1) == 0 && s.optInt("buttonCount", -1) == 0

    private fun dom(web: WebView, operation: String, active: AtomicBoolean, deadline: Long,
                    expectedWindow: Int = -1, expectedOrigin: Double? = null): JSONObject {
        val done = CountDownLatch(1)
        val accepting = AtomicBoolean(true)
        val result = AtomicReference<JSONObject>()
        val handler = Handler(Looper.getMainLooper())
        val until = minOf(deadline, SystemClock.elapsedRealtime() + 1_500)
        fun live() = accepting.get() && active.get() && !uncertainWork.get() && SystemClock.elapsedRealtime() < until
        val request = Runnable {
            if (!live()) { uncertainWork.set(true); done.countDown(); return@Runnable }
            try {
                val native = native(web, expectedWindow)
                if (operation != "read") check(nativeEligible(native)) { "Native operation precondition changed" }
                val expiry = System.currentTimeMillis() + (until - SystemClock.elapsedRealtime()).coerceAtLeast(0)
                val script = DOM.replace("__OPERATION__", JSONObject.quote(operation))
                    .replace("__EXPIRY__", expiry.toString())
                    .replace("__ORIGIN__", expectedOrigin?.toString() ?: "null")
                check(live()) { "DOM request expired" }
                web.evaluateJavascript(script) { raw ->
                    try {
                        if (live()) {
                            check(raw.length <= 16_384)
                            val state = JSONObject(JSONTokener(raw).nextValue() as String)
                            check(state.getString("status") == "observed")
                            if (live()) result.set(native.put("state", state)
                                .put("callbackElapsedRealtimeMs", SystemClock.elapsedRealtime()))
                            else uncertainWork.set(true)
                        } else uncertainWork.set(true)
                    } catch (failure: Throwable) {
                        if (live()) result.set(JSONObject().put("status", "error").put("errorType", failure.javaClass.simpleName))
                        else uncertainWork.set(true)
                    } finally { done.countDown() }
                }
            } catch (failure: Throwable) {
                if (live()) result.set(JSONObject().put("status", "error").put("errorType", failure.javaClass.simpleName))
                else uncertainWork.set(true)
                done.countDown()
            }
        }
        try {
            check(handler.post(request)) { "Main handler rejected" }
            val remaining = until - SystemClock.elapsedRealtime()
            if (remaining <= 0 || !done.await(remaining, TimeUnit.MILLISECONDS)) {
                uncertainWork.set(true)
                error("DOM callback timeout")
            }
            if (!live()) { uncertainWork.set(true); error("DOM observation expired") }
            return checkNotNull(result.get()).also { check(it.has("state")) { "DOM observation failed" } }
        } finally {
            accepting.set(false)
            handler.removeCallbacks(request)
            // Includes interrupted awaits: a queued/in-progress callback cannot admit a later instance.
            if (done.count != 0L) uncertainWork.set(true)
            if (uncertainWork.get()) active.set(false)
        }
    }

    private fun tree(auto: UiAutomation, window: Int, active: AtomicBoolean, deadline: Long): Sample {
        val target = InstrumentationRegistry.getInstrumentation().targetContext.packageName
        val started = SystemClock.elapsedRealtime()
        val until = minOf(deadline, started + 3_000)
        val items = JSONArray()
        var roots = 0; var editables = 0; var buttons = 0; var bytes = 0; var webNodes = 0
        var document: AccessibilityNodeInfo? = null
        var title = "unavailable"
        val root = auto.rootInActiveWindow ?: return Sample(JSONObject().put("complete", false)
            .put("status", "root_unavailable").put("windowId", -1).put("truncated", false), null)
        fun receipt(complete: Boolean) = JSONObject().put("complete", complete).put("truncated", !complete)
            .put("windowId", root.windowId).put("nodes", items).put("nodeCount", items.length()).put("webNodes", webNodes)
            .put("documentRoots", roots).put("rootTitle", title).put("rootChildren", document?.childCount ?: -1)
            .put("visibleWebEditables", editables).put("visibleWebButtons", buttons)
            .put("startElapsedRealtimeMs", started).put("endElapsedRealtimeMs", SystemClock.elapsedRealtime())
        try {
            check(root.windowId == window)
            fun visit(node: AccessibilityNodeInfo, depth: Int, parent: Int, parentWebView: Boolean, inWeb: Boolean) {
                check(active.get() && SystemClock.elapsedRealtime() < until && items.length() < 256 && depth <= 32) { "Tree cap" }
                check(node.windowId == window && node.packageName?.toString() == target) { "Foreign tree" }
                val isWebView = node.className?.toString() == "android.webkit.WebView"
                if (isWebView) webNodes++
                val web = inWeb || isWebView
                val button = web && node.className?.toString() == "android.widget.Button"
                if (web && node.isVisibleToUser && node.isEditable) editables++
                if (button && node.isVisibleToUser) buttons++
                if (isWebView && parentWebView) {
                    roots++
                    if (document == null) document = AccessibilityNodeInfo.obtain(node)
                    title = when (node.text?.toString()) { ORIGINAL -> "original"; MARKER -> "marker"; else -> "other" }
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
            check(active.get() && SystemClock.elapsedRealtime() < until) { "Tree deadline" }
            return Sample(receipt(true), document)
        } catch (failure: Throwable) {
            val incomplete = receipt(false).put("status", "incomplete").put("errorType", failure.javaClass.simpleName)
            document?.recycle()
            return Sample(incomplete, null)
        }
        finally { root.recycle() }
    }

    companion object {
        private const val ORIGINAL = "輸入測試"
        private const val MARKER = "AX title probe"
        private const val EDITOR_SELECTOR = "com.wangzan101.mika.woowbot.BotWebEmptySubtreeUpdateDeviceTest#editorFirstClick"
        private const val TEXTAREA_SELECTOR = "com.wangzan101.mika.woowbot.BotWebEmptySubtreeUpdateDeviceTest#textareaFirstClick"
        private const val HOST_SHAM_SELECTOR = "com.wangzan101.mika.woowbot.BotWebHostLifecycleDeviceTest#textareaAfterTwelveHostsWithTitleSham"
        private const val HOST_TITLE_SELECTOR = "com.wangzan101.mika.woowbot.BotWebHostLifecycleDeviceTest#textareaAfterTwelveHostsWithTitleUpdate"
        private val inFlight = AtomicBoolean(false)
        // Process-wide poison: timing out one helper must not admit another instance/trial.
        private val uncertainWork = AtomicBoolean(false)

        fun requireEnvironment() {
            val inst = InstrumentationRegistry.getInstrumentation()
            val args = InstrumentationRegistry.getArguments()
            check(args.getString("enableFailedEditableTitleProbe") == "true" && args.getString("enableReaderLikeService") == "true")
            check(BuildConfig.DEBUG && Build.VERSION.SDK_INT == 35 && Build.HARDWARE in setOf("ranchu", "goldfish"))
            check(inst.targetContext.packageName in setOf("io.woowtech.agent.pocomediaqa", "io.woowtech.assistant.dev"))
            check(inst.context.packageName == inst.targetContext.packageName + ".test")
            when (args.getString("class")) {
                EDITOR_SELECTOR, TEXTAREA_SELECTOR -> Unit
                HOST_SHAM_SELECTOR, HOST_TITLE_SELECTOR -> check(args.getString("enableHostLifecycleDiagnostic") == "true")
                else -> error("Exact title probe selector required")
            }
            check(args.getString("expectedProductWebView") == "preserving")
            check(BotServiceActivity.debugInitialNavigationForFixture == null && !BotServiceActivity.debugUsePlatformWebViewForFixture)
        }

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

        // No arbitrary values/URLs/text leave this script. Only an existing title Text.data is written.
        // Renderer expiry prevents an indefinitely queued command from mutating a later document.
        private val DOM = """
            (() => {
              const op=__OPERATION__, expectedOrigin=__ORIGIN__;
              const fail=()=>JSON.stringify({status:'fixture_mismatch'});
              if(Date.now()>=__EXPIRY__) return JSON.stringify({status:'expired'});
              if(!['read','sham','title'].includes(op)) return fail();
              if(location.href!=='https://web-entry-fixture.invalid/' && location.href!=='https://web-entry-fixture.invalid') return fail();
              const t=document.querySelector('head > title'), n=t?.firstChild;
              const c=document.getElementById('composer'), e=document.getElementById('editor');
              if(!n || n.nodeType!==3 || t.childNodes.length!==1 || !document.body ||
                 !['輸入測試','AX title probe'].includes(document.title) ||
                 c?.tagName!=='TEXTAREA' || e?.getAttribute('contenteditable')!=='true' ||
                 !document.getElementById('send') || !document.getElementById('plainButton') ||
                 !Array.isArray(window.events) || !Array.isArray(window.focusTrace) ||
                 window.events.length>1000 || window.focusTrace.length>1000 ||
                 !Number.isFinite(performance.timeOrigin) || performance.timeOrigin<=0 ||
                 (expectedOrigin!==null && performance.timeOrigin!==expectedOrigin)) return fail();
              const body=document.body, bodyMarkup=body.outerHTML;
              // Rechecked inside the renderer immediately before the sole possible write.
              // Native focus/IME was sampled on main before dispatch; these observations are not atomic across processes.
              if(op!=='read' && (expectedOrigin===null || document.title!=='輸入測試' || document.activeElement!==body ||
                 document.hasFocus() || document.readyState!=='complete' || document.visibilityState!=='visible' ||
                 c.value!=='' || e.textContent!=='' || window.events.length!==0 || window.focusTrace.length!==0 ||
                 window.submitCount!==0 || window.buttonCount!==0)) return fail();
              const readTitle=n.data; let titleWrite=false;
              if(Date.now()>=__EXPIRY__) return JSON.stringify({status:'expired'});
              if(op==='title') { n.data='AX title probe'; titleWrite=true; }
              const counts=id=>{const a=window.events.filter(x=>x.id===id); return {
                starts:a.filter(x=>x.type==='compositionstart').length,
                updates:a.filter(x=>x.type==='compositionupdate').length,
                ends:a.filter(x=>x.type==='compositionend').length, inputs:a.filter(x=>x.type==='input').length};};
              const active=document.activeElement;
              return JSON.stringify({status:'observed',timeOrigin:performance.timeOrigin,
                readyState:document.readyState,visibility:document.visibilityState,
                title:document.title==='輸入測試'?'original':'marker',titleWrite,
                sameTitleNode:n===t.firstChild&&t.childNodes.length===1,
                sameBodyDuringEval:body===document.body&&body.outerHTML===bodyMarkup,
                bodyElementCount:body.querySelectorAll('*').length,
                active:active===c?'composer':active===e?'editor':active===body?'BODY':'other',hasFocus:document.hasFocus(),
                composerEmpty:c.value==='',editorEmpty:e.textContent==='',eventCount:window.events.length,focusTraceCount:window.focusTrace.length,
                composition:{composer:counts('composer'),editor:counts('editor')},
                focusin:window.focusTrace.filter(x=>x.type==='focusin').length,
                focusout:window.focusTrace.filter(x=>x.type==='focusout').length,
                submitCount:Number.isSafeInteger(window.submitCount)?window.submitCount:null,
                buttonCount:Number.isSafeInteger(window.buttonCount)?window.buttonCount:null});
            })()
        """.trimIndent()
    }
}

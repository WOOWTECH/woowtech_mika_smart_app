package com.wangzan101.mika.woowbot

import android.app.UiAutomation
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.accessibility.AccessibilityNodeInfo
import android.webkit.WebView
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.BuildConfig
import org.json.JSONObject
import org.json.JSONTokener
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/** Failure-only structural-update experiment, NOT a recovery or proof of a native cache hit.
 * Chromium 124: ui/accessibility/ax_event_generator.cc:343-359 generates CHILDREN_CHANGED;
 * content/browser/accessibility/browser_accessibility_manager_android.cc:228-249 conditionally
 * clears the native leaf cache AND emits content-changed. Other update paths are confounders.
 * Fixed source: 7741f71cbce3b7dfe3eb5890976d2596364b0733. No focus, refresh, or cache clearing.
 */
internal class FailedEditableDomChildProbe {
    private val attempted = AtomicBoolean(false)

    fun recordAfterFailure(automation: UiAutomation, web: WebView?, label: String) {
        val inst = InstrumentationRegistry.getInstrumentation()
        val args = InstrumentationRegistry.getArguments()
        if (args.getString("enableFailedEditableDomChildProbe") != "true") return
        if (!attempted.compareAndSet(false, true)) return
        val receipt = try {
            val targetPackage = inst.targetContext.packageName
            val eligible = BuildConfig.DEBUG && Build.VERSION.SDK_INT >= 35 &&
                Build.HARDWARE in setOf("ranchu", "goldfish") &&
                targetPackage in setOf("io.woowtech.agent.pocomediaqa", "io.woowtech.assistant.dev") &&
                inst.context.packageName == targetPackage + ".test" &&
                args.getString("enableReaderLikeService") == "true" &&
                label in setOf("訊息輸入", "富文字輸入") && web != null &&
                Looper.myLooper() != Looper.getMainLooper()
            if (!eligible) status("fixture_required") else collect(automation, web!!, label, targetPackage)
        } catch (failure: Throwable) { error(failure) }
        inst.sendStatus(2, Bundle().apply {
            putString("failed_editable_dom_child_probe", receipt.put("originalFailureRetained", true)
                .put("target", when (label) { "訊息輸入" -> "composer"; "富文字輸入" -> "editor"; else -> "unknown" })
                .put("nativeLeafCacheHitProven", false).toString())
        })
    }

    private fun collect(automation: UiAutomation, web: WebView, label: String, targetPackage: String): JSONObject {
        val deadline = SystemClock.elapsedRealtime() + 8_000
        val active = AtomicBoolean(true)
        val done = CountDownLatch(1)
        val result = AtomicReference<JSONObject>()
        val phases = AtomicReference(JSONObject())
        val worker = Thread({
            val out = status("diagnostic_only").put("sameWebViewInstance", true)
                .put("scope", "fixed_synthetic_non_atomic_samples").put("observationDelayMs", 500)
            fun observe(key: String, action: () -> JSONObject): JSONObject {
                val start = SystemClock.elapsedRealtime()
                val value = if (!active.get() || start >= deadline) status("deadline") else try {
                    action()
                } catch (failure: Throwable) { error(failure) }
                value.put("startElapsedRealtimeMs", start).put("endElapsedRealtimeMs", SystemClock.elapsedRealtime())
                out.put(key, value)
                // Publish an immutable copy so timeout reporting never races JSONObject writes.
                phases.set(JSONObject(out.toString()))
                return value
            }
            fun sample(key: String): JSONObject = observe(key) {
                val dom = dom(web, false, active, deadline)
                val window = dom.optInt("nativeWindowId", -1)
                val ui = if (window >= 0 && active.get() && SystemClock.elapsedRealtime() < deadline)
                    tree(automation, window, targetPackage, active, deadline) else status("native_window_unavailable")
                val reader = if (window >= 0 && active.get() && SystemClock.elapsedRealtime() < deadline)
                    ReaderLikeRootProbe.collect(web) else status("deadline_or_window_unavailable")
                JSONObject().put("dom", dom).put("automation", ui).put("reader", reader)
                    .put("sameWindow", window >= 0 && ui.optInt("windowId", -1) == window &&
                        reader.optInt("windowId", -1) == window && reader.optBoolean("sameNativeWindowBeforeAfter"))
            }
            try {
                val before = sample("before")
                val ui = before.getJSONObject("automation")
                val reader = before.getJSONObject("reader")
                if (!before.optBoolean("sameWindow") || ui.optString("status") != "observed" ||
                    reader.optString("status") != "observed" || reader.optBoolean("truncated", true)) {
                    out.put("status", "before_observation_incomplete")
                } else if (ui.optBoolean(if (label == "訊息輸入") "composerVisible" else "editorVisible")) {
                    out.put("status", "target_visible_before_mutation")
                } else {
                    val firstWindow = before.getJSONObject("dom").optInt("nativeWindowId", -1)
                    val mutation = observe("insertion") { dom(web, true, active, deadline, firstWindow) }
                    if (mutation.optJSONObject("state")?.optBoolean("inserted") == true) {
                        // One fixed observation delay and one post-mutation sample, never retry-until-found.
                        val remaining = deadline - SystemClock.elapsedRealtime()
                        if (active.get() && remaining > 500) {
                            Thread.sleep(500)
                            val after = sample("after")
                            out.put("sameWindowAcrossSamples", firstWindow >= 0 &&
                                mutation.optInt("nativeWindowId", -1) == firstWindow &&
                                after.getJSONObject("dom").optInt("nativeWindowId", -1) == firstWindow &&
                                after.optBoolean("sameWindow"))
                        } else out.put("status", "after_observation_deadline")
                    } else out.put("status", "insertion_unconfirmed")
                }
                result.set(out)
            } catch (failure: Throwable) {
                result.set(out.put("status", "probe_error").put("error", error(failure)))
            } finally { inFlight.set(false); done.countDown() }
        }, "failed-editable-dom-child-probe").apply { isDaemon = true }
        if (!inFlight.compareAndSet(false, true)) return status("busy")
        try {
            worker.start()
            return if (done.await(8_000, TimeUnit.MILLISECONDS)) result.get() ?: status("missing_receipt")
                else JSONObject(phases.get().toString()).put("status", "probe_timeout")
                    .put("insertionOutcomeMayBeUnknown", true)
        } catch (failure: Throwable) {
            if (worker.state == Thread.State.NEW) inFlight.set(false)
            return error(failure)
        } finally { active.set(false) }
    }

    private fun dom(web: WebView, insert: Boolean, active: AtomicBoolean, deadline: Long, expectedWindow: Int? = null): JSONObject {
        val done = CountDownLatch(1)
        val accepting = AtomicBoolean(true)
        val result = AtomicReference<JSONObject>()
        val handler = Handler(Looper.getMainLooper())
        val request = Runnable {
            if (!accepting.get() || !active.get() || SystemClock.elapsedRealtime() >= deadline) return@Runnable
            try {
                if (BotServiceActivity.debugWebFixture == null || !web.isAttachedToWindow || !web.isShown || !web.hasWindowFocus()) {
                    result.set(status("synthetic_host_not_ready")); done.countDown(); return@Runnable
                }
                val source = AccessibilityNodeInfo(web)
                val native = try {
                    status("observed").put("nativeWindowId", source.windowId).put("attached", web.isAttachedToWindow)
                        .put("shown", web.isShown).put("windowFocus", web.hasWindowFocus()).put("viewFocus", web.hasFocus())
                } finally { @Suppress("DEPRECATION") source.recycle() }
                if (expectedWindow != null && (expectedWindow < 0 || native.optInt("nativeWindowId", -1) != expectedWindow)) {
                    result.set(status("native_window_changed")); done.countDown(); return@Runnable
                }
                // Renderer-side expiry also guards a queued evaluateJavascript after caller timeout.
                val expiry = System.currentTimeMillis() + minOf(1_000L, deadline - SystemClock.elapsedRealtime())
                val script = DOM_SCRIPT.replace("__INSERT__", insert.toString()).replace("__EXPIRY__", expiry.toString())
                web.evaluateJavascript(script) { raw ->
                    if (!accepting.get() || !active.get()) return@evaluateJavascript
                    try {
                        check(raw.length <= 12_000)
                        val state = JSONObject(JSONTokener(raw).nextValue() as String)
                        result.set(native.put("state", state))
                    } catch (failure: Throwable) { result.set(error(failure)) }
                    finally { done.countDown() }
                }
            } catch (failure: Throwable) { result.set(error(failure)); done.countDown() }
        }
        try {
            if (!handler.post(request)) return status("main_handler_rejected")
            val remaining = minOf(1_000L, deadline - SystemClock.elapsedRealtime())
            return if (remaining > 0 && done.await(remaining, TimeUnit.MILLISECONDS)) result.get() ?: status("missing_dom_receipt")
                else status("dom_timeout")
        } finally { accepting.set(false); handler.removeCallbacks(request) }
    }

    private fun tree(automation: UiAutomation, window: Int, targetPackage: String, active: AtomicBoolean, deadline: Long): JSONObject {
        val until = minOf(deadline, SystemClock.elapsedRealtime() + 800)
        var nodes = 0; var webNodes = 0; var editables = 0; var buttons = 0
        var composer = false; var editor = false; var truncated = false
        val root = automation.rootInActiveWindow ?: return status("root_unavailable")
        val rootWindow = root.windowId
        fun visit(node: AccessibilityNodeInfo, depth: Int, inWeb: Boolean) {
            try {
                if (!active.get() || SystemClock.elapsedRealtime() >= until || nodes >= 100 || depth > 20 ||
                    node.windowId != window || node.packageName?.toString() != targetPackage) {
                    truncated = true; return
                }
                nodes++
                val web = inWeb || node.className?.toString() == "android.webkit.WebView"
                if (web) {
                    webNodes++
                    if (node.isVisibleToUser && node.isEditable) {
                        editables++
                        composer = composer || WebFocusNodeLabels.matches(node, "訊息輸入")
                        editor = editor || WebFocusNodeLabels.matches(node, "富文字輸入")
                    }
                    if (node.isVisibleToUser && node.className?.toString() == "android.widget.Button") buttons++
                }
                for (i in 0 until node.childCount) {
                    if (!active.get() || nodes >= 100 || SystemClock.elapsedRealtime() >= until) { truncated = true; break }
                    node.getChild(i)?.let { visit(it, depth + 1, web) }
                }
            } finally { @Suppress("DEPRECATION") node.recycle() }
        }
        visit(root, 0, false)
        return status(if (truncated) "bounded_incomplete" else "observed").put("windowId", rootWindow)
            .put("nodes", nodes).put("webNodes", webNodes).put("visibleWebEditables", editables)
            .put("visibleWebButtons", buttons).put("composerVisible", composer).put("editorVisible", editor)
            .put("truncated", truncated)
    }

    companion object {
        private val inFlight = AtomicBoolean(false)
        private fun status(value: String) = JSONObject().put("status", value)
        private fun error(failure: Throwable): JSONObject {
            if (failure is InterruptedException) Thread.currentThread().interrupt()
            return status("error").put("errorType", failure.javaClass.simpleName)
        }
        // No URL/text/value output. Strings are fixed IDs/enums; composition is event-derived,
        // not a claim about native InputConnection spans. Keep the marker until Activity teardown.
        private val DOM_SCRIPT = """
            (() => {
              if (Date.now()>__EXPIRY__) return JSON.stringify({status:'expired'});
              if (location.origin!=='https://web-entry-fixture.invalid' || document.title!=='輸入測試' ||
                  !document.getElementById('composer') || !document.getElementById('editor') ||
                  !Array.isArray(window.events) || !Array.isArray(window.focusTrace))
                return JSON.stringify({status:'synthetic_fixture_mismatch'});
              const ids=['composer','editor','plainButton','send'], markerId='ax-dom-child-probe';
              const snapshot=()=>({active:ids.includes(document.activeElement?.id)?document.activeElement.id:
                  (document.activeElement===document.body?'BODY':'other'), hasFocus:document.hasFocus(),
                focusEvents:ids.map(id=>({id,focusin:window.focusTrace.filter(e=>e.id===id&&e.type==='focusin').length,
                  focusout:window.focusTrace.filter(e=>e.id===id&&e.type==='focusout').length})),
                composition:['composer','editor'].map(id=>{const e=window.events.filter(e=>e.id===id);
                  const boundaries=e.filter(x=>x.type==='compositionstart'||x.type==='compositionend');
                  return {id,starts:e.filter(x=>x.type==='compositionstart').length,
                    updates:e.filter(x=>x.type==='compositionupdate').length,ends:e.filter(x=>x.type==='compositionend').length,
                    inputs:e.filter(x=>x.type==='input').length,
                    eventDerivedActive:boundaries.length>0&&boundaries[boundaries.length-1].type==='compositionstart'};})});
              const before=snapshot(); let inserted=false;
              if (__INSERT__ && !document.getElementById(markerId)) {
                const n=document.createElement('span'); n.id=markerId; n.setAttribute('role','img');
                n.setAttribute('aria-label','AX diagnostic child'); n.textContent='AX';
                n.style.cssText='position:fixed;right:0;bottom:0;width:24px;height:24px;display:block;visibility:visible;opacity:1;pointer-events:none;z-index:2147483647';
                document.body.appendChild(n); inserted=true;
              }
              const marker=document.getElementById(markerId), r=marker?.getBoundingClientRect();
              return JSON.stringify({status:'synthetic_fixture_matched',inserted,before,after:snapshot(),
                marker:{exists:!!marker,visible:!!r&&r.width>0&&r.height>0&&r.right>0&&r.bottom>0&&r.left<innerWidth&&r.top<innerHeight,
                  focusable:!!marker&&marker.tabIndex>=0,live:!!marker&&marker.hasAttribute('aria-live')}});
            })()
        """.trimIndent()
    }
}

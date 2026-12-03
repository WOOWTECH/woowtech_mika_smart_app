package com.wangzan101.mika.woowbot

import android.app.UiAutomation
import android.content.ContextWrapper
import android.graphics.Rect
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.accessibility.AccessibilityNodeInfo
import android.webkit.WebView
import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/** Diagnostic only, called after a timeout is irrevocably a failure. No activation/retry. */
internal object WebFocusTreeDiagnostics {
    /** Supply web ONLY from the fixed BotWebImeAccessibilityDeviceTest synthetic fixture. */
    fun afterFailure(automation: UiAutomation, web: WebView? = null): JSONObject {
        // A diagnostic must never block the UI thread or replace the caller's original failure.
        if (Looper.myLooper() == Looper.getMainLooper()) return status("skipped_main_thread")
        val result = JSONObject()
        observe(result, "windowIdentity") { windowIdentity(automation, web) }
        observe(result, "beforeCacheClear") { tree(automation) }
        // API 35 sometimes exposes the native probe but no visible editable node. Compare
        // cached/fresh queries without retroactively converting the timed-out case to pass.
        observe(result, "clearCacheAccepted") { automation.clearCache() }
        observe(result, "afterCacheClear") { tree(automation) }
        observe(result, "assistProbe") {
            if (web == null) status("web_not_supplied") else JSONObject().also { probe ->
                observe(probe, "beforeAssist") { tree(automation) }
                observe(probe, "collection") { collectSyntheticAssist(web) }
                observe(probe, "afterAssist") { tree(automation) }
                probe.put("status", "diagnostic_only_original_failure_retained")
            }
        }
        return result
    }

    private fun status(value: String) = JSONObject().put("status", value)
    private fun error(failure: Throwable) = status("error").put("errorType", failure.javaClass.simpleName)
    private fun observe(target: JSONObject, key: String, action: () -> Any) {
        val started = SystemClock.elapsedRealtime()
        try { target.put(key, action()) } catch (failure: Throwable) {
            if (failure is InterruptedException) Thread.currentThread().interrupt()
            // Exception messages/stacks can contain URLs or page data; emit only the type.
            target.put(key, error(failure))
        } finally {
            val timings = target.optJSONObject("elapsedRealtimeMs") ?: JSONObject().also {
                target.put("elapsedRealtimeMs", it)
            }
            timings.put(key, JSONObject().put("start", started).put("end", SystemClock.elapsedRealtime()))
        }
    }

    /** Window identity only: no activation, cache clearing, alternate-window roots or page data. */
    private fun windowIdentity(automation: UiAutomation, web: WebView?): JSONObject {
        val result = status("observed").put("comparisonScope", "window_only_non_atomic")
        observe(result, "native") {
            if (web == null) status("web_not_supplied") else nativeWindowIdentity(web)
        }
        observe(result, "activeRoot") {
            val root = automation.rootInActiveWindow
            if (root == null) status("root_unavailable") else try {
                status("observed").put("windowId", root.windowId)
                    .put("sampledAtElapsedRealtimeMs", SystemClock.elapsedRealtime())
            } finally {
                @Suppress("DEPRECATION")
                root.recycle()
            }
        }
        observe(result, "windows") {
            val windows = automation.windows
            try {
                val items = JSONArray()
                // getWindows() is display-scoped and lists interactive windows only.
                // Never access window.title, window.root or any node/page text here.
                windows.take(32).forEach { window ->
                    val bounds = Rect().also(window::getBoundsInScreen)
                    items.put(JSONObject().put("id", window.id).put("displayId", window.displayId)
                        .put("type", window.type).put("layer", window.layer)
                        .put("active", window.isActive).put("focused", window.isFocused)
                        .put("accessibilityFocused", window.isAccessibilityFocused)
                        .put("bounds", bounds.toShortString())
                        .put("sampledAtElapsedRealtimeMs", SystemClock.elapsedRealtime()))
                }
                status("observed").put("count", windows.size).put("truncated", windows.size > 32)
                    .put("items", items)
            } finally {
                windows.forEach { window ->
                    @Suppress("DEPRECATION")
                    window.recycle()
                }
            }
        }
        val native = result.optJSONObject("native")
        val root = result.optJSONObject("activeRoot")
        val nativeId = native?.optInt("windowId", -1) ?: -1
        val rootId = root?.optInt("windowId", -1) ?: -1
        // Unavailable/detached sources and negative IDs never establish an identity match.
        val comparable = native?.optString("status") == "observed" && native.optBoolean("attached") &&
            root?.optString("status") == "observed" && nativeId >= 0 && rootId >= 0
        return result.put("nativeVsActiveRoot", when {
            !comparable -> "unavailable"
            nativeId == rootId -> "same_window_id"
            else -> "different_window_id"
        })
    }

    private fun nativeWindowIdentity(web: WebView): JSONObject {
        val done = CountDownLatch(1)
        val active = AtomicBoolean(true)
        val result = AtomicReference<JSONObject>()
        try {
            if (!Handler(Looper.getMainLooper()).post {
                if (!active.get()) return@post
                try {
                    // Public source-only constructor; unlike web.createAccessibilityNodeInfo(),
                    // it does not ask the WebView/provider to initialize or populate its AX node.
                    val source = AccessibilityNodeInfo(web)
                    try {
                        result.set(status("observed").put("windowId", source.windowId)
                            .put("attached", web.isAttachedToWindow).put("shown", web.isShown)
                            .put("windowFocus", web.hasWindowFocus())
                            .put("displayId", web.display?.displayId ?: JSONObject.NULL)
                            .put("sampledAtElapsedRealtimeMs", SystemClock.elapsedRealtime()))
                    } finally {
                        @Suppress("DEPRECATION")
                        source.recycle()
                    }
                } catch (failure: Throwable) { result.set(error(failure)) }
                finally { done.countDown() }
            }) return status("main_handler_rejected")
            return if (done.await(1_000, TimeUnit.MILLISECONDS)) result.get() ?: status("missing_native_receipt")
                else status("main_thread_timeout")
        } finally { active.set(false) }
    }

    private fun syntheticHost(web: WebView): Boolean {
        if (BotServiceActivity.debugWebFixture == null || !web.isAttachedToWindow) return false
        var context = web.context
        repeat(8) {
            if (context is BotServiceActivity) return true
            context = (context as? ContextWrapper)?.baseContext ?: return false
        }
        return false
    }

    private fun domSnapshot(web: WebView): JSONObject {
        val done = CountDownLatch(1)
        val active = AtomicBoolean(true)
        val result = AtomicReference<JSONObject>()
        try {
            if (!Handler(Looper.getMainLooper()).post {
                if (!active.get()) return@post
                try {
                    if (!syntheticHost(web)) {
                        result.set(status("synthetic_host_required")); done.countDown()
                    } else web.evaluateJavascript(SYNTHETIC_LAYOUT) { raw ->
                        if (!active.get()) return@evaluateJavascript
                        try {
                            check(raw.length <= 32_000) { "diagnostic size limit" }
                            val value = JSONTokener(raw).nextValue() as? String
                            result.set(if (value == null) status("invalid_dom_receipt") else JSONObject(value))
                        } catch (failure: Throwable) { result.set(error(failure)) }
                        finally { done.countDown() }
                    }
                } catch (failure: Throwable) { result.set(error(failure)); done.countDown() }
            }) return status("main_handler_rejected")
            return if (done.await(2_000, TimeUnit.MILLISECONDS)) result.get() ?: status("missing_dom_receipt")
                else status("dom_timeout")
        } finally { active.set(false) }
    }

    /** Standalone positive-control entry point; same gate, recorder and timeouts as failure probes.
     * completed means async callbacks finished, not that controls exist; assert counts separately.
     * DOM presence never contributes to the Assist-derived control counts or IDs.
     */
    fun collectSyntheticAssist(web: WebView): JSONObject {
        if (Looper.myLooper() == Looper.getMainLooper()) return status("skipped_main_thread")
        val result = JSONObject()
        observe(result, "dom") { domSnapshot(web) }
        if (result.optJSONObject("dom")?.optString("status") != "synthetic_fixture_matched") {
            return result.put("status", "assist_not_requested")
        }
        val recorder = SyntheticAssistRecordingStructure()
        val active = AtomicBoolean(true)
        val invocationError = AtomicReference<JSONObject>()
        try {
            val posted = Handler(Looper.getMainLooper()).post {
                if (!active.get()) return@post
                try {
                    if (syntheticHost(web)) web.onProvideVirtualStructure(recorder)
                    else invocationError.set(status("synthetic_host_no_longer_available"))
                } catch (failure: Throwable) { invocationError.set(error(failure)) }
                finally { recorder.invocationReturned() }
            }
            val completed = posted && recorder.await(4_000)
            active.set(false)
            val outcome = when {
                !posted -> "main_handler_rejected"
                invocationError.get() != null -> "invocation_error"
                completed -> "completed"
                else -> "async_timeout"
            }
            result.put("snapshot", recorder.snapshot(outcome)).put("status", outcome)
            invocationError.get()?.let { result.put("invocationError", it) }
        } catch (failure: Throwable) {
            if (failure is InterruptedException) Thread.currentThread().interrupt()
            result.put("snapshotError", error(failure))
            observe(result, "snapshot") { recorder.snapshot("error") }
            result.put("status", "error")
        } finally {
            active.set(false)
            recorder.close()
        }
        return result
    }

    private fun tree(automation: UiAutomation): JSONArray {
        val result = JSONArray()
        fun visit(node: AccessibilityNodeInfo?, depth: Int) {
            if (node == null) return
            try {
                if (result.length() >= 100 || depth > 20) return
                val bounds = Rect().also(node::getBoundsInScreen)
                result.put(JSONObject().put("depth", depth).put("class", SyntheticAssistRecordingStructure.safeClass(node.className))
                    .put("windowId", node.windowId)
                    .put("text", SyntheticAssistRecordingStructure.safeText(node.text))
                    .put("description", SyntheticAssistRecordingStructure.safeText(node.contentDescription))
                    .put("hint", SyntheticAssistRecordingStructure.safeText(node.hintText)).put("bounds", bounds.toShortString())
                    .put("visible", node.isVisibleToUser).put("editable", node.isEditable)
                    .put("inputFocused", node.isFocused).put("clickable", node.isClickable)
                    .put("enabled", node.isEnabled).put("children", node.childCount)
                    .put("actions", JSONArray(node.actionList.map { it.id })))
                for (i in 0 until minOf(node.childCount, 100 - result.length())) visit(node.getChild(i), depth + 1)
            } finally {
                @Suppress("DEPRECATION")
                node.recycle()
            }
        }
        visit(automation.rootInActiveWindow, 0)
        return result
    }

    // One read-only DOM snapshot. No URL, text/value, storage, session or arbitrary attributes.
    // Every string emitted is a fixed enum; unknown CSS/attribute values become "other".
    private val SYNTHETIC_LAYOUT = """
        (() => {
          if (document.title !== '輸入測試' || !Array.isArray(window.events) || !Array.isArray(window.focusTrace))
            return JSON.stringify({status:'synthetic_fixture_mismatch'});
          const enumValue=(v,allowed)=>allowed.includes(v)?v:'other';
          const rect=e=>{const r=e.getBoundingClientRect();return ['x','y','width','height'].map(k=>
            Number.isFinite(r[k])?Math.round(Math.max(-100000,Math.min(100000,r[k]))):null)};
          const style=e=>{const s=getComputedStyle(e);return {
            tag:enumValue(e.tagName,['HTML','BODY','DIV','LABEL','TEXTAREA','BUTTON']),rect:rect(e),
            display:enumValue(s.display,['none','block','inline','inline-block','flex','inline-flex','grid','contents']),
            visibility:enumValue(s.visibility,['visible','hidden','collapse']),
            ariaHidden:enumValue(e.getAttribute('aria-hidden'),[null,'true','false']),inert:e.hasAttribute('inert')
          }};
          const controls=['composer','editor','plainButton','send'].map(id=>{
            const e=document.getElementById(id),ancestors=[];
            if(e)for(let p=e.parentElement;p&&ancestors.length<12;p=p.parentElement)ancestors.push(style(p));
            return {id,exists:!!e,node:e?style(e):null,ancestors};
          });
          return JSON.stringify({status:'synthetic_fixture_matched',
            readyState:enumValue(document.readyState,['loading','interactive','complete']),
            visibility:enumValue(document.visibilityState,['visible','hidden']),controls});
        })()
    """.trimIndent()
}

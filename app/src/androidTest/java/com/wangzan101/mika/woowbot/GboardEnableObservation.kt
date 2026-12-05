package com.wangzan101.mika.woowbot

import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.webkit.WebView
import androidx.test.platform.app.InstrumentationRegistry
import org.json.JSONObject
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/** Test-only, once after the existing enable action. No delayed action, retry or cache clear.
 * 2s is a caller wait bound, not cancellation of an OS accessibility IPC. Snapshots are non-atomic.
 */
internal class GboardEnableObservation(val host: String) {
    private var sample: ((Long, AtomicBoolean, (JSONObject) -> Unit) -> Unit)? = null
    private var called = false
    private var result: JSONObject? = null
    private var emissionFailure: Throwable? = null

    fun bindNative(read: (Long, AtomicBoolean, (JSONObject) -> Unit) -> Unit) {
        check(host == "native"); sample = read
    }
    fun bindWeb(web: WebView, document: String) {
        check(host == "product" || host == "platform")
        val origin = requireNotNull(document.toDoubleOrNull())
        check(origin.isFinite() && origin > 0)
        sample = { deadline, active, receive ->
            val posted = Handler(Looper.getMainLooper()).post {
                if (active.get() && SystemClock.elapsedRealtime() < deadline) try {
                    web.evaluateJavascript("""
                        (()=>{if(location.origin!=='https://web-entry-fixture.invalid'||performance.timeOrigin!==$origin)
                          return {status:'unavailable',errorType:'DocumentMismatch'};
                        const f=document.getElementById('composer'),o=document.getElementById('editor');
                        if(!f||!o||!Array.isArray(window.events)||!Array.isArray(window.focusTrace))
                          return {status:'unavailable',errorType:'FixtureMismatch'};
                        return {status:'observed',sameDocument:true,valueEmpty:f.value==='',valueLength:f.value.length,
                          activeField:document.activeElement===f,documentFocused:document.hasFocus(),
                          inputs:window.events.filter(x=>x.id==='composer'&&x.type==='input').length,
                          events:window.events.length,focusout:window.focusTrace.filter(x=>x.type==='focusout').length,
                          otherFieldEmpty:o.textContent==='',submitCount:window.submitCount,buttonCount:window.buttonCount};})()
                    """.trimIndent()) { raw ->
                        if (active.get() && SystemClock.elapsedRealtime() < deadline) try {
                            check(raw.toByteArray().size <= 4096)
                            val value = JSONObject(raw)
                            value.put("viewFocus", web.hasFocus()).put("attached", web.isAttachedToWindow)
                                .put("shown", web.isShown).put("windowFocus", web.hasWindowFocus())
                                .put("imeKnown", web.rootWindowInsets != null)
                                .put("imeVisible", web.rootWindowInsets?.isVisible(android.view.WindowInsets.Type.ime()) == true)
                            receive(value)
                        } catch (failure: Throwable) { receive(unknown(failure)) }
                    }
                } catch (failure: Throwable) { receive(unknown(failure)) }
            }
            if (!posted) receive(unknown(IllegalStateException()))
        }
    }

    fun record(window: Int, sequence: Int, action: JSONObject,
               tree: (Int, Long, AtomicBoolean) -> JSONObject) {
        // Observation cannot change the native result or replace the original exception.
        val start = SystemClock.elapsedRealtime()
        val deadline = start + 2000
        val active = AtomicBoolean(true)
        val finished = CountDownLatch(2)
        val hostResult = AtomicReference<String?>(null)
        val treeResult = AtomicReference<String?>(null)
        val hostDone = AtomicBoolean(false)
        val out = JSONObject().put("schema", 1).put("host", host)
            .put("stage", "clipboard_enable_onboarding").put("sequence", sequence)
            .put("windowId", window).put("action", JSONObject(action.toString()))
            .put("originalFailureRetained", action.opt("accepted") != true)
            .put("additionalActions", 0).put("atomic", false).put("mayUseCachedNodes", true)
            .put("delay", "none").put("readMode", "accessibility_snapshot_no_cache_clear")
            .put("waitBudgetMs", 2000).put("startedElapsedRealtimeMs", start)
        try {
            check(!called); called = true
            check(inFlight.compareAndSet(false, true)) { "Previous post-enable observation unresolved" }
            val receiver: (JSONObject) -> Unit = { value ->
                if (hostDone.compareAndSet(false, true)) {
                    if (active.get()) hostResult.set(value.toString())
                    finished.countDown()
                }
            }
            try { requireNotNull(sample)(deadline, active, receiver) }
            catch (failure: Throwable) { receiver(unknown(failure)) }
            try {
                Thread({
                    try {
                        val snapshot = tree(window, deadline, active)
                        if (active.get()) treeResult.set(JSONObject().put("status", "observed").put("snapshot", snapshot).toString())
                    } catch (failure: Throwable) { if (active.get()) treeResult.set(unknown(failure).toString()) }
                    finally { finished.countDown() }
                }, "gboard-enable-post-read").apply { isDaemon = true }.start()
            } catch (failure: Throwable) { treeResult.set(unknown(failure).toString()); finished.countDown() }
            out.put("status", if (finished.await((deadline-SystemClock.elapsedRealtime()).coerceAtLeast(0), TimeUnit.MILLISECONDS)) "collected" else "timeout")
        } catch (failure: Throwable) { out.put("status", "unavailable").put("errorType", failure.javaClass.simpleName) }
        finally {
            active.set(false)
            // A timeout poisons this process even if its OS IPC eventually returns.
            if (finished.count == 0L) inFlight.set(false)
            out.put("hostState", JSONObject(hostResult.get() ?: "{\"status\":\"unavailable\"}"))
                .put("panelState", JSONObject(treeResult.get() ?: "{\"status\":\"unavailable\"}"))
                .put("inFlight", inFlight.get()).put("elapsedMs", SystemClock.elapsedRealtime()-start)
            try {
                if (out.toString().toByteArray().size > 160*1024) {
                    out.remove("hostState"); out.remove("panelState"); out.put("status", "capped").put("truncated", true)
                }
                result = out
                InstrumentationRegistry.getInstrumentation().sendStatus(2, Bundle().apply {
                    putString("gboard_clipboard_enable_observation", out.toString())
                })
            } catch (failure: Throwable) { emissionFailure = failure }
        }
    }
    fun summary() = JSONObject().put("invoked", called).put("inFlight", inFlight.get())
        .put("status", result?.optString("status") ?: "notInvoked")
    /** Called only after accepted=true, before any subsequent panel read or action. */
    fun requireCompleteBeforeNextStage() {
        // Keep the stored emission error for teardown. Rethrowing the same instance here
        // would make outer cleanup try to add that Throwable as its own suppressed error.
        emissionFailure?.let { throw IllegalStateException("Post-enable observation emission failed", it) }
        check(!inFlight.get()) { "Post-enable work unresolved" }
        val out = result
        val hostState = out?.optJSONObject("hostState")
        val panelState = out?.optJSONObject("panelState")
        val tree = panelState?.optJSONObject("snapshot")
        check(called && out?.opt("status") == "collected" && out.opt("inFlight") == false &&
            !out.has("errorType") && (!out.has("truncated") || out.opt("truncated") == false) &&
            hostState?.opt("status") == "observed" && !hostState.has("errorType") &&
            panelState?.opt("status") == "observed" && !panelState.has("errorType") &&
            tree?.opt("complete") == true && tree.opt("truncated") == false && !tree.has("errorType")) {
            "Post-enable observation incomplete"
        }
    }
    fun assertQuiescent() { emissionFailure?.let { throw it }; check(!inFlight.get()) { "Post-enable work unresolved" } }
    private fun unknown(failure: Throwable) = JSONObject().put("status", "unavailable").put("errorType", failure.javaClass.simpleName)
    private companion object { val inFlight = AtomicBoolean(false) }
}

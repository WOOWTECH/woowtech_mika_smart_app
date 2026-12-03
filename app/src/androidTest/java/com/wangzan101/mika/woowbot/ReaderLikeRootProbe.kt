package com.wangzan101.mika.woowbot

import android.app.BroadcastOptions
import android.content.ContextWrapper
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.ResultReceiver
import android.os.SystemClock
import android.view.accessibility.AccessibilityNodeInfo
import android.webkit.WebView
import androidx.test.platform.app.InstrumentationRegistry
import org.json.JSONObject
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/** Test APK only. Queries the real bound service after failure, never performs an action. */
internal object ReaderLikeRootProbe {
    private fun status(value: String) = JSONObject().put("status", value)

    fun collect(web: WebView): JSONObject {
        if (Looper.myLooper() == Looper.getMainLooper()) return status("skipped_main_thread")
        val inst = InstrumentationRegistry.getInstrumentation()
        val context = inst.targetContext
        if (Build.VERSION.SDK_INT < 35 || Build.HARDWARE !in setOf("ranchu", "goldfish") ||
            context.packageName !in setOf("io.woowtech.agent.pocomediaqa", "io.woowtech.assistant.dev") ||
            inst.context.packageName != context.packageName + ".test" ||
            InstrumentationRegistry.getArguments().getString("enableReaderLikeService") != "true") return status("fixture_required")
        val window = nativeWindow(web)
        if (window < 0) return status("native_window_unavailable")
        val nonce = UUID.randomUUID().toString()
        val deadline = SystemClock.elapsedRealtime() + 1_200
        val active = AtomicBoolean(true)
        val done = CountDownLatch(1)
        val result = AtomicReference<Bundle>()
        val receiver = object : ResultReceiver(Handler(Looper.getMainLooper())) {
            override fun onReceiveResult(code: Int, data: Bundle?) {
                if (!active.get() || code != 0 || data?.getString("nonce") != nonce || data.getInt("window", -1) != window) return
                if (result.compareAndSet(null, data)) done.countDown()
            }
        }
        try {
            context.sendBroadcast(Intent(ReaderLikeAccessibilityService.QUERY).setPackage(inst.context.packageName)
                .putExtra("nonce", nonce).putExtra("deadline", deadline).putExtra("window", window)
                .putExtra("syntheticOptIn", true).putExtra("reply", receiver), null,
                BroadcastOptions.makeBasic().setShareIdentityEnabled(true).toBundle())
            if (!done.await(1_600, TimeUnit.MILLISECONDS)) return status("reply_timeout")
            val data = result.get() ?: return status("missing_reply")
            val currentWindow = nativeWindow(web)
            if (currentWindow != window) return status("native_window_changed")
            val outcome = data.getString("status")
            val allowed = setOf("observed", "busy", "timeout", "unavailable", "window_or_package_mismatch",
                "bounded_incomplete", "query_error", "service_invalidated", "worker_unavailable")
            if (outcome !in allowed) return status("invalid_reply")
            val out = status(outcome!!).put("windowId", window).put("sameNativeWindowBeforeAfter", true)
                .put("sampledAtElapsedRealtimeMs", data.getLong("sampledAtElapsedRealtimeMs"))
                .put("scope", "bound_synthetic_service_non_atomic_read_only_counts")
            if (outcome == "observed" || outcome == "bounded_incomplete") {
                for (name in listOf("nodes", "webNodes", "webEditables", "webButtons")) {
                    val count = data.getInt(name, -1)
                    if (count !in 0..100) return status("invalid_counts")
                    out.put(name, count)
                }
                out.put("truncated", data.getBoolean("truncated", true))
            }
            return out
        } catch (failure: Exception) {
            if (failure is InterruptedException) Thread.currentThread().interrupt()
            return status("probe_error").put("errorType", failure.javaClass.simpleName)
        } finally { active.set(false) }
    }

    private fun nativeWindow(web: WebView): Int {
        val done = CountDownLatch(1)
        val active = AtomicBoolean(true)
        var result = -1
        try {
            Handler(Looper.getMainLooper()).post {
                try {
                    if (!active.get() || BotServiceActivity.debugWebFixture == null || !web.isAttachedToWindow || !web.isShown || !web.hasWindowFocus()) return@post
                    var context = web.context
                    var host = false
                    for (i in 0 until 8) {
                        if (context is BotServiceActivity) { host = true; break }
                        context = (context as? ContextWrapper)?.baseContext ?: break
                    }
                    if (!host) return@post
                    val node = AccessibilityNodeInfo(web)
                    try { result = node.windowId } finally { @Suppress("DEPRECATION") node.recycle() }
                } catch (_: Throwable) {
                    // This runnable executes outside collect()'s stack. A diagnostic
                    // must not crash the host main thread and replace the original failure.
                    result = -1
                } finally { done.countDown() }
            }
            return if (done.await(1_000, TimeUnit.MILLISECONDS)) result else -1
        } catch (failure: Throwable) {
            if (failure is InterruptedException) Thread.currentThread().interrupt()
            return -1
        } finally { active.set(false) }
    }
}

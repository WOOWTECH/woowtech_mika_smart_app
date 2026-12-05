package com.wangzan101.mika.woowbot

import android.app.Activity
import android.app.Application
import android.os.Bundle
import android.os.Looper
import android.os.SystemClock
import android.view.View
import android.view.ViewGroup
import android.view.ViewTreeObserver
import android.view.WindowInsets
import android.webkit.WebView
import org.json.JSONArray
import org.json.JSONObject

/** Passive, synthetic-host-only diagnostic. No focus, IME, AX queries, posts or waits. */
internal class GboardFocusTimeline {
    enum class Mark { BEFORE_LANGUAGE_SWITCH, AFTER_LANGUAGE_SWITCH, BEFORE_FIRST_KEY,
        AFTER_FIRST_KEY, AFTER_FIRST_KEY_ASSERTION }

    private var host: Activity? = null
    private var web: WebView? = null
    private var root: View? = null
    private var observer: ViewTreeObserver? = null
    private var application: Application? = null
    private var focusAttempted = false
    private var attachAttempted = false
    private var lifecycleAttempted = false
    private var installed = false
    @Volatile private var active = false
    @Volatile private var communicationErrorType: String? = null
    private val events = JSONArray()
    private val errors = JSONObject()
    private val cleanup = JSONObject()
    private var eventBytes = 0
    private var truncated = false
    private var observerChanged = false
    private var closed = false
    private var startedAt = 0L
    private var stoppedAt = 0L

    private fun error(stage: String, failure: Throwable) {
        // Fixed stages and exception types only: never a message or view text.
        errors.put(stage, failure.javaClass.simpleName.take(80))
    }

    private fun observe(stage: String, action: () -> Unit) {
        if (!active) return
        try { action() } catch (failure: Throwable) { runCatching { error(stage, failure) } }
    }

    // Shared fixed buckets for focus identities and ancestor geometry; no view text or resource names.
    private fun classKind(view: View): String = when {
        view === web -> "host_webview"
        view === root -> "host_decor"
        view.javaClass.name == "androidx.compose.ui.platform.AndroidComposeView" -> "compose_root"
        view.javaClass.name == "androidx.compose.ui.viewinterop.AndroidViewHolder" -> "compose_view_holder"
        view is WebView -> "other_webview"
        view is ViewGroup -> "view_group"
        else -> "view"
    }

    private fun identity(view: View?): JSONObject = JSONObject().apply {
        put("present", view != null)
        if (view != null) {
            // Class buckets are a fixed allowlist, not arbitrary runtime class/resource strings.
            put("classKind", classKind(view))
            put("id", view.id).put("sameWebView", view === web).put("sameDecor", view === root)
            put("focused", view.isFocused).put("hasFocus", view.hasFocus())
            put("attached", view.isAttachedToWindow)
        }
    }

    private fun dimensions(view: View): JSONObject = JSONObject()
        .put("width", view.width).put("height", view.height)
        .put("measuredWidth", view.measuredWidth).put("measuredHeight", view.measuredHeight)
        .put("paddingLeft", view.paddingLeft).put("paddingTop", view.paddingTop)
        .put("paddingRight", view.paddingRight).put("paddingBottom", view.paddingBottom)

    /** Pixels at this callback/mark, not an atomic Compose measure or a settled animation frame. */
    private fun geometry(view: WebView, decor: View): JSONObject {
        val ancestors = JSONArray()
        var parent = view.parent
        var reachedDecor = false
        while (parent is View && ancestors.length() < 8) {
            val ancestor = parent
            ancestors.put(dimensions(ancestor).put("classKind", classKind(ancestor)))
            if (ancestor === decor) reachedDecor = true
            parent = ancestor.parent
        }
        val insets = decor.rootWindowInsets
        val rootInsets = JSONObject().put("known", insets != null)
        if (insets != null) {
            fun sample(mask: Int): JSONObject {
                val size = insets.getInsets(mask)
                return JSONObject().put("left", size.left).put("top", size.top)
                    .put("right", size.right).put("bottom", size.bottom)
                    .put("visible", insets.isVisible(mask))
            }
            rootInsets.put("ime", sample(WindowInsets.Type.ime()))
                .put("systemBars", sample(WindowInsets.Type.systemBars()))
        }
        return JSONObject().put("web", dimensions(view).put("focusable", view.isFocusable)
            .put("focusableInTouchMode", view.isFocusableInTouchMode)
            .put("enabled", view.isEnabled).put("visibility", view.visibility))
            .put("root", dimensions(decor)).put("rootInsets", rootInsets)
            .put("ancestors", ancestors).put("maxAncestors", 8)
            .put("ancestorsTruncated", parent is View).put("reachedDecor", reachedDecor)
    }

    private fun record(kind: String, old: View? = null, new: View? = null) {
        if (!active || truncated) return
        val view = requireNotNull(web)
        val decor = requireNotNull(root)
        val original = observer
        if (original != null && (!original.isAlive || decor.viewTreeObserver !== original)) observerChanged = true
        val item = JSONObject().put("kind", kind).put("elapsedRealtimeMs", SystemClock.elapsedRealtime())
            .put("webAttached", view.isAttachedToWindow).put("webShown", view.isShown)
            .put("windowFocus", view.hasWindowFocus()).put("webFocus", view.hasFocus())
            .put("webIsFocused", view.isFocused).put("currentFocus", identity(decor.findFocus()))
        try { item.put("geometry", geometry(view, decor)) } catch (failure: Throwable) {
            item.put("geometryErrorType", failure.javaClass.simpleName.take(80))
            error("geometry", failure)
        }
        if (kind == "global_focus") {
            item.put("old", identity(old)).put("new", identity(new)).put("sameOldNew", old === new)
            val path = JSONArray()
            item.put("callpath", path).put("callpathTruncated", false).put("callpathStringsTruncated", false)
            try {
                for (frame in Throwable().stackTrace) {
                    val name = frame.className
                    if (name.startsWith(GboardFocusTimeline::class.java.name) ||
                        !(name.startsWith("android.view.") || name.startsWith("androidx.compose.") ||
                            name.startsWith("com.wangzan101."))) continue
                    if (path.length() == 12) { item.put("callpathTruncated", true); break }
                    if (name.length > 160 || frame.methodName.length > 80) item.put("callpathStringsTruncated", true)
                    path.put(JSONObject().put("class", name.take(160)).put("method", frame.methodName.take(80))
                        .put("line", frame.lineNumber))
                }
            } catch (failure: Throwable) {
                item.put("callpathErrorType", failure.javaClass.simpleName.take(80))
                error("callpath", failure)
            }
        }
        val bytes = item.toString().toByteArray(Charsets.UTF_8).size
        // Reserve room for metadata/errors/cleanup inside the independent 32 KiB cap.
        if (events.length() >= 64 || eventBytes + bytes > 28 * 1024) {
            truncated = true
            return
        }
        eventBytes += bytes
        events.put(item)
    }

    private val focusListener = ViewTreeObserver.OnGlobalFocusChangeListener { old, new ->
        observe("globalFocus") { record("global_focus", old, new) }
    }
    private val attachListener = object : View.OnAttachStateChangeListener {
        override fun onViewAttachedToWindow(view: View) {
            observe("attached") { record("web_attached") }
        }
        override fun onViewDetachedFromWindow(view: View) {
            observe("detached") { record("web_detached") }
        }
    }
    private val lifecycle = object : Application.ActivityLifecycleCallbacks {
        override fun onActivityPaused(activity: Activity) {
            if (activity === host) observe("paused") { record("host_paused") }
        }
        override fun onActivityResumed(activity: Activity) {
            if (activity === host) observe("resumed") { record("host_resumed") }
        }
        override fun onActivityCreated(activity: Activity, state: Bundle?) = Unit
        override fun onActivityStarted(activity: Activity) = Unit
        override fun onActivityStopped(activity: Activity) = Unit
        override fun onActivitySaveInstanceState(activity: Activity, state: Bundle) = Unit
        override fun onActivityDestroyed(activity: Activity) = Unit
    }

    /** Called by the fixture's real scenario.onActivity callback on the main thread. */
    fun start(activity: Activity, view: WebView) {
        active = true
        observe("install") {
            check(Looper.myLooper() == Looper.getMainLooper())
            check(host == null)
            host = activity
            web = view
            root = activity.window.decorView
            application = activity.application
            check(activity is BotServiceActivity && BotServiceActivity.debugWebFixture != null &&
                activity.packageName == "io.woowtech.assistant.dev" &&
                view.rootView === root && view.isAttachedToWindow)
            startedAt = SystemClock.elapsedRealtime()
            val current = requireNotNull(root).viewTreeObserver
            check(current.isAlive)
            observer = current
            focusAttempted = true
            current.addOnGlobalFocusChangeListener(focusListener)
            attachAttempted = true
            view.addOnAttachStateChangeListener(attachListener)
            lifecycleAttempted = true
            requireNotNull(application).registerActivityLifecycleCallbacks(lifecycle)
            installed = true
            record("started")
        }
    }

    /** Installation/main communication failure is diagnostic unknown, never a replacement assertion. */
    fun unavailable(failure: Throwable) { communicationErrorType = failure.javaClass.simpleName.take(80) }

    fun mark(mark: Mark) {
        observe("mark") {
            check(Looper.myLooper() == Looper.getMainLooper())
            record(mark.name.lowercase())
        }
    }

    /** Prevent callbacks from changing a delivered trace, even if removal subsequently fails. */
    fun stopRecording() { active = false }

    /** Each cleanup is attempted independently; call on main even after partial installation. */
    fun close() {
        stopRecording()
        check(Looper.myLooper() == Looper.getMainLooper())
        stoppedAt = SystemClock.elapsedRealtime()
        var primary: Throwable? = null
        fun attempt(name: String, action: () -> String) {
            try { cleanup.put(name, action()) } catch (failure: Throwable) {
                cleanup.put(name, "failed")
                error(name, failure)
                val previous = primary
                if (previous == null) primary = failure else if (previous !== failure) previous.addSuppressed(failure)
            }
        }
        attempt("originalObserver") {
            val original = observer
            when {
                !focusAttempted || original == null -> "not_registered"
                !original.isAlive -> { observerChanged = true; "dead" }
                else -> { original.removeOnGlobalFocusChangeListener(focusListener); "removed" }
            }
        }
        // A dead observer may have transferred listeners when the root reattached.
        attempt("currentObserver") {
            val current = root?.viewTreeObserver
            when {
                !focusAttempted || current == null -> "not_registered"
                current === observer && current.isAlive && cleanup.optString("originalObserver") == "removed" -> "same_removed"
                !current.isAlive -> error("current root observer is dead")
                else -> {
                    if (current !== observer) observerChanged = true
                    current.removeOnGlobalFocusChangeListener(focusListener)
                    "removed"
                }
            }
        }
        attempt("attachListener") {
            if (attachAttempted) { requireNotNull(web).removeOnAttachStateChangeListener(attachListener); "removed" }
            else "not_registered"
        }
        attempt("activityLifecycle") {
            if (lifecycleAttempted) { requireNotNull(application).unregisterActivityLifecycleCallbacks(lifecycle); "removed" }
            else "not_registered"
        }
        closed = primary == null
        primary?.let { throw it }
    }

    /** Called after synchronous removal; never posts or delivers a late callback. */
    fun receipt(): JSONObject {
        val reportedErrors = JSONObject(errors.toString())
        communicationErrorType?.let { reportedErrors.put("communication", it) }
        val complete = installed && closed && !active && !truncated && !observerChanged && reportedErrors.length() == 0
        val result = JSONObject().put("schema", 1).put("status", if (complete) "observed" else "unknown")
            .put("geometrySchema", 1)
            .put("observationOnly", true).put("atomic", false).put("causeEstablished", false)
            .put("scope", "language_switch_through_phonetic_assertions")
            .put("startedElapsedRealtimeMs", startedAt).put("stoppedElapsedRealtimeMs", stoppedAt)
            .put("installed", installed).put("recordingStopped", !active).put("cleanupComplete", closed)
            .put("observerChanged", observerChanged).put("truncated", truncated)
            .put("maxEvents", 64).put("maxBytes", 32 * 1024).put("eventCount", events.length())
            .put("events", events).put("errors", reportedErrors).put("cleanup", cleanup)
        if (result.toString().toByteArray(Charsets.UTF_8).size > 32 * 1024) {
            result.remove("events")
            result.put("status", "unknown").put("truncated", true).put("eventsOmitted", true)
        }
        return result
    }
}

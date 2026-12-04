package com.wangzan101.mika.woowbot

import android.app.UiAutomation
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.view.accessibility.AccessibilityEvent
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.BuildConfig
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.atomic.AtomicBoolean

/** Passive, exclusive single-method diagnostic. No node/source queries, event text, or actions.
 * UiAutomation has one listener setter and NO public previous-listener getter. The runner must
 * attest ownership of a fresh, isolated instrumentation process; this is not a shared listener
 * multiplexer. The selected fixture has no other listener writer or executeAndWaitForEvent.
 * API35 UiAutomation maintains its wait-event queue independently of this callback slot.
 */
internal class GboardPanelEventTrace private constructor(
    private val auto: UiAutomation, private val windowId: Int,
) {
    private data class Event(val type: Int, val eventTime: Long, val receivedUptime: Long,
        val contentChangeFlags: Int, val windowId: Int)
    private data class Marker(val stage: String, val boundary: String, val uptime: Long)
    private val lock = Any()
    private val events = mutableListOf<Event>()
    private val markers = mutableListOf<Marker>()
    private var active = false
    private var closed = false
    private var installed = false
    private var installAttempted = false
    private var truncated = false
    private var dropped = 0
    private var callbackErrorType: String? = null
    private val listener = UiAutomation.OnAccessibilityEventListener { event ->
        // Never throw through the framework callback, nor retain the framework event.
        try {
            val receivedAt = SystemClock.uptimeMillis()
            synchronized(lock) {
                if (active && event.windowId == windowId &&
                    event.packageName?.toString() == GBOARD) {
                    if (events.size == MAX_EVENTS) {
                        truncated = true
                        if (dropped < Int.MAX_VALUE) dropped++
                    } else events += Event(event.eventType, event.eventTime, receivedAt,
                        event.contentChangeTypes, event.windowId)
                }
            }
        } catch (failure: Throwable) {
            synchronized(lock) {
                if (active) callbackErrorType = failure.javaClass.simpleName.take(64)
            }
        }
    }

    private fun install() {
        synchronized(lock) { active = true }
        installAttempted = true
        auto.setOnAccessibilityEventListener(listener)
        installed = true
        mark("scope", "listener_installed", SystemClock.uptimeMillis())
    }

    /** Only scalar boundary records; existing refresh/action timing and result are untouched. */
    fun mark(stage: String, boundary: String, uptime: Long) {
        synchronized(lock) {
            if (!active) return
            if (markers.size == MAX_MARKERS) truncated = true
            else markers += Marker(stage, boundary, uptime)
        }
    }

    fun finish(original: Throwable?) {
        try { finishInternal(original) } catch (failure: Throwable) {
            if (original == null) throw failure
            if (original !== failure) original.addSuppressed(failure)
        }
    }

    private fun finishInternal(original: Throwable?) {
        val stoppedAt: Long
        val capturedEvents: List<Event>
        val capturedMarkers: List<Marker>
        val wasTruncated: Boolean
        val droppedCount: Int
        val callbackFailure: String?
        synchronized(lock) {
            if (closed) return
            closed = true
            active = false // Already queued callbacks cannot mutate or emit this receipt.
            stoppedAt = SystemClock.uptimeMillis()
            capturedEvents = events.toList()
            capturedMarkers = markers.toList()
            wasTruncated = truncated
            droppedCount = dropped
            callbackFailure = callbackErrorType
        }
        var cleanupFailure: Throwable? = null
        var removalReturned = false
        try {
            if (installAttempted) {
                auto.setOnAccessibilityEventListener(null)
                removalReturned = true
            }
        } catch (failure: Throwable) {
            cleanupFailure = failure
            // Keep the process-wide lease poisoned: do not reuse an uncertain callback slot.
        } finally {
            if (!installAttempted || removalReturned) leased.set(false)
        }
        val receipt = JSONObject().put("schema", 1).put("diagnosticOnly", true)
            .put("method", METHOD).put("panel", "clipboard-draft").put("fieldId", "editor")
            .put("expectedWindowId", windowId).put("packageFilter", GBOARD)
            .put("status", if (!installed || callbackFailure != null || cleanupFailure != null) "unknown"
                else if (wasTruncated) "capped" else "observed")
            .put("truncated", wasTruncated).put("droppedEvents", droppedCount)
            .put("eventLimit", MAX_EVENTS).put("markerLimit", MAX_MARKERS).put("receiptByteLimit", MAX_BYTES)
            .put("listenerInstalled", installed).put("listenerRemovalAttempted", installAttempted)
            .put("listenerRemovalReturned", removalReturned).put("leasePoisoned", leased.get())
            .put("listenerOwnership", "exclusive_fresh_single_method_attested")
            .put("previousListenerVerified", false).put("previousListenerGetterAvailable", false)
            .put("stoppedAtUptime", stoppedAt).put("lateCallbacksExcluded", true)
            .put("callbacksDrained", false).put("eventTimesMayBeOutOfOrder", true)
            .put("deliveryMayBeDelayedOrCoalesced", true).put("eventAbsenceProvesNoTransition", false)
            .put("additionalActions", 0).put("sourceQueries", 0).put("serviceInfoChanged", false)
            .put("originalFailureRetained", original != null)
            .put("events", JSONArray(capturedEvents.map {
                JSONObject().put("type", it.type).put("eventTime", it.eventTime)
                    .put("receivedUptime", it.receivedUptime).put("contentChangeFlags", it.contentChangeFlags)
                    .put("windowId", it.windowId)
            }))
            .put("markers", JSONArray(capturedMarkers.map {
                JSONObject().put("stage", it.stage).put("boundary", it.boundary).put("uptime", it.uptime)
            }))
        callbackFailure?.let { receipt.put("callbackErrorType", it) }
        cleanupFailure?.let { receipt.put("cleanupErrorType", it.javaClass.simpleName.take(64)) }
        original?.let { receipt.put("originalFailureType", it.javaClass.simpleName.take(64)) }
        try {
            var encoded = receipt.toString()
            if (encoded.toByteArray(Charsets.UTF_8).size > MAX_BYTES) {
                receipt.put("events", JSONArray()).put("markers", JSONArray())
                    .put("status", "capped").put("truncated", true).put("payloadOmitted", true)
                encoded = receipt.toString()
            }
            InstrumentationRegistry.getInstrumentation().sendStatus(2, Bundle().apply {
                putString("gboard_panel_event_trace", encoded)
            })
        } catch (failure: Throwable) {
            if (cleanupFailure == null) cleanupFailure = failure
            else if (cleanupFailure !== failure) cleanupFailure.addSuppressed(failure)
        }
        cleanupFailure?.let { failure ->
            if (original == null) throw failure else if (original !== failure) original.addSuppressed(failure)
        }
    }

    companion object {
        private const val GBOARD = "com.google.android.inputmethod.latin"
        private const val METHOD = "com.wangzan101.mika.woowbot.BotWebExistingTalkBackDeviceTest#actualGboardEditorClipboardDraft"
        private const val MAX_EVENTS = 64
        private const val MAX_MARKERS = 16
        private const val MAX_BYTES = 32 * 1024
        private val leased = AtomicBoolean(false)

        fun startIfRequested(auto: UiAutomation, evidence: JSONObject, windowId: Int): GboardPanelEventTrace? {
            val args = InstrumentationRegistry.getArguments()
            if (args.getString("gboardPanelEventTrace") != "true") return null
            // There is no public API to inspect/restore an arbitrary prior listener. Refuse
            // this opt-in unless the runner explicitly owns the entire selected process.
            check(args.getString("gboardPanelEventTraceOwnsUiAutomation") == "true")
            check(args.getString("class") == METHOD)
            check(args.getString("gboardProbeFreshEmulator") == "true" &&
                args.getString("gboardPanelsDisposable") == "true" &&
                args.getString("observeExistingTalkBack") == "true")
            check(BuildConfig.DEBUG && Build.VERSION.SDK_INT == 35 &&
                Build.HARDWARE in setOf("ranchu", "goldfish"))
            check(InstrumentationRegistry.getInstrumentation().targetContext.packageName == "io.woowtech.agent.pocomediaqa")
            check(evidence.getString("panel") == "clipboard-draft" && evidence.getString("fieldId") == "editor")
            check(evidence.getBoolean("clipboardOptInRequired") && windowId >= 0)
            check(leased.compareAndSet(false, true)) { "UiAutomation event trace already leased or poisoned" }
            val trace = GboardPanelEventTrace(auto, windowId)
            try { trace.install() } catch (failure: Throwable) {
                trace.finish(failure)
                throw failure
            }
            return trace
        }
    }
}

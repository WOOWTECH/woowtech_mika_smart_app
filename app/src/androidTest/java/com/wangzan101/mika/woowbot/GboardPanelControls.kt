package com.wangzan101.mika.woowbot

import android.app.UiAutomation
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.webkit.WebView
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo
import androidx.test.platform.app.InstrumentationRegistry
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/** Stock Gboard public panels on a disposable AVD. No coordinates or text injection.
 * Each action has one complete package/window-bound tree and one attempt. Unknown
 * controls fail with the last bounded tree, never a guessed coordinate/retry.
 */
internal class GboardPanelControls(private val auto: UiAutomation, private val evidence: JSONObject,
    private val pasteObservationWeb: WebView? = null, private val expectedDocument: String? = null,
    private val enableObservation: GboardEnableObservation? = null,
    private val enableRefreshArm: EnableRefreshArm? = null) {
    internal enum class EnableRefreshArm(val wire: String, val method: String) {
        REFRESH("refresh", "platformBodyEnableWithRefresh"),
        SNAPSHOT_ONLY("snapshot_only", "platformBodyEnableSnapshotOnly"),
        IDENTITY_REFRESH("refresh", "platformBodyEnableFocusIdentity");

        fun receipt() = JSONObject().put("schema", 1).put("arm", wire)
            .put("stage", "clipboard_enable_onboarding").put("actionId", 16)
    }

    /** One local copy only. Equality is reported identity, never freshness or delivery. */
    internal class FocusTargetIdentity<T : Any>(private val copy: (T) -> T,
        private val equal: (T, T) -> Boolean, private val release: (T) -> Unit) : AutoCloseable {
        private var saved: T? = null
        private var accepted: Boolean? = null
        private var compared = false
        private var closed = false
        fun capture(node: T) {
            check(!closed && saved == null)
            saved = copy(node)
        }
        fun focusResult(value: Boolean) {
            check(!closed && saved != null && accepted == null)
            accepted = value
        }
        fun sameTarget(node: T): Boolean {
            check(!closed && accepted == true && !compared)
            return equal(requireNotNull(saved), node)
        }
        fun compare(node: T): JSONObject {
            check(!closed && accepted == true && !compared)
            val original = requireNotNull(saved)
            compared = true
            return JSONObject().put("schema", 1).put("captured", true)
                .put("focusAccepted", true).put("compared", true).put("same", equal(original, node))
        }
        override fun close() {
            if (closed) return
            closed = true
            val original = saved
            saved = null
            if (original != null) release(original)
        }
    }

    private var focusIdentity: FocusTargetIdentity<AccessibilityNodeInfo>? = null

    private fun withFocusIdentity(actions: () -> Unit) {
        check(focusIdentity == null && enableObservation?.host == "platform" &&
            enableRefreshArm == EnableRefreshArm.IDENTITY_REFRESH)
        val identity = FocusTargetIdentity<AccessibilityNodeInfo>(
            { AccessibilityNodeInfo(it) }, { first, second -> first.equals(second) }, { it.recycle() })
        focusIdentity = identity
        var primary: Throwable? = null
        try { actions() } catch (failure: Throwable) { primary = failure; throw failure }
        finally {
            focusIdentity = null
            try { identity.close(); evidence.put("focusIdentityCleanup", true) }
            catch (failure: Throwable) {
                evidence.put("focusIdentityCleanup", false)
                if (primary == null) throw failure else primary.addSuppressed(failure)
            }
        }
    }

    /** Only the new preselected platform experiment may omit enable CLICK refresh.
     * Snapshot-only says nothing about current freshness or action delivery.
     */
    private fun skipEnableRefresh(stage: String, action: Int, observed: Boolean): Boolean {
        if (enableRefreshArm == null || stage != "clipboard_enable_onboarding") return false
        check(action == 16 && observed) { "Refresh comparison requires the observed body CLICK" }
        return enableRefreshArm == EnableRefreshArm.SNAPSHOT_ONLY
    }

    private fun isClipboardPanel() = evidence.getString("panel") in setOf("clipboard", "clipboard-draft")
    private fun matches(node: AccessibilityNodeInfo, labels: Set<String>) = node.isVisibleToUser &&
        listOfNotNull(node.text?.toString(), node.contentDescription?.toString()).any { value ->
            labels.any { it.equals(value, ignoreCase = true) }
        }
    private fun clipboardHeader(node: AccessibilityNodeInfo) = node.isVisibleToUser &&
        node.text?.toString() == "Clipboard"
    private fun clipboardEnabled(nodes: List<AccessibilityNodeInfo>) = nodes.any(::clipboardHeader) &&
        nodes.any { matches(it, setOf("Turn off clipboard")) } &&
        nodes.none { matches(it, setOf("Turn on clipboard.")) }

    private fun identity(node: AccessibilityNodeInfo): List<Any?> = listOf(
        node.packageName?.toString(), node.windowId, node.text?.toString(),
        node.contentDescription?.toString(), node.className?.toString(), node.viewIdResourceName,
        node.isVisibleToUser, node.isEnabled, node.isAccessibilityFocused,
        node.childCount, node.actionList.map { it.id })

    fun action(stage: String, labels: Set<String>, action: Int = AccessibilityNodeInfo.ACTION_CLICK,
               inClipboard: Boolean = false, outsideClipboard: Boolean = false,
               requireAccessibilityFocus: Boolean = false) {
        observe(stage, { nodes -> (!inClipboard || clipboardEnabled(nodes)) &&
            (!outsideClipboard || nodes.none(::clipboardHeader)) && nodes.any { matches(it, labels) } &&
            (!requireAccessibilityFocus || nodes.filter { matches(it, labels) }.all { it.isAccessibilityFocused }) }) { screen ->
            val indices = screen.nodes.indices.filter { matches(screen.nodes[it], labels) }
            val targets = indices.map { source ->
                var index = source
                while (index >= 0 && screen.nodes[index].actionList.none { it.id == action })
                    index = screen.parents[index]
                check(index >= 0) { "Panel label has no actionable ancestor" }
                index
            }.distinct()
            check(targets.size == 1) { "Panel control ambiguous" }
            val index = targets.single()
            performRecordedAction(screen, stage, labels, indices, index, action, requireAccessibilityFocus)
        }
    }

    /** Separate functional path: resolve CLICK ancestor first, focus that same target once.
     * The second complete tree is not a delivery/freshness claim; refresh and all old gates remain.
     */
    fun focusedPaste(labels: Set<String>) {
        check(evidence.optInt("focusedPasteRevision") == 1 && enableRefreshArm == null)
        val identity = FocusTargetIdentity<AccessibilityNodeInfo>(
            { AccessibilityNodeInfo(it) }, { first, second -> first.equals(second) }, { it.recycle() })
        var window: Int? = null
        var primary: Throwable? = null
        fun target(nodes: List<AccessibilityNodeInfo>, parents: List<Int>): Pair<List<Int>, Int> {
            val indices = nodes.indices.filter { matches(nodes[it], labels) }
            check(indices.isNotEmpty())
            val targets = indices.map { source ->
                var index = source
                while (index >= 0 && nodes[index].actionList.none { it.id == 16 })
                    index = parents[index]
                check(index >= 0) { "Clipboard label has no CLICK ancestor" }
                index
            }.distinct()
            check(targets.size == 1) { "Clipboard CLICK target ambiguous" }
            return indices to targets.single()
        }
        try {
            observe("clipboard_focus_paste", { clipboardEnabled(it) && it.any { node -> matches(node, labels) } }) { screen ->
                val (indices, index) = target(screen.nodes, screen.parents)
                val node = screen.nodes[index]
                check(node.actionList.any { it.id == 64 }) { "CLICK target cannot take accessibility focus" }
                window = screen.receipt.getInt("windowId")
                screen.receipt.put("focusedPaste", JSONObject().put("schema", 1).put("role", "focus_click_target"))
                performRecordedAction(screen, "clipboard_focus_paste", labels, indices, index, 64, false) { identity.capture(node) }
                identity.focusResult(true)
            }
            observe("paste_clipboard_tile", { clipboardEnabled(it) && it.any { node -> matches(node, labels) } },
                parentAccept = { nodes, parents ->
                    val (_, index) = target(nodes, parents)
                    val node = nodes[index]
                    check(window == node.windowId && identity.sameTarget(node)) { "Clipboard CLICK identity changed" }
                    node.isVisibleToUser && node.isEnabled && node.isAccessibilityFocused
                }) { screen ->
                val (indices, index) = target(screen.nodes, screen.parents)
                val node = screen.nodes[index]
                val comparison = identity.compare(node)
                val sameWindow = window == screen.receipt.getInt("windowId")
                screen.receipt.put("focusedPaste", JSONObject().put("schema", 1).put("role", "click_focused_target")
                    .put("sameWindow", sameWindow).put("identity", comparison)
                    .put("targetFocused", node.isAccessibilityFocused))
                requireFocusedPasteTarget(comparison.getBoolean("same"), sameWindow, node.isAccessibilityFocused)
                performRecordedAction(screen, "paste_clipboard_tile", labels, indices, index, 16, true)
            }
        } catch (failure: Throwable) { primary = failure; throw failure }
        finally {
            try { identity.close(); evidence.put("focusedPasteCopyReleased", true) }
            catch (failure: Throwable) {
                evidence.put("focusedPasteCopyReleased", false)
                if (primary == null) throw failure else primary.addSuppressed(failure)
            }
        }
    }

    internal fun requireFocusedPasteTarget(sameIdentity: Boolean, sameWindow: Boolean, focused: Boolean) {
        check(sameIdentity && sameWindow && focused) { "Focused clipboard CLICK target changed or is not focused" }
    }

    private fun performRecordedAction(screen: GboardLanguageInventory.Screen, stage: String,
        labels: Set<String>, indices: List<Int>, index: Int, action: Int,
        requireAccessibilityFocus: Boolean, beforeAction: (() -> Unit)? = null) {
        val node = screen.nodes[index]
        check(node.isVisibleToUser && node.isEnabled)
        check(!requireAccessibilityFocus || node.isAccessibilityFocused)
        val record = JSONObject().put("labels", JSONArray(labels.toList())).put("labelIndices", JSONArray(indices))
            .put("actionIndex", index).put("actionId", action).put("attempts", 0)
        screen.receipt.put("action", record)
        val observeEnable = stage == "clipboard_enable_onboarding" && enableObservation != null
        val snapshotOnly = skipEnableRefresh(stage, action, observeEnable)
        if (enableRefreshArm != null && observeEnable) record.put("refreshArm", enableRefreshArm.wire)
        if (snapshotOnly) {
            check(isClipboardPanel())
            record.put("freshness", JSONObject().put("mode", "snapshot_only").put("refreshedIndices", JSONArray()))
        } else if (isClipboardPanel()) {
            val checked = JSONArray()
            val freshness = JSONObject().put("refreshedIndices", checked).put("matched", false)
            record.put("freshness", freshness)
            val guards = screen.nodes.indices.filter { guard -> clipboardHeader(screen.nodes[guard]) ||
                matches(screen.nodes[guard], setOf("Turn on clipboard.", "Turn off clipboard")) }
            for (freshIndex in (indices + index + guards).distinct()) {
                val freshNode = screen.nodes[freshIndex]
                val before = identity(freshNode)
                check(freshNode.refresh()) { "Clipboard control no longer exists" }
                checked.put(freshIndex)
                check(before == identity(freshNode)) { "Clipboard control changed before action" }
            }
            freshness.put("matched", true)
        }
        if (stage == "clipboard_focus_onboarding") focusIdentity?.capture(node)
        if (stage == "clipboard_enable_onboarding") focusIdentity?.let {
            record.put("focusIdentity", it.compare(node))
        }
        beforeAction?.invoke()
        record.put("attempts", 1)
        val observePaste = stage == "paste_clipboard_tile" && pasteObservationWeb != null
        val timed = observePaste || observeEnable
        val started = if (timed) SystemClock.elapsedRealtime() else 0L
        val startedUptime = if (timed) SystemClock.uptimeMillis() else 0L
        try {
            record.put("accepted", node.performAction(action))
        } catch (failure: Throwable) {
            if (timed) record.put("actionErrorType", failure.javaClass.simpleName)
            throw failure
        } finally {
            if (stage == "clipboard_focus_onboarding" && record.has("accepted"))
                focusIdentity?.focusResult(record.getBoolean("accepted"))
            if (timed) {
                val ended = SystemClock.elapsedRealtime()
                val endedUptime = SystemClock.uptimeMillis()
                record.put("timing", JSONObject().put("schema", 1)
                    .put("startedElapsedRealtimeMs", started).put("endedElapsedRealtimeMs", ended)
                    .put("startedUptimeMs", startedUptime).put("endedUptimeMs", endedUptime)
                    .put("elapsedMs", ended - started).put("uptimeMs", endedUptime - startedUptime)
                    .put("timeoutCauseEstablished", false))
            }
            if (observeEnable) try { enableObservation!!.record(screen.receipt.getInt("windowId"),
                evidence.getInt("panelStageCount") - 1, record) { window, deadline, active, progress ->
                rejectedActionSnapshot(window, deadline, active, progress)
            } } catch (failure: Throwable) { record.put("observationErrorType", failure.javaClass.simpleName) }
        }
        if (observePaste && !record.getBoolean("accepted")) {
            val original = IllegalStateException("Panel action refused")
            try { recordPasteRefusal(screen, record, original) }
            catch (failure: Throwable) { original.addSuppressed(failure) }
            throw original
        }
        check(record.getBoolean("accepted")) { "Panel action refused" }
        if (observeEnable) {
            check(!record.has("observationErrorType")) { "Post-enable observation failed" }
            enableObservation!!.requireCompleteBeforeNextStage()
        }
    }

    /** Failure-only reads, no delay/action/refresh/cache clear. The two-second wait is
     * not an OS IPC cancellation guarantee. Late work cannot emit or initiate more reads.
     * A complete tree is sequential and may be cached, not an atomic post-action truth.
     */
    private fun recordPasteRefusal(screen: GboardLanguageInventory.Screen, action: JSONObject, original: Throwable) {
        if (evidence.optInt("focusedPasteRevision") == 1) {
            recordLatePasteRefusal(screen, action, original)
            return
        }
        val start = SystemClock.elapsedRealtime()
        val deadline = start + 2_000
        val active = AtomicBoolean(true)
        val dom = AtomicReference<String?>(null)
        val panel = AtomicReference<String?>(null)
        val done = CountDownLatch(2)
        val diagnostic = JSONObject().put("schema", 1).put("stage", "paste_clipboard_tile")
            .put("sequence", evidence.getInt("panelStageCount") - 1)
            .put("fieldId", "composer").put("fieldKind", "textarea").put("panel", "clipboard-draft")
            .put("expectedWindowId", screen.receipt.getInt("windowId"))
            .put("actionIndex", action.getInt("actionIndex")).put("actionId", action.getInt("actionId"))
            .put("accepted", false).put("originalFailureRetained", true).put("additionalActions", 0)
            .put("readMode", "accessibility_snapshot_no_cache_clear").put("delay", "none")
            .put("atomic", false).put("mayUseCachedNodes", true).put("waitBudgetMs", 2_000)
            .put("startedElapsedRealtimeMs", start).put("status", "unavailable")
        fun finish() { done.countDown(); if (done.count == 0L) pasteReadInFlight.set(false) }
        fun unknown(failure: Throwable) = JSONObject().put("status", "unavailable")
            .put("errorType", failure.javaClass.simpleName).toString()
        try {
            check(Looper.myLooper() != Looper.getMainLooper())
            val view = requireNotNull(pasteObservationWeb)
            // Only this fixture's numeric document identity may enter the fixed script.
            val origin = requireNotNull(expectedDocument?.toDoubleOrNull())
            check(origin.isFinite() && origin > 0)
            check(pasteReadInFlight.compareAndSet(false, true)) { "Previous diagnostic still in flight" }
            val posted = Handler(Looper.getMainLooper()).post {
                if (!active.get() || SystemClock.elapsedRealtime() >= deadline) { finish(); return@post }
                try {
                    view.evaluateJavascript("""
                        (()=>{if(location.origin!=='https://web-entry-fixture.invalid'||performance.timeOrigin!==$origin)
                          return {status:'unavailable',errorType:'DocumentMismatch'};
                        const f=document.getElementById('composer'),o=document.getElementById('editor');
                        if(!f||f.tagName!=='TEXTAREA'||!o||!Array.isArray(window.events)||!Array.isArray(window.focusTrace))
                          return {status:'unavailable',errorType:'FixtureMismatch'};
                        const e=window.events.filter(x=>x.id==='composer'),c=t=>e.filter(x=>x.type===t).length;
                        return {status:'observed',sameDocument:true,fieldId:'composer',fieldKind:'textarea',
                          value:f.value.slice(0,32),valueLength:f.value.length,valueTruncated:f.value.length>32,
                          selectionStart:f.selectionStart,selectionEnd:f.selectionEnd,
                          activeField:document.activeElement===f,documentFocused:document.hasFocus(),
                          otherFieldEmpty:o.textContent==='',otherFieldEvents:window.events.filter(x=>x.id==='editor').length,
                          starts:c('compositionstart'),updates:c('compositionupdate'),ends:c('compositionend'),inputs:c('input'),
                          focusout:window.focusTrace.filter(x=>x.id==='composer'&&x.type==='focusout').length,
                          documentFocusout:window.focusTrace.filter(x=>x.type==='focusout').length,
                          submitCount:window.submitCount,buttonCount:window.buttonCount};})()
                    """.trimIndent()) { raw ->
                        try {
                            if (active.get() && SystemClock.elapsedRealtime() < deadline) {
                                check(raw.toByteArray(Charsets.UTF_8).size <= 4 * 1024)
                                val value = JSONObject(raw).put("capturedElapsedRealtimeMs", SystemClock.elapsedRealtime())
                                dom.set(value.toString())
                            }
                        } catch (failure: Throwable) { if (active.get()) dom.set(unknown(failure)) }
                        finally { finish() }
                    }
                } catch (failure: Throwable) {
                    if (active.get()) dom.set(unknown(failure))
                    finish()
                }
            }
            if (!posted) { dom.set(unknown(IllegalStateException())); finish() }
            try {
                Thread({
                    try {
                        val tree = rejectedActionSnapshot(screen.receipt.getInt("windowId"), deadline, active)
                        if (active.get() && SystemClock.elapsedRealtime() < deadline)
                            panel.set(JSONObject().put("status", "observed").put("snapshot", tree)
                                .put("capturedElapsedRealtimeMs", SystemClock.elapsedRealtime()).toString())
                    } catch (failure: Throwable) { if (active.get()) panel.set(unknown(failure)) }
                    finally { finish() }
                }, "gboard-refused-paste-read").apply { isDaemon = true }.start()
            } catch (failure: Throwable) { panel.set(unknown(failure)); finish() }
            val completed = done.await((deadline - SystemClock.elapsedRealtime()).coerceAtLeast(0), TimeUnit.MILLISECONDS)
            active.set(false)
            diagnostic.put("status", if (completed) "collected" else "timeout")
        } catch (failure: Throwable) {
            diagnostic.put("errorType", failure.javaClass.simpleName)
        } finally {
            active.set(false)
            diagnostic.put("dom", JSONObject(dom.get() ?: "{\"status\":\"unavailable\"}"))
                .put("panelObservation", JSONObject(panel.get() ?: "{\"status\":\"unavailable\"}"))
                .put("inFlight", pasteReadInFlight.get()).put("elapsedMs", SystemClock.elapsedRealtime() - start)
        }
        try {
            var output = diagnostic.toString()
            if (output.toByteArray(Charsets.UTF_8).size > 160 * 1024) {
                diagnostic.remove("dom"); diagnostic.remove("panelObservation")
                diagnostic.put("status", "capped").put("truncated", true)
                output = diagnostic.toString()
            }
            InstrumentationRegistry.getInstrumentation().sendStatus(2, Bundle().apply {
                putString("gboard_panel_paste_observation", output)
            })
        } catch (failure: Throwable) {
            original.addSuppressed(IllegalStateException("Paste diagnostic emission failed: ${failure.javaClass.simpleName}"))
        }
    }

    private fun rejectedActionSnapshot(windowId: Int, deadline: Long, active: AtomicBoolean,
        progress: GboardEnableObservation.PanelProgress? = null): JSONObject {
        val start = SystemClock.elapsedRealtime()
        val items = JSONArray()
        var bytes = 2
        fun live() { check(active.get() && SystemClock.elapsedRealtime() < deadline) { "Diagnostic expired" } }
        fun text(value: CharSequence?): Any {
            check(value == null || value.length <= 256) { "Diagnostic string cap" }
            return value?.toString() ?: JSONObject.NULL
        }
        fun visit(node: AccessibilityNodeInfo, parent: Int, depth: Int) {
            live()
            check(items.length() < 256 && depth <= 32) { "Diagnostic tree cap" }
            check(node.windowId == windowId && node.packageName?.toString() == "com.google.android.inputmethod.latin") {
                "Diagnostic package/window mismatch"
            }
            val actions = node.actionList.map { it.id }
            check(actions.size <= 32) { "Diagnostic action cap" }
            val index = items.length()
            val item = JSONObject().put("index", index).put("parent", parent).put("depth", depth)
                .put("text", text(node.text)).put("description", text(node.contentDescription))
                .put("resource", text(node.viewIdResourceName)).put("class", text(node.className))
                .put("visible", node.isVisibleToUser).put("enabled", node.isEnabled)
                .put("accessibilityFocused", node.isAccessibilityFocused).put("selected", node.isSelected)
                .put("editable", node.isEditable).put("scrollable", node.isScrollable)
                .put("checked", node.isChecked).put("checkable", node.isCheckable)
                .put("childCount", node.childCount).put("actions", JSONArray(actions))
            bytes += item.toString().toByteArray(Charsets.UTF_8).size + 1
            check(bytes <= 128 * 1024) { "Diagnostic tree byte cap" }
            items.put(item)
            progress?.visited(items.length())
            for (childIndex in 0 until node.childCount) {
                live()
                progress?.enter(GboardEnableObservation.PanelProgress.Phase.CHILD, depth, childIndex)
                val candidate = node.getChild(childIndex)
                progress?.returned()
                val child = requireNotNull(candidate) { "Diagnostic incomplete tree" }
                try { visit(child, index, depth + 1) } finally { child.recycle() }
            }
        }
        live()
        progress?.enter(GboardEnableObservation.PanelProgress.Phase.WINDOWS)
        val windows = auto.windows
        progress?.returned()
        try {
            live()
            check(windowId >= 0 && windows.size <= 16) { "Diagnostic window cap/identity" }
            val matches = windows.filter { it.id == windowId && it.type == AccessibilityWindowInfo.TYPE_INPUT_METHOD }
            check(matches.size == 1) { "Original IME window missing/ambiguous" }
            live()
            progress?.enter(GboardEnableObservation.PanelProgress.Phase.ROOT)
            val candidate = matches.single().root
            progress?.returned()
            val root = requireNotNull(candidate) { "Original IME root missing" }
            try { visit(root, -1, 0) } finally { root.recycle() }
        } finally { windows.forEach { it.recycle() } }
        live()
        return JSONObject().put("complete", true).put("truncated", false).put("windowId", windowId)
            .put("windowType", AccessibilityWindowInfo.TYPE_INPUT_METHOD).put("packageMatchesGboard", true)
            .put("sameWindow", true).put("nodeCount", items.length()).put("treeBytes", bytes).put("nodes", items)
            .put("polls", 1).put("incompletePolls", 0).put("navigationObservations", JSONArray())
            .put("queryElapsedMs", SystemClock.elapsedRealtime() - start)
    }

    /** Immutable strings cross threads. Freezing never waits for or cancels Android IPC.
     * An unfinished slot poisons this observation permanently, including after a late return. */
    internal class LateDeliveryState(val start: Long) {
        val deadline = start + 2000
        val lateAt = start + 1500
        private val requested = arrayOfNulls<Long>(3)
        private val values = arrayOfNulls<String>(3)
        private var frozen: List<String?>? = null
        private var frozenIncomplete = true
        private var failed = false
        @Synchronized fun unavailable(now: Long) {
            if (frozen == null && now < deadline) failed = true
        }
        @Synchronized fun begin(slot: Int, now: Long): Boolean {
            check(slot in 0..2 && requested[slot] == null)
            if (frozen != null || now >= deadline) return false
            check(now >= start && (slot != 1 || now >= lateAt))
            requested[slot] = now
            return true
        }
        @Synchronized fun publish(slot: Int, now: Long, value: String): Boolean {
            check(slot in 0..2)
            if (frozen != null || now >= deadline) return false
            if (requested[slot] == null || now < requested[slot]!! || values[slot] != null) return false
            check(value.toByteArray(Charsets.UTF_8).size <= if (slot == 2) 140*1024 else 6*1024)
            values[slot] = value
            return true
        }
        @Synchronized fun freeze(): List<String?> {
            if (frozen == null) {
                frozenIncomplete = failed || values.any { it == null }
                frozen = values.toList()
            }
            return requireNotNull(frozen).toList()
        }
        @Synchronized fun uncertain(): Boolean = frozen == null || frozenIncomplete
    }

    /** Failure only. Keep the first sample and schedule exactly one end-window read;
     * all three operations share the original 2s deadline. No input listener or DOM write. */
    private fun recordLatePasteRefusal(screen: GboardLanguageInventory.Screen, action: JSONObject, original: Throwable) {
        val start = SystemClock.elapsedRealtime()
        val startedUptime = SystemClock.uptimeMillis()
        val args = InstrumentationRegistry.getArguments()
        val host = requireNotNull(enableObservation).host
        check(host in setOf("product", "platform") && enableRefreshArm == null)
        check(args.getString("class") == "com.wangzan101.mika.woowbot.GboardClipboardHostComparisonDeviceTest#" + host + "FocusedClipboardPaste")
        for (flag in listOf("focusedClipboardPaste", "observeClipboardEnable", "gboardClipboardOnboardingButton",
            "gboardPanelsDisposable", "observeGboardKeyboard", "gboardProbeFreshEmulator", "gboardProbeSyntheticImeDisabled"))
            check(args.getString(flag) == "true")
        check(args.getString("clipboardHost") == host && args.getString("expectedProductWebView") == if (host == "platform") "platform" else "preserving")
        check(com.wangzan101.mika.BuildConfig.DEBUG && com.wangzan101.mika.BuildConfig.PLAY_EDITION &&
            android.os.Build.VERSION.SDK_INT == 35 && android.os.Build.HARDWARE in setOf("ranchu", "goldfish") &&
            InstrumentationRegistry.getInstrumentation().targetContext.packageName == "io.woowtech.assistant.dev")
        check(evidence.getString("panel") == "clipboard-draft" && evidence.getString("fieldId") == "composer")
        check(action.getBoolean("accepted") == false && action.getInt("actionId") == 16 && action.getInt("attempts") == 1)
        check(Looper.myLooper() != Looper.getMainLooper())
        val view = requireNotNull(pasteObservationWeb)
        val origin = requireNotNull(expectedDocument?.toDoubleOrNull())
        check(origin.isFinite() && origin > 0)
        val state = LateDeliveryState(start)
        check(latePasteState.compareAndSet(null, state)) { "Failure-only late observation already invoked" }
        evidence.put("lateDeliveryRevision", 1)
        val active = AtomicBoolean(true)
        val done = CountDownLatch(3)
        val handler = Handler(Looper.getMainLooper())
        fun unknown(error: String) = JSONObject().put("status", "unavailable").put("errorType", error)
        fun sample(slot: Int) = Runnable {
            val received = AtomicBoolean(false)
            fun finish() { if (received.compareAndSet(false, true)) done.countDown() }
            try {
                if (!active.get()) { finish(); return@Runnable }
                val request = SystemClock.elapsedRealtime()
                val requestUptime = SystemClock.uptimeMillis()
                if (!state.begin(slot, request)) { finish(); return@Runnable }
                fun receive(raw: String?, error: String? = null) {
                    if (!received.compareAndSet(false, true)) return
                    try {
                        if (!active.get() || SystemClock.elapsedRealtime() >= state.deadline) return
                        val callback = SystemClock.elapsedRealtime()
                        val callbackUptime = SystemClock.uptimeMillis()
                        val value = if (error != null) unknown(error) else {
                            check(requireNotNull(raw).toByteArray(Charsets.UTF_8).size <= 4096)
                            JSONObject(raw)
                        }
                        value.put("requestElapsedRealtimeMs", request).put("requestUptimeMs", requestUptime)
                            .put("callbackElapsedRealtimeMs", callback).put("callbackUptimeMs", callbackUptime)
                            // Legacy name is callback receipt time; renderer sample clock is separate.
                            .put("capturedElapsedRealtimeMs", callback)
                        state.publish(slot, SystemClock.elapsedRealtime(), value.toString())
                    } catch (_: Throwable) {
                        // No JSON construction or second publish in the error path.
                        state.unavailable(SystemClock.elapsedRealtime())
                    } finally { done.countDown() }
                }
                try {
                    view.evaluateJavascript("""
                    (()=>{if(location.origin!=='https://web-entry-fixture.invalid'||performance.timeOrigin!==$origin)
                      return {status:'unavailable',errorType:'DocumentMismatch'};
                    const f=document.getElementById('composer'),o=document.getElementById('editor');
                    if(!f||f.tagName!=='TEXTAREA'||!o||!Array.isArray(window.events)||!Array.isArray(window.focusTrace))
                      return {status:'unavailable',errorType:'FixtureMismatch'};
                    const sampled=performance.now(),e=window.events.filter(x=>x.id==='composer'),c=t=>e.filter(x=>x.type===t).length;
                    return {status:'observed',sameDocument:true,fieldId:'composer',fieldKind:'textarea',
                      jsSamplePerformanceNowMs:sampled,jsTimeOriginMs:performance.timeOrigin,
                      value:f.value.slice(0,32),valueLength:f.value.length,valueTruncated:f.value.length>32,
                      selectionStart:f.selectionStart,selectionEnd:f.selectionEnd,
                      activeField:document.activeElement===f,documentFocused:document.hasFocus(),
                      otherFieldEmpty:o.textContent==='',otherFieldEvents:window.events.filter(x=>x.id==='editor').length,
                      starts:c('compositionstart'),updates:c('compositionupdate'),ends:c('compositionend'),inputs:c('input'),
                      focusout:window.focusTrace.filter(x=>x.id==='composer'&&x.type==='focusout').length,
                      documentFocusout:window.focusTrace.filter(x=>x.type==='focusout').length,
                      submitCount:window.submitCount,buttonCount:window.buttonCount};})()
                    """.trimIndent()) { raw -> receive(raw) }
                } catch (_: Throwable) { receive(null, "JavascriptRequestFailed") }
            } catch (_: Throwable) { state.unavailable(SystemClock.elapsedRealtime()); finish() }
        }
        val initial = sample(0)
        val late = sample(1)
        val diagnostic = JSONObject().put("schema", 1).put("lateDeliveryRevision", 1)
            .put("stage", "paste_clipboard_tile").put("sequence", evidence.getInt("panelStageCount") - 1)
            .put("fieldId", "composer").put("fieldKind", "textarea").put("panel", "clipboard-draft")
            .put("expectedWindowId", screen.receipt.getInt("windowId")).put("actionIndex", action.getInt("actionIndex"))
            .put("actionId", 16).put("accepted", false).put("originalFailureRetained", true).put("additionalActions", 0)
            .put("readMode", "accessibility_snapshot_no_cache_clear").put("delay", "fixed_late_sample")
            .put("initialSampleDelay", "none").put("atomic", false)
            .put("mayUseCachedNodes", true).put("waitBudgetMs", 2000).put("lateSampleOffsetMs", 1500)
            .put("expectedDocumentTimeOriginMs", origin).put("startedElapsedRealtimeMs", start)
        try {
            check(handler.post(initial))
            check(handler.postAtTime(late, startedUptime + 1500))
            Thread({
                try {
                    if (state.begin(2, SystemClock.elapsedRealtime())) {
                        val value = try {
                            JSONObject().put("status", "observed")
                                .put("snapshot", rejectedActionSnapshot(screen.receipt.getInt("windowId"), state.deadline, active))
                                .put("capturedElapsedRealtimeMs", SystemClock.elapsedRealtime())
                        } catch (_: Throwable) { unknown("PanelReadFailed") }
                        state.publish(2, SystemClock.elapsedRealtime(), value.toString())
                    }
                } catch (_: Throwable) {
                    state.unavailable(SystemClock.elapsedRealtime())
                } finally { done.countDown() }
            }, "gboard-late-paste-read").apply { isDaemon = true }.start()
            done.await((state.deadline - SystemClock.elapsedRealtime()).coerceAtLeast(0), TimeUnit.MILLISECONDS)
        } catch (failure: Throwable) {
            diagnostic.put("errorType", failure.javaClass.simpleName)
        } finally {
            active.set(false)
            val parts = state.freeze()
            handler.removeCallbacks(initial); handler.removeCallbacks(late)
            diagnostic.put("dom", JSONObject(parts[0] ?: "{\"status\":\"unavailable\"}"))
                .put("lateDom", JSONObject(parts[1] ?: "{\"status\":\"unavailable\"}"))
                .put("panelObservation", JSONObject(parts[2] ?: "{\"status\":\"unavailable\"}"))
                .put("status", if (state.uncertain()) "timeout" else "collected")
                .put("inFlight", state.uncertain()).put("uncertainWork", state.uncertain())
                .put("elapsedMs", SystemClock.elapsedRealtime() - start)
        }
        try {
            if (diagnostic.toString().toByteArray(Charsets.UTF_8).size > 160*1024) {
                diagnostic.remove("dom"); diagnostic.remove("lateDom"); diagnostic.remove("panelObservation")
                diagnostic.put("status", "capped").put("truncated", true)
            }
            InstrumentationRegistry.getInstrumentation().sendStatus(2, Bundle().apply {
                putString("gboard_panel_paste_observation", diagnostic.toString())
            })
        } catch (failure: Throwable) {
            latePasteEmissionFailed.set(true)
            original.addSuppressed(IllegalStateException("Late paste diagnostic emission failed", failure))
        }
    }

    internal companion object {
        private val pasteReadInFlight = AtomicBoolean(false)
        private val latePasteState = AtomicReference<LateDeliveryState?>(null)
        private val latePasteEmissionFailed = AtomicBoolean(false)
        fun lateDeliverySummary(): JSONObject {
            val state = latePasteState.get()
            return JSONObject().put("schema", 1).put("invoked", state != null)
                .put("status", if (state == null) "notInvoked" else if (state.uncertain()) "timeout" else "collected")
                .put("inFlight", state?.uncertain() ?: false).put("uncertainWork", state?.uncertain() ?: false)
                .put("emissionFailed", latePasteEmissionFailed.get())
        }
        fun assertLateDeliveryQuiescent() {
            check(latePasteState.get()?.uncertain() != true && !latePasteEmissionFailed.get()) { "Late paste observation unresolved" }
        }
    }

    private fun onboardingAction(stage: String, action: Int, requireFocus: Boolean) {
        fun bodyButton(node: AccessibilityNodeInfo) = node.isVisibleToUser && node.isEnabled &&
            node.className?.toString() == "android.widget.Button" &&
            node.text?.toString() == "Turn on Clipboard" && node.contentDescription?.toString() == "Turn on Clipboard"
        observe(stage, { nodes -> nodes.any(::clipboardHeader) &&
            nodes.any { bodyButton(it) && (!requireFocus || it.isAccessibilityFocused) } }) { screen ->
            val indices = screen.nodes.indices.filter { bodyButton(screen.nodes[it]) }
            check(indices.size == 1) { "Onboarding button missing or ambiguous" }
            val index = indices.single()
            check(screen.nodes[index].actionList.any { it.id == action })
            // Preselected independent control, never a fallback after toolbar refusal.
            performRecordedAction(screen, stage, setOf("Turn on Clipboard"), indices, index, action, requireFocus)
        }
    }

    fun enableClipboard(onboardingButton: Boolean = false) {
        // Fresh Gboard may require public opt-in. This preference belongs to the
        // disposable AVD, not the user's phone; it is not claimed restored.
        var enable = false
        observe("clipboard_admission", { nodes -> nodes.any(::clipboardHeader) }) { screen ->
            enable = screen.nodes.any { matches(it, setOf("Turn on clipboard.")) }
            evidence.put("clipboardOptInRequired", enable)
        }
        if (onboardingButton) check(enable) { "Independent onboarding case requires fresh opt-in" }
        // Existing methods retain the header toggle; the new method selects the body in advance.
        if (enable) {
            // 418274's fresh control refused direct activation in both fields.
            // This is a separately recorded focus-then-activation path, not a retry.
            if (onboardingButton) {
                if (enableRefreshArm == EnableRefreshArm.IDENTITY_REFRESH) withFocusIdentity {
                    onboardingAction("clipboard_focus_onboarding", AccessibilityNodeInfo.ACTION_ACCESSIBILITY_FOCUS, false)
                    onboardingAction("clipboard_enable_onboarding", AccessibilityNodeInfo.ACTION_CLICK, true)
                } else {
                    onboardingAction("clipboard_focus_onboarding", AccessibilityNodeInfo.ACTION_ACCESSIBILITY_FOCUS, false)
                    onboardingAction("clipboard_enable_onboarding", AccessibilityNodeInfo.ACTION_CLICK, true)
                }
            } else {
                action("clipboard_focus_enable", setOf("Turn on clipboard."), AccessibilityNodeInfo.ACTION_ACCESSIBILITY_FOCUS)
                action("clipboard_enable", setOf("Turn on clipboard."), requireAccessibilityFocus = true)
            }
            // da73 returned to letter keys after opt-in. Observe which public
            // screen is now present; never toggle again to force a chosen screen.
            var reopen = false
            observe("clipboard_post_enable_location", { nodes -> clipboardEnabled(nodes) ||
                (nodes.none(::clipboardHeader) && nodes.any { it.isVisibleToUser &&
                    it.contentDescription?.toString() == "Clipboard" }) }) { screen ->
                reopen = screen.nodes.none(::clipboardHeader)
                evidence.put("optInReopenRequired", reopen)
            }
            if (reopen) action("clipboard_reopen_after_enable", setOf("Clipboard"), outsideClipboard = true)
        }
        observe("clipboard_enabled", ::clipboardEnabled)
    }

    private fun observe(name: String, accept: (List<AccessibilityNodeInfo>) -> Boolean,
        parentAccept: ((List<AccessibilityNodeInfo>, List<Int>) -> Boolean)? = null,
        action: (GboardLanguageInventory.Screen) -> Unit = {}) {
        evidence.put("phase", name)
        val sequence = evidence.optInt("panelStageCount")
        evidence.put("panelStageCount", sequence + 1)
        val last = JSONObject().put("stage", name).put("sequence", sequence)
        var primary: Throwable? = null
        try {
            GboardLanguageInventory.capture(auto, name, AccessibilityWindowInfo.TYPE_INPUT_METHOD,
                lastObserved = last, accept = { nodes, parents -> accept(nodes) && (parentAccept?.invoke(nodes, parents) ?: true) }).use { screen ->
                last.put("screen", screen.receipt); last.remove("nodes")
                action(screen)
                last.put("status", "observed")
            }
        } catch (failure: Throwable) {
            primary = failure
            last.put("status", "failed").put("failureType", failure.javaClass.simpleName)
            throw failure
        } finally {
            try {
                val output = last.toString()
                check(output.toByteArray(Charsets.UTF_8).size <= 192 * 1024)
                InstrumentationRegistry.getInstrumentation().sendStatus(2, Bundle().apply {
                    putString("gboard_panel_stage", output)
                })
            } catch (failure: Throwable) {
                if (primary == null) throw failure else primary.addSuppressed(failure)
            }
        }
    }
}

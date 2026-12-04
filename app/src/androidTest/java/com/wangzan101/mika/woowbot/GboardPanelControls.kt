package com.wangzan101.mika.woowbot

import android.app.UiAutomation
import android.os.Bundle
import android.os.Looper
import android.os.SystemClock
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
internal class GboardPanelControls(private val auto: UiAutomation, private val evidence: JSONObject) {
    private var clipboardCleanupWindowId: Int? = null
    private var optInEventTrace: GboardPanelEventTrace? = null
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
            val node = screen.nodes[index]
            check(node.isVisibleToUser && node.isEnabled)
            check(!requireAccessibilityFocus || node.isAccessibilityFocused)
            performRecordedAction(screen, stage, labels, indices, index, action)
        }
    }

    private fun performRecordedAction(screen: GboardLanguageInventory.Screen, stage: String, labels: Set<String>,
        indices: List<Int>, index: Int, action: Int) {
        val node = screen.nodes[index]
        val record = JSONObject().put("labels", JSONArray(labels.toList())).put("labelIndices", JSONArray(indices))
            .put("actionIndex", index).put("actionId", action).put("attempts", 0)
        screen.receipt.put("action", record)
        val timing = JSONObject().put("schema", 1).put("atomic", false)
            .put("queryCompletedElapsedRealtimeMs", screen.receipt.getLong("queryCompletedElapsedRealtimeMs"))
            .put("queryCompletedUptimeMs", screen.receipt.getLong("queryCompletedUptimeMs"))
            .put("refreshCompletedElapsedRealtimeMs", JSONObject.NULL)
            .put("refreshCompletedUptimeMs", JSONObject.NULL)
            .put("timeoutCauseEstablished", false)
        record.put("timing", timing)
        optInEventTrace?.mark(stage, "query_completed", timing.getLong("queryCompletedUptimeMs"))
        if (isClipboardPanel()) {
            val checked = JSONArray()
            val freshness = JSONObject().put("refreshedIndices", checked).put("matched", false)
            record.put("freshness", freshness)
            val guards = screen.nodes.indices.filter { guard -> clipboardHeader(screen.nodes[guard]) ||
                matches(screen.nodes[guard], setOf("Turn on clipboard.", "Turn off clipboard")) }
            optInEventTrace?.mark(stage, "refresh_started", SystemClock.uptimeMillis())
            for (freshIndex in (indices + index + guards).distinct()) {
                val freshNode = screen.nodes[freshIndex]
                val before = identity(freshNode)
                check(freshNode.refresh()) { "Clipboard control no longer exists" }
                checked.put(freshIndex)
                check(before == identity(freshNode)) { "Clipboard control changed before action" }
            }
            freshness.put("matched", true)
            timing.put("refreshCompletedElapsedRealtimeMs", SystemClock.elapsedRealtime())
                .put("refreshCompletedUptimeMs", SystemClock.uptimeMillis())
            optInEventTrace?.mark(stage, "refresh_completed", timing.getLong("refreshCompletedUptimeMs"))
        }
        record.put("attempts", 1)
        val actionStartedElapsed = SystemClock.elapsedRealtime()
        val actionStartedUptime = SystemClock.uptimeMillis()
        try {
            optInEventTrace?.mark(stage, "action_started", actionStartedUptime)
            record.put("accepted", node.performAction(action))
        } finally {
            // Record even when IPC throws. Timing cannot identify the public API's
            // false reason; retain the single action and the original failure.
            val actionFinishedElapsed = SystemClock.elapsedRealtime()
            val actionFinishedUptime = SystemClock.uptimeMillis()
            timing.put("actionStartedElapsedRealtimeMs", actionStartedElapsed)
                .put("actionStartedUptimeMs", actionStartedUptime)
                .put("actionFinishedElapsedRealtimeMs", actionFinishedElapsed)
                .put("actionFinishedUptimeMs", actionFinishedUptime)
                .put("queryToActionElapsedMs", actionStartedElapsed - timing.getLong("queryCompletedElapsedRealtimeMs"))
                .put("actionElapsedMs", actionFinishedElapsed - actionStartedElapsed)
                .put("actionUptimeMs", actionFinishedUptime - actionStartedUptime)
            optInEventTrace?.mark(stage, "action_finished", actionFinishedUptime)
        }
        if (!record.getBoolean("accepted")) {
            val failure = IllegalStateException("Panel action refused")
            if (isClipboardPanel()) {
                try {
                    recordRejectedAction(stage, evidence.getInt("panelStageCount") - 1,
                        screen.receipt.getInt("windowId"), index, action, failure)
                } catch (diagnosticFailure: Throwable) {
                    failure.addSuppressed(IllegalStateException(
                        "Post-action diagnostic failed: ${diagnosticFailure.javaClass.simpleName}"))
                }
            }
            throw failure
        }
    }

    /** One read after refusal, never another action or an alternative success path.
     * The caller's wait is bounded; an OS accessibility IPC may outlive it. Such a
     * worker retains the process-wide guard until return and cannot emit late data.
     */
    private fun recordRejectedAction(stage: String, sequence: Int, windowId: Int,
        actionIndex: Int, actionId: Int, original: Throwable) {
        val start = SystemClock.elapsedRealtime()
        val deadline = start + 2_000
        val active = AtomicBoolean(true)
        val diagnostic = JSONObject().put("schema", 1).put("stage", stage).put("sequence", sequence)
            .put("expectedWindowId", windowId).put("actionIndex", actionIndex).put("actionId", actionId)
            .put("accepted", false).put("originalFailureType", original.javaClass.simpleName)
            .put("originalFailureRetained", true).put("additionalActions", 0).put("atomic", false)
            .put("readMode", "accessibility_snapshot_no_cache_clear").put("delay", "none")
            .put("mayUseCachedNodes", true)
            .put("waitBudgetMs", 2_000).put("startedElapsedRealtimeMs", start)
            .put("status", "unavailable")
        try {
            check(Looper.myLooper() != Looper.getMainLooper()) { "Diagnostic wait on main thread" }
            if (!postActionInFlight.compareAndSet(false, true)) {
                diagnostic.put("reason", "previous_query_in_flight")
            } else {
                val done = CountDownLatch(1)
                val result = AtomicReference<String?>(null)
                try {
                    val worker = Thread({
                        try {
                            val snapshot = rejectedActionSnapshot(windowId, deadline, active)
                            if (active.get() && SystemClock.elapsedRealtime() < deadline)
                                result.set(JSONObject().put("status", "observed").put("snapshot", snapshot).toString())
                        } catch (failure: Throwable) {
                            if (active.get()) result.set(JSONObject().put("status", "unavailable")
                                .put("errorType", failure.javaClass.simpleName).toString())
                        } finally {
                            postActionInFlight.set(false)
                            done.countDown()
                        }
                    }, "gboard-rejected-action-read")
                    worker.isDaemon = true
                    worker.start()
                } catch (failure: Throwable) {
                    postActionInFlight.set(false)
                    throw failure
                }
                val finished = done.await((deadline - SystemClock.elapsedRealtime()).coerceAtLeast(0), TimeUnit.MILLISECONDS)
                active.set(false)
                val serialized = if (finished) result.get() else null
                if (serialized == null) diagnostic.put("status", "timeout") else {
                    val captured = JSONObject(serialized)
                    diagnostic.put("status", captured.getString("status"))
                    if (captured.has("snapshot")) diagnostic.put("snapshot", captured.getJSONObject("snapshot"))
                    if (captured.has("errorType")) diagnostic.put("errorType", captured.getString("errorType"))
                }
            }
        } catch (failure: Throwable) {
            diagnostic.put("status", "unavailable").put("errorType", failure.javaClass.simpleName)
        } finally {
            active.set(false)
            diagnostic.put("inFlight", postActionInFlight.get())
                .put("elapsedMs", SystemClock.elapsedRealtime() - start)
        }
        try {
            var output = diagnostic.toString()
            if (output.toByteArray(Charsets.UTF_8).size > 160 * 1024) {
                diagnostic.remove("snapshot")
                diagnostic.put("status", "capped").put("truncated", true)
                output = diagnostic.toString()
            }
            InstrumentationRegistry.getInstrumentation().sendStatus(2, Bundle().apply {
                putString("gboard_panel_post_action", output)
            })
        } catch (failure: Throwable) {
            original.addSuppressed(IllegalStateException("Post-action diagnostic emission failed: ${failure.javaClass.simpleName}"))
        }
    }

    private fun rejectedActionSnapshot(windowId: Int, deadline: Long, active: AtomicBoolean): JSONObject {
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
                .put("checked", node.isChecked).put("checkable", node.isCheckable)
                .put("childCount", node.childCount).put("actions", JSONArray(actions))
            bytes += item.toString().toByteArray(Charsets.UTF_8).size + 1
            check(bytes <= 128 * 1024) { "Diagnostic tree byte cap" }
            items.put(item)
            for (childIndex in 0 until node.childCount) {
                live()
                val child = requireNotNull(node.getChild(childIndex)) { "Diagnostic incomplete tree" }
                try { visit(child, index, depth + 1) } finally { child.recycle() }
            }
        }
        live()
        val windows = auto.windows
        try {
            live()
            check(windowId >= 0 && windows.size <= 16) { "Diagnostic window cap/identity" }
            val matches = windows.filter { it.id == windowId && it.type == AccessibilityWindowInfo.TYPE_INPUT_METHOD }
            check(matches.size == 1) { "Original IME window missing/ambiguous" }
            live()
            val root = requireNotNull(matches.single().root) { "Original IME root missing" }
            try { visit(root, -1, 0) } finally { root.recycle() }
        } finally { windows.forEach { it.recycle() } }
        live()
        return JSONObject().put("complete", true).put("truncated", false).put("windowId", windowId)
            .put("windowType", AccessibilityWindowInfo.TYPE_INPUT_METHOD).put("packageMatchesGboard", true)
            .put("sameWindow", true).put("nodeCount", items.length()).put("treeBytes", bytes).put("nodes", items)
    }

    private companion object {
        val postActionInFlight = AtomicBoolean(false)
    }

    private fun onboardingAction(stage: String, actionId: Int, requireFocus: Boolean) {
        fun bodyButton(node: AccessibilityNodeInfo) = node.isVisibleToUser && node.isEnabled &&
            node.className?.toString() == "android.widget.Button" &&
            node.text?.toString() == "Turn on Clipboard" && node.contentDescription?.toString() == "Turn on Clipboard"
        observe(stage, { nodes -> nodes.any(::clipboardHeader) &&
            nodes.any { bodyButton(it) && (!requireFocus || it.isAccessibilityFocused) } }) { screen ->
            val indices = screen.nodes.indices.filter { bodyButton(screen.nodes[it]) }
            check(indices.size == 1) { "Onboarding button missing or ambiguous" }
            val index = indices.single()
            val node = screen.nodes[index]
            check(node.actionList.any { it.id == actionId } && (!requireFocus || node.isAccessibilityFocused))
            // This independent method never activates the toolbar or walks to an ancestor.
            performRecordedAction(screen, stage, setOf("Turn on Clipboard"), indices, index, actionId)
        }
    }

    fun enableClipboard(onboardingButton: Boolean = false) {
        // Fresh Gboard may require public opt-in. This preference belongs to the
        // disposable AVD, not the user's phone; it is not claimed restored.
        var enable = false
        var optInWindowId = -1
        observe("clipboard_admission", { nodes -> nodes.any(::clipboardHeader) }) { screen ->
            enable = screen.nodes.any { matches(it, setOf("Turn on clipboard.")) }
            optInWindowId = screen.receipt.getInt("windowId")
            evidence.put("clipboardOptInRequired", enable)
        }
        if (onboardingButton) check(enable) { "Independent onboarding case requires fresh opt-in" }
        // Default methods retain the header toggle; the explicitly selected
        // onboarding method uses the exact body button as a separate experiment.
        if (enable) {
            // 418274's fresh control refused direct activation in both fields.
            // This is a separately recorded focus-then-activation path, not a retry.
            val trace = if (onboardingButton) null else GboardPanelEventTrace.startIfRequested(auto, evidence, optInWindowId)
            optInEventTrace = trace
            var primary: Throwable? = null
            try {
                if (onboardingButton) {
                    onboardingAction("clipboard_focus_onboarding", AccessibilityNodeInfo.ACTION_ACCESSIBILITY_FOCUS, false)
                    onboardingAction("clipboard_enable_onboarding", AccessibilityNodeInfo.ACTION_CLICK, true)
                } else {
                    action("clipboard_focus_enable", setOf("Turn on clipboard."),
                        AccessibilityNodeInfo.ACTION_ACCESSIBILITY_FOCUS)
                    action("clipboard_enable", setOf("Turn on clipboard."), requireAccessibilityFocus = true)
                }
            } catch (failure: Throwable) {
                primary = failure
                throw failure
            } finally {
                optInEventTrace = null
                // Includes the existing rejection snapshot. Never repeat/replace a refused action.
                trace?.finish(primary)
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

    fun absent(stage: String, text: String) = observe(stage,
        { nodes -> clipboardEnabled(nodes) && nodes.none { matches(it, setOf(text)) } })

    fun emojiReady() = observe("emoji_panel_ready",
        { nodes -> nodes.any { matches(it, setOf("grinning face", "😀")) } })

    fun prepareClipboardCleanup(text: String) {
        var reopen = false
        observe("clipboard_cleanup_location", { nodes ->
            (clipboardEnabled(nodes) && nodes.any { matches(it, setOf(text)) }) ||
                (nodes.none(::clipboardHeader) && nodes.any { matches(it, setOf("Open features menu")) })
        }) { screen ->
            reopen = screen.nodes.none(::clipboardHeader)
            evidence.put("cleanupReopenRequired", reopen)
        }
        if (reopen) {
            action("reopen_features_menu", setOf("Open features menu"))
            action("reopen_clipboard_panel", setOf("Clipboard"))
        }
        observe("clipboard_reopened",
            { nodes -> clipboardEnabled(nodes) && nodes.any { matches(it, setOf(text)) } }) { screen ->
            clipboardCleanupWindowId = screen.receipt.getInt("windowId")
        }
    }

    /** 5c observed this exact entry, but not the edit-mode selection semantics.
     * Capture one complete post-action tree, then fail explicitly. No tile/delete
     * action is justified yet; accepted navigation alone never proves cleanup.
     */
    fun inspectClipboardEdit(text: String, domSnapshot: (String) -> Unit) {
        evidence.put("cleanupDiagnosticOnly", true).put("cleanupCompleted", false)
            .put("cleanupSelectionActions", 0).put("cleanupDeleteActions", 0)
        val expectedWindow = requireNotNull(clipboardCleanupWindowId) { "Clipboard cleanup window missing" }
        val label = "Open edit menu"
        val resource = "com.google.android.inputmethod.latin:id/key_pos_clipboard_edit_and_add"
        var primary: Throwable? = null
        var openStarted = false
        try {
            evidence.put("phase", "clipboard_edit_dom")
            domSnapshot("beforeEditMenu")
            openStarted = true
            observe("open_clipboard_edit_menu", { nodes -> clipboardEnabled(nodes) &&
                nodes.any { it.isVisibleToUser && it.contentDescription?.toString() == label } }) { screen ->
                check(expectedWindow >= 0 && screen.receipt.getInt("windowId") == expectedWindow) {
                    "Clipboard edit entry changed window"
                }
                val indices = screen.nodes.indices.filter { screen.nodes[it].isVisibleToUser &&
                    screen.nodes[it].contentDescription?.toString() == label }
                check(indices.size == 1) { "Clipboard edit entry ambiguous" }
                check(screen.nodes.count { it.isVisibleToUser && it.text?.toString() == text } == 1) {
                    "Owned clipboard text missing/ambiguous before edit"
                }
                val index = indices.single()
                val node = screen.nodes[index]
                check(node.viewIdResourceName == resource && node.isEnabled &&
                    node.actionList.any { it.id == AccessibilityNodeInfo.ACTION_CLICK }) {
                    "Clipboard edit entry metadata mismatch"
                }
                screen.receipt.put("selector", JSONObject().put("contentDescription", label)
                    .put("resource", resource).put("directTarget", true))
                // Directly activate this observed node; never climb to a paste ancestor.
                performRecordedAction(screen, "open_clipboard_edit_menu", setOf(label), indices, index,
                    AccessibilityNodeInfo.ACTION_CLICK)
            }
            // Use capture's existing 12-second deadline/polls, retaining its last
            // complete tree on timeout. Disappearance is only transition evidence.
            observe("clipboard_edit_inventory", { nodes ->
                nodes.none { it.contentDescription?.toString() == label && it.viewIdResourceName == resource }
            }) { screen ->
                screen.receipt.put("readMode", "accessibility_snapshot_no_cache_clear")
                    .put("atomic", false).put("mayUseCachedNodes", true)
                    .put("expectedWindowId", expectedWindow)
                val sameWindow = screen.receipt.getInt("windowId") == expectedWindow
                val packageMatches = screen.nodes.all {
                    it.packageName?.toString() == "com.google.android.inputmethod.latin"
                }
                fun indices(predicate: (AccessibilityNodeInfo) -> Boolean) = JSONArray(
                    screen.nodes.indices.filter { screen.nodes[it].isVisibleToUser && predicate(screen.nodes[it]) })
                val inventory = JSONObject().put("schema", 1).put("sameWindow", sameWindow)
                    .put("packageMatchesGboard", packageMatches).put("windowId", screen.receipt.getInt("windowId"))
                    .put("nodeCount", screen.nodes.size).put("elapsedRealtimeMs", SystemClock.elapsedRealtime())
                    .put("exactEditEntryAbsent", true).put("polls", screen.receipt.getInt("polls"))
                    .put("queryElapsedMs", screen.receipt.getLong("queryElapsedMs"))
                    .put("ownedLabelIndices", indices { it.text?.toString() == text })
                    .put("checkableIndices", indices { it.isCheckable })
                    .put("checkedIndices", indices { it.isChecked })
                    .put("selectedIndices", indices { it.isSelected })
                    .put("editModeVerified", false).put("selectionVerified", false)
                screen.receipt.put("inventory", inventory)
                evidence.put("clipboardEditInventory", inventory)
                check(sameWindow && packageMatches) { "Clipboard edit inventory changed package/window" }
            }
        } catch (failure: Throwable) {
            primary = failure
        } finally {
            // Read DOM even when navigation/capture fails; never replace that failure.
            if (openStarted) try {
                domSnapshot("afterEditAttempt")
            } catch (failure: Throwable) {
                if (primary == null) {
                    evidence.put("phase", "clipboard_edit_dom")
                    primary = failure
                } else primary!!.addSuppressed(failure)
            }
        }
        primary?.let { throw it }
        evidence.put("phase", "clipboard_cleanup_diagnostic_incomplete")
        error("Clipboard edit inventory only; safe selection/deletion not implemented")
    }

    private fun observe(name: String, accept: (List<AccessibilityNodeInfo>) -> Boolean,
        action: (GboardLanguageInventory.Screen) -> Unit = {}) {
        evidence.put("phase", name)
        val sequence = evidence.optInt("panelStageCount")
        evidence.put("panelStageCount", sequence + 1)
        val last = JSONObject().put("stage", name).put("sequence", sequence)
        var primary: Throwable? = null
        try {
            GboardLanguageInventory.capture(auto, name, AccessibilityWindowInfo.TYPE_INPUT_METHOD,
                lastObserved = last, accept = { nodes, _ -> accept(nodes) }).use { screen ->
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

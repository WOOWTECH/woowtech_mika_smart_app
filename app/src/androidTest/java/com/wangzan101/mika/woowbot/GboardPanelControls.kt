package com.wangzan101.mika.woowbot

import android.app.UiAutomation
import android.os.Bundle
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo
import androidx.test.platform.app.InstrumentationRegistry
import org.json.JSONArray
import org.json.JSONObject

/** Stock Gboard public panels on a disposable AVD. No coordinates or text injection.
 * Each action has one complete package/window-bound tree and one attempt. Unknown
 * controls fail with the last bounded tree, never a guessed coordinate/retry.
 */
internal class GboardPanelControls(private val auto: UiAutomation, private val evidence: JSONObject) {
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
            val record = JSONObject().put("labels", JSONArray(labels.toList())).put("labelIndices", JSONArray(indices))
                .put("actionIndex", index).put("actionId", action).put("attempts", 0)
            screen.receipt.put("action", record)
            if (isClipboardPanel()) {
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
            record.put("attempts", 1)
            record.put("accepted", node.performAction(action))
            check(record.getBoolean("accepted")) { "Panel action refused" }
        }
    }

    fun enableClipboard() {
        // Fresh Gboard may require public opt-in. This preference belongs to the
        // disposable AVD, not the user's phone; it is not claimed restored.
        var enable = false
        observe("clipboard_admission", { nodes -> nodes.any(::clipboardHeader) }) { screen ->
            enable = screen.nodes.any { matches(it, setOf("Turn on clipboard.")) }
            evidence.put("clipboardOptInRequired", enable)
        }
        // Pin the actual native header toggle, not the tutorial's body button.
        if (enable) {
            // 418274's fresh control refused direct activation in both fields.
            // This is a separately recorded focus-then-activation path, not a retry.
            action("clipboard_focus_enable", setOf("Turn on clipboard."),
                AccessibilityNodeInfo.ACTION_ACCESSIBILITY_FOCUS)
            action("clipboard_enable", setOf("Turn on clipboard."), requireAccessibilityFocus = true)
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
            { nodes -> clipboardEnabled(nodes) && nodes.any { matches(it, setOf(text)) } })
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

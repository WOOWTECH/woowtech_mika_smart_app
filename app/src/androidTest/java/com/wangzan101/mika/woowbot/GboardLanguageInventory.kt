package com.wangzan101.mika.woowbot

import android.app.UiAutomation
import android.os.SystemClock
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo
import org.json.JSONArray
import org.json.JSONObject

/** Disposable-emulator settings navigation only. Never selects/saves a language or types.
 * The Settings key is pinned by the 906a58 runtime inventory. Later labels follow
 * Google's documented Languages / Add keyboard route and must match the actual
 * complete, unique, visible runtime tree before each single action; no coordinates.
 */
internal object GboardLanguageInventory {
    private const val PACKAGE = "com.google.android.inputmethod.latin"

    fun collect(auto: UiAutomation, evidence: JSONObject) {
        val screens = JSONArray()
        evidence.put("screens", screens).put("settingsNavigationActions", 0)
            .put("languageChangeActions", 0).put("languageSelectionVerified", false)
        screen(auto, "Languages").use { settings ->
            screens.put(settings.receipt.put("name", "settings"))
            click(settings, "Languages", evidence)
        }
        screen(auto, "Add keyboard").use { languages ->
            screens.put(languages.receipt.put("name", "configured_languages"))
            click(languages, "Add keyboard", evidence)
        }
        // Catalog title only: collect what is actually offered. No inferred language
        // name/layout selector and no activation of a language or Done control.
        screen(auto, "Add keyboard", titleOnly = true).use { catalog ->
            screens.put(catalog.receipt.put("name", "available_languages"))
            check(catalog.receipt.getJSONArray("nodes").toString() !=
                screens.getJSONObject(1).getJSONArray("nodes").toString()) {
                "Add keyboard did not navigate to a new catalog"
            }
        }
    }

    private class IncompleteScreen : RuntimeException()

    internal class Screen(val nodes: List<AccessibilityNodeInfo>, val parents: List<Int>,
                         val receipt: JSONObject) : AutoCloseable {
        override fun close() { nodes.forEach { it.recycle() } }
    }

    private fun labelMatches(node: AccessibilityNodeInfo, label: String) =
        node.text?.toString()?.equals(label, ignoreCase = true) == true ||
            node.contentDescription?.toString()?.equals(label, ignoreCase = true) == true

    internal fun click(screen: Screen, label: String, evidence: JSONObject) {
        val matches = screen.nodes.indices.filter {
            val node = screen.nodes[it]
            node.isVisibleToUser && labelMatches(node, label)
        }
        check(matches.size == 1) { "Expected one visible exact navigation label: $label" }
        var target = matches.single()
        while (target >= 0 && !screen.nodes[target].actionList.any { it.id == AccessibilityNodeInfo.ACTION_CLICK })
            target = screen.parents[target]
        check(target >= 0) { "Navigation label has no actionable ancestor" }
        val node = screen.nodes[target]
        check(node.isVisibleToUser && node.isEnabled) { "Navigation target is not visible/enabled" }
        val action = JSONObject().put("label", label).put("labelIndex", matches.single())
            .put("actionIndex", target).put("attempts", 1)
        screen.receipt.put("navigation", action)
        evidence.put("settingsNavigationActions", evidence.getInt("settingsNavigationActions") + 1)
        val accepted = node.performAction(AccessibilityNodeInfo.ACTION_CLICK)
        action.put("accepted", accepted)
        check(accepted) { "Single navigation action rejected: $label" }
    }

    private fun screen(auto: UiAutomation, marker: String, titleOnly: Boolean = false): Screen =
        capture(auto, marker, accept = { nodes, parents ->
            val matches = nodes.indices.filter { nodes[it].isVisibleToUser && labelMatches(nodes[it], marker) }
            if (matches.isEmpty()) false else {
                check(matches.size == 1) { "Ambiguous page marker" }
                var ancestor = matches.single()
                var clickable = false
                while (ancestor >= 0) {
                    clickable = clickable || nodes[ancestor].actionList.any { it.id == AccessibilityNodeInfo.ACTION_CLICK }
                    ancestor = parents[ancestor]
                }
                !titleOnly || !clickable
            }
        })

    internal fun capture(auto: UiAutomation, marker: String,
                         windowType: Int = AccessibilityWindowInfo.TYPE_APPLICATION,
                         lastObserved: JSONObject? = null,
                         timeoutMs: Long = 12_000,
                         pollIntervalMs: Long = 100,
                         accept: (List<AccessibilityNodeInfo>, List<Int>) -> Boolean): Screen {
        require(timeoutMs in 1..120_000 && pollIntervalMs in 100..1_000)
        val start = SystemClock.elapsedRealtime()
        val deadline = start + timeoutMs
        var polls = 0
        var incompletePolls = 0
        val navigationObservations = JSONArray()
        while (SystemClock.elapsedRealtime() < deadline) {
            polls++
            var root: AccessibilityNodeInfo? = null
            var matches = 0
            val windows = auto.windows
            try {
                check(windows.size <= 16) { "Too many windows" }
                for (window in windows) {
                    if (window.type != windowType || (windowType == AccessibilityWindowInfo.TYPE_APPLICATION && !window.isActive)) continue
                    val candidate = window.root ?: continue
                    try {
                        if (candidate.packageName?.toString() != PACKAGE) continue
                        matches++
                        check(matches == 1) { "Ambiguous active Gboard application windows" }
                        check(window.id >= 0 && candidate.windowId == window.id) { "Window identity mismatch" }
                        root = AccessibilityNodeInfo.obtain(candidate)
                    } finally { candidate.recycle() }
                }
            } catch (failure: Throwable) {
                root?.recycle()
                throw failure
            } finally { windows.forEach { it.recycle() } }
            val captured = root
            if (captured != null) {
                val nodes = mutableListOf<AccessibilityNodeInfo>()
                val parents = mutableListOf<Int>()
                val items = JSONArray()
                var bytes = 2
                fun text(value: CharSequence?): Any {
                    check(value == null || value.length <= 256) { "String cap exceeded" }
                    return value?.toString() ?: JSONObject.NULL
                }
                fun visit(node: AccessibilityNodeInfo, depth: Int, parent: Int) {
                    check(SystemClock.elapsedRealtime() < deadline) { "Tree query deadline" }
                    check(nodes.size < 256 && depth <= 32) { "Tree size/depth cap exceeded" }
                    check(node.windowId == captured.windowId && node.packageName?.toString() == PACKAGE) {
                        "Foreign package/window in settings tree"
                    }
                    check(node.actionList.size <= 32) { "Action cap exceeded" }
                    val index = nodes.size
                    nodes.add(AccessibilityNodeInfo.obtain(node)); parents.add(parent)
                    val item = JSONObject().put("index", index).put("parent", parent).put("depth", depth)
                        .put("text", text(node.text)).put("description", text(node.contentDescription))
                        .put("resource", text(node.viewIdResourceName)).put("class", text(node.className))
                        .put("visible", node.isVisibleToUser).put("enabled", node.isEnabled)
                        .put("accessibilityFocused", node.isAccessibilityFocused)
                        .put("checked", node.isChecked).put("selected", node.isSelected).put("checkable", node.isCheckable)
                        .put("editable", node.isEditable).put("scrollable", node.isScrollable)
                        .put("childCount", node.childCount).put("actions", JSONArray(node.actionList.map { it.id }))
                    bytes += item.toString().toByteArray(Charsets.UTF_8).size + 1
                    check(bytes <= 128 * 1024) { "Tree byte cap exceeded" }
                    items.put(item)
                    for (i in 0 until node.childCount) {
                        val child = node.getChild(i) ?: throw IncompleteScreen()
                        try { visit(child, depth + 1, index) } finally { child.recycle() }
                    }
                }
                var keep = false
                try {
                    visit(captured, 0, -1)
                    lastObserved?.put("complete", true)?.put("windowId", captured.windowId)
                        ?.put("nodes", items)?.put("nodeCount", nodes.size)?.put("polls", polls)
                        ?.put("incompletePolls", incompletePolls)
                    if (accept(nodes, parents)) {
                        keep = true
                        val queryCompletedElapsed = SystemClock.elapsedRealtime()
                        val queryCompletedUptime = SystemClock.uptimeMillis()
                        return Screen(nodes, parents, JSONObject().put("complete", true)
                            .put("windowId", captured.windowId).put("nodes", items).put("nodeCount", nodes.size)
                            .put("treeBytes", bytes).put("polls", polls).put("incompletePolls", incompletePolls)
                            .put("navigationObservations", navigationObservations)
                            .put("queryElapsedMs", queryCompletedElapsed - start)
                            .put("queryCompletedElapsedRealtimeMs", queryCompletedElapsed)
                            .put("queryCompletedUptimeMs", queryCompletedUptime))
                    }
                } catch (_: IncompleteScreen) {
                    // A child can disappear while an accepted navigation replaces the page.
                    // Discard the ENTIRE snapshot, retain this failed read, and perform no action.
                    // The original deadline still bounds admission of one complete new page.
                    incompletePolls++
                    check(navigationObservations.length() < 128) { "Navigation observation cap exceeded" }
                    navigationObservations.put(JSONObject().put("poll", polls).put("visitedNodes", nodes.size)
                        .put("elapsedMs", SystemClock.elapsedRealtime() - start).put("complete", false))
                } finally {
                    captured.recycle()
                    if (!keep) nodes.forEach { it.recycle() }
                }
            }
            SystemClock.sleep(minOf(pollIntervalMs, (deadline - SystemClock.elapsedRealtime()).coerceAtLeast(0)))
        }
        error("Gboard application page marker missing within bound: $marker")
    }
}

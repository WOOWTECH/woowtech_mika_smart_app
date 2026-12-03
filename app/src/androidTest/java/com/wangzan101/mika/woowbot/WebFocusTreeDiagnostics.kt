package com.wangzan101.mika.woowbot

import android.app.UiAutomation
import android.graphics.Rect
import android.view.accessibility.AccessibilityNodeInfo
import org.json.JSONArray
import org.json.JSONObject

/** Diagnostic only, called after a timeout is irrevocably a failure. No activation/retry. */
internal object WebFocusTreeDiagnostics {
    fun afterFailure(automation: UiAutomation): JSONObject {
        val result = JSONObject().put("beforeCacheClear", tree(automation))
        // API 35 sometimes exposes the native probe but no visible editable node. Compare
        // cached/fresh queries without retroactively converting the timed-out case to pass.
        result.put("clearCacheAccepted", automation.clearCache())
        return result.put("afterCacheClear", tree(automation))
    }

    private fun tree(automation: UiAutomation): JSONArray {
        val result = JSONArray()
        fun visit(node: AccessibilityNodeInfo?, depth: Int) {
            if (node == null) return
            try {
                if (result.length() >= 100 || depth > 20) return
                val bounds = Rect().also(node::getBoundsInScreen)
                result.put(JSONObject().put("depth", depth).put("class", node.className)
                    .put("text", node.text?.take(100)).put("description", node.contentDescription?.take(100))
                    .put("hint", node.hintText?.take(100)).put("bounds", bounds.toShortString())
                    .put("visible", node.isVisibleToUser).put("editable", node.isEditable)
                    .put("inputFocused", node.isFocused).put("clickable", node.isClickable)
                    .put("enabled", node.isEnabled).put("children", node.childCount)
                    .put("actions", JSONArray(node.actionList.map { it.id })))
                for (i in 0 until node.childCount) visit(node.getChild(i), depth + 1)
            } finally {
                @Suppress("DEPRECATION")
                node.recycle()
            }
        }
        visit(automation.rootInActiveWindow, 0)
        return result
    }
}

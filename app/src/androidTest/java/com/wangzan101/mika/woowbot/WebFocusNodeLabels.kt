package com.wangzan101.mika.woowbot

import android.os.Build
import android.view.accessibility.AccessibilityNodeInfo

/** Test locator only. Read OS-provided labels, never infer labels from sibling text or DOM. */
internal object WebFocusNodeLabels {
    const val SUPPLEMENTAL_KEY = "androidx.view.accessibility.AccessibilityNodeInfoCompat.SUPPLEMENTAL_DESCRIPTION_KEY"

    fun supplemental(node: AccessibilityNodeInfo): CharSequence? =
        if (Build.VERSION.SDK_INT >= 36) node.supplementalDescription
        else node.extras.getCharSequence(SUPPLEMENTAL_KEY)

    internal fun ownLabel(node: AccessibilityNodeInfo, label: String): Boolean =
        listOf(node.text, node.contentDescription, node.hintText, supplemental(node))
            .any { it?.toString() == label }

    @Suppress("DEPRECATION")
    fun matches(node: AccessibilityNodeInfo, label: String): Boolean {
        if (ownLabel(node, label)) return true
        // A single explicit label relationship is enough for our fixed HTML fixture.
        // Do not traverse parents/siblings or recursively follow potentially cyclic labels.
        val linked = node.labeledBy ?: return false
        return try { ownLabel(linked, label) } finally { linked.recycle() }
    }
}

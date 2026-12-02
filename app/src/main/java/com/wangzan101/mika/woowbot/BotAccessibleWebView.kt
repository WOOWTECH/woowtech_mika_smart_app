package com.wangzan101.mika.woowbot

import android.content.Context
import android.os.Build
import android.os.Bundle
import android.util.AttributeSet
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityNodeProvider
import android.webkit.WebView

/**
 * Editable activation compatibility for the API 36 / AOSP WebView build reproduced in CI.
 *
 * Chromium 133's default-action path can return without reaching Blink, while its focus
 * path works. Blink's native click action for a text field is itself a focus operation.
 * Keep the workaround version-bounded; do not infer that every API 36 provider is broken.
 * See docs-woowtech/woowtechbot/api36-accessible-webview.md for sources and CI limits.
 *
 * No WebView calls in the constructor: the owner must still set its isolated profile first.
 */
class BotAccessibleWebView @JvmOverloads constructor(
    context: Context,
    attrs: AttributeSet? = null,
    defStyleAttr: Int = android.R.attr.webViewStyle,
) : WebView(context, attrs, defStyleAttr) {
    private var wrappedProvider: BotEditableClickProvider? = null

    override fun getAccessibilityNodeProvider(): AccessibilityNodeProvider? {
        val provider = super.getAccessibilityNodeProvider() ?: return null
        val pkg = getCurrentWebViewPackage()
        if (!needsEditableClickRepair(Build.VERSION.SDK_INT, pkg?.packageName, pkg?.versionName)) {
            return provider
        }
        return wrappedProvider?.takeIf { it.delegate === provider }
            ?: BotEditableClickProvider(provider) {
                isAttachedToWindow && isShown && hasWindowFocus()
            }.also { wrappedProvider = it }
    }

    companion object {
        internal fun needsEditableClickRepair(api: Int, packageName: String?, version: String?) =
            api == 36 && packageName == "com.android.webview" && version == "133.0.6943.137"
    }
}

/** Delegates the complete public provider API; never replays clicks or retains virtual node IDs. */
internal class BotEditableClickProvider(
    val delegate: AccessibilityNodeProvider,
    private val hostReady: () -> Boolean,
) : AccessibilityNodeProvider() {
    override fun createAccessibilityNodeInfo(virtualViewId: Int): AccessibilityNodeInfo? =
        delegate.createAccessibilityNodeInfo(virtualViewId)

    override fun findAccessibilityNodeInfosByText(text: String, virtualViewId: Int): List<AccessibilityNodeInfo>? =
        delegate.findAccessibilityNodeInfosByText(text, virtualViewId)

    override fun findFocus(focus: Int): AccessibilityNodeInfo? = delegate.findFocus(focus)

    override fun addExtraDataToAccessibilityNodeInfo(
        virtualViewId: Int, info: AccessibilityNodeInfo, extraDataKey: String, arguments: Bundle?,
    ) = delegate.addExtraDataToAccessibilityNodeInfo(virtualViewId, info, extraDataKey, arguments)

    override fun performAction(virtualViewId: Int, action: Int, arguments: Bundle?): Boolean {
        if (action == AccessibilityNodeInfo.ACTION_CLICK && virtualViewId != HOST_VIEW_ID && hostReady()) {
            val node = delegate.createAccessibilityNodeInfo(virtualViewId)
            if (node != null) {
                try {
                    if (node.isEditable && node.isEnabled && node.isVisibleToUser &&
                        node.isFocusable && node.isClickable &&
                        node.actionList.any { it.id == AccessibilityNodeInfo.ACTION_CLICK }) {
                        // Chromium's Android focus path blurs an already focused field first.
                        // Do not end an IME composition or reset its selection on repeat activation.
                        if (node.isFocused) return true
                        if (node.actionList.any { it.id == AccessibilityNodeInfo.ACTION_FOCUS }) {
                            // The incoming action remains ACTION_CLICK. Implement its editable
                            // activation via one native focus operation, with no click before/after.
                            // False remains false; acceptance is not proof of eventual DOM focus.
                            return delegate.performAction(virtualViewId, AccessibilityNodeInfo.ACTION_FOCUS, null)
                        }
                    }
                } finally {
                    @Suppress("DEPRECATION")
                    node.recycle()
                }
            }
        }
        return delegate.performAction(virtualViewId, action, arguments)
    }
}

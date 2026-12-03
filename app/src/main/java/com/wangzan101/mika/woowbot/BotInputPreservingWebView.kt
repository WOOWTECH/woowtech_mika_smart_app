package com.wangzan101.mika.woowbot

import android.content.Context
import android.os.Build
import android.os.Bundle
import android.util.AttributeSet
import android.view.WindowInsets
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityNodeProvider
import android.view.inputmethod.InputMethodManager
import android.webkit.WebView

/**
 * Preserve input focus/composition when an already focused editable is activated again.
 *
 * CI reproduced a hidden IME staying hidden on API 35 / WebView 124, and unnecessary
 * blur/refocus on API 36 / WebView 133 and API 35 / snapshot 161. Blink's Android
 * focus action clears the focused element. Stock Google 124 with TalkBack 15 also ends
 * composition on repeat activation and fails to reopen the IME. Only reproduced builds
 * are intercepted.
 * First activation and every noneditable/other action still belong to the provider.
 *
 * Tradeoff: intercepted repeat clicks do not invoke the provider's default action or
 * dispatch a DOM click. Arbitrary editable click handlers and activation side effects
 * are not guaranteed preserved. This is a bounded input/composition compatibility fix,
 * not a general replacement for HTML activation. See the linked source/CI report.
 *
 * No WebView calls in construction: the host can still select its isolated profile first.
 */
class BotInputPreservingWebView @JvmOverloads constructor(
    context: Context,
    attrs: AttributeSet? = null,
    defStyleAttr: Int = android.R.attr.webViewStyle,
) : WebView(context, attrs, defStyleAttr) {
    private var wrappedProvider: BotRepeatedEditableClickProvider? = null

    override fun getAccessibilityNodeProvider(): AccessibilityNodeProvider? {
        val provider = super.getAccessibilityNodeProvider() ?: return null
        val pkg = getCurrentWebViewPackage()
        if (!needsRepeatedClickRepair(Build.VERSION.SDK_INT, pkg?.packageName, pkg?.versionName)) return provider
        return wrappedProvider?.takeIf { it.delegate === provider }
            ?: BotRepeatedEditableClickProvider(
                provider,
                hostReady = { isAttachedToWindow && isShown && hasWindowFocus() && hasFocus() },
                imeVisible = { rootWindowInsets?.isVisible(WindowInsets.Type.ime()) == true },
                showIme = { context.getSystemService(InputMethodManager::class.java)?.showSoftInput(this, 0) == true },
            ).also { wrappedProvider = it }
    }

    companion object {
        internal fun needsRepeatedClickRepair(api: Int, packageName: String?, version: String?): Boolean =
            (packageName == "com.android.webview" &&
                ((api == 35 && version in setOf("124.0.6367.219", "161.0.8199.0")) ||
                    (api == 36 && version == "133.0.6943.137"))) ||
                (packageName == "com.google.android.webview" && api == 35 && version == "124.0.6367.219")
    }
}

/** No stored virtual IDs, click replay, ACTION_FOCUS, restartInput, or JavaScript activation. */
internal class BotRepeatedEditableClickProvider(
    val delegate: AccessibilityNodeProvider,
    private val hostReady: () -> Boolean,
    private val imeVisible: () -> Boolean,
    private val showIme: () -> Boolean,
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
                    if (node.isEditable && node.isFocused && node.isEnabled && node.isVisibleToUser &&
                        node.isFocusable && node.isClickable &&
                        node.actionList.any { it.id == AccessibilityNodeInfo.ACTION_CLICK }) {
                        // Input focus, not accessibility focus. Re-focusing can end composition.
                        // Native acceptance is not proof of actual IME window visibility;
                        // instrumentation separately asserts WindowInsets and DOM state.
                        return imeVisible() || showIme()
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

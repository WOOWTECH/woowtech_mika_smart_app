package com.wangzan101.mika.woowbot

import android.graphics.Color
import android.os.Looper
import android.view.View
import android.view.ViewGroup
import android.webkit.WebChromeClient
import android.widget.FrameLayout

/** Presentation only. All methods must be called on the main thread. See fullscreen-candidate.md. */
internal class BotWebFullscreen(
    private val root: ViewGroup,
    private val eligible: (owner: Any) -> Boolean,
) {
    private data class Showing(
        val owner: Any,
        val overlay: FrameLayout,
        val callback: WebChromeClient.CustomViewCallback,
    )

    private var showing: Showing? = null
    private var closed = false
    private var rejecting = false

    fun onShowCustomView(owner: Any, view: View, callback: WebChromeClient.CustomViewCallback) {
        requireMainThread()
        // A duplicate delivery of the active callback cannot be rejected without also ending the active request.
        if (showing?.callback === callback) return
        if (closed || showing != null || view.parent != null || !runCatching { eligible(owner) }.getOrDefault(false)) {
            // A rejected callback can synchronously cause the WebChromeClient to hide.
            val wasRejecting = rejecting
            rejecting = true
            try { callback.onCustomViewHidden() } finally { rejecting = wasRejecting }
            return
        }
        val overlay = FrameLayout(root.context).apply {
            setBackgroundColor(Color.BLACK)
            isFocusable = true
            isFocusableInTouchMode = true
            addView(view, FrameLayout.LayoutParams(-1, -1, android.view.Gravity.CENTER))
        }
        val request = Showing(owner, overlay, callback)
        showing = request
        try {
            root.addView(overlay, ViewGroup.LayoutParams(-1, -1))
            overlay.requestFocus()
        } catch (failure: RuntimeException) {
            // A host that can no longer attach must still complete WebView's request.
            if (showing === request) finish(request)
        }
    }

    fun onHideCustomView(owner: Any) {
        requireMainThread()
        if (rejecting) return
        showing?.takeIf { it.owner === owner }?.let(::finish)
    }

    /** Returns true only when Back was consumed by fullscreen. */
    fun onBack(): Boolean {
        requireMainThread()
        val request = showing ?: return false
        finish(request)
        return true
    }

    /** Call before an owner is hidden, parked, navigated, replaced or destroyed. */
    fun invalidate(owner: Any) = onHideCustomView(owner)

    /** Call on pause and destruction, including activity recreation. A closed instance is never reusable. */
    fun close() {
        requireMainThread()
        closed = true
        showing?.let(::finish)
    }

    private fun finish(request: Showing) {
        if (showing !== request) return
        // Clear state before calling WebView: it may synchronously reenter onHideCustomView.
        showing = null
        (request.overlay.parent as? ViewGroup)?.removeView(request.overlay)
        request.overlay.removeAllViews()
        request.callback.onCustomViewHidden()
    }

    private fun requireMainThread() {
        check(Looper.myLooper() == Looper.getMainLooper()) { "Fullscreen must run on the main thread" }
    }
}

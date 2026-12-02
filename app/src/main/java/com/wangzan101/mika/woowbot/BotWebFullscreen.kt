package com.wangzan101.mika.woowbot

import android.graphics.Color
import android.os.Looper
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.webkit.WebChromeClient
import android.webkit.WebView
import android.widget.FrameLayout
import java.util.WeakHashMap

/** Main-thread fullscreen presentation, scoped to the WebView which issued each callback. */
internal class BotWebFullscreen(private val root: ViewGroup) {
    private data class Showing(val owner: WebView, val overlay: FrameLayout, val callback: WebChromeClient.CustomViewCallback)
    // A locally completed request must receive its hide before that WebView can show another request.
    // If another show is rejected in the meantime, hide callbacks are ambiguous for that WebView forever.
    private enum class Retired { AWAITING_HIDE, AMBIGUOUS }
    private val retired = WeakHashMap<WebView, Retired>()
    private var showing: Showing? = null
    private var rejecting = false
    private var closed = false

    fun show(owner: WebView, view: View, callback: WebChromeClient.CustomViewCallback, eligible: Boolean) {
        mainThread()
        if (showing?.callback === callback) return
        if (closed || !eligible || showing != null || view.parent != null || retired.containsKey(owner)) {
            // A rejected request may itself produce an unidentifiable delayed hide. Never let it
            // cancel another request belonging to this same WebView, including an active request.
            retired[owner] = Retired.AMBIGUOUS
            showing?.takeIf { it.owner === owner }?.let { finish(it, local = false) }
            val alreadyRejecting = rejecting
            rejecting = true
            try { callback.onCustomViewHidden() } finally { rejecting = alreadyRejecting }
            return
        }
        val overlay = FrameLayout(root.context).apply {
            tag = OVERLAY_TAG
            setBackgroundColor(Color.BLACK)
            isFocusable = true
            isFocusableInTouchMode = true
            addView(view, FrameLayout.LayoutParams(-1, -1, Gravity.CENTER))
        }
        val request = Showing(owner, overlay, callback)
        showing = request
        try {
            root.addView(overlay, ViewGroup.LayoutParams(-1, -1))
            overlay.requestFocus()
        } catch (_: RuntimeException) {
            if (showing === request) finish(request, local = true)
        }
    }

    fun hide(owner: WebView) {
        mainThread()
        if (rejecting) return
        when (retired[owner]) {
            Retired.AWAITING_HIDE -> { retired.remove(owner); return }
            Retired.AMBIGUOUS -> return
            null -> Unit
        }
        showing?.takeIf { it.owner === owner }?.let { finish(it, local = false) }
    }

    fun back(): Boolean {
        mainThread()
        val request = showing ?: return false
        finish(request, local = true)
        return true
    }

    fun invalidate(owner: WebView) {
        mainThread()
        showing?.takeIf { it.owner === owner }?.let { finish(it, local = true) }
    }

    fun close() {
        mainThread()
        closed = true
        showing?.let { finish(it, local = true) }
    }

    private fun finish(request: Showing, local: Boolean) {
        if (showing !== request) return
        showing = null
        if (local && retired[request.owner] != Retired.AMBIGUOUS) retired[request.owner] = Retired.AWAITING_HIDE
        (request.overlay.parent as? ViewGroup)?.removeView(request.overlay)
        request.overlay.removeAllViews()
        request.callback.onCustomViewHidden()
    }

    private fun mainThread() = check(Looper.myLooper() == Looper.getMainLooper())

    companion object { const val OVERLAY_TAG = "bot-web-fullscreen-overlay" }
}

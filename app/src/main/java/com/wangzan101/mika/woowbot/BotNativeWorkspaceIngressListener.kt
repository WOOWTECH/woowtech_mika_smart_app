package com.wangzan101.mika.woowbot

import android.net.Uri
import android.webkit.WebView
import androidx.webkit.JavaScriptReplyProxy
import androidx.webkit.WebMessageCompat
import androidx.webkit.WebViewCompat

/**
 * Unregistered candidate. The owner must establish the proxy belongs to the intended
 * document before constructing this listener, and retire ingress before replacement.
 * Neither first-message binding nor a JavaScript claim establishes that provenance.
 */
internal class BotNativeWorkspaceIngressListener(
    private val source: BotNativeWorkspaceIngressCandidate.Source,
    private val proxy: JavaScriptReplyProxy,
    private val ingress: BotNativeWorkspaceIngressCandidate,
) : WebViewCompat.WebMessageListener {
    init { require(source.view is WebView && ingress.isBoundTo(source)) }

    override fun onPostMessage(view: WebView, message: WebMessageCompat, sourceOrigin: Uri,
        isMainFrame: Boolean, replyProxy: JavaScriptReplyProxy) {
        // Check platform metadata before reading the payload. The fixed generation is
        // valid only under the owner's independent proxy-binding and retirement contract.
        if (view !== source.view || sourceOrigin.toString() != source.origin || !isMainFrame || replyProxy !== proxy) return
        ingress.accept(source) { message.data }
    }
}

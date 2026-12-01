package com.wangzan101.mika.woowbot

import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.webkit.WebView
import androidx.webkit.JavaScriptReplyProxy
import androidx.webkit.WebMessageCompat
import androidx.webkit.WebViewCompat
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.intOrNull

/** Unwired candidate. Install only after native session/profile verification; page claims are not proof. */
internal class BotNativeWorkspaceWebMessageCallback(
    private val boundView: WebView,
    private val gate: BotNativeWorkspaceGate,
    private val context: String,
    private val generation: Long,
    private val currentGeneration: () -> Long,
    private val selected: () -> BotNativeWorkspaceGate.Binding?,
    /** Must schedule work off the WebView thread; returns cancellation for that work. */
    private val dispatch: (JsonObject, (String) -> Unit) -> (() -> Unit),
) : WebViewCompat.WebMessageListener {
    override fun onPostMessage(view: WebView, message: WebMessageCompat, sourceOrigin: Uri,
        isMainFrame: Boolean, replyProxy: JavaScriptReplyProxy) {
        val source = sourceOrigin.toString()
        val binding = selected() ?: return
        if (view !== boundView || generation != currentGeneration() ||
            !gate.isTrusted(view, source, isMainFrame, binding, context)) return
        // The platform has already materialized this message; this bounds subsequent parsing.
        val data = runCatching { message.data }.getOrNull() ?: return
        if (data.toByteArray(Charsets.UTF_8).size > MAX_MESSAGE_BYTES) return
        val envelope = runCatching { Json.parseToJsonElement(data) as JsonObject }.getOrNull() ?: return
        val version = envelope["v"] as? JsonPrimitive ?: return
        val idValue = envelope["id"] as? JsonPrimitive ?: return
        val opValue = envelope["op"] as? JsonPrimitive ?: return
        if (version.isString || version.intOrNull != 1 || !idValue.isString || !opValue.isString) return
        val id = idValue.content; val op = opValue.content
        if (!ID.matches(id) || !OP.matches(op)) return
        val contextValue = envelope["context"]
        if (op == "hello") {
            if (contextValue != null) return
        } else {
            val primitive = contextValue as? JsonPrimitive ?: return
            if (!primitive.isString || primitive.content != context) return
        }
        val cancelled = AtomicBoolean(false)
        val cancelAction = AtomicReference<(() -> Unit)?>(null)
        val cancellationDelivered = AtomicBoolean(false)
        fun cancelOnce() {
            val action = cancelAction.get()
            if (action != null && cancellationDelivered.compareAndSet(false, true)) action()
        }
        if (!gate.register(view, source, isMainFrame, binding, context, id) {
                cancelled.set(true); cancelOnce()
            }) return
        try {
            val cancel = dispatch(envelope) { response ->
                // Never allow a background callback to reply to a different document or selection.
                Handler(Looper.getMainLooper()).post {
                    val current = selected()
                    if (!cancelled.get() && generation == currentGeneration() && current != null &&
                        response.toByteArray(Charsets.UTF_8).size <= MAX_MESSAGE_BYTES) {
                        gate.deliver(view, source, isMainFrame, current, context, id) { replyProxy.postMessage(response) }
                    }
                }
            }
            cancelAction.set(cancel)
            if (cancelled.get()) cancelOnce()
        } catch (_: Exception) {
            gate.cancel(view, source, isMainFrame, binding, context, id)
        }
    }
    companion object {
        private const val MAX_MESSAGE_BYTES = 2 * 1024 * 1024
        private val ID = Regex("[A-Za-z0-9_-]{1,64}")
        private val OP = Regex("[a-z.]{1,32}")
    }
}

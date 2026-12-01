package com.wangzan101.mika.woowbot

import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.webkit.WebView
import androidx.webkit.JavaScriptReplyProxy
import androidx.webkit.WebMessageCompat
import androidx.webkit.WebViewCompat
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.Executor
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
    /** Suppliers are also read on the worker; lifecycle must invalidate the gate before changing them. */
    private val currentGeneration: () -> Long,
    private val selected: () -> BotNativeWorkspaceGate.Binding?,
    /** Must enqueue promptly and run tasks off the WebView thread. */
    private val executor: Executor,
    /** Must construct a side-effect-free, promptly returned operation. */
    private val prepare: (JsonObject) -> BotNativeWorkspacePreparedOperation,
) : WebViewCompat.WebMessageListener {
    override fun onPostMessage(view: WebView, message: WebMessageCompat, sourceOrigin: Uri,
        isMainFrame: Boolean, replyProxy: JavaScriptReplyProxy) {
        val source = sourceOrigin.toString()
        val binding = selected() ?: return
        if (view !== boundView || generation != currentGeneration() ||
            !gate.isTrusted(view, source, isMainFrame, binding, context)) return
        // The platform has already materialized this message; this bounds subsequent parsing.
        val data = runCatching { message.data }.getOrNull() ?: return
        if (data.toByteArray(Charsets.UTF_8).size > MAX_INPUT_BYTES) return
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
        // No work, resource or asynchronous callback may be created by prepare.
        val prepared = if (op == "cancel") null else runCatching { prepare(envelope) }.getOrNull()
        val cancelled = AtomicBoolean(false)
        val settled = AtomicBoolean(false)
        val cancellationDelivered = AtomicBoolean(false)
        fun cancelOnce() {
            if (prepared != null && cancellationDelivered.compareAndSet(false, true)) prepared.cancel()
        }
        fun error(code: String) = "{\"v\":1,\"id\":\"$id\",\"context\":\"$context\",\"ok\":false,\"error\":{\"code\":\"$code\",\"retryable\":false}}"
        val control = op in CONTROL_OPS
        val registration = gate.registerResult(view, source, isMainFrame, binding, context, id, control,
            cancellable = !control && op != "hello", cancelControl = op == "cancel") { cancellingTicket ->
            cancelled.set(true)
            runCatching { cancelOnce() }
            if (settled.compareAndSet(false, true)) Handler(Looper.getMainLooper()).post {
                val current = selected()
                if (generation == currentGeneration() && current != null) {
                    gate.deliverCancellation(view, source, isMainFrame, current, context, cancellingTicket) {
                        replyProxy.postMessage(error("CANCELLED"))
                    }
                }
            }
        }
        val ticket = when (registration) {
            is BotNativeWorkspaceGate.Registration.Accepted -> registration.ticket
            BotNativeWorkspaceGate.Registration.Duplicate -> return // An error with this ID could settle an earlier call.
            BotNativeWorkspaceGate.Registration.Unavailable -> {
                // The listener is on the WebView thread. Do not queue an unowned BUSY reply
                // which could arrive after the caller has reused this ID.
                val current = selected()
                if (generation == currentGeneration() && current != null)
                    gate.rejectBusy(view, source, isMainFrame, current, context, id) { replyProxy.postMessage(error("BUSY")) }
                return
            }
        }
        fun finish(response: String) {
            Handler(Looper.getMainLooper()).post {
                val current = selected()
                if (generation == currentGeneration() && current != null && !cancelled.get()) {
                    gate.deliver(view, source, isMainFrame, current, context, ticket) {
                        if (settled.compareAndSet(false, true)) {
                            val safe = if (response.toByteArray(Charsets.UTF_8).size <= MAX_OUTPUT_BYTES) response else error("TOO_LARGE")
                            try { replyProxy.postMessage(safe) } catch (error: Exception) {
                                settled.set(false)
                                throw error
                            }
                        }
                    }
                }
            }
        }
        if (op == "cancel") {
            val cancelledRequest = BotNativeWorkspaceCancel.apply(gate, view, source, isMainFrame, binding, context, envelope["args"] as? JsonObject)
            val response = if (cancelledRequest == null) error("INVALID_REQUEST")
                else "{\"v\":1,\"id\":\"$id\",\"context\":\"$context\",\"ok\":true,\"result\":{\"cancelled\":$cancelledRequest}}"
            // WebMessageListener runs on the main thread. Retire this control immediately so a
            // burst of adapter cleanup messages can reuse the reserved cancellation slot.
            val current = selected()
            if (generation == currentGeneration() && current != null) {
                gate.deliver(view, source, isMainFrame, current, context, ticket) {
                    if (settled.compareAndSet(false, true)) replyProxy.postMessage(response)
                }
            }
            return
        }
        if (prepared == null) { finish(error("NETWORK_FAILURE")); return }
        try {
            executor.execute {
                try {
                    val current = selected()
                    if (generation == currentGeneration() && current != null) {
                        gate.startIfActive(view, source, isMainFrame, current, context, ticket) {
                            prepared.start(::finish)
                        }
                    }
                } catch (_: Exception) {
                    runCatching { cancelOnce() }
                    finish(error("NETWORK_FAILURE"))
                }
            }
        } catch (_: Exception) {
            runCatching { cancelOnce() }
            finish(error("NETWORK_FAILURE"))
        }
    }
    companion object {
        private const val MAX_INPUT_BYTES = 2 * 1024 * 1024
        // 2 MiB of raw response bytes encoded as base64, plus bounded metadata/envelope.
        internal const val MAX_OUTPUT_BYTES = 4 * ((2 * 1024 * 1024 + 2) / 3) + 16 * 1024
        private val CONTROL_OPS = setOf("cancel", "events.close", "transfer.cancel", "logout")
        private val ID = Regex("[A-Za-z0-9_-]{1,64}")
        private val OP = Regex("[a-z.]{1,32}")
    }
}

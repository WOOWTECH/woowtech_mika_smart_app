package com.wangzan101.mika.woowbot

import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.webkit.WebView
import androidx.webkit.JavaScriptReplyProxy
import androidx.webkit.WebMessageCompat
import androidx.webkit.WebViewCompat
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.Executor
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.intOrNull

/** markEnded is called under the gate lock and must be prompt; cleanup runs outside it. */
internal interface BotNativeWorkspaceSessionRetirement {
    fun markEnded()
    fun invalidateBoundContexts()
    /** Must run a non-blocking reply only while this native session remains active. */
    fun runIfActive(block: () -> Unit): Boolean
}

/** Cancellation may win while prepare is producing the handle; never call it under this lock. */
private class WorkspacePreparedHolder {
    private val lock = Any()
    private var cancelled = false
    private var prepared: BotNativeWorkspacePreparedOperation? = null
    fun install(operation: BotNativeWorkspacePreparedOperation): Boolean {
        val accepted = synchronized(lock) {
            if (cancelled) false else { check(prepared == null); prepared = operation; true }
        }
        if (!accepted) runCatching { operation.cancel() }
        return accepted
    }
    fun cancel() {
        val operation = synchronized(lock) {
            if (cancelled) null else { cancelled = true; prepared.also { prepared = null } }
        }
        if (operation != null) runCatching { operation.cancel() }
    }
}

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
    private val retirement: BotNativeWorkspaceSessionRetirement? = null,
    /** Used only to recheck the native selection for a retired document's final reply. */
    private val terminalSelected: () -> BotNativeWorkspaceGate.Binding? = selected,
    /** Must be side-effect-free; hello/control preparation also has to return promptly. */
    private val prepare: (JsonObject) -> BotNativeWorkspacePreparedOperation,
) : WebViewCompat.WebMessageListener {
    private val localPreparations = AtomicInteger()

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
        val control = op in CONTROL_OPS
        // Preserve the existing control and hello paths; ordinary preparation happens after admission.
        val preparedControl = if (op != "cancel" && (control || op == "hello")) runCatching { prepare(envelope) }.getOrNull() else null
        val holder = WorkspacePreparedHolder()
        if (preparedControl != null) holder.install(preparedControl)
        val cancelled = AtomicBoolean(false)
        val settled = AtomicBoolean(false)
        fun cancelOnce() = holder.cancel()
        fun error(code: String) = "{\"v\":1,\"id\":\"$id\",\"context\":\"$context\",\"ok\":false,\"error\":{\"code\":\"$code\",\"retryable\":false}}"
        fun upstreamUnauthorized() = "{\"v\":1,\"id\":\"$id\",\"context\":\"$context\",\"ok\":false,\"error\":{\"code\":\"SESSION_ENDED\",\"retryable\":false,\"httpStatus\":401}}"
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
                        // A different context can revoke the shared native session after the
                        // outer selection check but before this gate acquired its lock.
                        fun replyWhileActive() {
                            if (generation == currentGeneration() && selected() == current && settled.compareAndSet(false, true)) {
                                val safe = if (response.toByteArray(Charsets.UTF_8).size <= MAX_OUTPUT_BYTES) response else error("TOO_LARGE")
                                try { replyProxy.postMessage(safe) } catch (error: Exception) {
                                    settled.set(false)
                                    throw error
                                }
                            }
                        }
                        if (retirement == null) replyWhileActive() else retirement.runIfActive { replyWhileActive() }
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
        if ((control || op == "hello") && preparedControl == null) { finish(error("NETWORK_FAILURE")); return }
        fun upstreamSessionEnded() {
            val current = selected() ?: return
            if (generation != currentGeneration()) return
            val accepted = gate.retireOnSessionEnded(view, source, isMainFrame, current, context, ticket) {
                checkNotNull(retirement).markEnded()
            }
            if (accepted) {
                retirement?.invalidateBoundContexts()
                Handler(Looper.getMainLooper()).post {
                    val terminalBinding = terminalSelected()
                    if (generation == currentGeneration() && terminalBinding != null) {
                        gate.deliverSessionEnded(view, source, isMainFrame, terminalBinding, context, ticket) {
                            if (settled.compareAndSet(false, true)) {
                                try { replyProxy.postMessage(upstreamUnauthorized()) } catch (error: Exception) {
                                    settled.set(false); throw error
                                }
                            }
                        }
                    }
                }
            }
        }
        val needsPreparation = !control && op != "hello"
        if (needsPreparation && !reservePreparation()) { finish(error("BUSY")); return }
        val released = AtomicBoolean(false)
        fun releasePreparation() {
            if (needsPreparation && released.compareAndSet(false, true)) {
                localPreparations.decrementAndGet(); globalPreparations.decrementAndGet()
            }
        }
        try {
            executor.execute {
                try {
                    var current = selected()
                    val operation = if (needsPreparation) {
                        if (current == null || generation != currentGeneration() ||
                            !gate.mayPrepare(view, source, isMainFrame, current, context, ticket)) return@execute
                        // prepare remains side-effect-free; it may finish after cancellation.
                        val prepared = prepare(envelope)
                        if (!holder.install(prepared)) return@execute
                        prepared
                    } else preparedControl ?: return@execute
                    current = selected()
                    if (generation == currentGeneration() && current != null) {
                        val rejected = operation as? BotNativeWorkspacePreparedRejection
                        val started = try {
                            gate.startIfActive(view, source, isMainFrame, current, context, ticket) {
                                if (rejected == null) operation.start(::finish, ::upstreamSessionEnded)
                            }
                        } finally { operation.afterStart() }
                        // A synchronous validation error cannot re-enter the gate from start.
                        if (started && rejected != null) finish(rejected.response)
                    }
                } catch (_: Exception) {
                    runCatching { cancelOnce() }
                    finish(error("NETWORK_FAILURE"))
                } catch (_: StackOverflowError) {
                    runCatching { cancelOnce() }
                    finish(error("NETWORK_FAILURE"))
                } finally { releasePreparation() }
            }
        } catch (_: Exception) {
            releasePreparation()
            runCatching { cancelOnce() }
            finish(error("NETWORK_FAILURE"))
        }
    }
    private fun reservePreparation(): Boolean {
        if (!reserve(localPreparations, MAX_LOCAL_PREPARATIONS)) return false
        if (reserve(globalPreparations, MAX_GLOBAL_PREPARATIONS)) return true
        localPreparations.decrementAndGet()
        return false
    }
    companion object {
        // Permits survive cancellation until their queued/running runnable exits.
        private const val MAX_LOCAL_PREPARATIONS = 8
        private const val MAX_GLOBAL_PREPARATIONS = 64
        private val globalPreparations = AtomicInteger()
        private fun reserve(counter: AtomicInteger, limit: Int): Boolean {
            while (true) {
                val value = counter.get()
                if (value >= limit) return false
                if (counter.compareAndSet(value, value + 1)) return true
            }
        }
        private const val MAX_INPUT_BYTES = 2 * 1024 * 1024
        // 2 MiB of raw response bytes encoded as base64, plus bounded metadata/envelope.
        internal const val MAX_OUTPUT_BYTES = 4 * ((2 * 1024 * 1024 + 2) / 3) + 16 * 1024
        private val CONTROL_OPS = setOf("cancel", "events.close", "transfer.cancel", "logout")
        private val ID = Regex("[A-Za-z0-9_-]{1,64}")
        private val OP = Regex("[a-z.]{1,32}")
    }
}

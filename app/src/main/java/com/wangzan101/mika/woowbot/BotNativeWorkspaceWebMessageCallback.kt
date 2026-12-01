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
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CompletionStage
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.intOrNull

/** markEnded is called under the gate lock and must be prompt; cleanup runs outside it. */
internal interface BotNativeWorkspaceSessionRetirement {
    fun markEnded()
    fun invalidateBoundContexts()
    fun invalidateBoundContextsAsync(): CompletionStage<Void> {
        invalidateBoundContexts()
        return CompletableFuture.completedFuture(null)
    }
    fun invalidateBoundContextsAsync(initiatingGate: BotNativeWorkspaceGate): CompletionStage<Void> = invalidateBoundContextsAsync()
    fun afterSessionTerminal(initiatingGate: BotNativeWorkspaceGate) {}
    /** Must promptly record or surface failure without throwing. */
    fun onCancellationFailure(failure: Throwable)
    /** Must promptly record failure without throwing. */
    fun onTerminalScheduleFailure()
    /** Must run a non-blocking reply only while this native session remains active. */
    fun runIfActive(block: () -> Unit): Boolean
}

/** Tracks cancellation through an in-flight preparation and its late-produced handle. */
private class WorkspacePreparedHolder {
    private val lock = Any()
    private val completion = CompletableFuture<Void>()
    private var cancelled = false
    private var preparing = false
    private var cancelRunning = false
    private var failure: Throwable? = null
    private var prepared: BotNativeWorkspacePreparedOperation? = null

    /** A queued task which loses this race cannot create a handle later. */
    fun beginPreparation(): Boolean = synchronized(lock) {
        if (cancelled) false else { check(!preparing); preparing = true; true }
    }

    fun install(operation: BotNativeWorkspacePreparedOperation): Boolean {
        val accepted = synchronized(lock) {
            if (cancelled) { cancelRunning = true; false }
            else { check(prepared == null); prepared = operation; true }
        }
        if (!accepted) cancelOperation(operation)
        return accepted
    }
    fun cancel() {
        val operation = synchronized(lock) {
            if (cancelled) null else {
                cancelled = true
                prepared.also { prepared = null; if (it != null) cancelRunning = true }
            }
        }
        if (operation != null) cancelOperation(operation) else completeIfReady()
    }
    fun deliveryAccepted() {
        val aware = synchronized(lock) { prepared as? BotNativeWorkspaceDeliveryAware }
        aware?.deliveryAccepted()
    }
    fun deliveryLost() {
        val aware = synchronized(lock) { prepared is BotNativeWorkspaceDeliveryAware }
        if (aware) cancel()
    }
    fun cleanupUnauthorized(): CompletionStage<Void> {
        val needsCleanup = synchronized(lock) { prepared is BotNativeWorkspaceUnauthorizedCleanup }
        if (!needsCleanup) return CompletableFuture.completedFuture(null)
        cancel()
        return cleanup()
    }
    fun preparationFinished() { synchronized(lock) { preparing = false }; completeIfReady() }
    fun cleanup(): CompletionStage<Void> = completion

    private fun cancelOperation(operation: BotNativeWorkspacePreparedOperation) {
        try {
            operation.cancelAsync().whenComplete { _, error ->
                synchronized(lock) { cancelRunning = false; if (error != null && failure == null) failure = error }
                completeIfReady()
            }
        } catch (error: Throwable) {
            synchronized(lock) { cancelRunning = false; if (failure == null) failure = error }
            completeIfReady()
            throw error
        }
    }
    private fun completeIfReady() {
        var done = false; var error: Throwable? = null
        synchronized(lock) {
            if (cancelled && !preparing && !cancelRunning && !completion.isDone) { done = true; error = failure }
        }
        if (done) { if (error == null) completion.complete(null) else completion.completeExceptionally(error) }
    }
}

/** Never invoke terminal callbacks under the gate, even for synchronous start callbacks. */
private class WorkspaceStartCallbackBarrier {
    private val lock = Any()
    private var released = false
    private var received = false
    private var pending: (() -> Unit)? = null
    fun submit(action: () -> Unit) {
        val run = synchronized(lock) {
            if (received) false else { received = true; if (!released) pending = action; released }
        }
        if (run) action()
    }
    fun release() {
        val action = synchronized(lock) { released = true; pending.also { pending = null } }
        action?.invoke()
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
    /** Only for a gate and lifecycle sharing the same native owner monitor. */
    private val startGuard: () -> Boolean = { true },
    /** Test-only scheduling hook; runs outside the gate after preparation. */
    private val beforeGateStartForTest: () -> Unit = {},
    /** Stop this document's native ingress if a required terminal reply cannot be scheduled. */
    private val onReplyScheduleFailure: () -> Unit = {},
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
        onDecodedMessage(view, envelope, sourceOrigin, isMainFrame, replyProxy)
    }

    /** Decoded ingress handoff; reauthenticates native metadata and the shared lifecycle. */
    internal fun onDecodedMessage(view: WebView, envelope: JsonObject, sourceOrigin: Uri,
        isMainFrame: Boolean, replyProxy: JavaScriptReplyProxy) {
        val source = sourceOrigin.toString()
        val binding = selected() ?: return
        if (view !== boundView || generation != currentGeneration() ||
            !gate.isTrusted(view, source, isMainFrame, binding, context, startGuard)) return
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
        val needsPreparation = !control && op != "hello"
        val holder = WorkspacePreparedHolder()
        if (preparedControl != null) holder.install(preparedControl)
        val cancelled = AtomicBoolean(false)
        val settled = AtomicBoolean(false)
        fun cancelOnce() = holder.cancel()
        fun error(code: String) = "{\"v\":1,\"id\":\"$id\",\"context\":\"$context\",\"ok\":false,\"error\":{\"code\":\"$code\",\"retryable\":false}}"
        fun upstreamUnauthorized() = "{\"v\":1,\"id\":\"$id\",\"context\":\"$context\",\"ok\":false,\"error\":{\"code\":\"SESSION_ENDED\",\"retryable\":false,\"httpStatus\":401}}"
        fun replyScheduleFailed() {
            retirement?.onTerminalScheduleFailure()
            runCatching { onReplyScheduleFailure() }.onFailure { retirement?.onCancellationFailure(it) }
            // Also fail closed for the legacy callback and if the ingress host could not retire.
            gate.invalidateIfCurrent(view, binding, context).whenComplete { _, failure ->
                if (failure != null) retirement?.onCancellationFailure(failure)
            }
        }
        val registration = gate.registerResult(view, source, isMainFrame, binding, context, id, control,
            cancellable = !control && op != "hello", cancelControl = op == "cancel", guard = startGuard, cleanup = holder::cleanup) { cancellingTicket ->
            cancelled.set(true)
            val cancelError = runCatching { cancelOnce() }.exceptionOrNull()
            holder.cleanup().whenComplete { _, cleanupFailure ->
                if (cleanupFailure != null) retirement?.onCancellationFailure(cleanupFailure)
                if (settled.compareAndSet(false, true)) {
                    val posted = runCatching { Handler(Looper.getMainLooper()).post {
                    val current = selected()
                    if (generation == currentGeneration() && current != null) {
                        var failed = false
                        gate.deliverCancellation(view, source, isMainFrame, current, context, cancellingTicket, guard = startGuard) {
                            try { replyProxy.postMessage(error(if (cleanupFailure == null) "CANCELLED" else "NETWORK_FAILURE")) }
                            catch (error: Exception) { failed = true; throw error }
                        }
                        if (failed) replyScheduleFailed()
                    }
                    } }.getOrDefault(false)
                    if (!posted) replyScheduleFailed()
                }
            }
            cancelError?.let { throw it }
        }
        val ticket = when (registration) {
            is BotNativeWorkspaceGate.Registration.Accepted -> registration.ticket
            BotNativeWorkspaceGate.Registration.Duplicate -> return // An error with this ID could settle an earlier call.
            BotNativeWorkspaceGate.Registration.Unavailable -> {
                val target = if (op == "cancel") BotNativeWorkspaceCancel.requestId(envelope["args"] as? JsonObject) else null
                var busyReplyFailed = false
                if (target != null && gate.cancelWhenControlFull(view, source, isMainFrame, binding, context, id, target, startGuard) {
                    try { replyProxy.postMessage(error("BUSY")) } catch (_: Exception) { busyReplyFailed = true }
                }) { if (busyReplyFailed) replyScheduleFailed(); return }
                // The listener is on the WebView thread. Do not queue an unowned BUSY reply
                // which could arrive after the caller has reused this ID.
                val current = selected()
                if (generation == currentGeneration() && current != null)
                    gate.rejectBusy(view, source, isMainFrame, current, context, id, guard = startGuard) { replyProxy.postMessage(error("BUSY")) }
                return
            }
        }
        fun finish(response: String) {
            fun discardDelivery() {
                runCatching { holder.deliveryLost() }.onFailure { retirement?.onCancellationFailure(it) }
            }
            val posted = runCatching { Handler(Looper.getMainLooper()).post {
                var delivered = false
                try {
                    val current = selected()
                    if (generation == currentGeneration() && current != null && !cancelled.get()) {
                        gate.deliver(view, source, isMainFrame, current, context, ticket, guard = startGuard) {
                            fun replyWhileActive() {
                                if (generation == currentGeneration() && selected() == current && settled.compareAndSet(false, true)) {
                                    val fits = response.toByteArray(Charsets.UTF_8).size <= MAX_OUTPUT_BYTES
                                    val safe = if (fits) response else error("TOO_LARGE")
                                    try {
                                        replyProxy.postMessage(safe)
                                        if (fits) { holder.deliveryAccepted(); delivered = true }
                                    } catch (error: Exception) {
                                        settled.set(false)
                                        throw error
                                    }
                                }
                            }
                            if (retirement == null) replyWhileActive() else retirement.runIfActive { replyWhileActive() }
                        }
                    }
                } finally { if (!delivered) discardDelivery() }
            } }.getOrDefault(false)
            if (!posted) { retirement?.onTerminalScheduleFailure(); discardDelivery() }
        }
        if (op == "cancel") {
            val cancellation = BotNativeWorkspaceCancel.applyWithCompletion(gate, view, source, isMainFrame, binding, context, envelope["args"] as? JsonObject)
            fun deliverControl(response: String) {
                val current = selected()
                if (generation == currentGeneration() && current != null) {
                    var failed = false
                    gate.deliver(view, source, isMainFrame, current, context, ticket, guard = startGuard) {
                        if (settled.compareAndSet(false, true)) try { replyProxy.postMessage(response) }
                        catch (error: Exception) { failed = true; throw error }
                    }
                    if (failed) replyScheduleFailed()
                }
            }
            if (cancellation == null) deliverControl(error("INVALID_REQUEST"))
            else {
                val (didCancel, cleanup) = cancellation
                val future = cleanup.toCompletableFuture()
                if (future.isDone && !future.isCompletedExceptionally) {
                    deliverControl("{\"v\":1,\"id\":\"$id\",\"context\":\"$context\",\"ok\":true,\"result\":{\"cancelled\":$didCancel}}")
                } else cleanup.whenComplete { _, failure ->
                    if (failure != null) retirement?.onCancellationFailure(failure)
                    val response = if (failure != null) error("NETWORK_FAILURE") else
                        "{\"v\":1,\"id\":\"$id\",\"context\":\"$context\",\"ok\":true,\"result\":{\"cancelled\":$didCancel}}"
                    val posted = runCatching { Handler(Looper.getMainLooper()).post { deliverControl(response) } }.getOrDefault(false)
                    if (!posted) replyScheduleFailed()
                }
            }
            return
        }
        if ((control || op == "hello") && preparedControl == null) { finish(error("NETWORK_FAILURE")); return }
        fun upstreamSessionEnded() {
            val current = selected() ?: return
            if (generation != currentGeneration()) return
            // The gate records the initiator's cleanup in its retirement ledger before it
            // exposes the retired context, without cancelling the terminal reply ticket.
            val gateCleanup = gate.retireOnSessionEndedAsync(view, source, isMainFrame, current, context, ticket,
                initiatorCleanup = holder::cleanupUnauthorized) {
                checkNotNull(retirement).markEnded()
            } ?: return
            val contextCleanup = retirement?.invalidateBoundContextsAsync(gate) ?: CompletableFuture.completedFuture(null)
            CompletableFuture.allOf(gateCleanup.toCompletableFuture(), contextCleanup.toCompletableFuture()).whenComplete { _, failure ->
                if (failure != null) retirement?.onCancellationFailure(failure)
                val posted = runCatching { Handler(Looper.getMainLooper()).post {
                    try {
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
                    } finally { retirement?.afterSessionTerminal(gate) }
                } }.getOrDefault(false)
                if (!posted) {
                    retirement?.onTerminalScheduleFailure()
                    retirement?.afterSessionTerminal(gate)
                }
            }
        }
        if (needsPreparation && !reservePreparation()) { holder.preparationFinished(); finish(error("BUSY")); return }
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
                        if (!holder.beginPreparation()) return@execute
                        // prepare remains side-effect-free; it may finish after cancellation.
                        val prepared = prepare(envelope)
                        if (!holder.install(prepared)) return@execute
                        prepared
                    } else preparedControl ?: return@execute
                    (operation as? BotNativeWorkspaceTicketAware)?.bindTicket(ticket)
                    current = selected()
                    if (generation == currentGeneration() && current != null) {
                        val rejected = operation as? BotNativeWorkspacePreparedRejection
                        val callbacks = WorkspaceStartCallbackBarrier()
                        beforeGateStartForTest()
                        val started = try {
                            gate.startIfActive(view, source, isMainFrame, current, context, ticket, guard = startGuard) {
                                if (rejected == null) operation.start(
                                    { response -> callbacks.submit { finish(response) } },
                                    { callbacks.submit { upstreamSessionEnded() } })
                            }
                        } finally { try { operation.afterStart() } finally { callbacks.release() } }
                        // A synchronous validation error cannot re-enter the gate from start.
                        if (started && rejected != null) finish(rejected.response)
                    }
                } catch (_: Exception) {
                    runCatching { cancelOnce() }
                    finish(error("NETWORK_FAILURE"))
                } catch (_: StackOverflowError) {
                    runCatching { cancelOnce() }
                    finish(error("NETWORK_FAILURE"))
                } finally { holder.preparationFinished(); releasePreparation() }
            }
        } catch (_: Exception) {
            holder.preparationFinished(); releasePreparation()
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

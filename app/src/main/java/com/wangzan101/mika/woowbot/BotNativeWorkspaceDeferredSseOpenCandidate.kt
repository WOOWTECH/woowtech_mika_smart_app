package com.wangzan101.mika.woowbot

import okhttp3.OkHttpClient

/**
 * Unwired deferred SSE open experiment. This only protects the actual enqueue decision.
 * It does not implement wire delivery, 401 retirement or stream lifetime management.
 * The host must use the same cancellation object in the gate ticket's cancellation callback.
 */
internal class BotNativeWorkspaceDeferredSseOpenCandidate(
    private val verified: BotNativeWorkspaceVerifiedSession,
    private val gate: BotNativeWorkspaceGate,
    private val lifecycle: BotNativeWorkspaceLifecycleCandidate,
    private val identity: BotNativeWorkspaceLifecycleCandidate.Identity,
    private val context: String,
    private val currentGeneration: () -> Long,
    private val selected: () -> BotNativeWorkspaceGate.Binding?,
    client: OkHttpClient = OkHttpClient(),
) : java.io.Closeable {
    internal val events = BotNativeWorkspaceEvents(verified.binding.origin, verified.bearer, client)

    init {
        require(verified.ownsBoundary(gate, lifecycle, identity))
        require(identity.mainFrame && identity.origin == verified.binding.origin)
        require(gate.isTrusted(identity.view, identity.origin, true, verified.binding, context, lifecycle::allowsStartUnderBoundary))
    }

    /**
     * Execute on the queued worker, after the gate's initial startIfActive has succeeded.
     * Suppliers must be prompt, worker-safe and coordinated with the owner boundary. The
     * callback runs outside that boundary; it is not proof of document or wire delivery.
     */
    fun startQueued(ticket: BotNativeWorkspaceGate.Ticket, path: String, cursor: String?,
        cancellation: BotNativeWorkspaceEvents.Cancellation, complete: (Result<BotNativeWorkspaceEvents.Opened>) -> Unit): Boolean {
        val callbacks = CallbackBarrier(complete)
        val started = try {
            gate.startDeferredIfActive(identity.view, identity.origin, true, verified.binding, context, ticket,
                guard = { lifecycle.allowsStartUnderBoundary() && currentGeneration() == identity.generation && selected() == verified.binding }) {
                val failure = events.enqueueOpen(verified.verifiedPolicy, path, cursor, cancellation, callbacks::submit)
                if (failure != null) callbacks.submit(Result.failure(failure))
            }
        } finally { callbacks.release() }
        return started
    }

    override fun close() = events.close()

    /** Prevent synchronous failures and unexpected synchronous transport callbacks reentering the gate. */
    private class CallbackBarrier(private val complete: (Result<BotNativeWorkspaceEvents.Opened>) -> Unit) {
        private val lock = Any()
        private var released = false
        private var received = false
        private var pending: Result<BotNativeWorkspaceEvents.Opened>? = null
        fun submit(result: Result<BotNativeWorkspaceEvents.Opened>) {
            val run = synchronized(lock) {
                if (received) false else { received = true; if (!released) pending = result; released }
            }
            if (run) complete(result)
        }
        fun release() {
            val result = synchronized(lock) { released = true; pending.also { pending = null } }
            if (result != null) complete(result)
        }
    }
}

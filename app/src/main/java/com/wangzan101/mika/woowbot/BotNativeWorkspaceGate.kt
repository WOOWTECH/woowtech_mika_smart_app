package com.wangzan101.mika.woowbot

import java.util.UUID
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CompletionStage

/** Candidate document/session gate; callers must supply actual WebView callback metadata, never page claims. */
internal class BotNativeWorkspaceGate(private val lock: Any = Any()) {
    data class Binding(val serviceId: String, val profileId: String, val origin: String,
        val environmentId: String, val sessionId: String, val enabled: Boolean) {
        override fun toString(): String = "Binding(serviceId=$serviceId, origin=$origin, identity=[redacted])"
    }
    internal class Ticket internal constructor(val id: String, val control: Boolean, val cancelControl: Boolean,
        val cancellable: Boolean, val cancel: (Ticket) -> Unit, val cleanup: () -> CompletionStage<Void>,
        internal val ledger: CancellationLedger) {
        // Accessed only under lock; remains registered until the cancellation reply is delivered.
        var cancelling = false
        var started = false
        var deferredStarted = false
        var claimed = false
    }
    internal class CancellationLedger {
        val pending = LinkedHashSet<CompletableFuture<Void>>()
        var failure: Throwable? = null
    }
    internal sealed class Registration {
        class Accepted(val ticket: Ticket) : Registration()
        data object Duplicate : Registration()
        data object Unavailable : Registration()
    }
    private class State(val view: Any, val binding: Binding, val context: String) {
        val calls = linkedMapOf<String, Ticket>()
        val resources = mutableListOf<Ticket>()
        var primaryResource = false
        var transferResource = false
        val ledger = CancellationLedger()
    }
    private class Cancellation(val ticket: Ticket, val done: CompletableFuture<Void>)
    private class EndedNotice(val view: Any, val binding: Binding, val context: String, val ticket: Ticket)
    private class RetiredScope(val view: Any, val binding: Binding, val context: String, val completion: CompletionStage<Void>)
    internal fun sharesBoundary(boundary: Any): Boolean = lock === boundary
    private var state: State? = null
    private var endedNotice: EndedNotice? = null
    // Pending and failed retirements remain addressable by their exact document identity.
    // Successful ones need no tombstone: a repeated invalidation may safely complete.
    private val retiredScopes = LinkedHashMap<String, RetiredScope>()

    private fun rememberRetiredLocked(scope: State, completion: CompletionStage<Void>) {
        check(retiredScopes.size < MAX_TRACKED_DOCUMENTS)
        val retired = RetiredScope(scope.view, scope.binding, scope.context, completion)
        check(scope.context !in retiredScopes)
        retiredScopes[scope.context] = retired
        completion.whenComplete { _, failure ->
            if (failure == null) synchronized(lock) {
                if (retiredScopes[scope.context] === retired) retiredScopes.remove(scope.context)
            }
        }
    }

    private fun allRetirementsLocked(current: CompletionStage<Void>? = null): CompletionStage<Void> {
        val pending = retiredScopes.values.map { it.completion.toCompletableFuture() }.toMutableList()
        current?.let { pending.add(it.toCompletableFuture()) }
        return CompletableFuture.allOf(*pending.toTypedArray())
    }

    /** Session owners join only previous documents with their exact native binding. */
    internal fun retirementsForBinding(binding: Binding): CompletionStage<Void> = synchronized(lock) {
        val matching = retiredScopes.values.filter { it.binding == binding }.map { it.completion.toCompletableFuture() }
        CompletableFuture.allOf(*matching.toTypedArray())
    }

    /** Only call after native verification. Capacity exhaustion rejects without replacing the current document. */
    fun open(view: Any, binding: Binding): String {
        val origin = BotOrigin.parse(binding.origin).value
        require(origin == binding.origin && origin.startsWith("https://") && binding.enabled)
        require(binding.serviceId.isNotBlank() && binding.profileId.isNotBlank() && binding.environmentId.isNotBlank() && binding.sessionId.isNotBlank())
        val next = State(view, binding, UUID.randomUUID().toString())
        val cancelled = synchronized(lock) {
            val old = state
            // Reserve a slot for the next active document and, on replacement, the old one.
            check(retiredScopes.size + (if (old == null) 1 else 2) <= MAX_TRACKED_DOCUMENTS) {
                "retired document capacity exhausted"
            }
            check(next.context != old?.context && next.context !in retiredScopes) { "document context collision" }
            state = next; endedNotice = null
            val plans = old?.let { scope -> (scope.calls.values + scope.resources).filterNot { it.cancelling }.map(::cancellationLocked) }.orEmpty()
            if (old != null) rememberRetiredLocked(old, cancellationBarrierLocked(old.ledger))
            plans
        }
        cancelled.forEach(::cancelOutsideLock)
        return next.context
    }

    /** Invalidate before navigation, service switch, retirement, logout or WebView destruction. */
    fun invalidate(): CompletionStage<Void> {
        val (cancelled, barrier) = synchronized(lock) {
            val old = state; state = null; endedNotice = null
            val plans = old?.let { scope -> (scope.calls.values + scope.resources).filterNot { it.cancelling }.map(::cancellationLocked) }.orEmpty()
            val stage = old?.let { cancellationBarrierLocked(it.ledger).also { stage -> rememberRetiredLocked(it, stage) } }
            plans to allRetirementsLocked(stage)
        }
        cancelled.forEach(::cancelOutsideLock)
        return barrier
    }

    /** Retire only this document; an old callback must not retire a replacement context. */
    fun invalidateIfCurrent(view: Any, binding: Binding, context: String): CompletionStage<Void> {
        val (cancelled, barrier) = synchronized(lock) {
            val old = state
            if (old == null || old.view !== view || old.binding != binding || old.context != context) {
                val previous = retiredScopes[context]?.takeIf { it.view === view && it.binding == binding }
                emptyList<Cancellation>() to (previous?.completion ?: CompletableFuture<Void>().apply { complete(null) })
            }
            else {
                state = null
                val plans = (old.calls.values + old.resources).filterNot { it.cancelling }.map(::cancellationLocked)
                val stage = cancellationBarrierLocked(old.ledger)
                rememberRetiredLocked(old, stage)
                plans to stage
            }
        }
        cancelled.forEach(::cancelOutsideLock)
        return barrier
    }

    private fun matches(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding, context: String): Boolean {
        val active = state ?: return false
        val origin = runCatching { BotOrigin.parse(sourceOrigin).value }.getOrNull() ?: return false
        return mainFrame && active.view === view && active.context == context && selected.enabled &&
            active.binding == selected && active.binding.origin == origin
    }

    /** Authenticate native callback metadata before inspecting a page-supplied payload. */
    fun isTrusted(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding, context: String,
        guard: () -> Boolean = { true }): Boolean =
        synchronized(lock) { guard() && matches(view, sourceOrigin, mainFrame, selected, context) }

    /** Attach one context-owned resource; retirement invokes its cleanup outside the gate lock. */
    internal fun attachResource(view: Any, binding: Binding, context: String, guard: () -> Boolean,
        cancel: () -> Unit): Boolean = synchronized(lock) {
        if (!guard() || !matches(view, binding.origin, true, binding, context)) return@synchronized false
        val scope = state!!
        if (scope.primaryResource) return@synchronized false
        scope.primaryResource = true
        scope.resources.add(Ticket("", false, false, false, { cancel() },
            { CompletableFuture.completedFuture(null) }, scope.ledger))
        true
    }

    /** The resource reserves its cleanup capacity before attachment; retirement joins its stage. */
    internal fun attachAsyncResource(view: Any, binding: Binding, context: String, guard: () -> Boolean,
        cancel: () -> CompletionStage<Void>): Boolean = synchronized(lock) {
        if (!guard() || !matches(view, binding.origin, true, binding, context)) return@synchronized false
        val scope = state!!
        if (scope.primaryResource) return@synchronized false
        scope.primaryResource = true
        var cleanup: CompletionStage<Void> = CompletableFuture.completedFuture(null)
        scope.resources.add(Ticket("", false, false, false, { cleanup = cancel() }, { cleanup }, scope.ledger))
        true
    }

    /** A second, independently bounded slot lets transfer and the existing SSE resource coexist. */
    internal fun attachAsyncTransferResource(view: Any, binding: Binding, context: String, guard: () -> Boolean,
        cancel: () -> CompletionStage<Void>): Boolean = synchronized(lock) {
        if (!guard() || !matches(view, binding.origin, true, binding, context)) return@synchronized false
        val scope = state!!
        if (scope.transferResource) return@synchronized false
        scope.transferResource = true
        var cleanup: CompletionStage<Void> = CompletableFuture.completedFuture(null)
        scope.resources.add(Ticket("", false, false, false, { cleanup = cancel() }, { cleanup }, scope.ledger))
        true
    }

    /** A worker may prepare only for the still-current, not-yet-started ticket. */
    fun mayPrepare(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding,
        context: String, ticket: Ticket): Boolean = synchronized(lock) {
        matches(view, sourceOrigin, mainFrame, selected, context) && state!!.calls[ticket.id] === ticket &&
            !ticket.cancelling && !ticket.started
    }

    /** Send an admission failure now, only if the ID has not since become active. */
    fun rejectBusy(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding,
        context: String, id: String, guard: () -> Boolean = { true }, reply: () -> Unit): Boolean = synchronized(lock) {
        if (!guard() || !matches(view, sourceOrigin, mainFrame, selected, context) || id in state!!.calls) return@synchronized false
        try { reply() } catch (_: Exception) { return@synchronized false }
        true
    }

    /** Register one bounded operation. Hello and controls must not accept the cancel control. */
    fun register(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding,
        context: String, id: String, control: Boolean = false, cancellable: Boolean = false,
        cancelControl: Boolean = false, cancel: (Ticket) -> Unit): Ticket? =
        (registerResult(view, sourceOrigin, mainFrame, selected, context, id, control, cancellable, cancelControl, cancel = cancel) as? Registration.Accepted)?.ticket

    /** IDs may be reused after the previous ticket's terminal reply has been delivered. */
    fun registerResult(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding,
        context: String, id: String, control: Boolean = false, cancellable: Boolean = false,
        cancelControl: Boolean = false, guard: () -> Boolean = { true },
        cleanup: () -> CompletionStage<Void> = { CompletableFuture<Void>().apply { complete(null) } }, cancel: (Ticket) -> Unit): Registration = synchronized(lock) {
        if (!guard() || !matches(view, sourceOrigin, mainFrame, selected, context) || !ID.matches(id) || (cancelControl && !control)) return@synchronized Registration.Unavailable
        val calls = state!!.calls
        if (id in calls) return@synchronized Registration.Duplicate
        val count = calls.values.count { it.control == control && it.cancelControl == cancelControl }
        val limit = if (cancelControl) MAX_REQUESTS else if (control) MAX_CONTROLS else MAX_REQUESTS
        if (count >= limit) return@synchronized Registration.Unavailable
        Registration.Accepted(Ticket(id, control, cancelControl, cancellable && !control, cancel, cleanup, state!!.ledger).also { calls[id] = it })
    }

    /** Abort one operation in this document; this does not prove a server mutation was rolled back. */
    fun cancel(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding, context: String, id: String): Boolean {
        return cancelWithCompletion(view, sourceOrigin, mainFrame, selected, context, id).first
    }

    /** The stage tracks this exact ticket's cleanup, including late preparation. */
    fun cancelWithCompletion(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding,
        context: String, id: String): Pair<Boolean, CompletionStage<Void>> {
        val call = synchronized(lock) {
            if (!matches(view, sourceOrigin, mainFrame, selected, context)) null else {
                val calls = state!!.calls
                calls[id]?.takeIf { it.cancellable && !it.cancelling }?.let(::cancellationLocked)
            }
        } ?: return false to CompletableFuture.completedFuture(null)
        cancelOutsideLock(call)
        return true to call.done
    }

    /** When reply slots are full, signal the exact target but return BUSY, never a cleanup acknowledgement.
     * No control ticket or completion listener is allocated for the overflow message. */
    fun cancelWhenControlFull(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding,
        context: String, controlId: String, targetId: String, guard: () -> Boolean, replyBusy: () -> Unit): Boolean {
        var cancellation: Cancellation? = null
        val handled = synchronized(lock) {
            if (!guard() || !matches(view, sourceOrigin, mainFrame, selected, context) ||
                !ID.matches(controlId) || !ID.matches(targetId)) return@synchronized false
            val calls = state!!.calls
            if (controlId in calls || calls.values.count { it.cancelControl } < MAX_REQUESTS) return@synchronized false
            cancellation = calls[targetId]?.takeIf { it.cancellable && !it.cancelling }?.let(::cancellationLocked)
            try { replyBusy() } catch (_: Exception) { }
            true
        }
        cancellation?.let(::cancelOutsideLock)
        return handled
    }

    private fun cancellationLocked(ticket: Ticket): Cancellation {
        ticket.cancelling = true
        val done = CompletableFuture<Void>()
        ticket.ledger.pending.add(done)
        return Cancellation(ticket, done)
    }

    private fun cancellationBarrierLocked(ledger: CancellationLedger): CompletionStage<Void> {
        val pending = ledger.pending.toMutableList()
        ledger.failure?.let { pending.add(CompletableFuture<Void>().also { f -> f.completeExceptionally(it) }) }
        return CompletableFuture.allOf(*pending.toTypedArray())
    }

    private fun cancelOutsideLock(plan: Cancellation) {
        fun finish(error: Throwable?) {
            synchronized(lock) {
                plan.ticket.ledger.pending.remove(plan.done)
                if (error != null && plan.ticket.ledger.failure == null) plan.ticket.ledger.failure = error
            }
            if (error == null) plan.done.complete(null) else plan.done.completeExceptionally(error)
        }
        var failure: Throwable? = null
        try { plan.ticket.cancel(plan.ticket) } catch (error: Throwable) { failure = error }
        try { plan.ticket.cleanup().whenComplete { _, error -> finish(failure ?: error) } }
        catch (error: Throwable) { finish(failure ?: error) }
        failure?.let { if (it is VirtualMachineError || it is ThreadDeath) throw it }
    }

    /**
     * Linearize initiation against cancel, invalidate and context replacement. The initiation
     * must be non-blocking and must not wait for WebView, network, disk or another thread.
     * An asynchronous initiation accepted here counts as started even if I/O happens later.
     */
    fun startIfActive(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding,
        context: String, ticket: Ticket, guard: () -> Boolean = { true }, start: () -> Unit): Boolean = synchronized(lock) {
        if (!guard() || !matches(view, sourceOrigin, mainFrame, selected, context) || state!!.calls[ticket.id] !== ticket ||
            ticket.cancelling || ticket.started) return@synchronized false
        ticket.started = true
        start()
        true
    }

    /**
     * Recheck a previously started ticket at a deferred, actual initiation point. Only one
     * deferred initiation is allowed per ticket. The same prompt/non-reentrant start contract
     * applies as in startIfActive; the caller must use a lifecycle guard sharing this lock.
     */
    internal fun startDeferredIfActive(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding,
        context: String, ticket: Ticket, guard: () -> Boolean, start: () -> Unit): Boolean = synchronized(lock) {
        if (!guard() || !matches(view, sourceOrigin, mainFrame, selected, context) || state!!.calls[ticket.id] !== ticket ||
            !ticket.cancellable || ticket.cancelling || !ticket.started || ticket.deferredStarted) return@synchronized false
        ticket.deferredStarted = true
        start()
        true
    }

    /** A deferred worker claims initiation only while this exact started ticket remains live.
     * claim must be prompt and contain no I/O. If retirement wins this lock, claim cannot run.
     * An accepted claim does not prove that later physical I/O precedes retirement.
     */
    fun claimStartedIfActive(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding,
        context: String, ticket: Ticket, guard: () -> Boolean = { true }, claim: () -> Unit): Boolean = synchronized(lock) {
        if (!guard() || !matches(view, sourceOrigin, mainFrame, selected, context) || state!!.calls[ticket.id] !== ticket ||
            ticket.cancelling || !ticket.started || ticket.claimed) return@synchronized false
        ticket.claimed = true
        claim()
        true
    }

    /** Accept 401 only from this exact still-running ticket, then close this context. */
    fun retireOnSessionEnded(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding,
        context: String, ticket: Ticket, markEnded: () -> Unit): Boolean =
        retireOnSessionEndedAsync(view, sourceOrigin, mainFrame, selected, context, ticket, markEnded = markEnded) != null

    fun retireOnSessionEndedAsync(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding,
        context: String, ticket: Ticket, initiatorCleanup: (() -> CompletionStage<Void>)? = null,
        markEnded: () -> Unit): CompletionStage<Void>? {
        val (cancelled, barrier) = synchronized(lock) {
            if (!matches(view, sourceOrigin, mainFrame, selected, context) || state!!.calls[ticket.id] !== ticket ||
                ticket.cancelling || !ticket.started) return null
            // markEnded must be prompt and must not call a gate or external owner under this lock.
            val marked = runCatching { markEnded() }.isSuccess
            val old = state!!; state = null
            endedNotice = if (marked) EndedNotice(view, old.binding, context, ticket) else null
            val plans = (old.calls.values + old.resources).filterNot { it.cancelling || it === ticket }
                .map(::cancellationLocked).toMutableList()
            if (initiatorCleanup != null) {
                // Track the initiating operation without marking its terminal ticket cancelled.
                var cleanup: CompletionStage<Void> = CompletableFuture.completedFuture(null)
                val resource = Ticket("", false, false, false, { cleanup = initiatorCleanup() }, { cleanup }, old.ledger)
                plans.add(cancellationLocked(resource))
            }
            val stage = cancellationBarrierLocked(old.ledger)
            rememberRetiredLocked(old, stage)
            plans to stage
        }
        cancelled.forEach(::cancelOutsideLock)
        return barrier
    }

    /** Deliver the initiating ticket's SESSION_ENDED only while its retired document is current. */
    fun deliverSessionEnded(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding,
        context: String, ticket: Ticket, reply: () -> Unit): Boolean = synchronized(lock) {
        val notice = endedNotice ?: return@synchronized false
        val origin = runCatching { BotOrigin.parse(sourceOrigin).value }.getOrNull()
        if (state != null || notice.view !== view || !mainFrame || notice.binding != selected || !selected.enabled ||
            notice.binding.origin != origin || notice.context != context || notice.ticket !== ticket) return@synchronized false
        try { reply() } catch (_: Exception) { return@synchronized false }
        if (endedNotice === notice) endedNotice = null
        true
    }

    /** Recheck the native selection before delivering on the WebView thread; the reply must be non-blocking. */
    fun deliver(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding,
        context: String, ticket: Ticket, guard: () -> Boolean = { true }, reply: () -> Unit): Boolean = synchronized(lock) {
        if (!guard() || !matches(view, sourceOrigin, mainFrame, selected, context) || state!!.calls[ticket.id] !== ticket || ticket.cancelling) return@synchronized false
        try { reply() } catch (_: Exception) { return@synchronized false }
        if (state?.calls?.get(ticket.id) === ticket) state!!.calls.remove(ticket.id)
        true
    }

    /** Deliver only the cancellation belonging to this exact still-cancelling ticket. */
    fun deliverCancellation(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding,
        context: String, ticket: Ticket, guard: () -> Boolean = { true }, reply: () -> Unit): Boolean = synchronized(lock) {
        if (!guard() || !matches(view, sourceOrigin, mainFrame, selected, context) || state!!.calls[ticket.id] !== ticket || !ticket.cancelling) return@synchronized false
        try { reply() } catch (_: Exception) { return@synchronized false }
        if (state?.calls?.get(ticket.id) === ticket) state!!.calls.remove(ticket.id)
        true
    }

    companion object {
        internal const val MAX_TRACKED_DOCUMENTS = 32
        private val ID = Regex("[A-Za-z0-9_-]{1,64}")
        private const val MAX_REQUESTS = 8
        private const val MAX_CONTROLS = 4
    }
}

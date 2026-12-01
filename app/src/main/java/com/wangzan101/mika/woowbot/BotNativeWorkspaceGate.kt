package com.wangzan101.mika.woowbot

import java.util.UUID

/** Candidate document/session gate; callers must supply actual WebView callback metadata, never page claims. */
internal class BotNativeWorkspaceGate {
    data class Binding(val serviceId: String, val profileId: String, val origin: String,
        val environmentId: String, val sessionId: String, val enabled: Boolean) {
        override fun toString(): String = "Binding(serviceId=$serviceId, origin=$origin, identity=[redacted])"
    }
    internal class Ticket internal constructor(val id: String, val control: Boolean, val cancelControl: Boolean,
        val cancellable: Boolean, val cancel: (Ticket) -> Unit) {
        // Accessed only under lock; remains registered until the cancellation reply is delivered.
        var cancelling = false
        var started = false
    }
    internal sealed class Registration {
        class Accepted(val ticket: Ticket) : Registration()
        data object Duplicate : Registration()
        data object Unavailable : Registration()
    }
    private class State(val view: Any, val binding: Binding, val context: String) {
        val calls = linkedMapOf<String, Ticket>()
    }
    private class EndedNotice(val view: Any, val binding: Binding, val context: String, val ticket: Ticket)
    private val lock = Any()
    private var state: State? = null
    private var endedNotice: EndedNotice? = null

    /** Only call after the native caller independently validates the server session and profile. */
    fun open(view: Any, binding: Binding): String {
        val origin = BotOrigin.parse(binding.origin).value
        require(origin == binding.origin && origin.startsWith("https://") && binding.enabled)
        require(binding.serviceId.isNotBlank() && binding.profileId.isNotBlank() && binding.environmentId.isNotBlank() && binding.sessionId.isNotBlank())
        val next = State(view, binding, UUID.randomUUID().toString())
        val cancelled = synchronized(lock) { val old = state; state = next; endedNotice = null; old?.calls?.values?.filterNot { it.cancelling }.orEmpty() }
        cancelled.forEach { runCatching { it.cancel(it) } }
        return next.context
    }

    /** Invalidate before navigation, service switch, retirement, logout or WebView destruction. */
    fun invalidate() {
        val cancelled = synchronized(lock) { val old = state; state = null; endedNotice = null; old?.calls?.values?.filterNot { it.cancelling }.orEmpty() }
        cancelled.forEach { runCatching { it.cancel(it) } }
    }

    /** Retire only this document; an old callback must not retire a replacement context. */
    fun invalidateIfCurrent(view: Any, binding: Binding, context: String) {
        val cancelled = synchronized(lock) {
            val old = state
            if (old == null || old.view !== view || old.binding != binding || old.context != context) emptyList()
            else { state = null; old.calls.values.filterNot { it.cancelling } }
        }
        cancelled.forEach { runCatching { it.cancel(it) } }
    }

    private fun matches(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding, context: String): Boolean {
        val active = state ?: return false
        val origin = runCatching { BotOrigin.parse(sourceOrigin).value }.getOrNull() ?: return false
        return mainFrame && active.view === view && active.context == context && selected.enabled &&
            active.binding == selected && active.binding.origin == origin
    }

    /** Authenticate native callback metadata before inspecting a page-supplied payload. */
    fun isTrusted(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding, context: String): Boolean =
        synchronized(lock) { matches(view, sourceOrigin, mainFrame, selected, context) }

    /** A worker may prepare only for the still-current, not-yet-started ticket. */
    fun mayPrepare(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding,
        context: String, ticket: Ticket): Boolean = synchronized(lock) {
        matches(view, sourceOrigin, mainFrame, selected, context) && state!!.calls[ticket.id] === ticket &&
            !ticket.cancelling && !ticket.started
    }

    /** Send an admission failure now, only if the ID has not since become active. */
    fun rejectBusy(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding,
        context: String, id: String, reply: () -> Unit): Boolean = synchronized(lock) {
        if (!matches(view, sourceOrigin, mainFrame, selected, context) || id in state!!.calls) return@synchronized false
        try { reply() } catch (_: Exception) { return@synchronized false }
        true
    }

    /** Register one bounded operation. Hello and controls must not accept the cancel control. */
    fun register(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding,
        context: String, id: String, control: Boolean = false, cancellable: Boolean = false,
        cancelControl: Boolean = false, cancel: (Ticket) -> Unit): Ticket? =
        (registerResult(view, sourceOrigin, mainFrame, selected, context, id, control, cancellable, cancelControl, cancel) as? Registration.Accepted)?.ticket

    /** IDs may be reused after the previous ticket's terminal reply has been delivered. */
    fun registerResult(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding,
        context: String, id: String, control: Boolean = false, cancellable: Boolean = false,
        cancelControl: Boolean = false, cancel: (Ticket) -> Unit): Registration = synchronized(lock) {
        if (!matches(view, sourceOrigin, mainFrame, selected, context) || !ID.matches(id) || (cancelControl && !control)) return@synchronized Registration.Unavailable
        val calls = state!!.calls
        if (id in calls) return@synchronized Registration.Duplicate
        val count = calls.values.count { it.control == control && it.cancelControl == cancelControl }
        val limit = if (cancelControl) 1 else if (control) MAX_CONTROLS else MAX_REQUESTS
        if (count >= limit) return@synchronized Registration.Unavailable
        Registration.Accepted(Ticket(id, control, cancelControl, cancellable && !control, cancel).also { calls[id] = it })
    }

    /** Abort one operation in this document; this does not prove a server mutation was rolled back. */
    fun cancel(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding, context: String, id: String): Boolean {
        val call = synchronized(lock) {
            if (!matches(view, sourceOrigin, mainFrame, selected, context)) null else {
                val calls = state!!.calls
                calls[id]?.takeIf { it.cancellable && !it.cancelling }?.also { it.cancelling = true }
            }
        } ?: return false
        runCatching { call.cancel(call) }
        return true
    }

    /**
     * Linearize initiation against cancel, invalidate and context replacement. The initiation
     * must be non-blocking and must not wait for WebView, network, disk or another thread.
     * An asynchronous initiation accepted here counts as started even if I/O happens later.
     */
    fun startIfActive(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding,
        context: String, ticket: Ticket, start: () -> Unit): Boolean = synchronized(lock) {
        if (!matches(view, sourceOrigin, mainFrame, selected, context) || state!!.calls[ticket.id] !== ticket ||
            ticket.cancelling || ticket.started) return@synchronized false
        ticket.started = true
        start()
        true
    }

    /** Accept 401 only from this exact still-running ticket, then close this context. */
    fun retireOnSessionEnded(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding,
        context: String, ticket: Ticket, markEnded: () -> Unit): Boolean {
        val cancelled = synchronized(lock) {
            if (!matches(view, sourceOrigin, mainFrame, selected, context) || state!!.calls[ticket.id] !== ticket ||
                ticket.cancelling || !ticket.started) return false
            // markEnded must be prompt and must not call a gate or external owner under this lock.
            val marked = runCatching { markEnded() }.isSuccess
            val old = state!!; state = null
            endedNotice = if (marked) EndedNotice(view, old.binding, context, ticket) else null
            old.calls.values.filterNot { it.cancelling || it === ticket }
        }
        cancelled.forEach { runCatching { it.cancel(it) } }
        return true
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
        context: String, ticket: Ticket, reply: () -> Unit): Boolean = synchronized(lock) {
        if (!matches(view, sourceOrigin, mainFrame, selected, context) || state!!.calls[ticket.id] !== ticket || ticket.cancelling) return@synchronized false
        try { reply() } catch (_: Exception) { return@synchronized false }
        if (state?.calls?.get(ticket.id) === ticket) state!!.calls.remove(ticket.id)
        true
    }

    /** Deliver only the cancellation belonging to this exact still-cancelling ticket. */
    fun deliverCancellation(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding,
        context: String, ticket: Ticket, reply: () -> Unit): Boolean = synchronized(lock) {
        if (!matches(view, sourceOrigin, mainFrame, selected, context) || state!!.calls[ticket.id] !== ticket || !ticket.cancelling) return@synchronized false
        try { reply() } catch (_: Exception) { return@synchronized false }
        if (state?.calls?.get(ticket.id) === ticket) state!!.calls.remove(ticket.id)
        true
    }

    companion object {
        private val ID = Regex("[A-Za-z0-9_-]{1,64}")
        private const val MAX_REQUESTS = 8
        private const val MAX_CONTROLS = 4
    }
}

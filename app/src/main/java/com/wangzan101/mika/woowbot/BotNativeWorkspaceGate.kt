package com.wangzan101.mika.woowbot

import java.util.UUID

/** Candidate document/session gate; callers must supply actual WebView callback metadata, never page claims. */
internal class BotNativeWorkspaceGate(private val maxIds: Int = MAX_IDS) {
    init { require(maxIds in 1..MAX_IDS) }
    data class Binding(val serviceId: String, val profileId: String, val origin: String,
        val environmentId: String, val sessionId: String, val enabled: Boolean) {
        override fun toString(): String = "Binding(serviceId=$serviceId, origin=$origin, identity=[redacted])"
    }
    internal class Ticket internal constructor(val id: String, val control: Boolean, val cancelControl: Boolean,
        val cancellable: Boolean, val cancel: () -> Unit)
    internal sealed class Registration {
        class Accepted(val ticket: Ticket) : Registration()
        data object Duplicate : Registration()
        data object Unavailable : Registration()
        data object Exhausted : Registration()
    }
    private class State(val view: Any, val binding: Binding, val context: String) {
        val calls = linkedMapOf<String, Ticket>()
        val usedIds = hashSetOf<String>()
    }
    private val lock = Any()
    private var state: State? = null

    /** Only call after the native caller independently validates the server session and profile. */
    fun open(view: Any, binding: Binding): String {
        val origin = BotOrigin.parse(binding.origin).value
        require(origin == binding.origin && origin.startsWith("https://") && binding.enabled)
        require(binding.serviceId.isNotBlank() && binding.profileId.isNotBlank() && binding.environmentId.isNotBlank() && binding.sessionId.isNotBlank())
        val next = State(view, binding, UUID.randomUUID().toString())
        val cancelled = synchronized(lock) { val old = state; state = next; old?.calls?.values?.toList().orEmpty() }
        cancelled.forEach { runCatching { it.cancel() } }
        return next.context
    }

    /** Invalidate before navigation, service switch, retirement, logout or WebView destruction. */
    fun invalidate() {
        val cancelled = synchronized(lock) { val old = state; state = null; old?.calls?.values?.toList().orEmpty() }
        cancelled.forEach { runCatching { it.cancel() } }
    }

    /** Exhaustion may retire only the context that actually exhausted its ID budget. */
    fun invalidateIfCurrent(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding, context: String) {
        val cancelled = synchronized(lock) {
            if (!matches(view, sourceOrigin, mainFrame, selected, context)) emptyList() else {
                val old = state; state = null; old?.calls?.values?.toList().orEmpty()
            }
        }
        cancelled.forEach { runCatching { it.cancel() } }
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

    /** Register one bounded operation. Hello and controls must not accept the cancel control. */
    fun register(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding,
        context: String, id: String, control: Boolean = false, cancellable: Boolean = false,
        cancelControl: Boolean = false, cancel: () -> Unit): Ticket? =
        (registerResult(view, sourceOrigin, mainFrame, selected, context, id, control, cancellable, cancelControl, cancel) as? Registration.Accepted)?.ticket

    /** IDs are unique for the lifetime of a context, including after cancellation or completion. */
    fun registerResult(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding,
        context: String, id: String, control: Boolean = false, cancellable: Boolean = false,
        cancelControl: Boolean = false, cancel: () -> Unit): Registration = synchronized(lock) {
        if (!matches(view, sourceOrigin, mainFrame, selected, context) || !ID.matches(id) || (cancelControl && !control)) return@synchronized Registration.Unavailable
        val calls = state!!.calls
        val usedIds = state!!.usedIds
        if (id in usedIds) return@synchronized Registration.Duplicate
        if (usedIds.size >= maxIds) return@synchronized Registration.Exhausted
        // Even a BUSY response can be queued; never let a later call reuse its ID.
        usedIds.add(id)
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
                calls[id]?.takeIf { it.cancellable }?.also { calls.remove(id) }
            }
        } ?: return false
        runCatching { call.cancel() }
        return true
    }

    /** Recheck the native selection before delivering on the WebView thread; the reply must be non-blocking. */
    fun deliver(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding,
        context: String, ticket: Ticket, reply: () -> Unit): Boolean = synchronized(lock) {
        if (!matches(view, sourceOrigin, mainFrame, selected, context) || state!!.calls[ticket.id] !== ticket) return@synchronized false
        state!!.calls.remove(ticket.id)
        reply()
        true
    }

    companion object {
        private val ID = Regex("[A-Za-z0-9_-]{1,64}")
        private const val MAX_REQUESTS = 8
        private const val MAX_CONTROLS = 4
        private const val MAX_IDS = 65536
    }
}

package com.wangzan101.mika.woowbot

import java.util.UUID

/** Candidate document/session gate; callers must supply actual WebView callback metadata, never page claims. */
internal class BotNativeWorkspaceGate {
    data class Binding(val serviceId: String, val profileId: String, val origin: String,
        val environmentId: String, val sessionId: String, val enabled: Boolean) {
        override fun toString(): String = "Binding(serviceId=$serviceId, origin=$origin, identity=[redacted])"
    }
    internal class Ticket internal constructor(val id: String, val control: Boolean, val requestCancellable: Boolean, val cancel: () -> Unit)
    private class State(val view: Any, val binding: Binding, val context: String) {
        val calls = linkedMapOf<String, Ticket>()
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

    private fun matches(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding, context: String): Boolean {
        val active = state ?: return false
        val origin = runCatching { BotOrigin.parse(sourceOrigin).value }.getOrNull() ?: return false
        return mainFrame && active.view === view && active.context == context && selected.enabled &&
            active.binding == selected && active.binding.origin == origin
    }

    /** Authenticate native callback metadata before inspecting a page-supplied payload. */
    fun isTrusted(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding, context: String): Boolean =
        synchronized(lock) { matches(view, sourceOrigin, mainFrame, selected, context) }

    /** Register one bounded operation. Only explicitly marked requests accept the cancel control. */
    fun register(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding,
        context: String, id: String, control: Boolean = false, requestCancellable: Boolean = false, cancel: () -> Unit): Ticket? = synchronized(lock) {
        if (!matches(view, sourceOrigin, mainFrame, selected, context) || !ID.matches(id)) return@synchronized null
        val calls = state!!.calls
        if (id in calls || calls.values.count { it.control == control } >= if (control) MAX_CONTROLS else MAX_REQUESTS) return@synchronized null
        Ticket(id, control, requestCancellable && !control, cancel).also { calls[id] = it }
    }

    /** Abort a request in this document; cancellation does not prove a server mutation was rolled back. */
    fun cancel(view: Any, sourceOrigin: String, mainFrame: Boolean, selected: Binding, context: String, id: String): Boolean {
        val call = synchronized(lock) {
            if (!matches(view, sourceOrigin, mainFrame, selected, context)) null else {
                val calls = state!!.calls
                calls[id]?.takeIf { it.requestCancellable }?.also { calls.remove(id) }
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
    }
}

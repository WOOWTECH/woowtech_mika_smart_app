package com.wangzan101.mika.woowbot

/**
 * Lifecycle/start boundary used by the unwired ingress candidate, not a WebView host or gate.
 * Every initiation for one document must use this same instance and be paired with the native
 * owner's independently established document identity. See the test README before integration.
 */
internal class BotNativeWorkspaceLifecycleCandidate(
    private val document: Identity,
    private val clock: Clock,
    private val capacity: Int = 12,
    private val boundaryLock: Any = Any(),
    /** Called only while boundaryLock is held; must not acquire another lock or block. */
    private val sessionActive: () -> Boolean = { true },
) {
    init { require(capacity in 1..12) }

    // generation is a host claim, not WebMessage metadata or proof of document identity.
    data class Identity(val view: Any, val origin: String, val mainFrame: Boolean, val generation: Long)

    /** Monotonic, wrap-safe, prompt and non-reentrant; sampled under the lifecycle lock. */
    fun interface Clock { fun nowNanos(): Long }

    /** Constructed without I/O, scheduling or resource acquisition. */
    interface Prepared {
        /**
         * The actual start linearization point. Must return promptly, perform no blocking I/O,
         * acquire no other gate/lifecycle locks, and not call back into this boundary. It must
         * not defer an unchecked initiation. Starts that win cannot be called rolled back.
         */
        fun start()
        /** Called outside the lifecycle lock; safe concurrently with/after start, prompt and idempotent. */
        fun cancel()
    }

    class Ticket private constructor(internal val owner: BotNativeWorkspaceLifecycleCandidate,
        internal val operation: Prepared, internal val deadline: Long) {
        internal var started = false
        internal var active = true
        internal var cancelled = false
        internal companion object {
            fun create(owner: BotNativeWorkspaceLifecycleCandidate, operation: Prepared, deadline: Long) =
                Ticket(owner, operation, deadline)
        }
    }
    sealed class Admission {
        class Accepted(val ticket: Ticket) : Admission()
        data object Unauthorized : Admission()
        /** This call performed the stop transition and owns retirement scheduling. */
        data object Overflow : Admission()
        data object Retired : Admission()
    }
    enum class Start { STARTED, REJECTED, EXPIRED }

    private val lock = boundaryLock
    private val tickets = LinkedHashSet<Ticket>()
    private var retired = false

    /**
     * reserve is prompt, bounded and lock-order controlled; it must not enter a gate or do I/O.
     * A rejected operation remains the caller's responsibility; no ownership is transferred.
     */
    fun admit(source: Identity, deadline: Long, operation: Prepared, reserve: () -> Boolean = { true }): Admission {
        var cleanup: List<Prepared> = emptyList()
        val result = synchronized(lock) {
            when {
                !same(source) -> Admission.Unauthorized
                retired || !sessionActive() -> Admission.Retired
                tickets.size >= capacity || !reserve() -> {
                    cleanup = retireLocked()
                    Admission.Overflow
                }
                else -> {
                    val ticket = Ticket.create(this, operation, deadline)
                    tickets.add(ticket)
                    Admission.Accepted(ticket)
                }
            }
        }
        cancelOutsideLock(cleanup)
        return result
    }

    /** Timeout's token and stop transition is atomic with the start decision. */
    fun timeout(source: Identity, ticket: Ticket): Boolean {
        var cleanup: List<Prepared> = emptyList()
        val stopped = synchronized(lock) {
            if (!same(source) || retired || ticket.owner !== this || !ticket.active ||
                !expired(clock.nowNanos(), ticket.deadline)) false
            else { cleanup = retireLocked(); true }
        }
        cancelOutsideLock(cleanup)
        return stopped
    }

    /** Identity, ticket, deadline and actual start use the same lifecycle lock as retirement. */
    fun start(source: Identity, ticket: Ticket): Start {
        var cleanup: List<Prepared> = emptyList()
        var failure: Throwable? = null
        val result = synchronized(lock) {
            when {
                !same(source) || retired || !sessionActive() || ticket.owner !== this || !ticket.active || ticket.started || ticket.cancelled -> Start.REJECTED
                expired(clock.nowNanos(), ticket.deadline) -> { cleanup = retireLocked(); Start.EXPIRED }
                else -> {
                    ticket.started = true
                    try { ticket.operation.start() }
                    catch (error: Throwable) { cleanup = retireLocked(); failure = error }
                    Start.STARTED
                }
            }
        }
        cancelOutsideLock(cleanup)
        failure?.let { throw it }
        return result
    }

    /** Completion is identity-based, so a late completion cannot remove another ticket. */
    fun complete(ticket: Ticket): Boolean = synchronized(lock) {
        if (ticket.owner !== this || !ticket.active || !tickets.remove(ticket)) false
        else { ticket.active = false; true }
    }

    /** Mark one ticket before invoking its cancellation outside the shared boundary. */
    fun cancel(ticket: Ticket): Boolean {
        val operation = synchronized(lock) {
            if (ticket.owner !== this || !ticket.active || ticket.cancelled) null
            else { ticket.cancelled = true; ticket.operation }
        } ?: return false
        operation.cancel()
        return true
    }

    /** An owner must perform document replacement through this same boundary before exposing it. */
    fun invalidate(source: Identity): Boolean {
        var cleanup: List<Prepared> = emptyList()
        val stopped = synchronized(lock) {
            if (!same(source) || retired) false else { cleanup = retireLocked(); true }
        }
        cancelOutsideLock(cleanup)
        return stopped
    }

    private fun same(source: Identity) = source.view === document.view && source.origin == document.origin &&
        source.mainFrame && document.mainFrame && source.generation == document.generation

    // Caller holds lock. Set all cancellation markers before allowing another start decision.
    private fun retireLocked(): List<Prepared> {
        retired = true
        val operations = tickets.mapNotNull {
            val needsCancel = !it.cancelled
            it.cancelled = true; it.active = false
            if (needsCancel) it.operation else null
        }
        tickets.clear()
        return operations
    }

    private fun cancelOutsideLock(operations: List<Prepared>) {
        var failure: Throwable? = null
        operations.forEach {
            try { it.cancel() } catch (error: Throwable) {
                if (failure == null || error is VirtualMachineError || error is ThreadDeath) failure = error
            }
        }
        failure?.let { throw it }
    }
    private fun expired(now: Long, deadline: Long) = now - deadline >= 0L
}

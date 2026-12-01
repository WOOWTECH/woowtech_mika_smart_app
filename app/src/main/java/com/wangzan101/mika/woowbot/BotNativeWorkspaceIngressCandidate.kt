package com.wangzan101.mika.woowbot

import java.util.ArrayDeque
import java.util.concurrent.Executor
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject

/**
 * Unwired ingress experiment. Host identity checks and bound-document freeze must be supplied
 * by a native lifecycle owner; a page claim cannot implement them. No product callsite exists.
 */
internal class BotNativeWorkspaceIngressCandidate(
    private val document: Source,
    private val host: Host,
    private val worker: Executor,
    private val watchdog: Watchdog,
    private val clock: Clock,
    private val decoder: (String) -> JsonObject = { Json.parseToJsonElement(it) as JsonObject },
) {
    data class Source(val view: Any, val origin: String, val mainFrame: Boolean, val generation: Long)
    fun interface Clock { fun nowNanos(): Long }
    fun interface Timer { fun cancel() }
    /** Schedule against the same wrap-safe monotonic clock; must not fire early and cancel must be prompt. */
    fun interface Watchdog { fun schedule(deadlineNanos: Long, timeout: () -> Unit): Timer }
    class Cancellation internal constructor() {
        private val cancelled = AtomicBoolean(false)
        fun isCancelled() = cancelled.get()
        internal fun cancel() { cancelled.set(true) }
    }
    interface Host {
        /**
         * Atomically check native view/origin/main-frame/selection/generation and run the
         * prompt admission action while the same lifecycle identity remains current.
         * Must not call gate retirement or block from the action.
         */
        fun admitIfAuthorized(source: Source, action: () -> Unit): Boolean
        /** Recheck identity and synchronously retire the gate/resources before returning true; must not throw. */
        fun retireAndCancelIfCurrent(source: Source): Boolean
        /** Execute promptly on the document's WebView thread, or fail explicitly. */
        fun postToDocumentThread(action: () -> Unit)
        /** Atomically recheck the original document at execution and freeze only its bound adapter. */
        fun freezeIfCurrent(source: Source)
        /** Atomically recheck document and cancellation before any gate-protected initiation. */
        fun consumeIfCurrent(source: Source, cancellation: Cancellation, envelope: JsonObject)
        /** Native owner must surface/recover from failure to schedule a freeze. */
        fun onFreezeScheduleFailure(source: Source)
    }
    enum class Result { ACCEPTED, UNAUTHORIZED, RETIRED }

    private val entries = LinkedHashSet<Entry>() // guarded by Shared.lock
    private var closed = false // guarded by Shared.lock

    /** Read the already-materialized message only after native callback metadata is authorized. */
    fun accept(source: Source, data: () -> String?): Result {
        val arrival = clock.nowNanos()
        if (source.view !== document.view || source.origin != document.origin || !source.mainFrame ||
            !document.mainFrame || source.generation != document.generation) return Result.UNAUTHORIZED
        var admitted: Entry? = null
        val authorized = host.admitIfAuthorized(source) {
            val text = try { data() } catch (_: Exception) { null }
            if (text != null && text.length <= MAX_MESSAGE_CODE_UNITS) {
                val entry = Entry(this, source, text, arrival + TIMEOUT_NANOS)
                synchronized(Shared.lock) {
                    if (!closed && entries.size < MAX_SLOTS && Shared.slots < MAX_SLOTS &&
                        Shared.bytes + entry.bytes <= MAX_UTF16_BYTES) {
                        entries.add(entry); Shared.queue.addLast(entry)
                        Shared.slots++; Shared.bytes += entry.bytes; admitted = entry
                    }
                }
            }
        }
        if (!authorized) return Result.UNAUTHORIZED
        val entry = admitted ?: run { retire(source); return Result.RETIRED }
        val timer = try { watchdog.schedule(entry.deadline) { timeout(entry) } }
        catch (_: Exception) { retire(source); return Result.RETIRED }
        var cancelTimer = false
        synchronized(Shared.lock) {
            if (entry.released) cancelTimer = true else { entry.timer = timer; entry.timerReady = true }
        }
        if (cancelTimer) runCatching { timer.cancel() }
        kick()
        return if (synchronized(Shared.lock) { closed }) Result.RETIRED else Result.ACCEPTED
    }

    /** Lifecycle owner calls this after invalidating the old document; no freeze of a replacement. */
    fun invalidate() { close() }

    private fun timeout(entry: Entry) {
        val expired = synchronized(Shared.lock) {
            !entry.released && expired(clock.nowNanos(), entry.deadline)
        }
        if (expired) retire(entry.source, entry)
    }

    private fun retire(source: Source, expected: Entry? = null) {
        if (!close(expected)) return
        if (!host.retireAndCancelIfCurrent(source)) return
        try { host.postToDocumentThread { host.freezeIfCurrent(source) } }
        catch (_: Exception) { host.onFreezeScheduleFailure(source) }
    }

    /** Release queued work immediately. Active work stays charged until decode really exits. */
    private fun close(expected: Entry? = null): Boolean {
        val timers = mutableListOf<Timer>()
        synchronized(Shared.lock) {
            if (closed || (expected != null && expected.released)) return false
            closed = true
            for (entry in entries.toList()) {
                entry.cancellation.cancel()
                if (!entry.active) {
                    Shared.queue.remove(entry)
                    releaseLocked(entry)?.let(timers::add)
                }
            }
            if (Shared.queue.isEmpty() && Shared.running && !Shared.draining) {
                Shared.running = false; Shared.serial++
            }
        }
        timers.forEach { runCatching { it.cancel() } }
        kick()
        return true
    }

    private fun kick() {
        val scheduled = synchronized(Shared.lock) {
            val first = Shared.queue.peekFirst()
            if (Shared.running || Shared.failing || first == null || !first.timerReady) null
            else { Shared.running = true; Shared.serial++; first.owner.worker to Shared.serial }
        } ?: return
        try { scheduled.first.execute { drain(scheduled.second) } }
        catch (_: Exception) {
            val victims = synchronized(Shared.lock) {
                if (!Shared.running || Shared.serial != scheduled.second) null
                else {
                    Shared.running = false; Shared.failing = true
                    Shared.queue.map { it.owner to it.source }.distinctBy { it.first }
                }
            }
            if (victims != null) {
                try { victims.forEach { (owner, source) -> runCatching { owner.retire(source) } } }
                finally { synchronized(Shared.lock) { Shared.failing = false } }
                kick()
            }
        }
    }

    private fun drain(serial: Long) {
        synchronized(Shared.lock) {
            if (!Shared.running || Shared.serial != serial || Shared.draining) return
            Shared.draining = true
        }
        while (true) {
            val entry = synchronized(Shared.lock) {
                val next = Shared.queue.peekFirst()
                if (next == null || !next.timerReady) { Shared.running = false; Shared.draining = false; null }
                else { Shared.queue.removeFirst(); next.active = true; next }
            } ?: return
            val owner = entry.owner
            try {
                if (expired(owner.clock.nowNanos(), entry.deadline)) owner.retire(entry.source, entry)
                else if (!entry.cancellation.isCancelled()) {
                    val envelope = owner.decoder(entry.text!!)
                    if (expired(owner.clock.nowNanos(), entry.deadline)) owner.retire(entry.source, entry)
                    else if (!entry.cancellation.isCancelled())
                        owner.host.consumeIfCurrent(entry.source, entry.cancellation, envelope)
                }
            } catch (_: Exception) { owner.retire(entry.source, entry) }
              catch (_: StackOverflowError) { owner.retire(entry.source, entry) }
            finally {
                val timer = synchronized(Shared.lock) { releaseLocked(entry) }
                if (timer != null) runCatching { timer.cancel() }
            }
        }
    }

    private class Entry(val owner: BotNativeWorkspaceIngressCandidate, val source: Source,
        var text: String?, val deadline: Long) {
        val bytes = text!!.length.toLong() * 2L
        val cancellation = Cancellation()
        var timer: Timer? = null
        var timerReady = false
        var active = false
        var released = false
    }
    private object Shared {
        val lock = Any()
        val queue = ArrayDeque<Entry>()
        var running = false
        var draining = false
        var failing = false
        var serial = 0L
        var slots = 0
        var bytes = 0L
    }
    companion object {
        internal const val MAX_SLOTS = 12
        internal const val MAX_MESSAGE_CODE_UNITS = 2 * 1024 * 1024
        internal const val MAX_UTF16_BYTES = 48L * 1024 * 1024
        internal const val TIMEOUT_NANOS = 30_000_000_000L
        private fun expired(now: Long, deadline: Long) = now - deadline >= 0L
        /** Called only with Shared.lock held. */
        private fun releaseLocked(entry: Entry): Timer? {
            if (entry.released) return null
            entry.released = true; entry.owner.entries.remove(entry)
            Shared.slots--; Shared.bytes -= entry.bytes
            entry.text = null
            return entry.timer.also { entry.timer = null }
        }
    }
}

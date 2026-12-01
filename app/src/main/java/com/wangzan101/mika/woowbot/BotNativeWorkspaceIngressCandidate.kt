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
    /** Test-only scheduling hook, outside every candidate lock; not a product host contract. */
    private val beforeStartForTest: () -> Unit = {},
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
        /**
         * Test-candidate initiation only: prompt, nonblocking, no gate/session/host locks,
         * no reentry and no unchecked deferred start. Owner must invalidate this ingress
         * before document/session/selection replacement. Real dispatcher is unsupported.
         */
        fun startCandidate(source: Source, envelope: JsonObject)
        /** Native owner must surface/recover from failure to schedule a freeze. */
        fun onFreezeScheduleFailure(source: Source)
    }
    enum class Result { ACCEPTED, UNAUTHORIZED, RETIRED }

    private val identity = BotNativeWorkspaceLifecycleCandidate.Identity(document.view, document.origin, document.mainFrame, document.generation)
    private val lifecycle = BotNativeWorkspaceLifecycleCandidate(identity, { clock.nowNanos() })
    private val entries = LinkedHashSet<Entry>() // guarded by Shared.lock
    private var closed = false // guarded by Shared.lock

    /** Read the already-materialized message only after native callback metadata is authorized. */
    fun accept(source: Source, data: () -> String?): Result {
        val arrival = clock.nowNanos()
        if (source.view !== document.view || source.origin != document.origin || !source.mainFrame ||
            !document.mainFrame || source.generation != document.generation) return Result.UNAUTHORIZED
        var admitted: Entry? = null
        var mustRetire = false
        val authorized = host.admitIfAuthorized(source) {
            val text = try { data() } catch (_: Exception) { null }
            if (text == null || text.length > MAX_MESSAGE_CODE_UNITS) {
                mustRetire = lifecycle.invalidate(identity)
            } else {
                val entry = Entry(this, source, text, arrival + TIMEOUT_NANOS)
                val result = lifecycle.admit(identity, entry.deadline, entry.operation) {
                    synchronized(Shared.lock) {
                        if (!closed && entries.size < MAX_SLOTS && Shared.slots < MAX_SLOTS &&
                            Shared.bytes + entry.bytes <= MAX_UTF16_BYTES) {
                            entries.add(entry); Shared.queue.addLast(entry)
                            Shared.slots++; Shared.bytes += entry.bytes; true
                        } else false
                    }
                }
                if (result is BotNativeWorkspaceLifecycleCandidate.Admission.Accepted) {
                    entry.ticket = result.ticket; admitted = entry
                }
                if (result == BotNativeWorkspaceLifecycleCandidate.Admission.Overflow) mustRetire = true
            }
        }
        if (!authorized) return Result.UNAUTHORIZED
        val entry = admitted ?: run { if (mustRetire) finishRetirement(source); return Result.RETIRED }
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

    /** Owner must stop this boundary before exposing a replacement document/session. */
    fun invalidate() { lifecycle.invalidate(identity); close() }

    private fun timeout(entry: Entry) {
        if (lifecycle.timeout(identity, entry.ticket)) finishRetirement(entry.source)
    }

    private fun retire(source: Source, expected: Entry? = null) {
        val stopped = if (expected == null) lifecycle.invalidate(identity)
            else lifecycle.timeout(identity, expected.ticket)
        if (stopped) finishRetirement(source)
    }

    private fun finishRetirement(source: Source) {
        if (!close()) return
        if (!host.retireAndCancelIfCurrent(source)) return
        try { host.postToDocumentThread { host.freezeIfCurrent(source) } }
        catch (_: Exception) { host.onFreezeScheduleFailure(source) }
    }

    /** Release queued work immediately. Active work stays charged until decode really exits. */
    private fun close(): Boolean {
        val timers = mutableListOf<Timer>()
        synchronized(Shared.lock) {
            if (closed) return false
            closed = true
            for (entry in entries.toList()) {
                entry.cancellation.cancel()
                if (!entry.active) {
                    Shared.queue.remove(entry)
                    releaseLocked(entry)?.let(timers::add)
                }
            }
            // A submitted runnable still owns the global worker slot even if its queue
            // became empty. Only that runnable (or explicit rejection) can release it.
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
        try {
            while (true) {
                val entry = synchronized(Shared.lock) {
                    val next = Shared.queue.peekFirst()
                    if (next == null || !next.timerReady) null
                    else { Shared.queue.removeFirst(); next.active = true; next }
                } ?: return
                val owner = entry.owner
                try {
                    if (expired(owner.clock.nowNanos(), entry.deadline)) owner.retire(entry.source, entry)
                    else if (!entry.cancellation.isCancelled()) {
                        val text = entry.text!!
                        if (validateUtf8AndEscapedSurrogates(text, entry.cancellation)) {
                            if (expired(owner.clock.nowNanos(), entry.deadline)) owner.retire(entry.source, entry)
                            else if (!entry.cancellation.isCancelled()) {
                                val envelope = owner.decoder(text)
                                if (expired(owner.clock.nowNanos(), entry.deadline)) owner.retire(entry.source, entry)
                                else if (!entry.cancellation.isCancelled()) {
                                    entry.envelope = envelope
                                    owner.beforeStartForTest()
                                    val started = try { owner.lifecycle.start(owner.identity, entry.ticket) }
                                    catch (failure: Throwable) { owner.finishRetirement(entry.source); throw failure }
                                    if (started == BotNativeWorkspaceLifecycleCandidate.Start.EXPIRED)
                                        owner.finishRetirement(entry.source)
                                }
                            }
                        }
                    }
                } catch (failure: Throwable) {
                    owner.retire(entry.source)
                    if ((failure is VirtualMachineError && failure !is StackOverflowError) || failure is ThreadDeath)
                        throw failure
                }
                finally {
                    owner.lifecycle.complete(entry.ticket)
                    val timer = synchronized(Shared.lock) { releaseLocked(entry) }
                    if (timer != null) runCatching { timer.cancel() }
                }
            }
        } finally {
            synchronized(Shared.lock) { Shared.running = false; Shared.draining = false }
            // An entry can become ready while the previous runnable is exiting.
            kick()
        }
    }

    private class Entry(val owner: BotNativeWorkspaceIngressCandidate, val source: Source,
        var text: String?, val deadline: Long) {
        val bytes = text!!.length.toLong() * 2L
        val cancellation = Cancellation()
        lateinit var ticket: BotNativeWorkspaceLifecycleCandidate.Ticket
        var envelope: JsonObject? = null
        val operation = object : BotNativeWorkspaceLifecycleCandidate.Prepared {
            override fun start() { owner.host.startCandidate(source, checkNotNull(envelope)) }
            override fun cancel() { cancellation.cancel() }
        }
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
        internal const val MAX_MESSAGE_UTF8_BYTES = 2 * 1024 * 1024
        internal const val MAX_UTF16_BYTES = 48L * 1024 * 1024
        internal const val TIMEOUT_NANOS = 30_000_000_000L
        private fun expired(now: Long, deadline: Long) = now - deadline >= 0L

        /** Runs on the worker; scans without allocating a second UTF-8-sized buffer. */
        private fun validateUtf8AndEscapedSurrogates(text: String, cancellation: Cancellation): Boolean {
            var index = 0
            var bytes = 0
            var nextCancellationCheck = 0
            while (index < text.length) {
                if (index >= nextCancellationCheck) {
                    if (cancellation.isCancelled()) return false
                    nextCancellationCheck = index + 4096
                }
                val ch = text[index++]
                bytes += when {
                    ch.code <= 0x7f -> 1
                    ch.code <= 0x7ff -> 2
                    ch in '\uD800'..'\uDBFF' -> {
                        if (index >= text.length || text[index] !in '\uDC00'..'\uDFFF') throw IllegalArgumentException("invalid UTF-16")
                        index++; 4
                    }
                    ch in '\uDC00'..'\uDFFF' -> throw IllegalArgumentException("invalid UTF-16")
                    else -> 3
                }
                if (bytes > MAX_MESSAGE_UTF8_BYTES) throw IllegalArgumentException("UTF-8 limit")
            }
            // ASCII escape text can create ill-formed decoded strings.
            // Check all JSON strings, including values later overwritten by a duplicate key.
            var inString = false
            index = 0
            nextCancellationCheck = 0
            while (index < text.length) {
                if (index >= nextCancellationCheck) {
                    if (cancellation.isCancelled()) return false
                    nextCancellationCheck = index + 4096
                }
                val ch = text[index++]
                if (!inString) { if (ch == '"') inString = true; continue }
                if (ch == '"') { inString = false; continue }
                if (ch != '\\' || index >= text.length) continue
                if (text[index++] != 'u') continue
                val scalar = unicodeEscape(text, index)
                index += 4
                if (scalar in 0xD800..0xDBFF) {
                    if (index + 6 > text.length || text[index] != '\\' || text[index + 1] != 'u' ||
                        unicodeEscape(text, index + 2) !in 0xDC00..0xDFFF) throw IllegalArgumentException("unpaired JSON surrogate")
                    index += 6
                } else if (scalar in 0xDC00..0xDFFF) throw IllegalArgumentException("unpaired JSON surrogate")
            }
            return !cancellation.isCancelled()
        }

        private fun unicodeEscape(text: String, index: Int): Int {
            if (index + 4 > text.length) throw IllegalArgumentException("invalid JSON escape")
            var value = 0
            repeat(4) { offset ->
                val ch = text[index + offset]
                val digit = when (ch) {
                    in '0'..'9' -> ch.code - '0'.code
                    in 'a'..'f' -> ch.code - 'a'.code + 10
                    in 'A'..'F' -> ch.code - 'A'.code + 10
                    else -> throw IllegalArgumentException("invalid JSON escape")
                }
                value = value * 16 + digit
            }
            return value
        }
        /** Called only with Shared.lock held. */
        private fun releaseLocked(entry: Entry): Timer? {
            if (entry.released) return null
            entry.released = true; entry.owner.entries.remove(entry)
            Shared.slots--; Shared.bytes -= entry.bytes
            entry.text = null; entry.envelope = null
            return entry.timer.also { entry.timer = null }
        }
    }
}

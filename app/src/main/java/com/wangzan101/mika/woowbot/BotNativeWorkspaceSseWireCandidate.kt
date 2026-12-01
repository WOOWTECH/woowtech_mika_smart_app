package com.wangzan101.mika.woowbot

import java.io.Closeable
import java.util.Base64
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put

private fun runSseCleanup(actions: List<() -> Unit>) {
    var first: Throwable? = null
    actions.forEach { action -> try { action() } catch (error: Throwable) { if (first == null) first = error } }
    first?.let { throw it }
}

/** Modeled owner for one dispatcher and one document/session generation. */
internal class BotNativeWorkspaceSseOwnerCandidate {
    internal val boundary = Any()
    internal var active = true
    internal val dispatchers = mutableSetOf<BotNativeWorkspaceSseWireCandidate>()

    /** Model navigation, session retirement, or owner destruction. Cleanup is outside the boundary. */
    fun retire() {
        val cleanup = synchronized(boundary) { retireLocked() }
        runSseCleanup(cleanup)
    }
    internal fun retireLocked(): List<() -> Unit> {
        if (!active) return emptyList()
        active = false
        return dispatchers.toList().flatMap { it.stopLocked() }.also { dispatchers.clear() }
    }
}

/**
 * Standalone owner-bound experiment. Not a WebView listener or PreparedOperation.
 * Owner callbacks under the boundary must be prompt, nonblocking and non-reentrant.
 */
internal class BotNativeWorkspaceSseWireCandidate(
    private val events: BotNativeWorkspaceEvents,
    private val policy: String,
    private val owner: BotNativeWorkspaceSseOwnerCandidate = BotNativeWorkspaceSseOwnerCandidate(),
    private val beforeDeliveryForTest: () -> Unit = {},
    private val beforeInitiationForTest: () -> Unit = {},
) : Closeable {
    private val pending = mutableMapOf<String, Job>()
    private val readOwners = mutableMapOf<String, Job>()
    private var ended = false
    private val worker = ThreadPoolExecutor(2, 2, 0, TimeUnit.MILLISECONDS, ArrayBlockingQueue(8),
        { r -> Thread(r, "workspace-sse-candidate").apply { isDaemon = true } }, ThreadPoolExecutor.AbortPolicy())

    init { synchronized(owner.boundary) { check(owner.active && owner.dispatchers.isEmpty()); owner.dispatchers.add(this) } }

    private class Job(val readStream: String?) {
        val cancellation = BotNativeWorkspaceEvents.Cancellation()
    }

    /** Admission retains ticket identity until settlement or cancellation. */
    fun submit(id: String, context: String, op: String, args: JsonObject,
        complete: (String) -> Unit, unauthorized: () -> Unit): Boolean {
        val readStream = if (op == "events.read") (args["stream"] as? JsonPrimitive)?.takeIf { it.isString }?.content else null
        val job = Job(readStream)
        synchronized(owner.boundary) {
            if (!owner.active || ended || pending.containsKey(id) || pending.size >= 8 ||
                (readStream != null && readOwners.containsKey(readStream))) return false
            pending[id] = job
            if (readStream != null) readOwners[readStream] = job
            try {
                worker.execute {
                    beforeInitiationForTest()
                    var immediate: Result<JsonObject>? = null
                    synchronized(owner.boundary) {
                        if (!owner.active || ended || pending[id] !== job) return@execute
                        if (op == "events.open") {
                            val started = try { startOpen(args, job) { result ->
                                settle(id, context, job, result, complete, unauthorized)
                            } } catch (e: BotNativeWorkspaceEvents.Failure) { e }
                              catch (_: Exception) { BotNativeWorkspaceEvents.Failure("NETWORK_FAILURE") }
                            if (started != null) immediate = Result.failure(started)
                        }
                    }
                    if (op != "events.open") {
                        immediate = try { execute(op, args, job) }
                            catch (e: BotNativeWorkspaceEvents.Failure) { Result.failure(e) }
                            catch (_: Exception) { Result.failure(BotNativeWorkspaceEvents.Failure("NETWORK_FAILURE")) }
                    }
                    immediate?.let { settle(id, context, job, it, complete, unauthorized) }
                }
            } catch (_: java.util.concurrent.RejectedExecutionException) {
                pending.remove(id, job); releaseReadLocked(job); return false
            }
        }
        return true
    }

    private fun releaseReadLocked(job: Job) { job.readStream?.let { readOwners.remove(it, job) } }

    private fun startOpen(args: JsonObject, job: Job, complete: (Result<JsonObject>) -> Unit): BotNativeWorkspaceEvents.Failure? {
        fun invalid(): Nothing = throw BotNativeWorkspaceEvents.Failure("INVALID_REQUEST")
        if (args.keys.any { it !in setOf("path", "lastEventId") }) invalid()
        fun string(key: String) = (args[key] as? JsonPrimitive)?.takeIf { it.isString }?.content ?: invalid()
        return events.enqueueOpen(policy, string("path"), if ("lastEventId" in args) string("lastEventId") else null,
            job.cancellation) { result ->
            complete(result.map { opened -> buildJsonObject { put("stream", opened.stream); put("contentType", opened.contentType) } })
        }
    }

    private fun settle(id: String, context: String, job: Job, result: Result<JsonObject>,
        complete: (String) -> Unit, unauthorized: () -> Unit) {
        val failure = result.exceptionOrNull() as? BotNativeWorkspaceEvents.Failure
        val reply = if (failure?.httpStatus == 401) null else envelope(id, context, result)
        beforeDeliveryForTest()
        var cleanup: List<() -> Unit> = emptyList()
        synchronized(owner.boundary) {
            if (!owner.active || ended || pending[id] !== job) return
            if (failure?.httpStatus == 401) {
                pending.remove(id, job)
                releaseReadLocked(job)
                cleanup = owner.retireLocked()
                // The modeled owner records retirement while this exact ticket is current.
                runCatching { unauthorized() }
            } else {
                // Claim the terminal outcome before invoking external code. In particular,
                // a reentrant cancel or ID reuse cannot settle this job a second time or
                // remove a replacement job. Keep the read reservation until delivery or
                // failed-delivery cleanup has finished.
                pending.remove(id, job)
                try {
                    complete(checkNotNull(reply))
                    releaseReadLocked(job)
                } catch (_: Exception) {
                    val action = job.cancellation.markCancelled()
                    cleanup = listOf({ try { action?.invoke() } finally { synchronized(owner.boundary) { releaseReadLocked(job) } } })
                }
            }
        }
        runSseCleanup(cleanup)
    }

    /** Mark cancellation under the same owner boundary; release resources outside it. */
    fun cancel(id: String): Boolean {
        val job: Job
        val cleanup: (() -> Unit)?
        synchronized(owner.boundary) {
            job = pending.remove(id) ?: return false
            cleanup = job.cancellation.markCancelled()
        }
        try { cleanup?.invoke() } finally { synchronized(owner.boundary) { releaseReadLocked(job) } }
        return true
    }

    /** Called with owner boundary held; no blocking cleanup occurs here. */
    internal fun stopLocked(): List<() -> Unit> {
        if (ended) return emptyList()
        ended = true
        val cleanup = pending.values.mapNotNull { it.cancellation.markCancelled() }.toMutableList()
        pending.clear(); readOwners.clear()
        cleanup.add { worker.shutdownNow() }
        cleanup.add { events.close() }
        return cleanup
    }

    override fun close() {
        val cleanup = synchronized(owner.boundary) {
            owner.dispatchers.remove(this)
            stopLocked()
        }
        runSseCleanup(cleanup)
    }

    private fun execute(op: String, args: JsonObject, job: Job): Result<JsonObject> {
        fun invalid(): Nothing = throw BotNativeWorkspaceEvents.Failure("INVALID_REQUEST")
        fun keys(allowed: Set<String>) { if (args.keys.any { it !in allowed }) invalid() }
        fun str(key: String): String = (args[key] as? JsonPrimitive)?.takeIf { it.isString }?.content ?: invalid()
        fun int(key: String): Int = (args[key] as? JsonPrimitive)?.takeIf { !it.isString }?.intOrNull ?: invalid()
        fun long(key: String): Long = (args[key] as? JsonPrimitive)?.takeIf { !it.isString }?.longOrNull ?: invalid()
        if (job.cancellation.isCancelled()) throw BotNativeWorkspaceEvents.Failure("CANCELLED")
        val result = when (op) {
            "events.read" -> {
                keys(setOf("stream", "maxBytes", "waitMs"))
                val read = events.read(str("stream"), int("maxBytes"), long("waitMs"), job.cancellation)
                buildJsonObject {
                    put("stream", read.stream); put("sequence", read.sequence)
                    put("bytesBase64", Base64.getEncoder().encodeToString(read.bytes))
                    put("eof", read.eof); put("timedOut", read.timedOut)
                }
            }
            "events.close" -> {
                keys(setOf("stream"))
                val closed = events.close(str("stream"))
                buildJsonObject { put("closed", closed) }
            }
            else -> throw BotNativeWorkspaceEvents.Failure("UNSUPPORTED_OPERATION")
        }
        return Result.success(result)
    }

    private fun envelope(id: String, context: String, result: Result<JsonObject>): String = buildJsonObject {
        put("v", 1); put("id", id); put("context", context)
        result.fold({ value -> put("ok", true); put("result", value) }, { error ->
            val failure = error as? BotNativeWorkspaceEvents.Failure
            put("ok", false); put("error", buildJsonObject {
                put("code", failure?.code ?: "NETWORK_FAILURE"); put("retryable", false)
                failure?.httpStatus?.let { put("httpStatus", it) }
            })
        })
    }.toString()
}

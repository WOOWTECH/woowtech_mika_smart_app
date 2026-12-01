package com.wangzan101.mika.woowbot

import java.util.Base64
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CompletionStage
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put
import okhttp3.OkHttpClient

/** Candidate-only composition; its document owner must attach close to gate retirement. */
internal class BotNativeWorkspaceSseDispatcherCandidate(
    private val verified: BotNativeWorkspaceVerifiedSession,
    private val gate: BotNativeWorkspaceGate,
    private val lifecycle: BotNativeWorkspaceLifecycleCandidate,
    private val identity: BotNativeWorkspaceLifecycleCandidate.Identity,
    private val context: String,
    private val generation: () -> Long,
    private val selected: () -> BotNativeWorkspaceGate.Binding?,
    client: OkHttpClient,
    private val beforeDeferredStartForTest: () -> Unit = {},
    private val afterDeferredStartForTest: () -> Unit = {},
    private val beforeReadDeliveryForTest: () -> Unit = {},
    private val afterReadDeliveryForTest: () -> Unit = {},
    private val cleanup: BotNativeWorkspaceCleanupExecutor = sharedCleanup,
    private val beforeDocumentCloseForTest: () -> Unit = {},
) {
    private val deferred = BotNativeWorkspaceDeferredSseOpenCandidate(verified, gate, lifecycle, identity, context, generation, selected, client)
    private val documentClose = AtomicReference<CompletionStage<Void>?>()
    private val readOwner = AtomicReference<Operation?>()
    private val worker = ThreadPoolExecutor(2, 2, 0, TimeUnit.MILLISECONDS, ArrayBlockingQueue(8),
        { runnable -> Thread(runnable, "workspace-sse-integrated").apply { isDaemon = true } }, ThreadPoolExecutor.AbortPolicy())
    // Acquire last: a failed constructor cannot strand a document reservation.
    private val documentCleanup = requireNotNull(cleanup.reserve()) { "SSE cleanup capacity exhausted" }

    fun prepare(envelope: JsonObject): BotNativeWorkspacePreparedOperation {
        val id = (envelope["id"] as? JsonPrimitive)?.takeIf { it.isString }?.content ?: ""
        val op = (envelope["op"] as? JsonPrimitive)?.takeIf { it.isString }?.content ?: ""
        fun rejection() = BotNativeWorkspacePreparedRejection(error(id, "INVALID_REQUEST"))
        val args = envelope["args"] as? JsonObject ?: return rejection()
        fun string(key: String) = (args[key] as? JsonPrimitive)?.takeIf { it.isString }?.content
        return when (op) {
            "events.open" -> {
                if (args.keys.any { it !in setOf("path", "lastEventId") }) return rejection()
                val path = string("path") ?: return rejection()
                val cursor = if ("lastEventId" in args) string("lastEventId") ?: return rejection() else null
                Operation(id, op, path, cursor, 0, 0)
            }
            "events.read" -> {
                if (args.keys.any { it !in setOf("stream", "maxBytes", "waitMs") }) return rejection()
                val stream = string("stream") ?: return rejection()
                val max = (args["maxBytes"] as? JsonPrimitive)?.takeIf { !it.isString }?.intOrNull ?: return rejection()
                val wait = (args["waitMs"] as? JsonPrimitive)?.takeIf { !it.isString }?.longOrNull ?: return rejection()
                Operation(id, op, stream, null, max, wait)
            }
            "events.close" -> {
                if (args.keys.any { it != "stream" }) return rejection()
                Operation(id, op, string("stream") ?: return rejection(), null, 0, 0)
            }
            else -> rejection()
        }
    }

    private inner class Operation(val id: String, val op: String, val value: String, val cursor: String?, val max: Int, val wait: Long) :
        BotNativeWorkspacePreparedOperation, BotNativeWorkspaceTicketAware, BotNativeWorkspaceDeliveryAware, BotNativeWorkspaceUnauthorizedCleanup {
        private lateinit var ticket: BotNativeWorkspaceGate.Ticket
        private val cancellation = BotNativeWorkspaceEvents.Cancellation()
        private val cleanupLock = Any()
        private var reservation: BotNativeWorkspaceCleanupExecutor.Reservation? = null
        private var cancellationStage: CompletableFuture<Void>? = null
        private var workFinished: CompletableFuture<Void> = CompletableFuture.completedFuture(null)
        override fun bindTicket(ticket: BotNativeWorkspaceGate.Ticket) { check(!this::ticket.isInitialized); this.ticket = ticket }
        override fun start(complete: (String) -> Unit, onUpstreamUnauthorized: () -> Unit) {
            val reserved = cleanup.reserve()
            if (reserved == null) { complete(error(id, "BUSY")); return }
            val finished = CompletableFuture<Void>()
            synchronized(cleanupLock) { reservation = reserved; workFinished = finished }
            try {
                worker.execute {
                    var openPending = false
                    try {
                        when (op) {
                            "events.open" -> {
                                beforeDeferredStartForTest()
                                try {
                                    openPending = deferred.startQueued(ticket, value, cursor, cancellation) { result ->
                                        try {
                                            val failure = result.exceptionOrNull() as? BotNativeWorkspaceEvents.Failure
                                            if (failure?.httpStatus == 401) {
                                                // The 401 may be stale or its terminal callback may be deferred.
                                                // Always relinquish this operation's reservation after its work exits.
                                                try { onUpstreamUnauthorized() } finally { cancelAsync() }
                                            }
                                            else complete(result.fold({ opened -> success(id, buildJsonObject {
                                                put("stream", opened.stream); put("contentType", opened.contentType)
                                            }) }, { error(id, (it as? BotNativeWorkspaceEvents.Failure)?.code ?: "NETWORK_FAILURE", failure?.httpStatus) }))
                                        } finally { finished.complete(null) }
                                    }
                                } finally { afterDeferredStartForTest() }
                            }
                            "events.read" -> {
                                var acquired = false
                                val authorized = gate.startDeferredIfActive(identity.view, identity.origin, true, verified.binding, context, ticket,
                                    { lifecycle.allowsStartUnderBoundary() && generation() == identity.generation && selected() == verified.binding }) {
                                    acquired = readOwner.compareAndSet(null, this)
                                }
                                if (!authorized) return@execute
                                if (!acquired) { complete(error(id, "BUSY")); return@execute }
                                val read = deferred.events.read(value, max, wait, cancellation)
                                beforeReadDeliveryForTest()
                                try {
                                    complete(success(id, buildJsonObject {
                                        put("stream", read.stream); put("sequence", read.sequence)
                                        put("bytesBase64", Base64.getEncoder().encodeToString(read.bytes))
                                        put("eof", read.eof); put("timedOut", read.timedOut)
                                    }))
                                } finally { afterReadDeliveryForTest() }
                            }
                            "events.close" -> complete(success(id, buildJsonObject { put("closed", deferred.events.close(value)) }))
                        }
                    } catch (failure: BotNativeWorkspaceEvents.Failure) {
                        if (op == "events.read" && failure.code != "CANCELLED") cancel()
                        complete(error(id, failure.code, failure.httpStatus))
                    } catch (_: Exception) {
                        if (op == "events.read") cancel()
                        complete(error(id, "NETWORK_FAILURE"))
                    } finally { if (op != "events.open" || !openPending) finished.complete(null) }
                }
            } catch (_: Exception) { finished.complete(null); complete(error(id, "BUSY")) }
        }
        override fun deliveryAccepted() {
            val slot = synchronized(cleanupLock) {
                // Cancellation retains the read owner until both cleanup and the worker finish.
                if (cancellationStage != null) return
                readOwner.compareAndSet(this, null)
                reservation.also { reservation = null }
            }
            slot?.close()
        }
        override fun cancel() { cancelAsync() }
        override fun cancelAsync(): CompletionStage<Void> {
            val result: CompletableFuture<Void>
            val slot: BotNativeWorkspaceCleanupExecutor.Reservation?
            val finished: CompletableFuture<Void>
            val action: (() -> Unit)?
            synchronized(cleanupLock) {
                cancellationStage?.let { return it }
                result = CompletableFuture(); cancellationStage = result
                action = cancellation.markCancelled()
                slot = reservation; reservation = null; finished = workFinished
            }
            val cleanupStage = if (slot != null) slot.submit { action?.invoke() }
                else if (action == null) CompletableFuture.completedFuture(null)
                else CompletableFuture<Void>().also { it.completeExceptionally(IllegalStateException("SSE cleanup reservation missing")) }
            CompletableFuture.allOf(cleanupStage.toCompletableFuture(), finished).whenComplete { _, failure ->
                readOwner.compareAndSet(this, null)
                val problem = failure ?: cancellation.failure()
                if (problem == null) result.complete(null) else result.completeExceptionally(problem)
            }
            return result
        }
    }

    fun closeAsync(): CompletionStage<Void> {
        documentClose.get()?.let { return it }
        val result = CompletableFuture<Void>()
        if (!documentClose.compareAndSet(null, result)) return checkNotNull(documentClose.get())
        // Queued work must run its guarded check and release its own cancellation stage.
        worker.shutdown()
        documentCleanup.submit { beforeDocumentCloseForTest(); deferred.close() }.whenComplete { _, failure ->
            if (failure == null) result.complete(null) else result.completeExceptionally(failure)
        }
        return result
    }
    companion object { internal val sharedCleanup = BotNativeWorkspaceCleanupExecutor() }

    private fun success(id: String, result: JsonObject) = buildJsonObject {
        put("v", 1); put("id", id); put("context", context); put("ok", true); put("result", result)
    }.toString()
    private fun error(id: String, code: String, status: Int? = null) = buildJsonObject {
        put("v", 1); put("id", id); put("context", context); put("ok", false)
        put("error", buildJsonObject { put("code", code); put("retryable", false); status?.let { put("httpStatus", it) } })
    }.toString()
}

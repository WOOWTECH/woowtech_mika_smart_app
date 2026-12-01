package com.wangzan101.mika.woowbot

import java.io.Closeable
import java.util.Base64
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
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
) : Closeable {
    private val deferred = BotNativeWorkspaceDeferredSseOpenCandidate(verified, gate, lifecycle, identity, context, generation, selected, client)
    private val readOwner = AtomicReference<Operation?>()
    private val worker = ThreadPoolExecutor(2, 2, 0, TimeUnit.MILLISECONDS, ArrayBlockingQueue(8),
        { runnable -> Thread(runnable, "workspace-sse-integrated").apply { isDaemon = true } }, ThreadPoolExecutor.AbortPolicy())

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
        BotNativeWorkspacePreparedOperation, BotNativeWorkspaceTicketAware, BotNativeWorkspaceDeliveryAware {
        private lateinit var ticket: BotNativeWorkspaceGate.Ticket
        private val cancellation = BotNativeWorkspaceEvents.Cancellation()
        private val cancelled = AtomicBoolean()
        override fun bindTicket(ticket: BotNativeWorkspaceGate.Ticket) { check(!this::ticket.isInitialized); this.ticket = ticket }
        override fun start(complete: (String) -> Unit, onUpstreamUnauthorized: () -> Unit) {
            try {
                worker.execute {
                    try {
                        when (op) {
                            "events.open" -> {
                                beforeDeferredStartForTest()
                                try {
                                    deferred.startQueued(ticket, value, cursor, cancellation) { result ->
                                        val failure = result.exceptionOrNull() as? BotNativeWorkspaceEvents.Failure
                                        if (failure?.httpStatus == 401) onUpstreamUnauthorized()
                                        else complete(result.fold({ opened -> success(id, buildJsonObject {
                                            put("stream", opened.stream); put("contentType", opened.contentType)
                                        }) }, { error(id, (it as? BotNativeWorkspaceEvents.Failure)?.code ?: "NETWORK_FAILURE", failure?.httpStatus) }))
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
                    }
                }
            } catch (_: java.util.concurrent.RejectedExecutionException) { complete(error(id, "BUSY")) }
        }
        override fun deliveryAccepted() { readOwner.compareAndSet(this, null) }
        override fun cancel() {
            if (cancelled.compareAndSet(false, true)) {
                try { cancellation.cancel() } finally { readOwner.compareAndSet(this, null) }
            }
        }
    }

    override fun close() { try { worker.shutdownNow() } finally { deferred.close() } }

    private fun success(id: String, result: JsonObject) = buildJsonObject {
        put("v", 1); put("id", id); put("context", context); put("ok", true); put("result", result)
    }.toString()
    private fun error(id: String, code: String, status: Int? = null) = buildJsonObject {
        put("v", 1); put("id", id); put("context", context); put("ok", false)
        put("error", buildJsonObject { put("code", code); put("retryable", false); status?.let { put("httpStatus", it) } })
    }.toString()
}

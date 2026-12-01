package com.wangzan101.mika.woowbot

import java.io.Closeable
import java.io.File
import java.net.URLDecoder
import java.util.Base64
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.serialization.json.*
import okhttp3.OkHttpClient

/**
 * Worker-only candidate, NOT a WebMessageCallback prepared operation. The native owner must
 * authenticate the actual main-frame source, context, selected binding and generation before
 * constructing/dispatching, and recheck them before delivery. Never use renderer claims as proof.
 * One instance and its quota belong to one independently verified native session/document.
 * close() on retirement; do not advertise or register until lifecycle and 401 ownership exist.
 */
internal class BotNativeWorkspaceTransferDispatcher(
    private val verified: BotNativeWorkspaceVerifiedSession,
    private val context: String,
    privateDirectory: File,
    client: OkHttpClient = OkHttpClient(),
    /** Called only for a winning actual upstream 401. Owner must atomically validate this Call's ticket. */
    private val onUpstreamUnauthorized: (BotNativeWorkspaceTransferDispatcher.Call) -> Unit,
    /** Resolve only the exact still-owned request ticket for this context; null means no such ticket. */
    private val resolveRequest: (String) -> BotNativeWorkspaceTransferDispatcher.Call?,
    /** Trusted test seam; called after chunk I/O on the worker, never from a WebView/gate lock. */
    private val afterChunkIo: (String) -> Unit = {},
    private val onCancelForTest: () -> Unit = {},
    private val deleteStagingForTest: (File) -> Boolean = { it.delete() },
    private val onStagingFailure: () -> Unit = {},
    private val beforeBrokerForTest: (String) -> Unit = {},
    private val idleTimeoutMsForTest: Long = 60000,
    private val retryInExclusiveDirectory: Boolean = false,
) : Closeable {
    private val quota = BotNativeWorkspaceTransferQuota()
    private val stagingCleanup = BotNativeWorkspaceStagingCleanup(onStagingFailure, retryInExclusiveDirectory, deleteStagingForTest)
    private val uploads = BotNativeWorkspaceUploads(verified.binding.origin, verified.bearer, privateDirectory, client, idleTimeoutMs = idleTimeoutMsForTest, quota = quota,
        afterWriteForTest = { afterChunkIo("upload.write") }, cleanup = stagingCleanup)
    private val downloads = BotNativeWorkspaceDownloads(verified.binding.origin, verified.bearer, privateDirectory, client, quota = quota, idleTimeoutMs = idleTimeoutMsForTest,
        afterReadForTest = { afterChunkIo("download.read") }, cleanup = stagingCleanup)
    private val secrets = listOf(verified.bearer, verified.binding.sessionId)
    init { require(context.isNotBlank() && !secret(context)); require(verified.isActive()) }

    /** Each request is single-use. Cancellation is scoped to this request, not the dispatcher. */
    inner class Call internal constructor(private val envelope: JsonObject) {
        private val lock = Any()
        private val owner = this@BotNativeWorkspaceTransferDispatcher
        internal fun matchesRequest(dispatcher: BotNativeWorkspaceTransferDispatcher, id: String): Boolean =
            owner === dispatcher && runCatching {
                envelope.keys == setOf("v", "id", "context", "op", "args") && number(envelope, "v") == 1L &&
                    string(envelope, "context") == context && string(envelope, "id") == id &&
                    string(envelope, "op") in CANCELLABLE && envelope["args"] is JsonObject
            }.getOrDefault(false)
        private var cancelled = false
        // Prompt, lock-free owner signal; actual abort remains on the reserved cleanup worker.
        private val ownerCancellation = AtomicBoolean(false)
        internal fun signalOwnedCancellation() { ownerCancellation.set(true) }
        private var started = false
        private var done = false
        // Handles in a validated envelope can be discarded even if cancellation precedes execution.
        private var abort: (() -> Unit)? = initialAbort(envelope)
        // Kept only for the still-owned request ticket; ordinary cancel() remains terminal-safe.
        private var completedAbort: (() -> Unit)? = null

        /** May wait for broker disk I/O: never call under a gate or UI lock. */
        fun cancel(): Boolean = synchronized(lock) {
            if (done || cancelled || (envelope["op"] as? JsonPrimitive)?.content !in CANCELLABLE) return@synchronized false
            cancelled = true
            onCancelForTest()
            abort?.invoke()
            stagingCleanup.check()
            true
        }
        /** Exact owner ticket only; may block on broker I/O and must run on a cleanup worker. */
        internal fun cancelOwned(): Boolean = synchronized(lock) {
            if (cancelled || (envelope["op"] as? JsonPrimitive)?.content !in CANCELLABLE) return@synchronized false
            cancelled = true
            onCancelForTest()
            (abort ?: completedAbort)?.invoke()
            completedAbort = null
            stagingCleanup.check()
            true
        }
        private fun install(action: () -> Unit) = synchronized(lock) {
            abort = action
            if (cancelled) action()
        }
        private fun checkCancelled() { synchronized(lock) { if (cancelled || ownerCancellation.get()) throw Problem("CANCELLED") } }
        fun execute(): String {
            synchronized(lock) {
                check(!started); started = true
            }
            val id = (envelope["id"] as? JsonPrimitive)?.takeIf { it.isString }?.content ?: ""
            var result: JsonObject? = null
            var error: Problem? = null
            var upstream401 = false
            var stagingError: StagingCleanupFailure? = null
            try {
                checkCancelled()
                stagingCleanup.check()
                if (!verified.isActive()) throw Problem("SESSION_ENDED")
                result = dispatch(envelope, this)
                checkCancelled()
                stagingCleanup.check()
            } catch (e: StagingCleanupFailure) { stagingError = e }
              catch (e: Problem) { error = e }
              catch (_: BotNativeWorkspaceHttp.UpstreamUnauthorized) { error = Problem("SESSION_ENDED", 401); upstream401 = true }
              catch (e: BotNativeWorkspaceHttp.Failure) { error = Problem(e.code, e.httpStatus) }
              catch (e: BotNativeWorkspaceDownloads.Failure) {
                  error = Problem(e.code, e.httpStatus)
                  upstream401 = e.code == "SESSION_ENDED" && e.httpStatus == 401
              }
              catch (_: Exception) { error = Problem("INVALID_REQUEST") }
            synchronized(lock) {
                if (cancelled || ownerCancellation.get()) { error = Problem("CANCELLED"); upstream401 = false }
                done = true; completedAbort = abort; abort = null
            }
            // The owner must reject stale/cancelled/replaced tickets atomically at notification time.
            // Do not hold this call's lock while entering external lifecycle code.
            if (upstream401) try { onUpstreamUnauthorized(this) } catch (_: Exception) { close() }
            // A 401 must still initiate session retirement even when staging removal failed.
            if (!upstream401) { stagingError?.let { throw it }; stagingCleanup.check() }
            return if (error != null) reply(id, null, error) else reply(id, result, null)
        }
        internal fun setAbort(action: () -> Unit) = install(action)
        internal fun ensureActive() = checkCancelled()
    }

    fun call(envelope: JsonObject): Call = Call(envelope)
    internal fun hasStagingFailure(): Boolean = stagingCleanup.hasFailed()

    private fun dispatch(envelope: JsonObject, call: Call): JsonObject {
        if (envelope.keys != setOf("v", "id", "context", "op", "args") || number(envelope, "v") != 1L ||
            string(envelope, "context") != context || !ID.matches(string(envelope, "id"))) throw Problem("INVALID_REQUEST")
        val op = string(envelope, "op")
        val args = envelope["args"] as? JsonObject ?: throw Problem("INVALID_REQUEST")
        fun fields(vararg keys: String) { if (args.keys != keys.toSet()) throw Problem("INVALID_REQUEST") }
        fun transfer(): String = string(args, "transfer").also { if (!UUID.matches(it)) throw Problem("INVALID_REQUEST") }
        fun beforeBroker() { beforeBrokerForTest(op); call.ensureActive() }
        return when (op) {
            "upload.open" -> {
                fields("path", "contentType", "byteCount")
                val path = string(args, "path")
                if (secret(path) || secret(runCatching { URLDecoder.decode(path, "UTF-8") }.getOrDefault(path))) throw Problem("INVALID_REQUEST")
                val contentType = string(args, "contentType"); val byteCount = number(args, "byteCount")
                beforeBroker()
                val handle = uploads.open(verified.verifiedPolicy, path, contentType, byteCount)
                call.setAbort { uploads.cancel(handle) }; call.ensureActive()
                buildJsonObject { put("transfer", handle) }
            }
            "upload.write" -> {
                fields("transfer", "sequence", "bytesBase64")
                val handle = transfer(); val sequence = number(args, "sequence")
                if (sequence !in 0..Int.MAX_VALUE.toLong()) throw Problem("INVALID_REQUEST")
                val encoded = string(args, "bytesBase64")
                if (encoded.length > 4 * ((65536 + 2) / 3)) throw Problem("TOO_LARGE")
                val bytes = try { Base64.getDecoder().decode(encoded) } catch (_: IllegalArgumentException) { throw Problem("INVALID_REQUEST") }
                if (Base64.getEncoder().encodeToString(bytes) != encoded) throw Problem("INVALID_REQUEST")
                beforeBroker(); val ack = uploads.write(handle, sequence.toInt(), bytes)
                buildJsonObject { put("nextSequence", ack.nextSequence); put("acceptedBytes", ack.acceptedBytes) }
            }
            "upload.finish" -> {
                fields("transfer"); val handle = transfer()
                call.setAbort { uploads.cancel(handle) }; call.ensureActive()
                beforeBroker(); val response = uploads.finish(handle)
                if (response.headers.any { secret(it.key) || secret(it.value) } || secret(response.body.toString(Charsets.UTF_8)) ||
                    (response.body.isNotEmpty() && containsSecret(Json.parseToJsonElement(response.body.toString(Charsets.UTF_8))))) throw Problem("INVALID_RESPONSE")
                buildJsonObject {
                    put("status", response.status)
                    put("headers", buildJsonObject { response.headers.forEach { (k, v) -> put(k, v) } })
                    put("bodyBase64", Base64.getEncoder().encodeToString(response.body))
                }
            }
            "download.open" -> {
                if ("entry" in args) throw Problem("UNSUPPORTED_OPERATION")
                fields("threadId", "messageId", "reference")
                val thread = string(args, "threadId"); val message = string(args, "messageId"); val reference = string(args, "reference")
                if (listOf(thread, message, reference).any(::secret)) throw Problem("INVALID_REQUEST")
                beforeBroker(); val pending = downloads.prepare(verified.verifiedPolicy, thread, message, reference, false)
                call.setAbort { pending.cancel() }; call.ensureActive()
                val opened = pending.execute()
                call.setAbort { downloads.cancel(opened.transfer) }; call.ensureActive()
                if (secret(opened.filename) || secret(opened.contentType)) { downloads.cancel(opened.transfer); throw Problem("INVALID_RESPONSE") }
                buildJsonObject { put("transfer", opened.transfer); put("contentType", opened.contentType); put("byteCount", opened.byteCount); put("filename", opened.filename) }
            }
            "download.read" -> {
                fields("transfer", "maxBytes"); val max = number(args, "maxBytes")
                if (max !in 1..65536) throw Problem("INVALID_REQUEST")
                val handle = transfer(); beforeBroker(); val read = downloads.read(handle, max.toInt())
                buildJsonObject { put("sequence", read.sequence); put("bytesBase64", Base64.getEncoder().encodeToString(read.bytes)); put("eof", read.eof) }
            }
            "transfer.cancel" -> {
                fields("transfer"); val handle = transfer()
                beforeBroker(); val cancelled = uploads.cancel(handle) || downloads.cancel(handle)
                buildJsonObject { put("cancelled", cancelled) }
            }
            "cancel" -> {
                fields("requestId"); val requestId = string(args, "requestId")
                if (!ID.matches(requestId)) throw Problem("INVALID_REQUEST")
                val target = resolveRequest(requestId)
                val cancelled = target?.takeIf { it.matchesRequest(this, requestId) }?.cancel() ?: false
                buildJsonObject { put("cancelled", cancelled) }
            }
            else -> throw Problem("UNSUPPORTED_OPERATION")
        }
    }
    override fun close() {
        var failure: Throwable? = null
        try { uploads.close() } catch (error: Throwable) { failure = error }
        try { downloads.close() } catch (error: Throwable) {
            if (failure == null) failure = error else if (failure !== error) failure.addSuppressed(error)
        }
        failure?.let { throw it }
    }

    /** Only the joint owner may call this after every owned operation has settled. */
    internal fun closeAfterOwnedWork() {
        try { close() } finally { stagingCleanup.retryAfterClose() }
    }

    /** Only a correctly scoped envelope with the expected handle fields can cancel a transfer. */
    private fun initialAbort(envelope: JsonObject): (() -> Unit)? {
        return try {
            if (envelope.keys != setOf("v", "id", "context", "op", "args") || number(envelope, "v") != 1L ||
                string(envelope, "context") != context || !ID.matches(string(envelope, "id"))) return null
            val op = string(envelope, "op")
            val args = envelope["args"] as? JsonObject ?: return null
            val expected = when (op) {
                "upload.write" -> setOf("transfer", "sequence", "bytesBase64")
                "upload.finish" -> setOf("transfer")
                "download.read" -> setOf("transfer", "maxBytes")
                else -> return null
            }
            if (args.keys != expected) return null
            val handle = string(args, "transfer")
            if (!UUID.matches(handle)) return null
            if (op == "download.read") ({ downloads.cancel(handle); Unit }) else ({ uploads.cancel(handle); Unit })
        } catch (_: Problem) { null }
    }

    private class Problem(val code: String, val status: Int? = null) : Exception()
    private fun string(obj: JsonObject, key: String) = (obj[key] as? JsonPrimitive)?.takeIf { it.isString }?.content ?: throw Problem("INVALID_REQUEST")
    private fun number(obj: JsonObject, key: String): Long {
        val value = obj[key] as? JsonPrimitive ?: throw Problem("INVALID_REQUEST")
        if (value.isString || !INTEGER.matches(value.content)) throw Problem("INVALID_REQUEST")
        return value.content.toLongOrNull() ?: throw Problem("INVALID_REQUEST")
    }
    private fun secret(s: String) = secrets.any { s.contains(it) }
    private fun containsSecret(root: JsonElement): Boolean {
        val remaining = ArrayDeque<JsonElement>(); remaining.add(root)
        while (remaining.isNotEmpty()) when (val e = remaining.removeLast()) {
            is JsonObject -> e.forEach { (k, v) -> if (secret(k)) return true else remaining.add(v) }
            is JsonArray -> e.forEach { remaining.add(it) }
            is JsonPrimitive -> if (e.isString && secret(e.content)) return true
        }
        return false
    }
    private fun reply(id: String, result: JsonObject?, error: Problem?) = buildJsonObject {
        put("v", 1); put("id", id); put("context", context); put("ok", error == null)
        if (error == null) put("result", result!!) else put("error", buildJsonObject {
            put("code", error.code); put("retryable", false); error.status?.let { put("httpStatus", it) }
        })
    }.toString()
    companion object {
        private val CANCELLABLE = setOf("upload.open", "upload.write", "upload.finish", "download.open", "download.read")
        private val ID = Regex("[A-Za-z0-9_-]{1,64}")
        private val UUID = Regex("[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")
        private val INTEGER = Regex("-?(?:0|[1-9][0-9]*)")
    }
}

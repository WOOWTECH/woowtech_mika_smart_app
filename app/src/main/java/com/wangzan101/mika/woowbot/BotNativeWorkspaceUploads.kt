package com.wangzan101.mika.woowbot

import java.io.Closeable
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.util.Locale
import java.util.UUID
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.TimeUnit
import okhttp3.Authenticator
import okhttp3.CookieJar
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.RequestBody.Companion.asRequestBody

/** Unwired candidate upload store; one instance belongs to one verified document generation. */
internal class BotNativeWorkspaceUploads(
    origin: String,
    private val token: String,
    private val privateDirectory: File,
    client: OkHttpClient = OkHttpClient(),
    private val idleTimeoutMs: Long = 60000,
    private val quota: BotNativeWorkspaceTransferQuota = BotNativeWorkspaceTransferQuota(),
    private val afterWriteForTest: () -> Unit = {},
    private val cleanup: BotNativeWorkspaceStagingCleanup = BotNativeWorkspaceStagingCleanup(),
) : Closeable {
    private val origin = BotOrigin.parse(origin).also { require(it.value.startsWith("https://")) }.value
    private val client = client.newBuilder().cookieJar(CookieJar.NO_COOKIES).cache(null)
        .authenticator(Authenticator.NONE).proxyAuthenticator(Authenticator.NONE).followRedirects(false).followSslRedirects(false)
        .retryOnConnectionFailure(false).callTimeout(0, TimeUnit.MILLISECONDS)
        .readTimeout(60, TimeUnit.SECONDS).writeTimeout(60, TimeUnit.SECONDS).build()
    private class Entry(val target: String, val contentType: String, val expected: Long, val file: File, val fileToken: BotNativeWorkspaceStagingCleanup.FileToken,
        val output: FileOutputStream, val lease: BotNativeWorkspaceTransferQuota.Lease) {
        var bytes = 0L
        var sequence = 0
        var pending: BotNativeWorkspaceHttp.Pending? = null
        var timer: ScheduledFuture<*>? = null
        var timerGeneration = 0L
    }
    private val entries = mutableMapOf<String, Entry>()
    private var closed = false

    init {
        require(token.isNotBlank() && token.none { it.isISOControl() })
        require(privateDirectory.isDirectory)
        require(idleTimeoutMs in 1..60000)
    }

    data class Ack(val nextSequence: Int, val acceptedBytes: Long)

    @Synchronized fun open(policy: String?, target: String, contentType: String, byteCount: Long): String {
        if (closed) throw failure("SESSION_ENDED")
        cleanup.check()
        if (contentType.toByteArray(Charsets.UTF_8).size > 2048) throw failure("TOO_LARGE")
        if (!BotNativeWorkspaceRoutes.allows(policy, "upload.open", "POST", target, contentType)) throw failure("FORBIDDEN_ROUTE")
        if (byteCount < 0 || byteCount > FILE_LIMIT) throw failure("TOO_LARGE")
        if (entries.size >= TRANSFER_LIMIT) throw failure("BUSY")
        val lease = quota.acquire()
        val file = try { File.createTempFile("workspace-upload-", ".tmp", privateDirectory) }
            catch (_: Exception) { lease.close(); throw failure("NETWORK_FAILURE") }
        val fileToken = cleanup.track(file)
        val output = try { FileOutputStream(file) } catch (_: Exception) {
            cleanup.erase(fileToken); lease.close(); cleanup.check(); throw failure("NETWORK_FAILURE")
        }
        val handle = UUID.randomUUID().toString()
        val entry = Entry(target, contentType, byteCount, file, fileToken, output, lease)
        entries[handle] = entry
        scheduleIdle(handle, entry)
        return handle
    }

    @Synchronized fun write(handle: String, sequence: Int, chunk: ByteArray): Ack {
        if (closed) throw failure("SESSION_ENDED")
        val entry = entries[handle] ?: throw failure("INVALID_REQUEST")
        if (entry.pending != null || sequence != entry.sequence || chunk.isEmpty()) throw failure("INVALID_REQUEST")
        if (chunk.size > CHUNK_LIMIT || entry.bytes + chunk.size > entry.expected) throw failure("TOO_LARGE")
        try { entry.output.write(chunk) } catch (_: IOException) { discard(handle, entry); throw failure("NETWORK_FAILURE") }
        entry.bytes += chunk.size
        entry.sequence++
        afterWriteForTest()
        scheduleIdle(handle, entry)
        return Ack(entry.sequence, entry.bytes)
    }

    fun finish(handle: String): BotNativeWorkspaceHttp.Response {
        val entry: Entry
        val pending: BotNativeWorkspaceHttp.Pending
        synchronized(this) {
            if (closed) throw failure("SESSION_ENDED")
            entry = entries[handle] ?: throw failure("INVALID_REQUEST")
            if (entry.pending != null || entry.bytes != entry.expected) throw failure("INVALID_REQUEST")
            entry.timerGeneration++
            entry.timer?.cancel(false)
            try { entry.output.close() } catch (_: IOException) { discard(handle, entry); throw failure("NETWORK_FAILURE") }
            val mediaType = entry.contentType.substringBefore(';').trimEnd(' ', '\t').lowercase(Locale.ROOT) +
                if (';' in entry.contentType) "; charset=utf-8" else ""
            val request = Request.Builder().url(origin + entry.target).header("Authorization", "Bearer $token")
                .post(entry.file.asRequestBody(mediaType.toMediaType())).build()
            pending = BotNativeWorkspaceHttp.Pending(client.newCall(request))
            entry.pending = pending
        }
        try { return pending.execute() }
        finally { synchronized(this) { discard(handle, entry) } }
    }

    @Synchronized fun cancel(handle: String): Boolean {
        val entry = entries[handle] ?: return false
        if (entry.pending != null) entry.pending!!.cancel() else discard(handle, entry)
        cleanup.check()
        return true
    }

    @Synchronized override fun close() {
        if (closed) { cleanup.check(); return }
        closed = true
        entries.toMap().forEach { (handle, entry) ->
            if (entry.pending != null) entry.pending!!.cancel() else discard(handle, entry)
        }
        cleanup.check()
    }

    private fun discard(handle: String, entry: Entry) {
        entries.remove(handle)
        entry.timerGeneration++
        entry.timer?.cancel(false)
        runCatching { entry.output.close() }
        cleanup.erase(entry.fileToken)
        entry.lease.close()
    }

    /** Called under this instance's monitor; a generation prevents an old timer from deleting a renewed transfer. */
    private fun scheduleIdle(handle: String, entry: Entry) {
        entry.timer?.cancel(false)
        val generation = ++entry.timerGeneration
        entry.timer = IDLE_TIMER.schedule({ synchronized(this) {
            if (entries[handle] === entry && entry.pending == null && entry.timerGeneration == generation) discard(handle, entry)
        } }, idleTimeoutMs, TimeUnit.MILLISECONDS)
    }

    private fun failure(code: String) = BotNativeWorkspaceHttp.Failure(code)

    companion object {
        private const val FILE_LIMIT = 64L * 1024 * 1024
        private const val CHUNK_LIMIT = 64 * 1024
        private const val TRANSFER_LIMIT = 2
        private val IDLE_TIMER = ScheduledThreadPoolExecutor(1) { runnable ->
            Thread(runnable, "workspace-upload-idle").apply { isDaemon = true }
        }.apply { removeOnCancelPolicy = true }
    }
}

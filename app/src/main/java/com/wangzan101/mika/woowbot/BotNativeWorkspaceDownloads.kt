package com.wangzan101.mika.woowbot

import java.io.Closeable
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.util.UUID
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.TimeUnit
import javax.net.ssl.SSLException
import okhttp3.Authenticator
import okhttp3.Call
import okhttp3.CookieJar
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.MediaType.Companion.toMediaType

/** Candidate only: caller must bind policy, session, selected service and document generation. */
internal class BotNativeWorkspaceDownloads(
    origin: String,
    private val token: String,
    private val privateDirectory: File,
    client: OkHttpClient = OkHttpClient(),
    private val quota: BotNativeWorkspaceTransferQuota = BotNativeWorkspaceTransferQuota(),
    private val fileLimit: Long = 64L * 1024 * 1024,
    private val idleTimeoutMs: Long = 60000,
    private val afterReadForTest: () -> Unit = {},
    private val cleanup: BotNativeWorkspaceStagingCleanup = BotNativeWorkspaceStagingCleanup(),
) : Closeable {
    private val origin = BotOrigin.parse(origin).also { require(it.value.startsWith("https://")) }.value
    private val client = client.newBuilder().cookieJar(CookieJar.NO_COOKIES).cache(null)
        .authenticator(Authenticator.NONE).proxyAuthenticator(Authenticator.NONE)
        .followRedirects(false).followSslRedirects(false).retryOnConnectionFailure(false)
        .callTimeout(0, TimeUnit.MILLISECONDS).readTimeout(60, TimeUnit.SECONDS).writeTimeout(60, TimeUnit.SECONDS).build()
    private class Entry(val file: File, val fileToken: BotNativeWorkspaceStagingCleanup.FileToken, val lease: BotNativeWorkspaceTransferQuota.Lease, val call: Call) {
        var input: FileInputStream? = null
        var timer: ScheduledFuture<*>? = null
        var timerGeneration = 0L
        var sequence = 0L
        var eof = false
        var started = false
    }
    private val entries = mutableMapOf<String, Entry>()
    private var closed = false
    init {
        require(token.isNotBlank() && token.none { it.isISOControl() })
        require(privateDirectory.isDirectory && fileLimit in 1..(64L * 1024 * 1024) && idleTimeoutMs in 1..60000)
    }
    class Failure(val code: String, val httpStatus: Int? = null) : IOException(code)
    data class Opened(val transfer: String, val contentType: String, val byteCount: Long, val filename: String)
    data class Read(val sequence: Long, val bytes: ByteArray, val eof: Boolean)

    /** A pending call can be cancelled individually before a transfer handle exists. */
    inner class Pending internal constructor(private val handle: String) {
        fun cancel(): Boolean = synchronized(this@BotNativeWorkspaceDownloads) {
            val item = entries[handle] ?: return@synchronized false
            item.call.cancel()
            if (!item.started) discard(handle, item)
            cleanup.check()
            true
        }
        fun execute(): Opened {
            val item = synchronized(this@BotNativeWorkspaceDownloads) {
                val value = entries[handle] ?: throw Failure("CANCELLED")
                if (value.call.isCanceled()) throw Failure("CANCELLED")
                if (value.started) throw Failure("INVALID_REQUEST")
                value.started = true
                value
            }
            return executePending(handle, item)
        }
    }

    fun open(policy: String?, threadId: String, messageId: String, reference: String, entryPresent: Boolean): Opened =
        prepare(policy, threadId, messageId, reference, entryPresent).execute()

    fun prepare(policy: String?, threadId: String, messageId: String, reference: String, entryPresent: Boolean): Pending {
        val prepared = try { BotNativeWorkspaceDownloadRequest.prepare(policy, threadId, messageId, reference, entryPresent) }
            catch (e: BotNativeWorkspaceHttp.Failure) { throw Failure(e.code) }
        val request = Request.Builder().url(origin + prepared.target).header("Authorization", "Bearer $token")
            .post(prepared.body.toRequestBody("application/json".toMediaType())).build()
        val handle = UUID.randomUUID().toString()
        synchronized(this) {
            if (closed) throw Failure("SESSION_ENDED")
            cleanup.check()
            val lease = try { quota.acquire() } catch (e: BotNativeWorkspaceHttp.Failure) { throw Failure(e.code) }
            val file = try { File.createTempFile("workspace-download-", ".tmp", privateDirectory) }
                catch (_: IOException) { lease.close(); throw Failure("NETWORK_FAILURE") }
            val item = Entry(file, cleanup.track(file), lease, client.newCall(request))
            entries[handle] = item
            return Pending(handle)
        }
    }

    /** Network and bounded staging; call off the UI thread. */
    private fun executePending(handle: String, item: Entry): Opened {
        var completed = false
        try {
            val opened = item.call.execute().use { response ->
                if (response.code in 300..399) throw Failure("REDIRECT_REFUSED")
                if (response.code != 200) throw Failure(if (response.code == 401) "SESSION_ENDED" else "DOWNLOAD_REFUSED", response.code)
                // This is checked after OkHttp parses headers, not a parser-level allocation cap.
                var headersSize = 0
                for (i in 0 until response.headers.size) {
                    headersSize += response.headers.name(i).toByteArray(Charsets.UTF_8).size + response.headers.value(i).toByteArray(Charsets.UTF_8).size
                    if (headersSize > 16384) throw Failure("TOO_LARGE")
                }
                val contentTypes = response.headers.values("Content-Type")
                if (contentTypes.size > 1 || contentTypes.any { it.toByteArray(Charsets.UTF_8).size > 2048 || it.any { char -> char.isISOControl() && char != '\t' } }) throw Failure("INVALID_REQUEST")
                val contentType = contentTypes.firstOrNull() ?: "application/octet-stream"
                val lengths = response.headers.values("Content-Length")
                if (lengths.size > 1) throw Failure("INVALID_REQUEST")
                val expected = lengths.firstOrNull()?.let {
                    if (!it.matches(Regex("[0-9]{1,19}"))) throw Failure("INVALID_REQUEST")
                    it.toLongOrNull() ?: throw Failure("TOO_LARGE")
                }
                if (expected != null && expected > fileLimit) throw Failure("TOO_LARGE")
                val body = response.body ?: throw Failure("NETWORK_FAILURE")
                var size = 0L
                FileOutputStream(item.file).use { output -> body.byteStream().use { input ->
                    val buffer = ByteArray(65536)
                    while (true) {
                        val n = input.read(buffer)
                        if (n < 0) break
                        if (item.call.isCanceled()) throw Failure("CANCELLED")
                        size += n
                        if (size > fileLimit || (expected != null && size > expected)) throw Failure("TOO_LARGE")
                        output.write(buffer, 0, n)
                    }
                } }
                if (expected != null && size != expected) throw Failure("NETWORK_FAILURE")
                Opened(handle, contentType, size, BotNativeWorkspaceFilename.fromContentDisposition(response.headers.values("Content-Disposition")))
            }
            synchronized(this) {
                if (closed || entries[handle] !== item || item.call.isCanceled()) throw Failure("CANCELLED")
                item.input = FileInputStream(item.file)
                scheduleIdle(handle, item)
                completed = true
            }
            return opened
        } catch (e: Failure) { throw e }
          catch (_: SSLException) { throw Failure("TLS_FAILURE") }
          catch (_: IOException) { throw Failure(if (item.call.isCanceled()) "CANCELLED" else "NETWORK_FAILURE") }
          finally { if (!completed) synchronized(this) { discard(handle, item) } }
    }

    @Synchronized fun read(handle: String, maxBytes: Int): Read {
        if (closed) throw Failure("SESSION_ENDED")
        if (maxBytes !in 1..65536) throw Failure("INVALID_REQUEST")
        val item = entries[handle] ?: throw Failure("INVALID_REQUEST")
        val input = item.input ?: throw Failure("BUSY")
        if (item.eof) throw Failure("INVALID_REQUEST")
        val buffer = ByteArray(maxBytes)
        val count = try { input.read(buffer) } catch (_: IOException) { discard(handle, item); throw Failure("NETWORK_FAILURE") }
        val eof = count < 0
        if (eof) item.eof = true
        afterReadForTest()
        scheduleIdle(handle, item)
        return Read(item.sequence++, if (eof) byteArrayOf() else buffer.copyOf(count), eof)
    }
    @Synchronized fun cancel(handle: String): Boolean {
        val item = entries[handle] ?: return false
        if (item.input == null) { item.call.cancel(); if (!item.started) discard(handle, item) } else discard(handle, item)
        cleanup.check()
        return true
    }
    @Synchronized override fun close() {
        if (closed) { cleanup.check(); return }
        closed = true
        entries.toMap().forEach { (handle, item) -> if (item.input == null) { item.call.cancel(); if (!item.started) discard(handle, item) } else discard(handle, item) }
        cleanup.check()
    }
    private fun discard(handle: String, item: Entry) {
        if (entries[handle] !== item) return
        entries.remove(handle); item.timerGeneration++; item.timer?.cancel(false)
        runCatching { item.input?.close() }; cleanup.erase(item.fileToken); item.lease.close()
    }
    private fun scheduleIdle(handle: String, item: Entry) {
        item.timer?.cancel(false)
        val generation = ++item.timerGeneration
        item.timer = IDLE_TIMER.schedule({ synchronized(this) {
            if (entries[handle] === item && item.timerGeneration == generation) discard(handle, item)
        } }, idleTimeoutMs, TimeUnit.MILLISECONDS)
    }
    companion object {
        private val IDLE_TIMER = ScheduledThreadPoolExecutor(1) { runnable ->
            Thread(runnable, "workspace-download-idle").apply { isDaemon = true }
        }.apply { removeOnCancelPolicy = true }
    }
}

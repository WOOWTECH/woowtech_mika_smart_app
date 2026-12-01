package com.wangzan101.mika.woowbot

import java.io.Closeable
import java.io.IOException
import java.util.UUID
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import javax.net.ssl.SSLException
import okhttp3.Authenticator
import okhttp3.Call
import okhttp3.CookieJar
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response

/** Unwired SSE transport; the caller must independently verify and bind the document/session. */
internal class BotNativeWorkspaceEvents(origin: String, private val token: String, client: OkHttpClient = OkHttpClient(),
    private val openTimeoutMs: Long = 30000) : Closeable {
    private val origin = BotOrigin.parse(origin).also { require(it.value.startsWith("https://")) }.value
    private val client = client.newBuilder().cookieJar(CookieJar.NO_COOKIES).cache(null)
        .authenticator(Authenticator.NONE).proxyAuthenticator(Authenticator.NONE).followRedirects(false).followSslRedirects(false)
        .retryOnConnectionFailure(false).callTimeout(0, TimeUnit.MILLISECONDS).readTimeout(0, TimeUnit.MILLISECONDS).build()
    private val lock = Object()
    private var closed = false
    private var opening: Call? = null
    private var active: Stream? = null

    init { require(token.isNotBlank() && token.none { it.isISOControl() }); require(openTimeoutMs in 1..30000) }

    class Failure(val code: String, val httpStatus: Int? = null) : IOException(code)
    data class Opened(val stream: String, val contentType: String = "text/event-stream")
    data class Read(val stream: String, val sequence: Long, val bytes: ByteArray, val eof: Boolean, val timedOut: Boolean)

    /** Must run off the UI thread. A failed opening never leaves a stream active. */
    fun open(policy: String?, target: String, lastEventId: String?): Opened {
        if (!BotNativeWorkspaceRoutes.allows(policy, "events.open", "GET", target, null)) throw Failure("FORBIDDEN_ROUTE")
        if (lastEventId != null && !CURSOR.matches(lastEventId)) throw Failure("INVALID_REQUEST")
        val request = Request.Builder().url(origin + target).header("Authorization", "Bearer $token")
            .header("Accept", "text/event-stream").apply { if (lastEventId != null) header("Last-Event-ID", lastEventId) }.build()
        val call = client.newCall(request)
        synchronized(lock) {
            if (closed) throw Failure("SESSION_ENDED")
            if (opening != null || active != null) throw Failure("BUSY")
            opening = call
        }
        var response: Response? = null
        val timedOut = AtomicBoolean(false)
        val timeout = OPEN_TIMEOUT.schedule({ timedOut.set(true); call.cancel() }, openTimeoutMs, TimeUnit.MILLISECONDS)
        try {
            val received = call.execute()
            response = received
            if (!timeout.cancel(false) || timedOut.get()) { call.cancel(); throw Failure("NETWORK_FAILURE") }
            if (received.code in 300..399) throw Failure("REDIRECT_REFUSED")
            if (received.code != 200) throw Failure("NETWORK_FAILURE", received.code)
            val headerBytes = (0 until received.headers.size).sumOf { index ->
                received.headers.name(index).toByteArray(Charsets.UTF_8).size + received.headers.value(index).toByteArray(Charsets.UTF_8).size
            }
            // OkHttp parsed the headers already; this is not a parser-before-allocation cap.
            if (headerBytes > 16384) throw Failure("TOO_LARGE")
            val types = received.headers.values("Content-Type")
            if (types.size != 1 || types[0].toByteArray(Charsets.UTF_8).size > 2048 ||
                !EVENT_TYPE.matches(types[0]) || received.body == null) throw Failure("UNSUPPORTED_MEDIA_TYPE")
            val stream = Stream(UUID.randomUUID().toString(), call, received)
            synchronized(lock) {
                if (closed || opening !== call) throw Failure("SESSION_ENDED")
                opening = null
                active = stream
                stream.start()
            }
            response = null // Stream now owns it.
            return Opened(stream.handle)
        } catch (error: Failure) { throw error }
          catch (_: SSLException) { throw Failure("TLS_FAILURE") }
          catch (_: IOException) { throw Failure(if (call.isCanceled() && !timedOut.get()) "CANCELLED" else "NETWORK_FAILURE") }
          finally { timeout.cancel(false); synchronized(lock) { if (opening === call) opening = null }; runCatching { response?.close() } }
    }

    fun read(handle: String, maxBytes: Int, waitMs: Long): Read {
        if (maxBytes !in 1..CHUNK_LIMIT || waitMs !in 0..15000) throw Failure("INVALID_REQUEST")
        val stream = synchronized(lock) {
            if (closed) throw Failure("SESSION_ENDED")
            active?.takeIf { it.handle == handle } ?: throw Failure("INVALID_REQUEST")
        }
        return stream.read(maxBytes, waitMs)
    }

    fun close(handle: String): Boolean {
        val stream = synchronized(lock) {
            val value = active?.takeIf { it.handle == handle } ?: return false
            active = null
            value
        }
        stream.close()
        return true
    }

    override fun close() {
        val stream = synchronized(lock) {
            if (closed) return
            closed = true
            opening?.cancel(); opening = null
            val value = active; active = null
            value
        }
        stream?.close()
    }

    private class Stream(val handle: String, private val call: Call, private val response: Response) : Closeable {
        private val monitor = Object()
        private val buffer = ByteArray(QUEUE_LIMIT)
        private var head = 0
        private var length = 0
        private var ended = false
        private var stopped = false
        private var error: String? = null
        private var reading = false
        private var sequence = 0L

        fun start() {
            Thread({ pump() }, "workspace-sse").apply { isDaemon = true; start() }
        }

        private fun pump() {
            try {
                val source = response.body!!.byteStream()
                val bytes = ByteArray(8192)
                while (true) {
                    val available = synchronized(monitor) {
                        while (length == buffer.size && !stopped) monitor.wait()
                        if (stopped) return
                        minOf(bytes.size, buffer.size - length)
                    }
                    val count = source.read(bytes, 0, available)
                    if (count < 0) break
                    var offset = 0
                    while (offset < count) synchronized(monitor) {
                        while (length == buffer.size && !stopped) monitor.wait()
                        if (stopped) return
                        val tail = (head + length) % buffer.size
                        val take = minOf(count - offset, buffer.size - length, buffer.size - tail)
                        System.arraycopy(bytes, offset, buffer, tail, take)
                        length += take; offset += take
                        monitor.notifyAll()
                    }
                }
            } catch (_: IOException) {
                synchronized(monitor) { if (!stopped) error = "NETWORK_FAILURE" }
            } catch (_: InterruptedException) {
                synchronized(monitor) { if (!stopped) error = "CANCELLED" }
                Thread.currentThread().interrupt()
            } finally {
                runCatching { response.close() }
                synchronized(monitor) { ended = true; monitor.notifyAll() }
            }
        }

        fun read(maxBytes: Int, waitMs: Long): Read = synchronized(monitor) {
            if (stopped) throw Failure("CANCELLED")
            if (reading) throw Failure("BUSY")
            reading = true
            try {
                val deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(waitMs)
                while (length == 0 && !ended && !stopped) {
                    val remaining = deadline - System.nanoTime()
                    if (remaining <= 0) break
                    TimeUnit.NANOSECONDS.timedWait(monitor, remaining)
                }
                if (stopped) throw Failure("CANCELLED")
                if (length == 0 && error != null) throw Failure(error!!)
                val take = minOf(maxBytes, length)
                val out = ByteArray(take)
                val first = minOf(take, buffer.size - head)
                System.arraycopy(buffer, head, out, 0, first)
                if (first < take) System.arraycopy(buffer, 0, out, first, take - first)
                head = (head + take) % buffer.size; length -= take
                monitor.notifyAll()
                Read(handle, sequence++, out, eof = ended && length == 0 && error == null,
                    timedOut = take == 0 && !ended)
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt(); throw Failure("CANCELLED")
            } finally { reading = false }
        }

        override fun close() {
            synchronized(monitor) { stopped = true; buffer.fill(0); length = 0; monitor.notifyAll() }
            call.cancel()
            runCatching { response.close() }
        }
    }

    companion object {
        private const val QUEUE_LIMIT = 256 * 1024
        private const val CHUNK_LIMIT = 64 * 1024
        private val CURSOR = Regex("[A-Za-z0-9:_-]{1,128}")
        private val EVENT_TYPE = Regex("text/event-stream(?:[ \\t]*;[ \\t]*charset[ \\t]*=[ \\t]*utf-8)?", RegexOption.IGNORE_CASE)
        private val OPEN_TIMEOUT = ScheduledThreadPoolExecutor(1) { runnable ->
            Thread(runnable, "workspace-sse-open-timeout").apply { isDaemon = true }
        }.apply { removeOnCancelPolicy = true }
    }
}

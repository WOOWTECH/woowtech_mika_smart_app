package com.wangzan101.mika.woowbot

import java.io.Closeable
import java.io.IOException
import java.util.UUID
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CompletionException
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import javax.net.ssl.SSLException
import okhttp3.Authenticator
import okhttp3.Call
import okhttp3.Callback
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
    private val closing = LinkedHashSet<Stream>()
    private var closeFailure: Throwable? = null
    private fun rememberCloseFailure(error: Throwable) = synchronized(lock) { if (closeFailure == null) closeFailure = error }

    init { require(token.isNotBlank() && token.none { it.isISOControl() }); require(openTimeoutMs in 1..30000) }

    class Failure(val code: String, val httpStatus: Int? = null) : IOException(code)
    data class Opened(val stream: String, val contentType: String = "text/event-stream")
    data class Read(val stream: String, val sequence: Long, val bytes: ByteArray, val eof: Boolean, val timedOut: Boolean)

    /** Single-use per-request cancellation, including before the blocking call begins. */
    class Cancellation {
        private val lock = Any()
        private var cancelled = false
        private var action: (() -> Unit)? = null
        private var failure: Throwable? = null
        fun cancel() { markCancelled()?.invoke() }
        /** Mark under the owner boundary; run the possibly blocking cleanup outside it. */
        internal fun markCancelled(): (() -> Unit)? = synchronized(lock) {
            if (cancelled) null else { cancelled = true; action }
        }
        internal fun isCancelled() = synchronized(lock) { cancelled }
        internal fun failure() = synchronized(lock) { failure }
        internal fun recordFailure(error: Throwable) { synchronized(lock) { if (failure == null) failure = error } }
        internal fun attach(block: () -> Unit) {
            val now = synchronized(lock) { action = block; cancelled }
            if (now) try { block() } catch (error: Throwable) { recordFailure(error); throw error }
        }
    }

    /** Must run off the UI thread. A failed opening never leaves a stream active. */
    fun open(policy: String?, target: String, lastEventId: String?, cancellation: Cancellation = Cancellation()): Opened {
        if (!BotNativeWorkspaceRoutes.allows(policy, "events.open", "GET", target, null)) throw Failure("FORBIDDEN_ROUTE")
        if (lastEventId != null && !CURSOR.matches(lastEventId)) throw Failure("INVALID_REQUEST")
        val request = Request.Builder().url(origin + target).header("Authorization", "Bearer $token")
            .header("Accept", "text/event-stream").apply { if (lastEventId != null) header("Last-Event-ID", lastEventId) }.build()
        val call = client.newCall(request)
        cancellation.attach { call.cancel() }
        if (cancellation.isCancelled()) throw Failure("CANCELLED")
        synchronized(lock) {
            if (closed) throw Failure("SESSION_ENDED")
            if (cancellation.isCancelled()) throw Failure("CANCELLED")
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
                if (cancellation.isCancelled()) throw Failure("CANCELLED")
                opening = null
                active = stream
                stream.start()
            }
            response = null // Stream now owns it.
            cancellation.attach {
                call.cancel()
                retireStream(stream)
            }
            if (cancellation.isCancelled()) throw Failure("CANCELLED")
            return Opened(stream.handle)
        } catch (error: Failure) { throw error }
          catch (_: SSLException) { throw Failure("TLS_FAILURE") }
          catch (_: IOException) { throw Failure(if (call.isCanceled() && !timedOut.get()) "CANCELLED" else "NETWORK_FAILURE") }
          finally { timeout.cancel(false); synchronized(lock) { if (opening === call) opening = null }; runCatching { response?.close() } }
    }

    /** Enqueues actual network work promptly at the caller's owner boundary. */
    fun enqueueOpen(policy: String?, target: String, lastEventId: String?, cancellation: Cancellation,
        complete: (Result<Opened>) -> Unit): Failure? {
        if (!BotNativeWorkspaceRoutes.allows(policy, "events.open", "GET", target, null)) return Failure("FORBIDDEN_ROUTE")
        if (lastEventId != null && !CURSOR.matches(lastEventId)) return Failure("INVALID_REQUEST")
        val request = Request.Builder().url(origin + target).header("Authorization", "Bearer $token")
            .header("Accept", "text/event-stream").apply { if (lastEventId != null) header("Last-Event-ID", lastEventId) }.build()
        val call = client.newCall(request)
        cancellation.attach { call.cancel() }
        synchronized(lock) {
            if (closed) return Failure("SESSION_ENDED")
            if (cancellation.isCancelled()) return Failure("CANCELLED")
            if (opening != null || active != null) return Failure("BUSY")
            opening = call
        }
        val timedOut = AtomicBoolean(false)
        val timeout = OPEN_TIMEOUT.schedule({ timedOut.set(true); call.cancel() }, openTimeoutMs, TimeUnit.MILLISECONDS)
        fun clear() { synchronized(lock) { if (opening === call) opening = null } }
        try {
            call.enqueue(object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    timeout.cancel(false); clear()
                    complete(Result.failure(Failure(if (call.isCanceled() && !timedOut.get()) "CANCELLED" else if (e is SSLException) "TLS_FAILURE" else "NETWORK_FAILURE")))
                }
                override fun onResponse(call: Call, received: Response) {
                    var owned = false
                    val result = try {
                        if (!timeout.cancel(false) || timedOut.get()) throw Failure("NETWORK_FAILURE")
                        if (cancellation.isCancelled()) throw Failure("CANCELLED")
                        if (received.code in 300..399) throw Failure("REDIRECT_REFUSED")
                        if (received.code != 200) throw Failure("NETWORK_FAILURE", received.code)
                        val headerBytes = (0 until received.headers.size).sumOf { i ->
                            received.headers.name(i).toByteArray(Charsets.UTF_8).size + received.headers.value(i).toByteArray(Charsets.UTF_8).size
                        }
                        if (headerBytes > 16384) throw Failure("TOO_LARGE")
                        val types = received.headers.values("Content-Type")
                        if (types.size != 1 || types[0].toByteArray(Charsets.UTF_8).size > 2048 ||
                            !EVENT_TYPE.matches(types[0]) || received.body == null) throw Failure("UNSUPPORTED_MEDIA_TYPE")
                        val stream = Stream(UUID.randomUUID().toString(), call, received)
                        synchronized(lock) {
                            if (closed || opening !== call) throw Failure("SESSION_ENDED")
                            if (cancellation.isCancelled()) throw Failure("CANCELLED")
                            opening = null; active = stream; stream.start(); owned = true
                        }
                        cancellation.attach {
                            call.cancel()
                            retireStream(stream)
                        }
                        if (cancellation.isCancelled()) throw Failure("CANCELLED")
                        Result.success(Opened(stream.handle))
                    } catch (e: Failure) { Result.failure(e) }
                      catch (_: Exception) { Result.failure(Failure("NETWORK_FAILURE")) }
                    clear()
                    // ResponseBody.close() suppresses IOExceptions; close its source directly
                    // so a late response's failed cleanup remains observable to cancellation.
                    if (!owned) try { received.body?.source()?.close() } catch (error: Exception) {
                        cancellation.recordFailure(error); rememberCloseFailure(error)
                    }
                    complete(result)
                }
            })
        } catch (_: Exception) {
            timeout.cancel(false); clear(); call.cancel()
            return Failure("NETWORK_FAILURE")
        }
        return null
    }

    fun read(handle: String, maxBytes: Int, waitMs: Long, cancellation: Cancellation = Cancellation()): Read {
        if (maxBytes !in 1..CHUNK_LIMIT || waitMs !in 0..15000) throw Failure("INVALID_REQUEST")
        val stream = synchronized(lock) {
            if (closed) throw Failure("SESSION_ENDED")
            active?.takeIf { it.handle == handle } ?: throw Failure("INVALID_REQUEST")
        }
        return stream.read(maxBytes, waitMs, cancellation) { retireStream(stream) }
    }

    private fun retireStream(stream: Stream) {
        synchronized(lock) { if (active === stream) active = null; closing.add(stream) }
        try { stream.close() }
        catch (error: Throwable) { rememberCloseFailure(error); throw error }
        finally { synchronized(lock) { closing.remove(stream) } }
    }

    fun close(handle: String): Boolean {
        val stream = synchronized(lock) {
            val value = active?.takeIf { it.handle == handle } ?: return false
            active = null; closing.add(value)
            value
        }
        retireStream(stream)
        return true
    }

    override fun close() {
        val streams = synchronized(lock) {
            if (closed) return
            closed = true
            opening?.cancel(); opening = null
            active?.let { closing.add(it) }; active = null
            closing.toList()
        }
        streams.forEach { try { retireStream(it) } catch (_: Exception) { } }
        synchronized(lock) { closeFailure }?.let { throw it }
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
        private val responseCloseStarted = AtomicBoolean()
        private val responseClosed = CompletableFuture<Void>()

        private fun closeResponse() {
            if (responseCloseStarted.compareAndSet(false, true)) {
                try { response.body!!.source().close(); responseClosed.complete(null) }
                catch (error: Throwable) { responseClosed.completeExceptionally(error) }
            }
            try { responseClosed.join() } catch (error: CompletionException) { throw (error.cause ?: error) }
        }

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
                val closeFailed = runCatching { closeResponse() }.isFailure
                synchronized(monitor) {
                    if (closeFailed && !stopped && error == null) error = "NETWORK_FAILURE"
                    ended = true; monitor.notifyAll()
                }
            }
        }

        fun read(maxBytes: Int, waitMs: Long, cancellation: Cancellation, retireStream: () -> Unit): Read {
            // If cancellation arrives after bytes/sequence were consumed but before delivery,
            // retire this stream: retrying it would silently skip bytes or a sequence number.
            var committed = false
            cancellation.attach {
                val retire = synchronized(monitor) { monitor.notifyAll(); committed }
                if (retire) retireStream()
            }
            return synchronized(monitor) {
            if (stopped || cancellation.isCancelled()) throw Failure("CANCELLED")
            if (reading) throw Failure("BUSY")
            reading = true
            try {
                val deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(waitMs)
                while (length == 0 && !ended && !stopped && !cancellation.isCancelled()) {
                    val remaining = deadline - System.nanoTime()
                    if (remaining <= 0) break
                    TimeUnit.NANOSECONDS.timedWait(monitor, remaining)
                }
                if (stopped || cancellation.isCancelled()) throw Failure("CANCELLED")
                if (length == 0 && error != null) throw Failure(error!!)
                if (sequence > 9007199254740991L) throw Failure("TOO_LARGE")
                val take = minOf(maxBytes, length)
                val out = ByteArray(take)
                val first = minOf(take, buffer.size - head)
                System.arraycopy(buffer, head, out, 0, first)
                if (first < take) System.arraycopy(buffer, 0, out, first, take - first)
                head = (head + take) % buffer.size; length -= take
                monitor.notifyAll()
                committed = true
                Read(handle, sequence++, out, eof = ended && length == 0 && error == null,
                    timedOut = take == 0 && !ended)
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt(); throw Failure("CANCELLED")
            } finally { reading = false }
            }
        }

        override fun close() {
            synchronized(monitor) { stopped = true; buffer.fill(0); length = 0; monitor.notifyAll() }
            call.cancel()
            closeResponse()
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

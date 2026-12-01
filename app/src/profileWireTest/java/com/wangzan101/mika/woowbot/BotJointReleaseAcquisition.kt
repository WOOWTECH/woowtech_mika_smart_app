package com.wangzan101.mika.woowbot

import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.net.InetSocketAddress
import java.net.InetAddress
import java.net.URI
import java.net.Socket
import java.security.MessageDigest
import java.util.Base64
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.Semaphore
import java.util.concurrent.SynchronousQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory

/** Test-only acquisition. Call on a worker; this does not authorize execution or persist a floor. */
internal object BotJointReleaseAcquisition {
    private const val PREFIX = "/api/native-workspace/joint-release/v1"
    private val assetPath = Regex("[A-Za-z0-9._/-]{1,240}")
    private val tokenPattern = Regex("[A-Za-z0-9._~-]{1,4089}")
    private val names = listOf("bootstrap.mjs", "file-fetch.mjs", "renderer-client.mjs")
    private val admission = Semaphore(2)
    data class Authority(val binding: BotJointReleaseVerifier.Binding, val token: String) {
        override fun toString() = "Authority([redacted])"
    }
    interface Transport {
        fun get(origin: String, path: String, token: String, type: String, limit: Int, remainingMs: Long): ByteArray
    }
    data class Config(val authority: () -> Authority, val clock: () -> Long, val floor: () -> Long,
        val keys: Map<String, ByteArray>, val bundle: String, val mode: String,
        val transport: Transport = Https, val deadlineMs: Long = 120_000)

    @Suppress("UNCHECKED_CAST")
    private fun map(v: Any?) = v as Map<String, Any?>
    private fun decode(v: Any?, limit: Int): ByteArray {
        val s = v as String
        require(s.length <= 4 * ((limit + 2) / 3))
        val b = Base64.getDecoder().decode(s)
        require(b.size <= limit && Base64.getEncoder().encodeToString(b) == s)
        return b
    }
    private fun hash(bytes: ByteArray) = MessageDigest.getInstance("SHA-256").digest(bytes)
        .joinToString("") { "%02x".format(it.toInt() and 255) }
    private fun captured(a: Authority) = a.copy(binding = a.binding.copy(scopes = a.binding.scopes.toList()))

    fun acquire(c: Config): BotJointReleaseVerifier.Result? {
        if (!admission.tryAcquire()) return null
        try { return runCatching {
        require(c.deadlineMs in 1..120_000)
        val started = System.nanoTime()
        val initial = captured(c.authority())
        val keys = c.keys.mapValues { it.value.copyOf() }
        val b = initial.binding
        require(b.active && b.selected && b.kind == "session" && b.via == "bearer" &&
            b.generation in 0..9007199254740991L && b.revision in 0..9007199254740991L &&
            listOf(b.sessionId, b.environmentId).all { it.isNotEmpty() && BotProfileJson.wellFormed(it) &&
                it.toByteArray(Charsets.UTF_8).size <= 256 && it.none { ch -> ch.code < 32 || ch.code == 127 } } &&
            b.expiresAtMs in 0..9007199254740991L && "client" in b.scopes &&
            b.scopes.all { it == "client" || it == "admin" } && b.scopes.distinct().size == b.scopes.size &&
            tokenPattern.matches(initial.token) && b.origin.startsWith("https://") && BotOrigin.parse(b.origin).value == b.origin)
        var lastTime = -1L
        fun guard(): Long {
            check(!Thread.currentThread().isInterrupted)
            check(captured(c.authority()) == initial)
            val now = c.clock(); check(now in 0..9007199254740991L && now >= lastTime && now < b.expiresAtMs)
            lastTime = now
            val elapsed = TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - started)
            check(elapsed >= 0 && elapsed < c.deadlineMs)
            return c.deadlineMs - elapsed
        }
        fun get(path: String, type: String, limit: Int): ByteArray {
            val remaining = guard()
            val result = c.transport.get(b.origin, path, initial.token, type, limit, remaining)
            require(result.size <= limit); guard(); return result
        }
        val d = map(BotProfileJson.parse(get(PREFIX, "application/json", 131072), 131072))
        require(d.keys == setOf("v", "jointEnvelopeBase64", "packageEnvelopeBase64", "profileDocumentBase64") && d["v"] == 1L)
        val joint = decode(d["jointEnvelopeBase64"], 8192)
        val envelope = decode(d["packageEnvelopeBase64"], 8192)
        val profile = decode(d["profileDocumentBase64"], 49152)
        val base = "$PREFIX/${hash(joint)}"
        val manifest = get("$base/candidate.json", "application/json", 262144)
        // Untrusted metadata is used only to reduce transport budgets. The verifier
        // authenticates the manifest and validates its complete schema before any asset read.
        val listed = map(map(BotProfileJson.parse(manifest, 262144))["files"])
        require(listed.size in 1..512)
        var declaredTotal = 0L
        val sizes = listed.mapValues { (name, value) ->
            require(assetPath.matches(name) && name.split('/').none { it.isEmpty() || it == "." || it == ".." })
            val size = map(value)["bytes"] as Long
            require(size in 0..16777216)
            declaredTotal += size; require(declaredTotal <= 67108864)
            size.toInt()
        }
        var remainingAssets = 67108864L
        val fetched = mutableSetOf<String>()
        val sources = names.associateWith { get("$base/sources/$it", "application/octet-stream", 2097152) }
        val bootstrap = if (c.mode == "classic-iife") get("$base/bootstrap-iife.js", "application/octet-stream", 65536) else null
        val result = BotJointReleaseVerifier.verify(BotJointReleaseVerifier.Input(joint, envelope, manifest, profile, sources, bootstrap,
            { name ->
                require(assetPath.matches(name) && name.split('/').none { it.isEmpty() || it == "." || it == ".." })
                val size = requireNotNull(sizes[name])
                require(fetched.add(name) && size.toLong() <= remainingAssets)
                // Reserve before opening a stream or allocating its result.
                remainingAssets -= size
                val bytes = get("$base/assets/$name", "application/octet-stream", size)
                require(bytes.size == size)
                bytes
            }, keys, c.bundle, c.mode,
            { guard(); b }, { guard(); c.floor() }, { guard(); lastTime }))
        guard(); checkNotNull(result)
        }.getOrNull() } finally { admission.release() }
    }

    /** Direct TLS, no proxy, cookies, global HTTP state, redirect handling or page-supplied URL. */
    internal object Https : Transport {
        private val timer = Executors.newSingleThreadScheduledExecutor { r -> Thread(r, "joint-transport-deadline").apply { isDaemon = true } }
        // DNS may ignore interruption; never create unbounded stuck resolver workers.
        private val resolvers = ThreadPoolExecutor(2, 2, 0, TimeUnit.MILLISECONDS, SynchronousQueue(),
            { r -> Thread(r, "joint-resolver").apply { isDaemon = true } }, ThreadPoolExecutor.AbortPolicy())
        internal fun resolve(host: String, timeoutMs: Long, lookup: (String) -> InetAddress = InetAddress::getByName): InetAddress {
            require(timeoutMs in 1..120_000)
            val future = resolvers.submit<InetAddress> { lookup(host) }
            try { return future.get(timeoutMs, TimeUnit.MILLISECONDS) }
            finally { future.cancel(true) }
        }
        override fun get(origin: String, path: String, token: String, type: String, limit: Int, remainingMs: Long): ByteArray =
            getWith(origin, path, token, type, limit, remainingMs,
                SSLSocketFactory.getDefault() as SSLSocketFactory, InetAddress::getByName)

        // Test-only instance: scoped trust and resolver; never mutates process-wide TLS or DNS state.
        internal fun forTest(factory: SSLSocketFactory, lookup: (String) -> InetAddress): Transport =
            object : Transport {
                override fun get(origin: String, path: String, token: String, type: String, limit: Int, remainingMs: Long) =
                    getWith(origin, path, token, type, limit, remainingMs, factory, lookup)
            }

        private fun getWith(origin: String, path: String, token: String, type: String, limit: Int, remainingMs: Long,
            factory: SSLSocketFactory, lookup: (String) -> InetAddress): ByteArray {
            require(BotOrigin.parse(origin).value == origin && origin.startsWith("https://"))
            require(path.startsWith(PREFIX) && path.all { it.code in 33..126 && it != '%' && it != '?' && it != '#' && it != '\\' })
            require(tokenPattern.matches(token) && limit in 0..16777216 && remainingMs in 1..120_000)
            val uri = URI(origin); val host = requireNotNull(uri.host).removePrefix("[").removeSuffix("]")
            val port = if (uri.port == -1) 443 else uri.port
            val started = System.nanoTime()
            val address = resolve(host, minOf(remainingMs, 15_000), lookup)
            val elapsed = TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - started)
            check(elapsed >= 0 && elapsed < remainingMs)
            val available = remainingMs - elapsed
            val raw = Socket()
            val deadline = timer.schedule({ runCatching { raw.close() } }, available, TimeUnit.MILLISECONDS)
            try {
                raw.connect(InetSocketAddress(address, port), minOf(available, 15_000).toInt())
                raw.soTimeout = minOf(available, 15_000).toInt()
                val ssl = factory.createSocket(raw, host, port, true) as SSLSocket
                ssl.use {
                    val params = ssl.sslParameters
                    params.endpointIdentificationAlgorithm = "HTTPS"
                    ssl.sslParameters = params
                    ssl.startHandshake()
                    val hostHeader = uri.rawAuthority
                    val request = "GET $path HTTP/1.1\r\nHost: $hostHeader\r\nAuthorization: Bearer $token\r\nAccept: $type\r\nConnection: close\r\n\r\n"
                    ssl.outputStream.write(request.toByteArray(Charsets.US_ASCII)); ssl.outputStream.flush()
                    return readResponse(ssl.inputStream, type, limit)
                }
            } finally { deadline.cancel(false); runCatching { raw.close() } }
        }
        internal fun readResponse(input: InputStream, type: String, limit: Int): ByteArray {
            require(limit in 0..16777216)
            var headerBytes = 0
            fun line(): String {
                val out = ByteArrayOutputStream()
                while (true) {
                    val ch = input.read(); check(ch >= 0); headerBytes++; check(headerBytes <= 16384)
                    if (ch == 13) { check(input.read() == 10); headerBytes++; check(headerBytes <= 16384); break }
                    check(ch in 32..126); out.write(ch)
                }
                return out.toString("US-ASCII")
            }
            require(line().matches(Regex("HTTP/1\\.[01] 200(?: .*)?")))
            val headers = mutableMapOf<String, String>()
            while (true) {
                val h = line(); if (h.isEmpty()) break
                val pos = h.indexOf(':'); require(pos > 0)
                val key = h.substring(0, pos).lowercase(Locale.ROOT)
                require(key.matches(Regex("[a-z0-9-]+")) && !headers.containsKey(key))
                headers[key] = h.substring(pos + 1).trim()
            }
            require(headers["content-type"] == type && headers["transfer-encoding"] == null &&
                headers["content-encoding"] == null && headers["set-cookie"] == null && headers["location"] == null)
            val length = requireNotNull(headers["content-length"])
            require(length.matches(Regex("0|[1-9][0-9]{0,8}")))
            val count = length.toInt(); require(count <= limit)
            // Content-Length is mandatory. Never allocate from an unchecked peer length;
            // read in bounded chunks, enforce both its length and the caller's budget.
            val body = ByteArrayOutputStream(minOf(count, 8192))
            val chunk = ByteArray(8192); var received = 0
            while (received < count) {
                val n = input.read(chunk, 0, minOf(chunk.size, count - received))
                check(n > 0); received += n
                check(received <= count && received <= limit)
                body.write(chunk, 0, n)
            }
            check(received == count)
            return body.toByteArray()
        }
    }
}

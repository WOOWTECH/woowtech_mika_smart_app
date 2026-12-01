package com.wangzan101.mika.woowbot

import android.content.Context
import com.google.crypto.tink.subtle.Ed25519Sign
import java.io.ByteArrayOutputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.security.KeyStore
import java.security.MessageDigest
import java.security.cert.CertificateFactory
import java.util.Base64
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLServerSocket
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory
import javax.net.ssl.TrustManagerFactory

private fun b64(v: ByteArray) = Base64.getEncoder().encodeToString(v)
private fun un64(v: Any?) = Base64.getDecoder().decode(v as String)
private fun bytes(v: String) = v.toByteArray(Charsets.UTF_8)
private fun sha(v: ByteArray) = MessageDigest.getInstance("SHA-256").digest(v).joinToString("") { "%02x".format(it.toInt() and 255) }
@Suppress("UNCHECKED_CAST") private fun obj(v: ByteArray) = BotProfileJson.parse(v, 131072) as Map<String, Any?>

/** Reseals public synthetic vectors with a new in-memory test key and exact HTTPS origin. */
private class TlsRelease(input: BotJointReleaseVerifier.Input, origin: String) {
    private val pair = Ed25519Sign.KeyPair.newKeyPair()
    private val id = obj(input.joint)["keyId"] as String
    private fun sign(v: ByteArray): ByteArray = bytes("""{"v":1,"algorithm":"Ed25519","keyId":"$id","payloadBase64":"${b64(v)}","signatureBase64":"${b64(Ed25519Sign(pair.privateKey).sign(v))}"}""")
    private val envelope = sign(un64(obj(input.envelope)["payloadBase64"]))
    private val profile = run {
        val p = obj(input.profile); @Suppress("UNCHECKED_CAST") val signed = p["signed"] as Map<String, Any?>
        bytes("""{"environmentId":"${p["environmentId"]}","signed":${String(sign(un64(signed["payloadBase64"])))} }""")
    }
    private val joint = sign(bytes(String(un64(obj(input.joint)["payloadBase64"]))
        .replace(input.binding().origin, origin).replace(sha(input.envelope), sha(envelope))))
    val keys = mapOf(id to byteArrayOf(0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0x00) + pair.publicKey)
    val binding = input.binding().copy(origin = origin)
    private val prefix = "/api/native-workspace/joint-release/v1"
    private val base = "$prefix/${sha(joint)}"
    val routes = buildMap<String, ByteArray> {
        put(prefix, bytes("""{"v":1,"jointEnvelopeBase64":"${b64(joint)}","packageEnvelopeBase64":"${b64(envelope)}","profileDocumentBase64":"${b64(profile)}"}"""))
        put("$base/candidate.json", input.manifest)
        input.sources.forEach { (name, value) -> put("$base/sources/$name", value) }
        input.bootstrap?.let { put("$base/bootstrap-iife.js", it) }
        listOf("web/index.html", "web/assets/main.js", "native/message-invoke.js").forEach { put("$base/assets/$it", input.readAsset(it)) }
    }
}

/** Runs actual Android TLS over emulator loopback; all authority and data are synthetic. */
internal fun jointTlsDeviceChecks(context: Context) {
    val assets = context.assets
    val fixture = BotJointReleaseFixture(assets.open("woowbot/joint-release/joint-vectors.json").use { it.readBytes() })
    val cert = assets.open("woowbot/joint-tls/ca.der").use { CertificateFactory.getInstance("X.509").generateCertificate(it) }
    val trust = KeyStore.getInstance(KeyStore.getDefaultType()).apply { load(null); setCertificateEntry("synthetic-ca", cert) }
    val tm = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm()).apply { init(trust) }
    val client = SSLContext.getInstance("TLS").apply { init(null, tm.trustManagers, null) }.socketFactory
    val identity = KeyStore.getInstance("PKCS12").apply {
        assets.open("woowbot/joint-tls/server.p12").use { load(it, "synthetic-only".toCharArray()) }
    }
    val km = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm()).apply { init(identity, "synthetic-only".toCharArray()) }
    val serverContext = SSLContext.getInstance("TLS").apply { init(km.keyManagers, null, null) }
    val server = (serverContext.serverSocketFactory.createServerSocket() as SSLServerSocket).apply {
        bind(InetSocketAddress(InetAddress.getByName("127.0.0.1"), 0)); soTimeout = 12000
    }
    val origin = "https://fixture.test:${server.localPort}"
    val release = AtomicReference(TlsRelease(fixture.input(0), origin))
    val tamper = AtomicBoolean(false); val status = AtomicInteger(200); val delivered = AtomicInteger()
    val executor = Executors.newSingleThreadExecutor()
    val serverWork = executor.submit {
        while (!server.isClosed) {
            try {
                (server.accept() as SSLSocket).use { socket ->
                    socket.soTimeout = 5000; socket.startHandshake()
                    val input = socket.inputStream; val header = ByteArrayOutputStream()
                    while (true) {
                        val next = input.read(); if (next < 0) break
                        check(header.size() < 8192); header.write(next)
                        val b = header.toByteArray()
                        if (b.size >= 4 && b.takeLast(4) == listOf<Byte>(13, 10, 13, 10)) break
                    }
                    if (header.size() == 0) return@use
                    val request = header.toString("US-ASCII")
                    val path = request.substringBefore("\r\n").split(' ').let { check(it.size == 3 && it[0] == "GET"); it[1] }
                    check(request.contains("Authorization: Bearer synthetic-token\r\n"))
                    delivered.incrementAndGet()
                    if (status.get() != 200) {
                        socket.outputStream.write("HTTP/1.1 401 Unauthorized\r\nContent-Length: 0\r\n\r\n".toByteArray(Charsets.US_ASCII))
                    } else {
                        var body = if (path.endsWith("/probe")) bytes("abc") else checkNotNull(release.get().routes[path])
                        if (tamper.get() && path.endsWith("/assets/web/index.html")) body = bytes("tampered")
                        val type = if (path.endsWith("/v1") || path.endsWith("candidate.json")) "application/json" else "application/octet-stream"
                        socket.outputStream.write("HTTP/1.1 200 OK\r\nContent-Type: $type\r\nContent-Length: ${body.size}\r\n\r\n".toByteArray(Charsets.US_ASCII))
                        socket.outputStream.write(body)
                    }
                    socket.outputStream.flush()
                }
            } catch (_: java.io.IOException) {
                // Rejected TLS clients and closing the server can terminate a socket.
            }
        }
    }
    val lookup: (String) -> InetAddress = { name ->
        check(name == "fixture.test" || name == "wrong.test"); InetAddress.getByName("127.0.0.1")
    }
    val transport = BotJointReleaseAcquisition.Https.forTest(client, lookup)
    fun fetch(factory: SSLSocketFactory, host: String) = BotJointReleaseAcquisition.Https.forTest(factory, lookup).get(
        "https://$host:${server.localPort}", "/api/native-workspace/joint-release/v1/probe", "synthetic-token", "application/octet-stream", 3, 5000)
    fun config(index: Int): BotJointReleaseAcquisition.Config {
        val input = fixture.input(index)
        return BotJointReleaseAcquisition.Config({ BotJointReleaseAcquisition.Authority(release.get().binding, "synthetic-token") },
            input.clock, input.floor, release.get().keys, input.bundle, input.mode, transport)
    }
    try {
        check(fetch(client, "fixture.test").contentEquals(bytes("abc")))
        check(runCatching { fetch(client, "wrong.test") }.exceptionOrNull() is javax.net.ssl.SSLHandshakeException)
        check(runCatching { fetch(SSLSocketFactory.getDefault() as SSLSocketFactory, "fixture.test") }.exceptionOrNull() is javax.net.ssl.SSLHandshakeException)
        check(delivered.get() == 1)
        checkNotNull(BotJointReleaseAcquisition.acquire(config(0)))
        tamper.set(true); check(BotJointReleaseAcquisition.acquire(config(0)) == null); tamper.set(false)
        status.set(401); check(BotJointReleaseAcquisition.acquire(config(0)) == null); status.set(200)
        release.set(TlsRelease(fixture.input(1), origin)); checkNotNull(BotJointReleaseAcquisition.acquire(config(1)))
    } finally {
        server.close(); executor.shutdownNow(); serverWork.get(5, TimeUnit.SECONDS); executor.awaitTermination(5, TimeUnit.SECONDS)
    }
}

package com.wangzan101.mika.woowbot

import com.sun.net.httpserver.HttpsConfigurator
import com.sun.net.httpserver.HttpsServer
import java.io.File
import java.net.InetSocketAddress
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.MessageDigest
import java.security.Signature
import java.util.Base64
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicReference
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext

private fun b64(b: ByteArray) = Base64.getEncoder().encodeToString(b)
private fun hash(b: ByteArray) = MessageDigest.getInstance("SHA-256").digest(b).joinToString("") { "%02x".format(it.toInt() and 255) }
@Suppress("UNCHECKED_CAST") private fun obj(b: ByteArray) = BotProfileJson.parse(b, 131072) as Map<String, Any?>
private fun raw(value: Any?) = Base64.getDecoder().decode(value as String)
private fun text(value: String) = value.toByteArray(Charsets.UTF_8)

/** Re-sign public synthetic fixtures with an ephemeral key; this is not production trust. */
private class FixtureRelease(input: BotJointReleaseVerifier.Input, origin: String) {
    private val pair = KeyPairGenerator.getInstance("Ed25519").generateKeyPair()
    private val id = obj(input.joint)["keyId"] as String
    private fun sign(bytes: ByteArray): ByteArray {
        val signature = Signature.getInstance("Ed25519").apply { initSign(pair.private); update(bytes) }.sign()
        return text("""{"v":1,"algorithm":"Ed25519","keyId":"$id","payloadBase64":"${b64(bytes)}","signatureBase64":"${b64(signature)}"}""")
    }
    private val envelope = sign(raw(obj(input.envelope)["payloadBase64"]))
    private val profile = run {
        val p = obj(input.profile)
        @Suppress("UNCHECKED_CAST") val signed = p["signed"] as Map<String, Any?>
        text("""{"environmentId":"${p["environmentId"]}","signed":${String(sign(raw(signed["payloadBase64"])))} }""")
    }
    private val joint = sign(text(String(raw(obj(input.joint)["payloadBase64"]))
        .replace(input.binding().origin, origin).replace(hash(input.envelope), hash(envelope))))
    val keys = mapOf(id to pair.public.encoded)
    val binding = input.binding().copy(origin = origin)
    val discovery = text("""{"v":1,"jointEnvelopeBase64":"${b64(joint)}","packageEnvelopeBase64":"${b64(envelope)}","profileDocumentBase64":"${b64(profile)}"}""")
    private val prefix = "/api/native-workspace/joint-release/v1"
    private val base = "$prefix/${hash(joint)}"
    val routes = buildMap<String, ByteArray> {
        put(prefix, discovery)
        put("$base/candidate.json", input.manifest)
        input.sources.forEach { (name, data) -> put("$base/sources/$name", data) }
        input.bootstrap?.let { put("$base/bootstrap-iife.js", it) }
        listOf("web/index.html", "web/assets/main.js", "native/message-invoke.js").forEach {
            put("$base/assets/$it", input.readAsset(it))
        }
    }
}

fun main(args: Array<String>) {
    val fixture = BotJointReleaseFixture(File(args[0]).readBytes())
    val store = KeyStore.getInstance("PKCS12")
    File(args[1]).inputStream().use { store.load(it, "synthetic-only".toCharArray()) }
    val manager = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm())
    manager.init(store, "synthetic-only".toCharArray())
    val tls = SSLContext.getInstance("TLS").apply { init(manager.keyManagers, null, null) }
    val server = HttpsServer.create(InetSocketAddress("127.0.0.1", 0), 0)
    server.httpsConfigurator = HttpsConfigurator(tls)
    val executor = Executors.newFixedThreadPool(2)
    server.executor = executor
    val origin = "https://fixture.localhost:${server.address.port}"
    val fixtureRelease = AtomicReference(FixtureRelease(fixture.input(0), origin))
    val status = AtomicInteger(200)
    val tamper = AtomicBoolean(false)
    server.createContext("/") { exchange ->
        try {
            val path = exchange.requestURI.toString()
            check(exchange.requestMethod == "GET" && exchange.requestHeaders.getFirst("Authorization") == "Bearer synthetic-token")
            if (status.get() != 200) { exchange.sendResponseHeaders(status.get(), -1); return@createContext }
            var body = fixtureRelease.get().routes[path] ?: run { exchange.sendResponseHeaders(404, -1); return@createContext }
            if (tamper.get() && path.endsWith("/assets/web/index.html")) body = text("tampered")
            exchange.responseHeaders.add("Content-Type", if (path.endsWith("/v1") || path.endsWith("candidate.json")) "application/json" else "application/octet-stream")
            exchange.sendResponseHeaders(200, body.size.toLong())
            exchange.responseBody.use { it.write(body) }
        } finally { exchange.close() }
    }
    server.start()
    try {
        fun config(index: Int): BotJointReleaseAcquisition.Config {
            val input = fixture.input(index)
            return BotJointReleaseAcquisition.Config(
                { BotJointReleaseAcquisition.Authority(fixtureRelease.get().binding, "synthetic-token") },
                input.clock, input.floor, fixtureRelease.get().keys, input.bundle, input.mode,
            )
        }
        checkNotNull(BotJointReleaseAcquisition.acquire(config(0)))
        tamper.set(true)
        check(BotJointReleaseAcquisition.acquire(config(0)) == null)
        tamper.set(false)
        status.set(401)
        check(BotJointReleaseAcquisition.acquire(config(0)) == null)
        status.set(200)
        fixtureRelease.set(FixtureRelease(fixture.input(1), origin))
        checkNotNull(BotJointReleaseAcquisition.acquire(config(1)))
        println("Candidate socket acquisition plus three-signature verification: both fixture modes pass; tamper and 401 refused; JVM loopback only")
    } finally { server.stop(0); executor.shutdownNow() }
}

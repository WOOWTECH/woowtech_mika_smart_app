package com.wangzan101.mika.woowbot

import android.content.ContextWrapper
import android.os.Process
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import java.net.InetAddress
import java.net.Proxy
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import okhttp3.Dns
import okhttp3.OkHttpClient
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import okhttp3.tls.HandshakeCertificates
import okhttp3.tls.HeldCertificate
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

/** CI invokes the two methods in order, in separate instrumentation processes on a fresh emulator. */
@RunWith(AndroidJUnit4::class)
class BotPairingTlsStoreDeviceTest {
    private val target get() = InstrumentationRegistry.getInstrumentation().targetContext
    private val root get() = File(target.cacheDir, "synthetic-pairing-tls-process-test")
    private fun isolated() = object : ContextWrapper(target) {
        override fun getNoBackupFilesDir() = File(root, "store").apply { check(isDirectory || mkdirs()) }
    }
    private fun randomValue(): String = ByteArray(32).also { SecureRandom().nextBytes(it) }.let {
        Base64.getUrlEncoder().withoutPadding().encodeToString(it)
    }
    private fun digest(entry: BotNativeConnection): ByteArray = MessageDigest.getInstance("SHA-256")
        .digest(listOf(entry.id, entry.origin, entry.token, entry.session, entry.environmentId.orEmpty(),
            entry.verified.toString(), entry.environmentFromPairing.toString()).joinToString("\u0000").toByteArray())

    @Test fun exchangeAndPersist() {
        check(!root.exists()) { "fresh isolated emulator required" }
        check(root.mkdirs())
        val code = "omb_pair_" + randomValue()
        val token = "synthetic-" + randomValue()
        val sessionId = "synthetic-" + randomValue()
        val environment = "synthetic-" + randomValue()
        val certificate = HeldCertificate.Builder().commonName("pairing.fixture.test")
            .addSubjectAlternativeName("pairing.fixture.test").build()
        val serverTls = HandshakeCertificates.Builder().heldCertificate(certificate).build()
        val clientTls = HandshakeCertificates.Builder().addTrustedCertificate(certificate.certificate).build()
        val client = OkHttpClient.Builder().proxy(Proxy.NO_PROXY)
            .dns(object : Dns {
                override fun lookup(hostname: String): List<InetAddress> {
                    require(hostname == "pairing.fixture.test" || hostname == "wrong.fixture.test")
                    return listOf(InetAddress.getByName("127.0.0.1"))
                }
            })
            .sslSocketFactory(clientTls.sslSocketFactory(), clientTls.trustManager)
            .followRedirects(false).followSslRedirects(false).retryOnConnectionFailure(false)
            .addNetworkInterceptor(PairingExchangeAudit.interceptor()).build()
        try {
            MockWebServer().use { server ->
                server.useHttps(serverTls.sslSocketFactory(), false)
                val consumed = AtomicBoolean(false)
                val validRequest = AtomicBoolean(true)
                server.dispatcher = object : Dispatcher() {
                    override fun dispatch(request: RecordedRequest): MockResponse {
                        if (request.method != "POST" || request.path != "/api/auth/pair" ||
                            request.getHeader("Cookie") != null ||
                            request.body.readUtf8() != """{"code":"$code","label":"synthetic Android"}""") {
                            validRequest.set(false)
                            return MockResponse().setResponseCode(400)
                        }
                        if (!consumed.compareAndSet(false, true)) return MockResponse().setResponseCode(410)
                        return MockResponse().setBody("""{"token":"$token","session":{"id":"$sessionId","scopes":["client"],"expiresAt":2000000000},"environment":{"environmentId":"$environment"}}""")
                    }
                }
                server.start(InetAddress.getByName("127.0.0.1"), 0)
                val origin = "https://pairing.fixture.test:${server.port}"
                val invite = BotPairingInvite.manual(origin, code)
                val attempt = BotPairingAttempt(invite, client)
                val store = BotNativeStore(isolated())
                val pending = store.redeemAndAdd(origin) { attempt.redeem("synthetic Android") }
                assertTrue(validRequest.get())
                assertEquals(1, server.requestCount)
                assertTrue(pending.token == token && pending.session.contains(sessionId))
                assertTrue(pending.environmentId == environment && pending.environmentFromPairing)
                assertFalse(pending.verified)
                assertTrue(store.visible().isEmpty())
                assertTrue(store.pending().single() == pending)
                assertTrue(runCatching { attempt.redeem("synthetic Android") }.isFailure)
                assertEquals(1, server.requestCount)
                val replay = runCatching { BotPairingAttempt(invite, client).redeem("synthetic Android") }.exceptionOrNull()
                assertTrue(replay is BotPairingFailure && replay.kind == BotPairingFailure.Kind.EXPIRED_OR_USED)
                assertEquals(2, server.requestCount)
                val wrongHost = BotPairingAttempt(BotPairingInvite.manual("https://wrong.fixture.test:${server.port}", code), client)
                val tlsFailure = runCatching { wrongHost.redeem("synthetic Android") }.exceptionOrNull()
                assertTrue(tlsFailure is BotPairingFailure && tlsFailure.kind == BotPairingFailure.Kind.TLS)
                assertEquals(2, server.requestCount)
                val encrypted = File(isolated().noBackupFilesDir, "woowbot-native-connections.enc").readBytes()
                val raw = encrypted.toString(Charsets.ISO_8859_1)
                assertFalse(raw.contains(token) || raw.contains(sessionId) || raw.contains(environment))
                File(root, "expected.sha256").writeBytes(digest(pending))
                File(root, "writer.pid").writeText(Process.myPid().toString())
            }
            MockWebServer().use { server ->
                server.useHttps(serverTls.sslSocketFactory(), false)
                server.enqueue(MockResponse().setResponseCode(503).setHeader("Retry-After", "0"))
                server.enqueue(MockResponse().setResponseCode(200))
                server.start(InetAddress.getByName("127.0.0.1"), 0)
                val attempt = BotPairingAttempt(BotPairingInvite.manual("https://pairing.fixture.test:${server.port}", code), client)
                assertTrue(runCatching { attempt.redeem("synthetic Android") }.isFailure)
                assertTrue(runCatching { attempt.redeem("synthetic Android") }.isFailure)
                assertEquals(1, server.requestCount)
            }
        } finally {
            client.connectionPool.evictAll()
            client.dispatcher.executorService.shutdown()
        }
    }

    @Test fun readAfterProcessRestart() {
        try {
            assertNotEquals(File(root, "writer.pid").readText().toInt(), Process.myPid())
            val store = BotNativeStore(isolated())
            val entry = store.pending().single()
            assertTrue(MessageDigest.isEqual(File(root, "expected.sha256").readBytes(), digest(entry)))
            assertTrue(entry.environmentFromPairing && !entry.verified)
            assertTrue(store.visible().isEmpty())
        } finally {
            root.deleteRecursively()
        }
    }
}

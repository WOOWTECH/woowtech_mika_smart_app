package com.wangzan101.mika.woowbot

import android.content.Context
import com.wangzan101.mika.settings.KeystoreKeyCipher
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.net.InetAddress
import java.net.Proxy
import java.nio.file.Files
import java.nio.file.Path
import java.security.KeyStore
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import javax.net.ssl.TrustManagerFactory
import javax.net.ssl.X509TrustManager
import okhttp3.Dns
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.SocketPolicy
import org.junit.Assert.*
import org.junit.Test
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

private fun faultyIo(mode: String): BotNativeStoreFileIo = object : BotNativeStoreFileIo {
    override fun open(file: File): FileOutputStream = when (mode) {
        "close" -> object : FileOutputStream(file) {
            override fun close() { super.close(); throw IOException("synthetic close failure") }
        }
        "write" -> object : FileOutputStream(file) {
            override fun write(bytes: ByteArray) {
                super.write(bytes, 0, minOf(bytes.size, 16))
                throw IOException("synthetic partial write failure")
            }
        }
        else -> BotNativeStoreSystemFileIo.open(file)
    }
    override fun sync(output: FileOutputStream) {
        if (mode == "sync") throw IOException("synthetic sync failure")
        BotNativeStoreSystemFileIo.sync(output)
    }
    override fun syncDirectory(directory: File) {
        if (mode == "directory-sync") throw IOException("synthetic directory sync failure")
        BotNativeStoreSystemFileIo.syncDirectory(directory)
    }
    override fun move(source: File, target: File) {
        if (mode == "move") throw IOException("synthetic atomic move failure")
        if (mode != "silent-move") BotNativeStoreSystemFileIo.move(source, target)
    }
}

class PairingSafetyRegressionTest {
    @Test fun malformedTokenIsAnAmbiguousPairingFailureAndCannotBeRedeemedAgain() {
        for (token in listOf("{}", "[]", "123", "true", "null")) {
            val calls = AtomicInteger()
            val client = OkHttpClient.Builder().addInterceptor { chain ->
                calls.incrementAndGet()
                Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(200).message("fixture")
                    .body("{\"token\":$token,\"session\":{}}".toResponseBody()).build()
            }.build()
            val attempt = BotPairingAttempt(BotPairingInvite.manual("https://fixture.example", "7KQ2M9XDH4TP"), client)
            val failure = runCatching { attempt.redeem("fixture") }.exceptionOrNull()
            assertTrue("invalid token must be a pairing failure", failure is BotPairingFailure)
            assertEquals(BotPairingFailure.Kind.INVALID_RESPONSE, (failure as BotPairingFailure).kind)
            assertTrue(runCatching { attempt.redeem("fixture") }.isFailure)
            assertEquals(1, calls.get())
        }
    }

    @Test fun serviceUnavailableAndDisconnectNeverReplayPairingAcrossTls() {
        val dir = Files.createTempDirectory("pairing-loopback-tls-")
        val path = dir.resolve("loopback.p12"); val password = "fixture-password".toCharArray()
        try {
            val keytool = Path.of(System.getProperty("java.home"), "bin", "keytool").toString()
            val process = ProcessBuilder(keytool, "-J-Djava.io.tmpdir=" + System.getProperty("java.io.tmpdir"), "-genkeypair", "-alias", "loopback", "-keyalg", "RSA", "-keysize", "2048",
                "-validity", "1", "-dname", "CN=fixture.example", "-ext", "SAN=dns:fixture.example", "-storetype", "PKCS12",
                "-keystore", path.toString(), "-storepass", String(password), "-keypass", String(password), "-noprompt")
                .redirectErrorStream(true).start()
            process.inputStream.use { it.readBytes() }; assertEquals(0, process.waitFor())
            val store = KeyStore.getInstance("PKCS12").apply { Files.newInputStream(path).use { load(it, password) } }
            val kmf = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm()).apply { init(store, password) }
            val tmf = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm()).apply { init(store) }
            val trust = tmf.trustManagers.filterIsInstance<X509TrustManager>().single()
            val serverTls = SSLContext.getInstance("TLS").apply { init(kmf.keyManagers, null, null) }
            val clientTls = SSLContext.getInstance("TLS").apply { init(null, arrayOf(trust), null) }
            val dns = object : Dns { override fun lookup(name: String): List<InetAddress> { require(name == "fixture.example"); return listOf(InetAddress.getByName("127.0.0.1")) } }
            val client = OkHttpClient.Builder().proxy(Proxy.NO_PROXY).dns(dns).sslSocketFactory(clientTls.socketFactory, trust)
                .followRedirects(false).followSslRedirects(false).retryOnConnectionFailure(false).callTimeout(5, TimeUnit.SECONDS).build()
            try {
                MockWebServer().use { server ->
                    server.useHttps(serverTls.socketFactory, false)
                    server.enqueue(MockResponse().setResponseCode(503).setHeader("Retry-After", "0").setBody("{}"))
                    server.enqueue(MockResponse().setResponseCode(200).setBody("""{"token":"fixture-token","session":{}}"""))
                    val origin = server.url("/").newBuilder().host("fixture.example").build().toString().removeSuffix("/")
                    val attempt = BotPairingAttempt(BotPairingInvite.manual(origin, "7KQ2M9XDH4TP"), client)
                    val result = runCatching { attempt.redeem("fixture") }
                    assertTrue("503 must not be retried into success; observed requests=${server.requestCount}", result.isFailure)
                    assertEquals(1, server.requestCount)
                    assertEquals("POST", server.takeRequest(2, TimeUnit.SECONDS)?.method)
                    assertTrue(runCatching { attempt.redeem("fixture") }.isFailure)
                    assertEquals(1, server.requestCount)
                    // The queued 200 can be used by a separately initiated fixture attempt.
                    val next = BotPairingAttempt(BotPairingInvite.manual(origin, "7KQ2M9XDH4TP"), client)
                    assertEquals("fixture-token", next.redeem("fixture").token)
                    assertEquals(2, server.requestCount)
                    assertEquals("POST", server.takeRequest(2, TimeUnit.SECONDS)?.method)

                    // A real server may have consumed the code before dropping its response.
                    server.enqueue(MockResponse().setSocketPolicy(SocketPolicy.DISCONNECT_AFTER_REQUEST))
                    server.enqueue(MockResponse().setResponseCode(200).setBody("""{"token":"fixture-token","session":{}}"""))
                    val interrupted = BotPairingAttempt(BotPairingInvite.manual(origin, "7KQ2M9XDH4TP"), client)
                    val failure = runCatching { interrupted.redeem("fixture") }.exceptionOrNull()
                    assertTrue(failure is BotPairingFailure)
                    assertEquals(BotPairingFailure.Kind.UNAVAILABLE, (failure as BotPairingFailure).kind)
                    assertEquals("POST", server.takeRequest(2, TimeUnit.SECONDS)?.method)
                    assertEquals(3, server.requestCount)
                    assertTrue(runCatching { interrupted.redeem("fixture") }.isFailure)
                    assertEquals(3, server.requestCount)
                    val separate = BotPairingAttempt(BotPairingInvite.manual(origin, "7KQ2M9XDH4TP"), client)
                    assertEquals("fixture-token", separate.redeem("fixture").token)
                    assertEquals(4, server.requestCount)
                }
            } finally { client.connectionPool.evictAll(); client.dispatcher.executorService.shutdown() }
        } finally { Files.deleteIfExists(path); Files.deleteIfExists(dir) }
    }

    @Test fun oversizeEncryptedStoreCannotReplaceReadablePriorRecords() {
        val dir = Files.createTempDirectory("pairing-size-").toFile()
        try {
            val store = BotNativeStore(Context(dir))
            val entries = (1..8).map { store.add("https://fixture.example", BotPairingSession("fixture-$it", "x".repeat(60_000))) }
            assertEquals(entries, store.all())
            val oversized = runCatching {
                store.add("https://fixture.example", BotPairingSession("fixture-9", "x".repeat(60_000)))
            }
            assertTrue("oversize write must fail; observed ciphertext bytes=${dir.resolve("woowbot-native-connections.enc").length()}", oversized.isFailure)
            assertEquals(entries, BotNativeStore(Context(dir)).all())
            assertTrue(dir.resolve("woowbot-native-connections.enc").length() <= 512 * 1024)
        } finally { dir.deleteRecursively() }
    }

    @Test fun legacyAtomicBackupIsRestoredBeforeCheckedWrite() {
        val dir = Files.createTempDirectory("pairing-legacy-backup-").toFile()
        try {
            val first = BotNativeStore(Context(dir)).add("https://fixture.example", BotPairingSession("fixture-first", "{}"))
            val base = dir.resolve("woowbot-native-connections.enc")
            Files.move(base.toPath(), dir.resolve("woowbot-native-connections.enc.bak").toPath())
            val reopened = BotNativeStore(Context(dir))
            assertEquals(listOf(first), reopened.all())
            val second = reopened.add("https://fixture.example", BotPairingSession("fixture-second", "{}"))
            assertEquals(listOf(first, second), BotNativeStore(Context(dir)).all())
        } finally { dir.deleteRecursively() }
    }

    @Test fun unconfirmedLegacyBackupRestoreCannotOverwriteEitherCopy() {
        val dir = Files.createTempDirectory("pairing-legacy-failed-").toFile()
        try {
            val first = BotNativeStore(Context(dir)).add("https://fixture.example", BotPairingSession("fixture-first", "{}"))
            val base = dir.resolve("woowbot-native-connections.enc")
            Files.copy(base.toPath(), dir.resolve("woowbot-native-connections.enc.bak").toPath())
            val failing = BotNativeStore(Context(dir))
            assertTrue(runCatching { failing.add("https://fixture.example", BotPairingSession("fixture-second", "{}")) }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
            assertTrue(dir.resolve("woowbot-native-connections.enc.bak").exists())
            assertTrue(base.exists())
        } finally { dir.deleteRecursively() }
    }

    @Test fun ciphertextExpansionIsBoundedBeforeReplacingPriorFile() {
        val dir = Files.createTempDirectory("pairing-encryption-size-").toFile()
        try {
            val store = BotNativeStore(Context(dir))
            val entries = (1..7).map { store.add("https://fixture.example", BotPairingSession("fixture-$it", "x".repeat(60_000))) }
            // Match the real AES-GCM format's 12-byte IV and 16-byte tag.
            val emptyEntry = BotNativeConnection("0".repeat(36), "https://fixture.example", "fixture-8", "", verified = true)
            val baseSize = Json.encodeToString(entries + emptyEntry).toByteArray().size
            val filler = 512 * 1024 - baseSize - 14
            require(filler > 0)
            KeystoreKeyCipher.extraBytes = 28
            assertTrue(runCatching { store.add("https://fixture.example", BotPairingSession("fixture-8", "x".repeat(filler))) }.isFailure)
            assertTrue(KeystoreKeyCipher.lastPlainSize < 512 * 1024)
            assertTrue(KeystoreKeyCipher.lastCipherSize > 512 * 1024)
            KeystoreKeyCipher.extraBytes = 0
            assertEquals(entries, BotNativeStore(Context(dir)).all())
        } finally { KeystoreKeyCipher.extraBytes = 0; dir.deleteRecursively() }
    }

    @Test fun syncFailureDoesNotCommitOrReportSuccess() {
        val dir = Files.createTempDirectory("pairing-sync-fail-").toFile()
        try {
            val store = BotNativeStore(Context(dir))
            val first = store.add("https://fixture.example", BotPairingSession("fixture-first", "{}"))
            val failing = BotNativeStore(Context(dir), faultyIo("sync"))
            assertTrue(runCatching { failing.add("https://fixture.example", BotPairingSession("fixture-second", "{}")) }.isFailure)
            assertTrue(dir.resolve("woowbot-native-connections.enc.staging").exists())
            assertTrue(runCatching { BotNativeStore(Context(dir)).all() }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
            dir.resolve("woowbot-native-connections.enc.staging").delete()
            assertEquals(listOf(first), BotNativeStore(Context(dir)).all())
        } finally { dir.deleteRecursively() }
    }

    @Test fun writeCloseAndAtomicMoveFailuresPreservePriorRecord() {
        val dir = Files.createTempDirectory("pairing-commit-fail-").toFile()
        try {
            val first = BotNativeStore(Context(dir)).add("https://fixture.example", BotPairingSession("fixture-first", "{}"))
            for (mode in listOf("write", "close", "move")) {
                val failing = BotNativeStore(Context(dir), faultyIo(mode))
                assertTrue(mode, runCatching { failing.add("https://fixture.example", BotPairingSession("fixture-second", "{}")) }.isFailure)
                assertTrue(dir.resolve("woowbot-native-connections.enc.staging").exists())
                assertTrue(runCatching { BotNativeStore(Context(dir)).all() }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
                dir.resolve("woowbot-native-connections.enc.staging").delete()
                assertEquals(listOf(first), BotNativeStore(Context(dir)).all())
            }
        } finally { dir.deleteRecursively() }
    }

    @Test fun silentFailureOnFirstSaveDoesNotReportSuccess() {
        val dir = Files.createTempDirectory("pairing-first-silent-").toFile()
        try {
            val store = BotNativeStore(Context(dir), faultyIo("silent-move"))
            assertTrue(runCatching { store.add("https://fixture.example", BotPairingSession("fixture-first", "{}")) }.isFailure)
            assertTrue(dir.resolve("woowbot-native-connections.enc.staging").exists())
            assertTrue(runCatching { BotNativeStore(Context(dir)).all() }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
        } finally { dir.deleteRecursively() }
    }

    @Test fun silentRenameFailureMustNotReportSaveSuccess() {
        val dir = Files.createTempDirectory("pairing-silent-fail-").toFile()
        try {
            val store = BotNativeStore(Context(dir))
            val first = store.add("https://fixture.example", BotPairingSession("fixture-first", "{}"))
            val failing = BotNativeStore(Context(dir), faultyIo("silent-move"))
            assertTrue("silent rename failure must not report success", runCatching {
                failing.add("https://fixture.example", BotPairingSession("fixture-second", "{}"))
            }.isFailure)
            assertTrue(dir.resolve("woowbot-native-connections.enc.staging").exists())
            assertTrue(runCatching { BotNativeStore(Context(dir)).all() }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
            dir.resolve("woowbot-native-connections.enc.staging").delete()
            assertEquals(listOf(first), BotNativeStore(Context(dir)).all())
        } finally { dir.deleteRecursively() }
    }
}

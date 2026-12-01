package com.wangzan101.mika.woowbot

import java.nio.file.Files
import java.nio.file.Path
import java.net.InetAddress
import java.net.Proxy
import java.security.KeyStore
import java.util.concurrent.TimeUnit
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import javax.net.ssl.TrustManagerFactory
import javax.net.ssl.X509TrustManager
import okhttp3.OkHttpClient
import okhttp3.Dns
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.*
import org.junit.Test

/** Exercises the actual OkHttp TLS and redirect stack against an isolated loopback server. */
class BotNativeWorkspaceHttpsTest {
    @Test fun verifiedTlsRejectsRedirectsAndDoesNotRetainCookies() {
        val dir = Files.createTempDirectory("workspace-https-test")
        val storeFile = dir.resolve("ephemeral.p12")
        val password = "test-only-password".toCharArray()
        try {
            val keytool = Path.of(System.getProperty("java.home"), "bin", "keytool").toString()
            val process = ProcessBuilder(keytool, "-genkeypair", "-alias", "loopback", "-keyalg", "RSA",
                "-keysize", "2048", "-validity", "1", "-dname", "CN=bot.example", "-ext", "SAN=dns:bot.example",
                "-storetype", "PKCS12", "-keystore", storeFile.toString(), "-storepass", String(password),
                "-keypass", String(password), "-noprompt").redirectErrorStream(true).start()
            process.inputStream.use { it.readBytes() }
            assertEquals("ephemeral test certificate generation", 0, process.waitFor())
            val store = KeyStore.getInstance("PKCS12").apply { Files.newInputStream(storeFile).use { load(it, password) } }
            val kmf = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm()).apply { init(store, password) }
            val tmf = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm()).apply { init(store) }
            val trust = tmf.trustManagers.filterIsInstance<X509TrustManager>().single()
            val serverTls = SSLContext.getInstance("TLS").apply { init(kmf.keyManagers, null, null) }
            val clientTls = SSLContext.getInstance("TLS").apply { init(null, arrayOf(trust), null) }
            MockWebServer().use { server ->
                server.useHttps(serverTls.socketFactory, false)
                server.enqueue(MockResponse().setResponseCode(302).addHeader("Location", "/api/bots").setBody("{}"))
                server.enqueue(MockResponse().setResponseCode(403).addHeader("Content-Type", "application/json")
                    .addHeader("Set-Cookie", "secret=private").setBody("{\"error\":\"forbidden\"}"))
                server.enqueue(MockResponse().setResponseCode(200).addHeader("Content-Type", "application/json").setBody("{}"))
                server.enqueue(MockResponse().setResponseCode(201).addHeader("Content-Type", "application/json").setBody("{\"id\":\"file\"}"))
                server.enqueue(MockResponse().setResponseCode(200).addHeader("Content-Type", "text/event-stream")
                    .setBody("id: next:2\ndata: 測試\n\n"))
                server.enqueue(MockResponse().setResponseCode(200).addHeader("Content-Type", "text/csv; charset=utf-8")
                    .addHeader("Content-Disposition", "attachment; filename=fixture.csv").setBody("a,b\n1,2\n"))
                server.enqueue(MockResponse().setResponseCode(304).addHeader("ETag", "\"revision\""))
                val origin = server.url("/").newBuilder().host("bot.example").build().toString().removeSuffix("/")
                val loopbackDns = object : Dns {
                    override fun lookup(hostname: String): List<InetAddress> = listOf(InetAddress.getByName("127.0.0.1"))
                }
                val trustedClient = OkHttpClient.Builder().proxy(Proxy.NO_PROXY).dns(loopbackDns).sslSocketFactory(clientTls.socketFactory, trust).build()
                val untrustedClient = OkHttpClient.Builder().proxy(Proxy.NO_PROXY).dns(loopbackDns).build()
                try {
                    val http = BotNativeWorkspaceHttp(origin, "fake-local-token", trustedClient)
                    val policy = BotNativeWorkspaceRoutes.POLICY
                    try {
                        http.prepare(policy, "POST", "/api/bots/b/read", mapOf("content-type" to "application/json"), "{}".toByteArray()).execute()
                        fail("redirect accepted")
                    } catch (e: BotNativeWorkspaceHttp.Failure) { assertEquals("REDIRECT_REFUSED", e.code) }
                    val first = requireNotNull(server.takeRequest(5, TimeUnit.SECONDS))
                    assertEquals("POST", first.method)
                    assertEquals("Bearer fake-local-token", first.getHeader("Authorization"))
                    assertEquals(1, server.requestCount)
                    val denied = http.prepare(policy, "GET", "/api/bots", emptyMap(), null).execute()
                    assertEquals(403, denied.status)
                    assertFalse(denied.headers.containsKey("set-cookie"))
                    assertNotNull(server.takeRequest(5, TimeUnit.SECONDS))
                    assertEquals(200, http.prepare(policy, "GET", "/api/bots", emptyMap(), null).execute().status)
                    assertNull(requireNotNull(server.takeRequest(5, TimeUnit.SECONDS)).getHeader("Cookie"))
                    BotNativeWorkspaceUploads(origin, "fake-local-token", dir.toFile(), trustedClient).use { uploads ->
                        val bytes = "名稱,數量\n茶,2\n".toByteArray()
                        val handle = uploads.open(policy, "/api/files?name=a.csv&uploadId=12345678-1234-1234-1234-123456789abc",
                            "text/csv; charset=utf-8", bytes.size.toLong())
                        uploads.write(handle, 0, bytes)
                        assertEquals(201, uploads.finish(handle).status)
                        val uploaded = requireNotNull(server.takeRequest(5, TimeUnit.SECONDS))
                        assertEquals("Bearer fake-local-token", uploaded.getHeader("Authorization"))
                        assertNull(uploaded.getHeader("Cookie"))
                        assertArrayEquals(bytes, uploaded.body.readByteArray())
                    }
                    BotNativeWorkspaceEvents(origin, "fake-local-token", trustedClient).use { events ->
                        val stream = events.open(policy, "/api/events?screens=off&frames=thread&window=1", "prior:1").stream
                        val request = requireNotNull(server.takeRequest(5, TimeUnit.SECONDS))
                        assertEquals("prior:1", request.getHeader("Last-Event-ID"))
                        assertEquals("Bearer fake-local-token", request.getHeader("Authorization"))
                        val result = okio.Buffer()
                        var sequence = 0L
                        while (true) {
                            val part = events.read(stream, 8, 1000)
                            assertEquals(sequence++, part.sequence)
                            assertFalse(part.timedOut)
                            result.write(part.bytes)
                            if (part.eof) break
                        }
                        assertArrayEquals("id: next:2\ndata: 測試\n\n".toByteArray(), result.readByteArray())
                    }
                    BotNativeWorkspaceDownloads(origin, "fake-local-token", dir.toFile(), trustedClient).use { downloads ->
                        val opened = downloads.open(policy, "thread", "message", "fixture.csv", false)
                        val request = requireNotNull(server.takeRequest(5, TimeUnit.SECONDS))
                        assertEquals("POST", request.method)
                        assertEquals("/api/threads/thread/messages/message/file", request.path)
                        assertEquals("Bearer fake-local-token", request.getHeader("Authorization"))
                        assertNull(request.getHeader("Cookie"))
                        assertEquals("{\"path\":\"fixture.csv\"}", request.body.readUtf8())
                        assertEquals("fixture.csv", opened.filename)
                        val result = okio.Buffer()
                        var sequence = 0L
                        while (true) {
                            val part = downloads.read(opened.transfer, 3)
                            assertEquals(sequence++, part.sequence); result.write(part.bytes)
                            if (part.eof) break
                        }
                        assertEquals("a,b\n1,2\n", result.readUtf8())
                        assertTrue(downloads.cancel(opened.transfer))
                    }
                    val unchanged = http.prepare(policy, "GET", "/api/bots", mapOf("if-none-match" to "\"revision\""), null).execute()
                    assertEquals(304, unchanged.status); assertEquals(0, unchanged.body.size)
                    assertEquals("\"revision\"", unchanged.headers["etag"])
                    val conditional = requireNotNull(server.takeRequest(5, TimeUnit.SECONDS))
                    assertEquals("\"revision\"", conditional.getHeader("If-None-Match"))
                    try {
                        BotNativeWorkspaceHttp(origin, "fake-local-token", untrustedClient)
                            .prepare(policy, "GET", "/api/bots", emptyMap(), null).execute()
                        fail("untrusted test certificate accepted")
                    } catch (e: BotNativeWorkspaceHttp.Failure) { assertEquals("TLS_FAILURE", e.code) }
                    try {
                        val wrongHost = server.url("/").newBuilder().host("other.example").build().toString().removeSuffix("/")
                        BotNativeWorkspaceHttp(wrongHost, "fake-local-token", trustedClient)
                            .prepare(policy, "GET", "/api/bots", emptyMap(), null).execute()
                        fail("wrong hostname accepted")
                    } catch (e: BotNativeWorkspaceHttp.Failure) { assertEquals("TLS_FAILURE", e.code) }
                } finally {
                    listOf(trustedClient, untrustedClient).forEach {
                        it.connectionPool.evictAll()
                        it.dispatcher.executorService.shutdown()
                    }
                }
            }
        } finally {
            Files.deleteIfExists(storeFile)
            Files.deleteIfExists(dir)
        }
    }
}

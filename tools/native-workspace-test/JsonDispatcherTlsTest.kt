package com.wangzan101.mika.woowbot

import android.net.Uri
import android.os.Handler
import android.webkit.WebView
import androidx.webkit.JavaScriptReplyProxy
import androidx.webkit.WebMessageCompat
import java.util.concurrent.Executor
import java.net.InetAddress
import java.net.Proxy
import java.nio.file.Files
import java.nio.file.Path
import java.security.KeyStore
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import javax.net.ssl.TrustManagerFactory
import javax.net.ssl.X509TrustManager
import kotlinx.serialization.json.*
import okhttp3.Dns
import okhttp3.OkHttpClient
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.*
import org.junit.Test

/** Isolated loopback; standard hostname and trust checks, synthetic credentials only. */
class BotNativeWorkspaceJsonTlsTest {
    @Test fun asyncDispatcherUsesNormalTlsAndRefusesRedirectAndUntrustedPeers() {
        val dir = Files.createTempDirectory("workspace-json-tls")
        val storeFile = dir.resolve("loopback.p12"); val password = "test-only-password".toCharArray()
        try {
            val keytool = Path.of(System.getProperty("java.home"), "bin", "keytool").toString()
            val process = ProcessBuilder(keytool, "-genkeypair", "-alias", "loopback", "-keyalg", "RSA", "-keysize", "2048",
                "-validity", "1", "-dname", "CN=bot.example", "-ext", "SAN=dns:bot.example", "-storetype", "PKCS12",
                "-keystore", storeFile.toString(), "-storepass", String(password), "-keypass", String(password), "-noprompt")
                .redirectErrorStream(true).start()
            process.inputStream.use { it.readBytes() }; assertEquals(0, process.waitFor())
            val store = KeyStore.getInstance("PKCS12").apply { Files.newInputStream(storeFile).use { load(it, password) } }
            val kmf = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm()).apply { init(store, password) }
            val tmf = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm()).apply { init(store) }
            val trust = tmf.trustManagers.filterIsInstance<X509TrustManager>().single()
            val serverTls = SSLContext.getInstance("TLS").apply { init(kmf.keyManagers, null, null) }
            val clientTls = SSLContext.getInstance("TLS").apply { init(null, arrayOf(trust), null) }
            val dns = object : Dns { override fun lookup(hostname: String) = listOf(InetAddress.getByName("127.0.0.1")) }
            val trusted = OkHttpClient.Builder().proxy(Proxy.NO_PROXY).dns(dns).sslSocketFactory(clientTls.socketFactory, trust).build()
            val untrusted = OkHttpClient.Builder().proxy(Proxy.NO_PROXY).dns(dns).build()
            try {
                MockWebServer().use { server ->
                    server.useHttps(serverTls.socketFactory, false)
                    server.enqueue(MockResponse().setResponseCode(200).addHeader("Content-Type", "application/json")
                        .addHeader("Set-Cookie", "private=secret").setBody("{\"ok\":true}"))
                    server.enqueue(MockResponse().setResponseCode(302).addHeader("Location", "/api/bots").setBody("{}"))
                    server.enqueue(MockResponse().setResponseCode(401).addHeader("Content-Type", "text/html")
                        .setBody("<html>synthetic-bearer-abcdef synthetic-session-abcdef</html>"))
                    fun origin(host: String) = server.url("/").newBuilder().host(host).build().toString().removeSuffix("/")
                    fun result(client: OkHttpClient, host: String): JsonObject {
                        val binding = BotNativeWorkspaceGate.Binding("service", "profile", origin(host), "env", "synthetic-session-abcdef", true)
                        val dispatcher = BotNativeWorkspaceJsonDispatcher(BotNativeWorkspaceVerifiedSession(binding, "synthetic-bearer-abcdef", BotNativeWorkspaceRoutes.POLICY), client)
                        val view = WebView(); val gate = BotNativeWorkspaceGate(); val context = gate.open(view, binding)
                        val done = CountDownLatch(1); var reply = ""
                        val proxy = object : JavaScriptReplyProxy() {
                            override fun postMessage(message: String) { reply = message; done.countDown() }
                        }
                        val tasks = java.util.concurrent.LinkedBlockingQueue<Runnable>()
                        val callback = dispatcher.callback(view, gate, context, 1, { 1 }, { binding }, Executor { tasks.add(it) })
                        val envelope = buildJsonObject {
                            put("v", 1); put("id", "id"); put("context", context); put("op", "request")
                            put("args", buildJsonObject { put("method", "GET"); put("path", "/api/bots"); put("headers", buildJsonObject {}) })
                        }
                        val countBeforePrepare = server.requestCount
                        callback.onPostMessage(view, WebMessageCompat(envelope.toString()), Uri(binding.origin), true, proxy)
                        assertEquals(countBeforePrepare, server.requestCount)
                        (tasks.poll(5, TimeUnit.SECONDS) ?: error("missing queued task")).run()
                        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(10)
                        while (done.count > 0 && System.nanoTime() < deadline) { Handler.drain(); Thread.sleep(5) }
                        assertEquals(0, done.count)
                        gate.invalidate(); Handler.drain()
                        return Json.parseToJsonElement(reply).jsonObject
                    }
                    val ok = result(trusted, "bot.example")
                    assertTrue(ok["ok"]!!.jsonPrimitive.boolean)
                    assertEquals(200, ok["result"]!!.jsonObject["status"]!!.jsonPrimitive.int)
                    assertFalse(ok.toString().contains("synthetic-bearer-abcdef"))
                    assertFalse(ok.toString().contains("synthetic-session-abcdef"))
                    assertFalse(ok["result"]!!.jsonObject["headers"]!!.jsonObject.containsKey("set-cookie"))
                    val request = requireNotNull(server.takeRequest(5, TimeUnit.SECONDS))
                    assertEquals("Bearer synthetic-bearer-abcdef", request.getHeader("Authorization"))
                    assertNull(request.getHeader("Cookie")); assertEquals("/api/bots", request.path)
                    val redirect = result(trusted, "bot.example")
                    assertEquals("REDIRECT_REFUSED", redirect["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
                    assertNotNull(server.takeRequest(5, TimeUnit.SECONDS)); assertEquals(2, server.requestCount)
                    val expired = result(trusted, "bot.example")
                    assertEquals("SESSION_ENDED", expired["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
                    assertEquals(401, expired["error"]!!.jsonObject["httpStatus"]!!.jsonPrimitive.int)
                    assertFalse(expired.toString().contains("synthetic-bearer-abcdef"))
                    assertFalse(expired.toString().contains("synthetic-session-abcdef"))
                    assertNotNull(server.takeRequest(5, TimeUnit.SECONDS)); assertEquals(3, server.requestCount)
                    val badTrust = result(untrusted, "bot.example")
                    assertEquals("TLS_FAILURE", badTrust["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
                    val badHost = result(trusted, "other.example")
                    assertEquals("TLS_FAILURE", badHost["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
                }
            } finally {
                trusted.connectionPool.evictAll(); untrusted.connectionPool.evictAll()
                trusted.dispatcher.executorService.shutdown(); untrusted.dispatcher.executorService.shutdown()
            }
        } finally { Files.deleteIfExists(storeFile); Files.deleteIfExists(dir) }
    }
}

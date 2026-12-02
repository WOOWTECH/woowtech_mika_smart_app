package com.wangzan101.mika.woowbot

import android.os.SystemClock
import android.view.View
import android.view.ViewGroup
import android.webkit.WebView
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.BuildConfig
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.net.InetAddress
import java.security.KeyStore
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

/** A disposable HTTPS website on the emulator, with a test-build-only CA; never HA. */
@RunWith(AndroidJUnit4::class)
class BotWebLoginSyntheticDeviceTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context = instrumentation.targetContext
    private val site = MockWebServer()
    private val outsider = MockWebServer()
    private val services = mutableListOf<BotService>()
    private var scenario: ActivityScenario<BotServiceActivity>? = null
    private val pairPosts = AtomicInteger()
    private val pairPageGets = AtomicInteger()
    private val foreignRequests = AtomicInteger()
    private val unexpectedAuthorization = AtomicBoolean()
    private val pairUsed = AtomicBoolean()
    private val assetRequests = AtomicInteger()
    private val apiRequests = AtomicInteger()
    private val code = "synthetic-once-4815"
    private lateinit var origin: String
    private lateinit var foreign: String

    @Before fun setUp() {
        assertTrue("woowtechbot must be enabled", BuildConfig.WOOWTECHBOT_ENABLED)
        var supported = false
        instrumentation.runOnMainSync { supported = BotServices.supportsIsolation() }
        assertTrue("real WebView must support MULTI_PROFILE", supported)
        outsider.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                foreignRequests.incrementAndGet()
                return MockResponse().setBody("foreign")
            }
        }
        outsider.start(InetAddress.getByName("0.0.0.0"), 0)
        site.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse = respond(request)
        }
        val keyStore = KeyStore.getInstance("PKCS12").apply {
            instrumentation.context.assets.open("woowbot/web-login-tls/server.p12").use {
                load(it, "synthetic-only".toCharArray())
            }
        }
        val keyManagers = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm()).apply {
            init(keyStore, "synthetic-only".toCharArray())
        }
        val tls = SSLContext.getInstance("TLS").apply { init(keyManagers.keyManagers, null, null) }
        site.useHttps(tls.socketFactory, false)
        site.start(InetAddress.getByName("0.0.0.0"), 0)
        // AOSP emulator's private guest address, not host loopback and not a real service.
        origin = "https://10.0.2.15:${site.port}"
        foreign = "http://10.0.2.15:${outsider.port}"
        services += BotServices.registry(context).add("Synthetic pair", origin)
        services += BotServices.registry(context).add("Synthetic email", origin)
    }

    private fun html(body: String) = MockResponse().setHeader("Content-Type", "text/html; charset=utf-8").setBody(body)
    private fun redirect(session: String) = MockResponse().setResponseCode(303)
        .setHeader("Location", "/").addHeader("Set-Cookie", "site_session=$session; Path=/; HttpOnly; SameSite=Lax; Max-Age=3600")

    private fun respond(request: RecordedRequest): MockResponse {
        if (request.getHeader("Authorization") != null) unexpectedAuthorization.set(true)
        val path = request.requestUrl?.encodedPath ?: return MockResponse().setResponseCode(400)
        val cookie = request.getHeader("Cookie").orEmpty()
        val identity = when {
            cookie.contains("site_session=paired") -> "paired"
            cookie.contains("site_session=email") -> "email"
            else -> null
        }
        return when {
            path == "/" && identity == null -> html("""
                <!doctype html><title>Synthetic sign in</title>
                <form id="email" method="post" action="/email" onsubmit="localStorage.setItem('draft','email')">
                  <input type="email" name="email" value="person@example.invalid" required>
                  <button type="submit">Email sign in</button></form>
                <a id="pair" href="/pair?code=$code">Pair this browser</a>
            """.trimIndent())
            path == "/pair" && request.method == "GET" -> {
                pairPageGets.incrementAndGet()
                if (request.requestUrl?.queryParameter("code") != code) MockResponse().setResponseCode(400)
                else html("""
                    <!doctype html><title>Synthetic pair</title>
                    <form id="pair-form" method="post" action="/pair" onsubmit="localStorage.setItem('draft','paired')">
                      <input type="hidden" name="code" value="$code"><button type="submit">Pair</button></form>
                """.trimIndent())
            }
            path == "/pair" && request.method == "POST" -> {
                pairPosts.incrementAndGet()
                if (request.body.readUtf8() == "code=$code" && pairUsed.compareAndSet(false, true)) redirect("paired")
                else MockResponse().setResponseCode(403).setBody("invalid or used")
            }
            path == "/email" && request.method == "POST" ->
                if (request.body.readUtf8() == "email=person%40example.invalid") redirect("email")
                else MockResponse().setResponseCode(403)
            path == "/" -> html("""
                <!doctype html><title>Synthetic workspace</title>
                <link rel="stylesheet" href="/site.css"><script defer src="/site.js"></script>
                <main id="workspace"><h1>Workspace</h1><section id="conversation">Conversation</section>
                  <textarea id="composer"></textarea><img src="$foreign/foreign-image" alt=""></main>
            """.trimIndent())
            path == "/site.css" -> { assetRequests.incrementAndGet(); MockResponse().setHeader("Content-Type", "text/css").setBody("#workspace { color: rgb(12, 34, 56) }") }
            path == "/site.js" -> { assetRequests.incrementAndGet(); MockResponse().setHeader("Content-Type", "application/javascript").setBody("fetch('/api/me').then(r => r.text()).then(t => document.body.dataset.identity = t)") }
            path == "/api/me" && identity != null -> { apiRequests.incrementAndGet(); MockResponse().setHeader("Content-Type", "text/plain").setBody(identity) }
            else -> MockResponse().setResponseCode(404)
        }
    }

    @After fun tearDown() {
        scenario?.close()
        services.forEach { runCatching { BotServices.registry(context).remove(it.id) } }
        runCatching { site.shutdown() }
        runCatching { outsider.shutdown() }
    }

    private fun findWeb(view: View): WebView? = when (view) {
        is WebView -> view
        is ViewGroup -> (0 until view.childCount).firstNotNullOfOrNull { findWeb(view.getChildAt(it)) }
        else -> null
    }

    private fun currentWeb(): WebView? {
        var found: WebView? = null
        scenario?.onActivity { found = findWeb(it.window.decorView) }
        return found
    }

    private fun js(view: WebView, script: String): String? {
        val done = CountDownLatch(1)
        var result: String? = null
        instrumentation.runOnMainSync { view.evaluateJavascript(script) { result = it; done.countDown() } }
        assertTrue("WebView JS callback timed out", done.await(15, TimeUnit.SECONDS))
        return result
    }

    private fun awaitPage(expression: String, expected: String): WebView {
        val end = SystemClock.elapsedRealtime() + 35_000
        while (SystemClock.elapsedRealtime() < end) {
            val view = currentWeb()
            if (view != null && js(view, expression) == expected) return view
            SystemClock.sleep(250)
        }
        throw AssertionError("timed out waiting for $expression = $expected")
    }

    private fun open(service: BotService) {
        scenario?.close()
        scenario = ActivityScenario.launch(BotServiceActivity.intent(context, service.id))
    }

    private fun workspace(identity: String): WebView {
        val view = awaitPage("document.body && document.body.dataset.identity", "\"$identity\"")
        assertEquals("true", js(view, "!!document.querySelector('#conversation') && !!document.querySelector('#composer')"))
        assertEquals("\"rgb(12, 34, 56)\"", js(view, "getComputedStyle(document.querySelector('#workspace')).color"))
        assertEquals("\"$identity\"", js(view, "localStorage.getItem('draft')"))
        return view
    }

    @Test fun websitePairAndEmailSessionsStayInTheirOwnProfile() {
        open(services[0])
        var view = awaitPage("document.title", "\"Synthetic sign in\"")
        assertEquals("null", js(view, "localStorage.getItem('draft')"))
        js(view, "document.querySelector('#pair').click()")
        view = awaitPage("document.title", "\"Synthetic pair\"")
        js(view, "document.querySelector('#pair-form button').click()")
        workspace("paired")
        assertEquals(1, pairPosts.get())
        assertEquals(1, pairPageGets.get())

        // Close the activity and return to the site's root: persisted cookies restore the session,
        // without opening the one-time pair URL or submitting its code again.
        open(services[0])
        workspace("paired")
        assertEquals(1, pairPosts.get())
        assertEquals(1, pairPageGets.get())

        open(services[1])
        view = awaitPage("document.title", "\"Synthetic sign in\"")
        assertEquals("null", js(view, "localStorage.getItem('draft')"))
        js(view, "document.querySelector('#email button').click()")
        workspace("email")
        open(services[0])
        workspace("paired")
        assertEquals(1, pairPosts.get())
        assertEquals(1, pairPageGets.get())
        assertTrue("same-origin CSS and JS must actually load", assetRequests.get() >= 4)
        assertTrue("authenticated website API must actually load", apiRequests.get() >= 4)
        // Exercise both an HTTP subresource and an ungestured main-frame navigation to another port.
        view = awaitPage("document.querySelector('img').complete", "true")
        assertEquals("0", js(view, "document.querySelector('img').naturalWidth"))
        js(view, "location.href = '$foreign/foreign-navigation'")
        SystemClock.sleep(1_000)
        assertEquals("true", js(view, "location.origin === '$origin'"))
        assertEquals("foreign origin received a request", 0, foreignRequests.get())
        assertFalse("website received an Authorization header", unexpectedAuthorization.get())
    }
}

package com.wangzan101.mika.woowbot

import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.test.platform.app.InstrumentationRegistry
import androidx.webkit.JavaScriptReplyProxy
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import java.io.ByteArrayInputStream
import java.io.InputStream
import java.security.MessageDigest
import java.util.Collections
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CompletionStage
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.Executors
import java.util.concurrent.CountDownLatch
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.zip.GZIPInputStream
import kotlinx.serialization.json.JsonObject
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

/** Unsigned HA test input and a synthetic message peer; never registers a product bridge. */
class BotHaRevision2BootstrapWebViewDeviceTest {
    companion object {
        private const val ORIGIN = "https://ha-revision2-fixture.invalid"
        private const val BUNDLE_SHA = "5c56c1afebe00cac749f8a9933091195bb476c95f2c5ea107ebb24697d6f219c"
        private const val CANDIDATE_SHA = "86d3bc8f80c0be1ee5c0cf46f9c51e480804b0fcc80b3b72e6d3a8b737fef30f"
        private const val ENTRY = "/assets/index-BExlqFp3.js"
        private const val MAIN = "/assets/main-CuzJtVql.js"
        private const val POLICY = "woow.native-workspace.core.v1.2"
        private const val CONTEXT = "fixture_context"
        private fun sha(bytes: ByteArray) = MessageDigest.getInstance("SHA-256").digest(bytes)
            .joinToString("") { "%02x".format(it.toInt() and 255) }
        private fun readFully(input: InputStream, size: Int): ByteArray {
            val bytes = ByteArray(size); var offset = 0
            while (offset < size) {
                val n = input.read(bytes, offset, size - offset)
                check(n > 0) { "truncated archive" }; offset += n
            }
            return bytes
        }
        private fun tarString(block: ByteArray, start: Int, length: Int): String =
            block.copyOfRange(start, start + length).takeWhile { it != 0.toByte() }.toByteArray().toString(Charsets.US_ASCII)

        /** Verify the original bundle, its candidate manifest, and all 284 individual bytes. */
        private fun files(): Map<String, ByteArray> {
            val archive = InstrumentationRegistry.getInstrumentation().context.assets
                .open("ha-revision2/workspace-test-input.tar.gz.bin").use { it.readBytes() }
            check(sha(archive) == BUNDLE_SHA) { "bundle hash mismatch" }
            val members = linkedMapOf<String, ByteArray>()
            GZIPInputStream(ByteArrayInputStream(archive)).use { input ->
                while (true) {
                    val block = readFully(input, 512)
                    if (block.all { it == 0.toByte() }) break
                    val name = tarString(block, 0, 100)
                    check(name.matches(Regex("[A-Za-z0-9._/-]+")) && !name.startsWith('/') &&
                        name.split('/').none { it == "." || it == ".." || it.isEmpty() })
                    check(block[156] == '0'.code.toByte() || block[156] == 0.toByte())
                    val size = tarString(block, 124, 12).trim().toLong(8)
                    check(size in 0..10_000_000)
                    check(members.put(name, readFully(input, size.toInt())) == null) { "duplicate archive member" }
                    readFully(input, ((512 - size % 512) % 512).toInt())
                }
            }
            val manifestBytes = checkNotNull(members.remove("candidate.json"))
            check(sha(manifestBytes) == CANDIDATE_SHA) { "candidate hash mismatch" }
            val candidate = JSONObject(manifestBytes.toString(Charsets.UTF_8))
            check(candidate.getString("revision") == "20261201-workspace-test-input-2")
            check(!candidate.getBoolean("fullWorkspace") && !candidate.getBoolean("productEnabled"))
            check(candidate.getString("document") == "web/index.html" && candidate.getString("entry") == "web$ENTRY")
            check(candidate.getJSONObject("routePolicy").getString("id") == POLICY)
            val expected = candidate.getJSONObject("files")
            check(expected.length() == 284 && members.size == 284)
            val names = expected.keys().asSequence().toSet()
            check(members.keys == names)
            members.forEach { (name, bytes) ->
                val spec = expected.getJSONObject(name)
                check(bytes.size == spec.getInt("bytes") && sha(bytes) == spec.getString("sha256")) { "asset mismatch: $name" }
            }
            check(sha(members.getValue("native/message-invoke.js")) == "0d8ce4edf6c4e9b61cea20f2bf933011fa2dac6eeb6fffe74274ae31121e36fc")
            return members
        }

        /** Verify all archived assets against a separate, synthetic three-signature approval. */
        private fun signedFiles(): Map<String, ByteArray> {
            val fixtureBytes = InstrumentationRegistry.getInstrumentation().context.assets
                .open("woowbot/joint-release/revision2-signed-fixture.json").use { it.readBytes() }
            return BotRevision2SignedAssets.verify(fixtureBytes, files())
        }
    }

    private class Fixture(private val native: Boolean = false, signedAssets: Map<String, ByteArray>? = null) {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val assets = signedAssets ?: files()
        val resources = Collections.synchronizedList(mutableListOf<String>())
        val unexpectedResources = Collections.synchronizedList(mutableListOf<String>())
        val messages = Collections.synchronizedList(mutableListOf<JSONObject>())
        val hello = LinkedBlockingQueue<Pair<JSONObject, JavaScriptReplyProxy>>()
        val brand = CountDownLatch(1)
        @Volatile var helloAccepted = false
        lateinit var view: WebView
        lateinit var peer: NativePeer
        val projectedContext get() = if (native) peer.context else CONTEXT

        fun open() {
            assertTrue(WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER))
            assertTrue(WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT))
            instrumentation.runOnMainSync {
                view = WebView(instrumentation.targetContext)
                view.settings.javaScriptEnabled = true
                view.settings.allowFileAccess = false
                view.settings.allowContentAccess = false
                if (native) peer = NativePeer(view)
                WebViewCompat.addWebMessageListener(view, "fixtureNativePort", setOf(ORIGIN)) { actual, message, origin, main, proxy ->
                    if (!main || origin.toString() != ORIGIN) return@addWebMessageListener
                    val envelope = JSONObject(message.data ?: error("expected string message"))
                    check(envelope.optInt("v") == 1)
                    messages.add(envelope)
                    if (native && envelope.getString("op") != "hello") {
                        peer.accept(actual, origin, main, message.data, proxy, helloAccepted)
                        return@addWebMessageListener
                    }
                    when (envelope.getString("op")) {
                        "hello" -> { check(!envelope.has("context")); hello.put(envelope to proxy) }
                        "request" -> {
                            check(helloAccepted && envelope.optString("context") == CONTEXT)
                            val args = envelope.getJSONObject("args")
                            val headers = args.getJSONObject("headers")
                            check(!headers.has("authorization") && !headers.has("cookie"))
                            if (args.getString("method") == "GET" && args.getString("path") == "/api/brand") {
                                val result = JSONObject().put("status", 200).put("headers", JSONObject().put("content-type", "application/json"))
                                    .put("bodyBase64", "eyJuYW1lIjoiRml4dHVyZSJ9")
                                proxy.postMessage(reply(envelope, true).put("result", result).toString())
                                brand.countDown()
                            } else proxy.postMessage(errorReply(envelope))
                        }
                        else -> proxy.postMessage(errorReply(envelope))
                    }
                }
                val adapter = assets.getValue("native/message-invoke.js").toString(Charsets.UTF_8)
                // Guard transports not covered by WebView resource interception even before bootstrap installs its facade.
                val guard = """
                    (() => {
                      const denied = () => { throw new Error('fixture network disabled'); };
                      globalThis.fetch = () => Promise.reject(new Error('fixture network disabled'));
                      globalThis.XMLHttpRequest = class { constructor() { denied(); } };
                      globalThis.WebSocket = class { constructor() { denied(); } };
                      globalThis.EventSource = class { constructor() { denied(); } };
                      globalThis.Worker = class { constructor() { denied(); } };
                      globalThis.SharedWorker = class { constructor() { denied(); } };
                      if (navigator.serviceWorker) navigator.serviceWorker.register = () => Promise.reject(new Error('fixture network disabled'));
                      Object.defineProperty(navigator, 'sendBeacon', { configurable: true, value: denied });
                    })();
                """.trimIndent()
                WebViewCompat.addDocumentStartJavaScript(view, "$guard\n$adapter\nglobalThis.woowWorkspace = WorkspaceMessageCandidate.createMessageInvoke(globalThis.fixtureNativePort);", setOf(ORIGIN))
                view.webViewClient = object : WebViewClient() {
                    override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse {
                        val url = request.url
                        val sameOrigin = url.scheme == "https" && url.host == "ha-revision2-fixture.invalid" && url.port == -1 && url.userInfo == null
                        val path = url.encodedPath ?: ""
                        val name = if (path == "/") "web/index.html" else "web$path"
                        val body = if (sameOrigin && request.method == "GET" && url.query == null) assets[name] else null
                        if (body == null || !name.startsWith("web/")) {
                            unexpectedResources.add(url.toString())
                            return WebResourceResponse("text/plain", "UTF-8", 403, "Blocked", emptyMap(), ByteArrayInputStream(ByteArray(0)))
                        }
                        resources.add(path)
                        val mime = when (name.substringAfterLast('.', "")) {
                            "html" -> "text/html"
                            "js" -> "text/javascript"
                            "css" -> "text/css"
                            "json" -> "application/json"
                            "svg" -> "image/svg+xml"
                            "webp" -> "image/webp"
                            "woff" -> "font/woff"
                            "woff2" -> "font/woff2"
                            "ttf" -> "font/ttf"
                            else -> "application/octet-stream"
                        }
                        return WebResourceResponse(mime, null, 200, "OK", mapOf("Cache-Control" to "no-store"), ByteArrayInputStream(body))
                    }
                }
                view.loadUrl("$ORIGIN/")
            }
        }
        private fun reply(envelope: JSONObject, ok: Boolean) = JSONObject().put("v", 1).put("id", envelope.getString("id"))
            .put("context", projectedContext).put("ok", ok)
        private fun errorReply(envelope: JSONObject) = reply(envelope, false)
            .put("error", JSONObject().put("code", "FORBIDDEN_ROUTE").put("retryable", false)).toString()
        fun answerHello(pair: Pair<JSONObject, JavaScriptReplyProxy>, valid: Boolean) {
            val (envelope, proxy) = pair
            assertEquals("hello", envelope.getString("op"))
            val args = envelope.getJSONObject("args")
            assertEquals(1, args.getInt("rendererProtocol")); assertEquals(POLICY, args.getString("routePolicy"))
            val limits = JSONObject().put("requestBytes", 1048576).put("responseBytes", 2097152).put("chunkBytes", 65536)
                .put("fileBytes", 67108864).put("sseFrameBytes", 1048576).put("requestTimeoutMs", 30000)
            val result = JSONObject().put("protocol", 1).put("routePolicy", if (valid) POLICY else "fixture.invalid")
                .put("session", JSONObject().put("kind", "session").put("id", projectedContext))
                .put("operations", org.json.JSONArray().put("request").put("cancel")).put("limits", limits)
            instrumentation.runOnMainSync {
                helloAccepted = valid
                proxy.postMessage(reply(envelope, true).put("result", result).toString())
            }
        }
        fun nextHello(): Pair<JSONObject, JavaScriptReplyProxy> = checkNotNull(hello.poll(15, TimeUnit.SECONDS)) { "bootstrap did not send hello" }
        fun js(code: String): String {
            val done = CountDownLatch(1); var result = ""
            instrumentation.runOnMainSync { view.evaluateJavascript(code) { result = it; done.countDown() } }
            assertTrue("JavaScript completed", done.await(10, TimeUnit.SECONDS)); return result
        }
        fun waitFor(expression: String) {
            val end = System.nanoTime() + TimeUnit.SECONDS.toNanos(15)
            while (System.nanoTime() < end) { if (js(expression) == "true") return; Thread.sleep(30) }
            fail("timed out: $expression")
        }
        fun paths(): List<String> = synchronized(resources) { resources.toList() }
        fun recorded(): List<JSONObject> = synchronized(messages) { messages.toList() }
        fun assertNoDirectApiOrForeignResource() {
            val blocked = synchronized(unexpectedResources) { unexpectedResources.toList() }
            assertTrue("blocked resources must not include foreign origins or direct API: $blocked", blocked.all {
                val uri = android.net.Uri.parse(it)
                uri.scheme == "https" && uri.host == "ha-revision2-fixture.invalid" && uri.port == -1 &&
                    !(uri.path ?: "").startsWith("/api/")
            })
        }
        fun close() {
            if (::peer.isInitialized) peer.close()
            if (::view.isInitialized) instrumentation.runOnMainSync { view.destroy() }
        }
    }

    /** Test-only owner: hello is answered by Fixture, never by the request-only dispatcher. */
    private class NativePeer(private val view: WebView) {
        val binding = BotNativeWorkspaceGate.Binding("fixture-service", "fixture-profile", ORIGIN, "fixture-environment", "native-session-synthetic", true)
        val bearer = "native-bearer-synthetic"
        val session = BotNativeWorkspaceVerifiedSession(binding, bearer, BotNativeWorkspaceRoutes.POLICY)
        val gate = session.gateCandidate()
        val context = gate.open(view, binding)
        private val identity = BotNativeWorkspaceLifecycleCandidate.Identity(view, ORIGIN, true, 1)
        private val life = session.lifecycleCandidate(identity) { System.nanoTime() }
        private val ui = Handler(Looper.getMainLooper())
        private val decode = Executors.newSingleThreadExecutor()
        private val dispatch = Executors.newSingleThreadExecutor()
        private val scheduler = Executors.newSingleThreadScheduledExecutor()
        private val lock = Any()
        private val proxies = ArrayDeque<JavaScriptReplyProxy>()
        val admissions = LinkedBlockingQueue<BotNativeWorkspaceIngressCandidate.Result>()
        val handoffs = LinkedBlockingQueue<String>()
        val requests = LinkedBlockingQueue<Request>()
        val failures = ConcurrentLinkedQueue<String>()
        @Volatile private var current = true
        private val client = OkHttpClient.Builder().addInterceptor { chain ->
            val request = chain.request()
            requests.put(request)
            Response.Builder().request(request).protocol(Protocol.HTTP_1_1).code(200).message("synthetic")
                .header("Content-Type", "application/json")
                .body((if (request.url.encodedPath == "/api/brand") "{\"name\":\"Fixture\"}" else "{}").toResponseBody()).build()
        }.build()
        private val host: BotNativeWorkspaceIngressCandidate.Host = object : BotNativeWorkspaceIngressCandidate.Host {
            override fun admitIfAuthorized(source: BotNativeWorkspaceIngressCandidate.Source, action: () -> Unit): Boolean = synchronized(lock) {
                if (!current || source.view !== view || source.origin != ORIGIN || !source.mainFrame || source.generation != 1L ||
                    !gate.isTrusted(view, source.origin, source.mainFrame, binding, context)) false else { action(); true }
            }
            override fun retireAndCancelIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source): CompletionStage<Boolean> = synchronized(lock) {
                if (!current || source.view !== view || source.generation != 1L) CompletableFuture.completedFuture(false)
                else gate.invalidateIfCurrent(view, binding, context).thenApply { true }
            }
            override fun postToDocumentThread(action: () -> Unit) { check(ui.post(action)) }
            override fun freezeIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source) { synchronized(lock) { if (source.view === view) current = false } }
            override fun startCandidate(source: BotNativeWorkspaceIngressCandidate.Source, envelope: JsonObject) = Unit
            override fun afterStartCandidate(source: BotNativeWorkspaceIngressCandidate.Source, envelope: JsonObject, finished: () -> Unit) {
                val proxy = synchronized(lock) { proxies.removeFirst() }
                check(ui.post {
                    try {
                        callback.onDecodedMessage(view, envelope, Uri.parse(source.origin), source.mainFrame, proxy)
                        handoffs.put(envelope.toString())
                    } finally { finished() }
                })
            }
            override fun onFreezeScheduleFailure(source: BotNativeWorkspaceIngressCandidate.Source) { failures.add("freeze schedule") }
            override fun onCancellationFailure(source: BotNativeWorkspaceIngressCandidate.Source, failure: Throwable) { failures.add("cancellation: $failure") }
        }
        private val clock = BotNativeWorkspaceIngressCandidate.Clock { System.nanoTime() }
        private val watchdog = BotNativeWorkspaceIngressCandidate.Watchdog { deadline, timeout ->
            val future = scheduler.schedule(timeout, (deadline - System.nanoTime()).coerceAtLeast(0), TimeUnit.NANOSECONDS)
            BotNativeWorkspaceIngressCandidate.Timer { future.cancel(false); Unit }
        }
        private val ingress = BotNativeWorkspaceIngressCandidate(
            BotNativeWorkspaceIngressCandidate.Source(view, ORIGIN, true, 1), host, decode, watchdog, clock, sharedLifecycle = life)
        private val dispatcher = BotNativeWorkspaceJsonDispatcher(session, client)
        private val callback = dispatcher.callbackForIngress(view, gate, context, 1, life, ingress, { 1 },
            { if (current) binding else null }, dispatch)

        fun accept(actual: WebView, origin: Uri, main: Boolean, data: String?, proxy: JavaScriptReplyProxy, helloAccepted: Boolean) {
            if (!helloAccepted) { failures.add("message before valid test hello"); return }
            synchronized(lock) {
                val result = ingress.accept(BotNativeWorkspaceIngressCandidate.Source(actual, origin.toString(), main, 1)) { data }
                if (result == BotNativeWorkspaceIngressCandidate.Result.ACCEPTED) proxies.addLast(proxy)
                admissions.put(result)
            }
        }
        fun close() {
            ingress.invalidate()
            InstrumentationRegistry.getInstrumentation().runOnMainSync { current = false; gate.invalidate() }
            decode.shutdownNow(); dispatch.shutdownNow(); scheduler.shutdownNow()
            client.dispatcher.executorService.shutdownNow(); client.connectionPool.evictAll()
        }
    }

    @Test fun revision2BootstrapBrandThroughNativeIngressAndDispatcher() {
        val f = Fixture(native = true)
        try {
            f.open(); val hello = f.nextHello()
            assertFalse(f.paths().contains(MAIN))
            f.answerHello(hello, true)
            f.waitFor("document.readyState !== 'loading'")
            f.waitFor("document.getElementById('root') !== null")
            val bootstrapBrand = mutableListOf<Request>()
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(15)
            while (bootstrapBrand.none { it.url.encodedPath == "/api/brand" } && System.nanoTime() < deadline) {
                f.peer.requests.poll(100, TimeUnit.MILLISECONDS)?.let { bootstrapBrand.add(it) }
            }
            assertTrue("bootstrap brand reached native OkHttp before probe", bootstrapBrand.any { it.url.encodedPath == "/api/brand" })
            f.js("window.nativeBrand=null; fetch('/api/brand').then(r=>r.json()).then(x=>nativeBrand=x.name,e=>nativeBrand='error:'+e.code); true")
            f.waitFor("window.nativeBrand !== null")
            assertEquals("\"Fixture\"", f.js("nativeBrand"))
            assertTrue("main module requested", f.paths().contains(MAIN))
            val messages = f.recorded()
            assertTrue(messages.any { it.optString("op") == "request" && it.getJSONObject("args").optString("path") == "/api/brand" })
            val requests = bootstrapBrand
            f.peer.requests.drainTo(requests)
            val brand = requests.firstOrNull { it.url.encodedPath == "/api/brand" }
            assertNotNull("brand reached native OkHttp", brand)
            assertEquals("GET", brand!!.method)
            assertEquals("Bearer ${f.peer.bearer}", brand.header("Authorization"))
            assertEquals(ORIGIN, "${brand.url.scheme}://${brand.url.host}")
            assertNull(brand.url.query)
            assertTrue("ingress accepted requests", f.peer.admissions.contains(BotNativeWorkspaceIngressCandidate.Result.ACCEPTED))
            assertTrue("brand passed decoded ingress handoff", f.peer.handoffs.any { it.contains("/api/brand") })
            assertFalse(f.js("JSON.stringify(nativeBrand)").contains(f.peer.bearer))
            assertTrue(f.peer.failures.isEmpty())
            f.assertNoDirectApiOrForeignResource()
        } finally { f.close() }
    }

    @Test fun signedRevision2SnapshotStartsInWebViewThroughNativeIngress() {
        // Synthetic signing key, owner, hello and HTTP; no actual HA or product authorization.
        val f = Fixture(native = true, signedAssets = signedFiles())
        try {
            f.open()
            val hello = f.nextHello()
            assertFalse(f.paths().contains(MAIN))
            f.answerHello(hello, true)
            f.waitFor("document.getElementById('root') !== null")
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(15)
            var brand: Request? = null
            while (brand == null && System.nanoTime() < deadline) {
                f.peer.requests.poll(100, TimeUnit.MILLISECONDS)?.let {
                    if (it.url.encodedPath == "/api/brand") brand = it
                }
            }
            assertNotNull("verified snapshot routes brand through candidate HTTP", brand)
            assertTrue("main module requested", f.paths().contains(MAIN))
            assertTrue(f.peer.admissions.contains(BotNativeWorkspaceIngressCandidate.Result.ACCEPTED))
            assertTrue(f.peer.failures.isEmpty())
            f.assertNoDirectApiOrForeignResource()
        } finally { f.close() }
    }

    @Test fun revision2InvalidHelloNeverEntersNativeIngressOrHttp() {
        val f = Fixture(native = true)
        try {
            f.open(); val hello = f.nextHello()
            assertFalse(f.paths().contains(MAIN))
            f.js("window.nativePending='pending'; fetch('/api/brand').then(()=>nativePending='resolved',()=>nativePending='rejected'); true")
            assertEquals("\"pending\"", f.js("nativePending"))
            f.answerHello(hello, false)
            f.waitFor("nativePending === 'rejected'")
            f.waitFor("document.getElementById('root').textContent.includes('無法開啟工作區')")
            assertFalse(f.paths().contains(MAIN))
            assertEquals(listOf("hello"), f.recorded().map { it.getString("op") })
            assertTrue(f.peer.admissions.isEmpty()); assertTrue(f.peer.handoffs.isEmpty()); assertTrue(f.peer.requests.isEmpty())
            assertTrue(f.peer.failures.isEmpty())
            f.assertNoDirectApiOrForeignResource()
        } finally { f.close() }
    }

    @Test fun invalidHelloFailsClosedBeforeMainImport() {
        val f = Fixture()
        try {
            f.open(); val hello = f.nextHello()
            assertTrue(f.paths().contains(ENTRY)); assertFalse(f.paths().contains(MAIN))
            f.js("window.pendingProbe='pending'; fetch('/api/brand').then(()=>pendingProbe='resolved',()=>pendingProbe='rejected'); true")
            assertEquals("\"pending\"", f.js("pendingProbe"))
            f.answerHello(hello, false)
            f.waitFor("window.pendingProbe === 'rejected'")
            f.waitFor("document.getElementById('root').textContent.includes('無法開啟工作區')")
            assertFalse("main is never requested on failed handshake", f.paths().contains(MAIN))
            assertEquals(listOf("hello"), f.recorded().map { it.getString("op") })
            f.assertNoDirectApiOrForeignResource()
        } finally { f.close() }
    }

    @Test fun validSyntheticHelloLoadsMainAndRoutesBrandWithoutNetwork() {
        val f = Fixture()
        try {
            f.open(); val hello = f.nextHello()
            assertFalse("main waits for hello", f.paths().contains(MAIN))
            f.answerHello(hello, true)
            assertTrue("real bootstrap sent brand request", f.brand.await(15, TimeUnit.SECONDS))
            assertTrue("main module requested", f.paths().contains(MAIN))
            f.js("""
                window.fixtureChecks = null;
                (async () => {
                  const session = await (await fetch('/api/auth/session')).json();
                  const brand = await (await fetch('/api/brand')).json();
                  let foreign = '', auth = '', socket = '', denied = '';
                  try { await fetch('/api/health'); } catch(e) { denied = e.code; }
                  try { await fetch('https://other.example/api/brand'); } catch(e) { foreign = e.code; }
                  try { await fetch('/api/brand', {headers:{Authorization:'test'}}); } catch(e) { auth = e.code; }
                  try { new WebSocket('wss://other.example/socket'); } catch(e) { socket = e.code; }
                  window.fixtureChecks = {session, brand, foreign, auth, socket, denied};
                })().catch(e => { window.fixtureChecks = {failure: String(e)}; }); true
            """.trimIndent())
            f.waitFor("window.fixtureChecks !== null")
            assertEquals("true", f.js("fixtureChecks.session.kind==='session' && fixtureChecks.session.id==='$CONTEXT' && fixtureChecks.brand.name==='Fixture' && fixtureChecks.denied==='FORBIDDEN_ROUTE' && fixtureChecks.foreign==='FORBIDDEN_ROUTE' && fixtureChecks.auth==='INVALID_REQUEST' && fixtureChecks.socket==='UNSUPPORTED_OPERATION'"))
            val messages = f.recorded()
            assertTrue(messages.any { it.optString("op") == "request" && it.getJSONObject("args").optString("path") == "/api/brand" })
            assertTrue(messages.any { it.optString("op") == "request" && it.getJSONObject("args").optString("path") == "/api/health" })
            assertFalse(messages.any { it.optString("op") == "request" && it.getJSONObject("args").optString("path") == "/api/auth/session" })
            f.assertNoDirectApiOrForeignResource()
        } finally { f.close() }
    }
}

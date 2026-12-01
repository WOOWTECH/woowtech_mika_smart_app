package com.wangzan101.mika.woowbot

import android.net.Uri
import android.os.Handler
import android.webkit.WebView
import androidx.webkit.JavaScriptReplyProxy
import java.io.File
import java.security.MessageDigest
import java.util.Collections
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.serialization.json.*
import okhttp3.MediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody
import okio.BufferedSource
import okio.Pipe
import okio.ForwardingSource
import okio.buffer
import org.junit.Assert.*
import org.junit.Test

/** Exact fixed renderer + message fixture over process pipes, synthetic interceptors only. */
class HaSseRendererInteropTest {
    private fun digest(file: File) = MessageDigest.getInstance("SHA-256").digest(file.readBytes()).joinToString("") { "%02x".format(it) }
    private fun checked(file: File, bytes: Long, hash: String) {
        assertEquals(file.path, bytes, file.length()); assertEquals(file.path, hash, digest(file))
    }

    @Test(timeout = 30000) fun fixedRendererCursorReconnectSequenceAndCancelLateReply() {
        val root = File(checkNotNull(System.getProperty("workspace.fixture.root")))
        val harness = File(root, "tools/native-workspace-test")
        val fixture = File(harness, "ha-renderer-fixture")
        val bundle = File(fixture, "bootstrap-iife.js")
        val message = File(root, "app/src/androidTest/assets/message-invoke.js")
        checked(bundle, 28607, "4b659fd624d05fe78ca29f90ba9007a99e0729a79439e2122e828612569fdefc")
        checked(message, 9380, "0d8ce4edf6c4e9b61cea20f2bf933011fa2dac6eeb6fffe74274ae31121e36fc")
        checked(File(fixture, "renderer-client.mjs"), 12451, "f90bce11241162e18b22b10a0b80a6d55befcb77b162dd300ed0197f3698a81e")
        checked(File(fixture, "bootstrap.mjs"), 6972, "e377f32eb65c90a28a324ba72efee2722f06186af1b813a9b706e89d77a680ca")
        checked(File(fixture, "file-fetch.mjs"), 3906, "99b09ced1057f9d87aa3e1d3fda31eb5a7cae4d24740c02c62c09e232c8b0612")
        val binding = BotNativeWorkspaceGate.Binding("service", "profile", "https://fixture.example", "env", "synthetic-session", true)
        val session = BotNativeWorkspaceVerifiedSession(binding, "synthetic-bearer", BotNativeWorkspaceRoutes.POLICY)
        val view = WebView(); val gate = session.gateCandidate(); val context = gate.open(view, binding)
        val source = BotNativeWorkspaceIngressCandidate.Source(view, binding.origin, true, 1)
        val identity = BotNativeWorkspaceLifecycleCandidate.Identity(view, binding.origin, true, 1)
        val life = session.lifecycleCandidate(identity) { System.nanoTime() }
        val pipes = listOf(Pipe(8192), Pipe(8192))
        val opens = AtomicInteger()
        val closes = List(2) { AtomicInteger() }
        val cursors = Collections.synchronizedList(mutableListOf<String?>())
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            val index = opens.getAndIncrement(); check(index in pipes.indices)
            cursors.add(chain.request().header("Last-Event-ID"))
            val body = object : ResponseBody() {
                private val input = object : ForwardingSource(pipes[index].source) {
                    override fun close() { closes[index].incrementAndGet(); super.close() }
                }.buffer()
                override fun contentType(): MediaType? = null
                override fun contentLength() = -1L
                override fun source(): BufferedSource = input
            }
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(200).message("synthetic")
                .header("Content-Type", "text/event-stream").body(body).build()
        }.build()
        val decode = Executors.newSingleThreadExecutor()
        val document = Executors.newSingleThreadExecutor()
        val dispatch = Executors.newSingleThreadExecutor()
        val hold = AtomicBoolean(false); val running = AtomicBoolean(true)
        val cancelHandoff = java.util.concurrent.CountDownLatch(1)
        val process = ProcessBuilder("node", File(harness, "ha-sse-renderer-peer.cjs").path, bundle.path, message.path, context)
            .directory(root).redirectError(ProcessBuilder.Redirect.INHERIT).start()
        val input = process.outputStream.bufferedWriter()
        fun send(value: JsonObject) { synchronized(input) { input.write(value.toString()); input.newLine(); input.flush() } }
        val replies = Collections.synchronizedList(mutableListOf<JsonObject>())
        val requests = Collections.synchronizedList(mutableListOf<JsonObject>())
        val reply = object : JavaScriptReplyProxy() {
            override fun postMessage(message: String) {
                replies.add(Json.parseToJsonElement(message).jsonObject)
                send(buildJsonObject { put("kind", "reply"); put("text", message) })
            }
        }
        lateinit var callback: BotNativeWorkspaceWebMessageCallback
        val host = object : BotNativeWorkspaceIngressCandidate.Host {
            override fun admitIfAuthorized(source: BotNativeWorkspaceIngressCandidate.Source, action: () -> Unit): Boolean {
                var authorized = false
                session.runIfActive {
                    if (source.view === view && source.origin == binding.origin && source.mainFrame && source.generation == 1L &&
                        gate.isTrusted(view, binding.origin, true, binding, context, life::allowsStartUnderBoundary)) {
                        action(); authorized = true
                    }
                }
                return authorized
            }
            override fun retireAndCancelIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source) =
                gate.invalidateIfCurrent(view, binding, context).thenApply { true }
            override fun postToDocumentThread(action: () -> Unit) { document.execute(action) }
            override fun freezeIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source) { }
            override fun startCandidate(source: BotNativeWorkspaceIngressCandidate.Source, envelope: JsonObject) { }
            override fun afterStartCandidate(source: BotNativeWorkspaceIngressCandidate.Source, envelope: JsonObject, finished: () -> Unit) {
                document.execute { try { callback.onDecodedMessage(view, envelope, Uri(source.origin), source.mainFrame, reply) }
                    finally { if (envelope["op"]?.jsonPrimitive?.content == "cancel") cancelHandoff.countDown(); finished() } }
            }
            override fun onFreezeScheduleFailure(source: BotNativeWorkspaceIngressCandidate.Source) { error("freeze scheduling failed") }
            override fun onCancellationFailure(source: BotNativeWorkspaceIngressCandidate.Source, failure: Throwable) { throw AssertionError(failure) }
        }
        val watchdog = BotNativeWorkspaceIngressCandidate.Watchdog { _, _ -> BotNativeWorkspaceIngressCandidate.Timer { } }
        val ingress = BotNativeWorkspaceIngressCandidate(source, host, decode, watchdog, { System.nanoTime() }, sharedLifecycle = life)
        callback = BotNativeWorkspaceJsonDispatcher(session, client).callbackForIngress(view, gate, context, 1, life, ingress,
            { 1 }, { binding }, dispatch, enableSseCandidate = true)
        val pump = Thread {
            while (running.get()) { if (!hold.get()) Handler.drain(); Thread.sleep(2) }
            Handler.drain()
        }.apply { isDaemon = true; start() }
        var done: JsonObject? = null
        val output = LinkedBlockingQueue<String>()
        val reader = Thread {
            process.inputStream.bufferedReader().useLines { lines -> lines.forEach { output.put(it) } }
            output.offer("EOF")
        }.apply { isDaemon = true; start() }
        try {
            while (done == null) {
                val line = output.poll(15, TimeUnit.SECONDS) ?: error("renderer fixture timed out")
                check(line != "EOF") { "renderer exited before completion" }
                val messageObject = Json.parseToJsonElement(line).jsonObject
                when (messageObject["kind"]!!.jsonPrimitive.content) {
                    "wire" -> {
                        val envelope = messageObject["envelope"]!!.jsonObject
                        val op = envelope["op"]!!.jsonPrimitive.content
                        requests.add(envelope)
                        if (op == "hello") {
                            // The candidate has no hello operation; supply only this fixture handshake.
                            val result = buildJsonObject {
                                put("protocol", 1); put("routePolicy", BotNativeWorkspaceRoutes.POLICY)
                                put("session", buildJsonObject { put("kind", "session"); put("id", context) })
                                put("operations", buildJsonArray { listOf("request", "cancel", "events.open", "events.read", "events.close").forEach { add(JsonPrimitive(it)) } })
                                put("limits", buildJsonObject { put("requestBytes", 1048576); put("responseBytes", 2097152); put("chunkBytes", 65536)
                                    put("fileBytes", 67108864); put("sseFrameBytes", 1048576); put("requestTimeoutMs", 30000) })
                            }
                            reply.postMessage(buildJsonObject { put("v", 1); put("id", envelope["id"]!!); put("context", context); put("ok", true); put("result", result) }.toString())
                        } else assertEquals(BotNativeWorkspaceIngressCandidate.Result.ACCEPTED, ingress.accept(source) { envelope.toString() })
                    }
                    "control" -> {
                        val action = messageObject["action"]!!.jsonPrimitive.content
                        when (action) {
                            "feed" -> {
                                val data = messageObject["data"]!!.jsonObject
                                pipes[data["stream"]!!.jsonPrimitive.int].sink.buffer().apply { writeUtf8(data["text"]!!.jsonPrimitive.content); flush() }
                            }
                            "hold" -> hold.set(true)
                            "release" -> hold.set(false)
                            "await-cancel-handoff" -> assertTrue("cancel did not reach callback", cancelHandoff.await(5, TimeUnit.SECONDS))
                            "await-read-post" -> {
                                val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
                                while (Handler.pending() == 0 && System.nanoTime() < deadline) Thread.sleep(2)
                                assertTrue("consumed read did not post", Handler.pending() > 0)
                            }
                            else -> error("unknown control")
                        }
                        send(buildJsonObject { put("kind", "ack"); put("id", messageObject["id"]!!); put("ok", true) })
                    }
                    "done" -> done = messageObject
                    "failure" -> fail("renderer fixture failed: ${messageObject["message"]}")
                    else -> fail("unexpected renderer message")
                }
            }
            assertTrue("renderer process did not exit", process.waitFor(5, TimeUnit.SECONDS)); assertEquals(0, process.exitValue())
            val result = checkNotNull(done)
            val cancelledWire = result["oldWire"]!!.jsonPrimitive.content
            val recordedRequests = synchronized(requests) { requests.toList() }
            val recordedReplies = synchronized(replies) { replies.toList() }
            val openRequests = recordedRequests.filter { it["op"]!!.jsonPrimitive.content == "events.open" }
            assertEquals(2, openRequests.size)
            val streamHandles = openRequests.map { request ->
                recordedReplies.single { it["id"] == request["id"] }["result"]!!.jsonObject["stream"]!!.jsonPrimitive.content
            }
            val readIds = recordedRequests.filter { it["op"]!!.jsonPrimitive.content == "events.read" }.map { it["id"] }.toSet()
            val successfulReads = recordedReplies.filter { it["id"] in readIds && it["ok"]!!.jsonPrimitive.boolean }
            val firstSequences = successfulReads.map { it["result"]!!.jsonObject }.filter { it["stream"]!!.jsonPrimitive.content == streamHandles[0] }
            val secondSequences = successfulReads.map { it["result"]!!.jsonObject }.filter { it["stream"]!!.jsonPrimitive.content == streamHandles[1] }
            assertEquals(listOf(0L, 1L), firstSequences.map { it["sequence"]!!.jsonPrimitive.long })
            assertTrue(firstSequences.first()["timedOut"]!!.jsonPrimitive.boolean)
            assertEquals(listOf(0L), secondSequences.map { it["sequence"]!!.jsonPrimitive.long })
            val terminal = recordedReplies.filter { it["id"]!!.jsonPrimitive.content == cancelledWire }
            assertEquals(1, terminal.size)
            assertEquals("CANCELLED", terminal.single()["error"]!!.jsonObject["code"]!!.jsonPrimitive.content)
            assertTrue(recordedRequests.any { it["op"]!!.jsonPrimitive.content == "cancel" && it["args"]!!.jsonObject["requestId"]!!.jsonPrimitive.content == cancelledWire })
            assertEquals(listOf("seed_0", "cursor_1"), cursors.toList())
            assertEquals(2, opens.get()); assertTrue(session.isActive())
            assertTrue("first stream was not closed", closes[0].get() > 0)
            assertTrue("consumed cancelled read did not retire the second stream", closes[1].get() > 0)
        } finally {
            running.set(false); hold.set(false); pump.join(3000)
            ingress.invalidate(); gate.invalidate().toCompletableFuture().get(3, TimeUnit.SECONDS)
            decode.shutdownNow(); document.shutdownNow(); dispatch.shutdownNow(); pipes.forEach { it.cancel() }
            process.destroyForcibly(); reader.join(3000)
        }
    }
}

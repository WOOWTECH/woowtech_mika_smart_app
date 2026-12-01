package com.wangzan101.mika.woowbot

import android.net.Uri
import android.webkit.WebView
import androidx.webkit.WebMessageCompat
import androidx.webkit.JavaScriptReplyProxy
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import kotlinx.serialization.json.*
import okhttp3.OkHttpClient
import org.junit.Assert.*
import org.junit.Test

/** Demonstrates why directly adapting the existing blocking cancel is unsafe. */
class TransferBoundaryGapTest {
    @Test fun directPreparedAdapterBlocksCallbackThreadOnSingleRequestCancel() {
        val dir = Files.createTempDirectory("transfer-boundary-gap-").toFile()
        val pool = Executors.newCachedThreadPool()
        val moved = CountDownLatch(1); val release = CountDownLatch(1); val cancelEntered = CountDownLatch(1)
        val view = WebView(); val gate = BotNativeWorkspaceGate()
        val binding = BotNativeWorkspaceGate.Binding("svc", "profile", "https://bot.example", "env", "native-session-id", true)
        val context = gate.open(view, binding)
        val verified = BotNativeWorkspaceVerifiedSession(binding, "synthetic-token", BotNativeWorkspaceRoutes.POLICY)
        val error = AtomicReference<Throwable?>()
        val returned = CountDownLatch(1)
        var cancelling: Thread? = null
        try {
            BotNativeWorkspaceTransferDispatcher(verified, context, dir, OkHttpClient(), onUpstreamUnauthorized = {},
                resolveRequest = { null }, afterChunkIo = { op -> if (op == "upload.write") {
                    moved.countDown(); check(release.await(5, TimeUnit.SECONDS))
                } }, onCancelForTest = { cancelEntered.countDown() }).use { dispatcher ->
                fun envelope(id: String, op: String, args: JsonObject) = buildJsonObject {
                    put("v", 1); put("id", id); put("context", context); put("op", op); put("args", args)
                }
                val opened = Json.parseToJsonElement(dispatcher.call(envelope("open", "upload.open", buildJsonObject {
                    put("path", "/api/files?name=a.csv&uploadId=12345678-1234-1234-1234-123456789abc")
                    put("contentType", "text/csv"); put("byteCount", 1)
                })).execute()).jsonObject
                val handle = opened["result"]!!.jsonObject["transfer"]!!.jsonPrimitive.content
                val callback = BotNativeWorkspaceWebMessageCallback(view, gate, context, 1, { 1 }, { binding }, pool) { request ->
                    val call = dispatcher.call(request)
                    object : BotNativeWorkspacePreparedOperation {
                        override fun start(complete: (String) -> Unit, onUpstreamUnauthorized: () -> Unit) {
                            pool.execute { complete(call.execute()) }
                        }
                        override fun cancel() { call.cancel() }
                    }
                }
                val reply = object : JavaScriptReplyProxy() { override fun postMessage(message: String) {} }
                fun send(request: JsonObject) = callback.onPostMessage(view, WebMessageCompat(request.toString()), Uri(binding.origin), true, reply)
                send(envelope("write", "upload.write", buildJsonObject {
                    put("transfer", handle); put("sequence", 0); put("bytesBase64", "AQ==")
                }))
                assertTrue(moved.await(5, TimeUnit.SECONDS))
                cancelling = Thread({
                    try { send(envelope("cancel", "cancel", buildJsonObject { put("requestId", "write") })) }
                    catch (t: Throwable) { error.set(t) }
                    finally { returned.countDown() }
                }, "synthetic-webview-thread").also { it.start() }
                try {
                    assertTrue(cancelEntered.await(5, TimeUnit.SECONDS))
                    assertFalse("callback thread waits for the broker's chunk I/O", returned.await(100, TimeUnit.MILLISECONDS))
                } finally { release.countDown() }
                assertTrue(returned.await(5, TimeUnit.SECONDS))
                assertNull(error.get())
                cancelling!!.join(5000)
                gate.invalidate().toCompletableFuture().get(5, TimeUnit.SECONDS)
            }
        } finally {
            release.countDown(); cancelling?.join(5000); pool.shutdownNow(); pool.awaitTermination(5, TimeUnit.SECONDS)
            dir.deleteRecursively()
        }
    }
}

package com.wangzan101.mika.woowbot

import java.io.IOException
import java.nio.file.Files
import java.util.Base64
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import okhttp3.MediaType
import okhttp3.ResponseBody
import okio.ForwardingSource
import okio.buffer
import kotlinx.serialization.json.*
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import org.junit.Assert.*
import org.junit.Test

/** Synthetic application interceptors: no TLS/network or Android WebView evidence. */
class TransferDispatcherTest {
    private val path = "/api/files?name=a.csv&uploadId=12345678-1234-1234-1234-123456789abc"
    private val binding = BotNativeWorkspaceGate.Binding("svc", "profile", "https://bot.example", "env", "native-session-id", true)
    private val verified get() = BotNativeWorkspaceVerifiedSession(binding, "synthetic-token", BotNativeWorkspaceRoutes.POLICY)
    private fun obj(s: String) = Json.parseToJsonElement(s).jsonObject
    private fun envelope(op: String, args: JsonObject) = buildJsonObject {
        put("v", 1); put("id", "r1"); put("context", "native-context"); put("op", op); put("args", args)
    }
    private fun send(d: BotNativeWorkspaceTransferDispatcher, op: String, args: String) = obj(d.call(envelope(op, obj(args))).execute())
    private fun result(r: JsonObject) = r["result"]!!.jsonObject
    private fun code(r: JsonObject) = r["error"]!!.jsonObject["code"]!!.jsonPrimitive.content
    private fun openUpload(d: BotNativeWorkspaceTransferDispatcher, count: Long) = result(send(d, "upload.open", """{"path":"$path","contentType":"text/csv","byteCount":$count}"""))["transfer"]!!.jsonPrimitive.content
    private fun openDownload(d: BotNativeWorkspaceTransferDispatcher, name: String = "file") = send(d, "download.open", """{"threadId":"t","messageId":"m","reference":"$name"}""")
    private fun fixture(chain: okhttp3.Interceptor.Chain, code: Int, bytes: ByteArray) = Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(code).message("fixture").body(bytes.toResponseBody())

    @Test fun actualBytesAcrossWireAndQuotaWithCreatedAndRefusedStatuses() {
        val dir = Files.createTempDirectory("transfer-wire").toFile()
        val bytes = ByteArray(65537) { (it * 31).toByte() }
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            assertEquals("Bearer synthetic-token", chain.request().header("Authorization"))
            val body = Buffer(); chain.request().body!!.writeTo(body)
            if (chain.request().url.encodedPath == "/api/files") {
                assertArrayEquals(bytes, body.readByteArray())
                fixture(chain, 201, "{\"id\":\"f\"}".toByteArray()).header("Content-Type", "application/json").build()
            } else if (body.readUtf8().contains("denied")) fixture(chain, 403, byteArrayOf()).build()
            else fixture(chain, 200, bytes).header("Content-Type", "application/octet-stream").build()
        }.build()
        try { BotNativeWorkspaceTransferDispatcher(verified, "native-context", dir, client, onUpstreamUnauthorized = {}, resolveRequest = { null }).use { d ->
            val upload = openUpload(d, bytes.size.toLong())
            val down = result(openDownload(d))["transfer"]!!.jsonPrimitive.content
            assertEquals("BUSY", code(openDownload(d)))
            assertEquals("TOO_LARGE", code(send(d, "upload.write", """{"transfer":"$upload","sequence":0,"bytesBase64":"${Base64.getEncoder().encodeToString(bytes)}"}""")))
            for ((index, part) in listOf(bytes.copyOfRange(0, 65536), bytes.copyOfRange(65536, bytes.size)).withIndex()) {
                val ack = result(send(d, "upload.write", """{"transfer":"$upload","sequence":$index,"bytesBase64":"${Base64.getEncoder().encodeToString(part)}"}"""))
                assertEquals(index + 1, ack["nextSequence"]!!.jsonPrimitive.int)
            }
            assertEquals(201, result(send(d, "upload.finish", """{"transfer":"$upload"}"""))["status"]!!.jsonPrimitive.int)
            val output = Buffer(); var n = 0
            while (true) {
                val read = result(send(d, "download.read", """{"transfer":"$down","maxBytes":65536}"""))
                assertEquals(n++, read["sequence"]!!.jsonPrimitive.int)
                output.write(Base64.getDecoder().decode(read["bytesBase64"]!!.jsonPrimitive.content))
                if (read["eof"]!!.jsonPrimitive.boolean) break
            }
            assertArrayEquals(bytes, output.readByteArray())
            assertTrue(result(send(d, "transfer.cancel", """{"transfer":"$down"}"""))["cancelled"]!!.jsonPrimitive.boolean)
            val denied = openDownload(d, "denied")
            assertEquals("DOWNLOAD_REFUSED", code(denied)); assertEquals(403, denied["error"]!!.jsonObject["httpStatus"]!!.jsonPrimitive.int)
            assertEquals(0, dir.listFiles()!!.size)
        } } finally { dir.deleteRecursively() }
    }

    @Test fun malformedAndForbiddenInputsDoNotReachNetwork() {
        val dir = Files.createTempDirectory("transfer-wire-invalid").toFile()
        try { BotNativeWorkspaceTransferDispatcher(verified, "native-context", dir, OkHttpClient.Builder().addInterceptor { error("unexpected") }.build(), onUpstreamUnauthorized = {}, resolveRequest = { null }).use { d ->
            assertEquals("FORBIDDEN_ROUTE", code(send(d, "upload.open", """{"path":"/api/attachments?name=a&uploadId=12345678-1234-1234-1234-123456789abc","contentType":"text/csv","byteCount":0}""")))
            assertEquals("FORBIDDEN_ROUTE", code(send(d, "upload.open", """{"path":"/api/share?name=a&uploadId=12345678-1234-1234-1234-123456789abc","contentType":"text/csv","byteCount":0}""")))
            assertEquals("UNSUPPORTED_OPERATION", code(send(d, "download.open", """{"threadId":"t","messageId":"m","reference":"f","entry":"x"}""")))
            assertEquals("TOO_LARGE", code(send(d, "upload.open", """{"path":"$path","contentType":"text/csv","byteCount":67108865}""")))
            val h = openUpload(d, 1)
            assertEquals("INVALID_REQUEST", code(send(d, "upload.write", """{"transfer":"$h","sequence":0,"bytesBase64":"AQ"}""")))
            assertEquals("INVALID_REQUEST", code(send(d, "upload.write", """{"transfer":"$h","sequence":1,"bytesBase64":"AQ=="}""")))
            assertEquals("INVALID_REQUEST", code(send(d, "upload.finish", """{"transfer":"$h"}""")))
            assertTrue(d.call(envelope("upload.write", obj("""{"transfer":"$h","sequence":0,"bytesBase64":"AQ=="}"""))).cancel())
            assertEquals("INVALID_REQUEST", code(send(d, "upload.write", """{"transfer":"$h","sequence":0,"bytesBase64":"AQ=="}""")))
        } } finally { dir.deleteRecursively() }
    }

    @Test fun cancelOneOpeningDownloadDoesNotCancelPeer() {
        val dir = Files.createTempDirectory("transfer-wire-race").toFile()
        val began = CountDownLatch(1); val release = CountDownLatch(1); val pool = Executors.newSingleThreadExecutor()
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            if (chain.request().url.encodedPath.contains("/first/")) {
                began.countDown(); check(release.await(5, TimeUnit.SECONDS)); if (chain.call().isCanceled()) throw IOException("cancelled")
                error("not cancelled")
            }
            fixture(chain, 200, "peer".toByteArray()).build()
        }.build()
        try { BotNativeWorkspaceTransferDispatcher(verified, "native-context", dir, client, onUpstreamUnauthorized = {}, resolveRequest = { null }).use { d ->
            val pending = d.call(envelope("download.open", obj("""{"threadId":"t","messageId":"first","reference":"f"}""")))
            val future = pool.submit<String> { pending.execute() }
            assertTrue(began.await(5, TimeUnit.SECONDS))
            val other = result(openDownload(d))["transfer"]!!.jsonPrimitive.content
            assertTrue(pending.cancel()); release.countDown(); assertEquals("CANCELLED", code(obj(future.get(5, TimeUnit.SECONDS))))
            val read = result(send(d, "download.read", """{"transfer":"$other","maxBytes":10}"""))
            assertEquals("peer", String(Base64.getDecoder().decode(read["bytesBase64"]!!.jsonPrimitive.content)))
            send(d, "transfer.cancel", """{"transfer":"$other"}""")
            assertEquals(0, dir.listFiles()!!.size)
        } } finally { release.countDown(); pool.shutdownNow(); dir.deleteRecursively() }
    }
    @Test fun cancelQueuedAndInFlightFinishKeepsOtherUploadAndCleansFiles() {
        val dir = Files.createTempDirectory("transfer-finish-race").toFile()
        val began = CountDownLatch(1); val release = CountDownLatch(1); val pool = Executors.newSingleThreadExecutor()
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            val buffer = Buffer(); chain.request().body!!.writeTo(buffer)
            if (buffer.readByteArray().contentEquals(byteArrayOf(1))) {
                began.countDown(); check(release.await(5, TimeUnit.SECONDS))
                if (chain.call().isCanceled()) throw IOException("cancelled")
                error("not cancelled")
            }
            fixture(chain, 201, "{}".toByteArray()).header("Content-Type", "application/json").build()
        }.build()
        try { BotNativeWorkspaceTransferDispatcher(verified, "native-context", dir, client, onUpstreamUnauthorized = {}, resolveRequest = { null }).use { d ->
            val queued = d.call(envelope("download.open", obj("""{"threadId":"t","messageId":"m","reference":"f"}""")))
            assertTrue(queued.cancel()); assertEquals("CANCELLED", code(obj(queued.execute())))
            val first = openUpload(d, 1); val second = openUpload(d, 1)
            send(d, "upload.write", """{"transfer":"$first","sequence":0,"bytesBase64":"AQ=="}""")
            send(d, "upload.write", """{"transfer":"$second","sequence":0,"bytesBase64":"Ag=="}""")
            val pending = d.call(envelope("upload.finish", obj("""{"transfer":"$first"}""")))
            val future = pool.submit<String> { pending.execute() }
            assertTrue(began.await(5, TimeUnit.SECONDS)); assertTrue(pending.cancel()); release.countDown()
            assertEquals("CANCELLED", code(obj(future.get(5, TimeUnit.SECONDS))))
            assertEquals(201, result(send(d, "upload.finish", """{"transfer":"$second"}"""))["status"]!!.jsonPrimitive.int)
            assertEquals(0, dir.listFiles()!!.size)
        } } finally { release.countDown(); pool.shutdownNow(); dir.deleteRecursively() }
    }

    @Test fun contextBoundaryAndUpstream401AreNotSessionVerification() {
        val dir = Files.createTempDirectory("transfer-wire-401").toFile()
        var calls = 0
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            calls++
            fixture(chain, 401, "{}".toByteArray()).header("Content-Type", "application/json").build()
        }.build()
        try { BotNativeWorkspaceTransferDispatcher(verified, "native-context", dir, client, onUpstreamUnauthorized = {}, resolveRequest = { null }).use { d ->
            val wrong = buildJsonObject { put("v", 1); put("id", "r"); put("context", "foreign"); put("op", "download.open"); put("args", obj("""{"threadId":"t","messageId":"m","reference":"f"}""")) }
            assertEquals("INVALID_REQUEST", code(obj(d.call(wrong).execute()))); assertEquals(0, calls)
            val rejected = openDownload(d)
            assertEquals("SESSION_ENDED", code(rejected)); assertEquals(401, rejected["error"]!!.jsonObject["httpStatus"]!!.jsonPrimitive.int)
            val upload = openUpload(d, 0)
            val result = send(d, "upload.finish", """{"transfer":"$upload"}""")
            assertEquals("SESSION_ENDED", code(result)); assertEquals(401, result["error"]!!.jsonObject["httpStatus"]!!.jsonPrimitive.int)
            // The native owner must retire the verified session; this worker does not do so.
            assertEquals(0, dir.listFiles()!!.size)
        } } finally { dir.deleteRecursively() }
    }

    @Test fun nonJson401NotifiesExactCallWithoutReadingBodyAnd403KeepsStatus() {
        val dir = Files.createTempDirectory("transfer-status").toFile()
        val reads = AtomicInteger(); val notified = mutableListOf<BotNativeWorkspaceTransferDispatcher.Call>()
        var status = 401
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            val body = object : ResponseBody() {
                private val data = object : ForwardingSource(Buffer().writeUtf8("not json")) {
                    override fun read(sink: Buffer, byteCount: Long): Long { reads.incrementAndGet(); return super.read(sink, byteCount) }
                }.buffer()
                override fun contentType(): MediaType? = null
                override fun contentLength() = 8L
                override fun source() = data
            }
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(status).message("fixture")
                .header("Content-Type", "text/html").body(body).build()
        }.build()
        try { BotNativeWorkspaceTransferDispatcher(verified, "native-context", dir, client, onUpstreamUnauthorized = { notified.add(it) }, resolveRequest = { null }).use { d ->
            val u = openUpload(d, 0)
            val uploadCall = d.call(envelope("upload.finish", obj("""{"transfer":"$u"}""")))
            val upload = obj(uploadCall.execute())
            assertEquals("SESSION_ENDED", code(upload)); assertEquals(401, upload["error"]!!.jsonObject["httpStatus"]!!.jsonPrimitive.int)
            val downloadCall = d.call(envelope("download.open", obj("""{"threadId":"t","messageId":"m","reference":"f"}""")))
            val download = obj(downloadCall.execute())
            assertEquals("SESSION_ENDED", code(download)); assertEquals(401, download["error"]!!.jsonObject["httpStatus"]!!.jsonPrimitive.int)
            assertEquals(listOf(uploadCall, downloadCall), notified); assertEquals(0, reads.get())
            status = 403
            val denied = openDownload(d)
            assertEquals("DOWNLOAD_REFUSED", code(denied)); assertEquals(403, denied["error"]!!.jsonObject["httpStatus"]!!.jsonPrimitive.int)
            val h = openUpload(d, 0)
            val rejected = send(d, "upload.finish", """{"transfer":"$h"}""")
            assertEquals("UNSUPPORTED_MEDIA_TYPE", code(rejected)); assertEquals(403, rejected["error"]!!.jsonObject["httpStatus"]!!.jsonPrimitive.int)
            assertEquals(2, notified.size); assertEquals(0, reads.get())
            assertEquals(0, dir.listFiles()!!.size)
        } } finally { dir.deleteRecursively() }
    }

    @Test fun cancellingChunkRequestsDiscardsOnlyTheirHandlesAfterBytesMoved() {
        for (operation in listOf("upload.write", "download.read")) {
            val dir = Files.createTempDirectory("transfer-chunk-race").toFile()
            val moved = CountDownLatch(1); val release = CountDownLatch(1); val cancelling = CountDownLatch(1); val pool = Executors.newFixedThreadPool(2)
            val active = AtomicReference<BotNativeWorkspaceTransferDispatcher.Call?>()
            val client = OkHttpClient.Builder().addInterceptor { chain -> fixture(chain, 200, "abc".toByteArray()).build() }.build()
            try { BotNativeWorkspaceTransferDispatcher(verified, "native-context", dir, client,
                onUpstreamUnauthorized = {}, resolveRequest = { active.get() }, afterChunkIo = { op -> if (op == operation) { moved.countDown(); check(release.await(5, TimeUnit.SECONDS)) } },
                onCancelForTest = { cancelling.countDown() }).use { d ->
                val target = if (operation == "upload.write") openUpload(d, 1) else result(openDownload(d))["transfer"]!!.jsonPrimitive.content
                val peer = if (operation == "upload.write") openUpload(d, 1) else result(openDownload(d))["transfer"]!!.jsonPrimitive.content
                val args = if (operation == "upload.write") """{"transfer":"$target","sequence":0,"bytesBase64":"AQ=="}""" else """{"transfer":"$target","maxBytes":1}"""
                val pending = d.call(envelope(operation, obj(args)))
                active.set(pending)
                val future = pool.submit<String> { pending.execute() }
                assertTrue(moved.await(5, TimeUnit.SECONDS))
                val cancel = buildJsonObject { put("v", 1); put("id", "cancel1"); put("context", "native-context"); put("op", "cancel"); put("args", obj("""{"requestId":"r1"}""")) }
                val cancelResult = pool.submit<JsonObject> { obj(d.call(cancel).execute()) }
                assertTrue(cancelling.await(5, TimeUnit.SECONDS))
                assertFalse(cancelResult.isDone); assertFalse(future.isDone)
                release.countDown()
                assertTrue(result(cancelResult.get(5, TimeUnit.SECONDS))["cancelled"]!!.jsonPrimitive.boolean)
                assertEquals("CANCELLED", code(obj(future.get(5, TimeUnit.SECONDS))))
                assertFalse(result(obj(d.call(cancel).execute()))["cancelled"]!!.jsonPrimitive.boolean)
                assertEquals("INVALID_REQUEST", code(send(d, operation, args)))
                assertEquals(1, dir.listFiles()!!.size)
                assertTrue(result(send(d, "transfer.cancel", """{"transfer":"$peer"}"""))["cancelled"]!!.jsonPrimitive.boolean)
                assertEquals(0, dir.listFiles()!!.size)
            } } finally { release.countDown(); pool.shutdownNow(); dir.deleteRecursively() }
        }
    }

    @Test fun cancelledLate401DoesNotNotifyAndOwnerCanRejectReplacedCall() {
        val dir = Files.createTempDirectory("transfer-late-401").toFile()
        val entered = CountDownLatch(1); val release = CountDownLatch(1); val pool = Executors.newSingleThreadExecutor()
        val notices = AtomicInteger()
        val current = AtomicReference<BotNativeWorkspaceTransferDispatcher.Call?>()
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            entered.countDown(); check(release.await(5, TimeUnit.SECONDS))
            fixture(chain, 401, "not json".toByteArray()).header("Content-Type", "text/html").build()
        }.build()
        try { BotNativeWorkspaceTransferDispatcher(verified, "native-context", dir, client,
            onUpstreamUnauthorized = { if (current.get() === it) notices.incrementAndGet() }, resolveRequest = { null }).use { d ->
            val call = d.call(envelope("download.open", obj("""{"threadId":"t","messageId":"m","reference":"f"}""")))
            current.set(call)
            val future = pool.submit<String> { call.execute() }
            assertTrue(entered.await(5, TimeUnit.SECONDS)); assertTrue(call.cancel()); release.countDown()
            assertEquals("CANCELLED", code(obj(future.get(5, TimeUnit.SECONDS)))); assertEquals(0, notices.get())
            val stale = d.call(envelope("download.open", obj("""{"threadId":"t","messageId":"m","reference":"f"}""")))
            current.set(d.call(envelope("download.open", obj("""{"threadId":"t","messageId":"m","reference":"f"}"""))))
            assertEquals("SESSION_ENDED", code(obj(stale.execute()))); assertEquals(0, notices.get())
            assertEquals(0, dir.listFiles()!!.size)
        } } finally { release.countDown(); pool.shutdownNow(); dir.deleteRecursively() }
    }

    @Test fun requestIdCancelBeforeStartDiscardsHandleAndRejectsWrongOwnerResolution() {
        val dir = Files.createTempDirectory("transfer-wire-queued").toFile()
        val active = AtomicReference<BotNativeWorkspaceTransferDispatcher.Call?>()
        val client = OkHttpClient.Builder().addInterceptor { error("unexpected network") }.build()
        try { BotNativeWorkspaceTransferDispatcher(verified, "native-context", dir, client,
            onUpstreamUnauthorized = {}, resolveRequest = { active.get() }).use { d ->
            val h = openUpload(d, 1)
            val pending = d.call(envelope("upload.write", obj("""{"transfer":"$h","sequence":0,"bytesBase64":"AQ=="}""")))
            active.set(pending)
            val wrong = buildJsonObject { put("v", 1); put("id", "cancel1"); put("context", "native-context"); put("op", "cancel"); put("args", obj("""{"requestId":"other"}""")) }
            assertFalse(result(obj(d.call(wrong).execute()))["cancelled"]!!.jsonPrimitive.boolean)
            val cancel = buildJsonObject { put("v", 1); put("id", "cancel2"); put("context", "native-context"); put("op", "cancel"); put("args", obj("""{"requestId":"r1"}""")) }
            assertTrue(result(obj(d.call(cancel).execute()))["cancelled"]!!.jsonPrimitive.boolean)
            assertEquals("CANCELLED", code(obj(pending.execute())))
            assertEquals("INVALID_REQUEST", code(send(d, "upload.finish", """{"transfer":"$h"}""")))
            assertEquals(0, dir.listFiles()!!.size)
        } } finally { dir.deleteRecursively() }
    }

    @Test fun callbackFailureClosesLocalDispatcherWithoutClaimingOwnerRetirement() {
        val dir = Files.createTempDirectory("transfer-notify-failure").toFile()
        val client = OkHttpClient.Builder().addInterceptor { chain -> fixture(chain, 401, "no".toByteArray()).build() }.build()
        try { BotNativeWorkspaceTransferDispatcher(verified, "native-context", dir, client,
            onUpstreamUnauthorized = { throw IllegalStateException("owner unavailable") }, resolveRequest = { null }).use { d ->
            val rejected = openDownload(d)
            assertEquals("SESSION_ENDED", code(rejected)); assertEquals(401, rejected["error"]!!.jsonObject["httpStatus"]!!.jsonPrimitive.int)
            val local = send(d, "upload.open", """{"path":"$path","contentType":"text/csv","byteCount":0}""")
            assertEquals("SESSION_ENDED", code(local)); assertFalse("httpStatus" in local["error"]!!.jsonObject)
        } } finally { dir.deleteRecursively() }
    }

    @Test fun cancelledUploadReturningLate401NeverNotifiesOwner() {
        val dir = Files.createTempDirectory("transfer-upload-late-401").toFile()
        val entered = CountDownLatch(1); val release = CountDownLatch(1); val pool = Executors.newSingleThreadExecutor()
        val notices = AtomicInteger()
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            entered.countDown(); check(release.await(5, TimeUnit.SECONDS))
            fixture(chain, 401, "no".toByteArray()).header("Content-Type", "text/html").build()
        }.build()
        try { BotNativeWorkspaceTransferDispatcher(verified, "native-context", dir, client,
            onUpstreamUnauthorized = { notices.incrementAndGet() }, resolveRequest = { null }).use { d ->
            val h = openUpload(d, 0)
            val call = d.call(envelope("upload.finish", obj("""{"transfer":"$h"}""")))
            val result = pool.submit<String> { call.execute() }
            assertTrue(entered.await(5, TimeUnit.SECONDS)); assertTrue(call.cancel()); release.countDown()
            assertEquals("CANCELLED", code(obj(result.get(5, TimeUnit.SECONDS))))
            assertEquals(0, notices.get()); assertEquals(0, dir.listFiles()!!.size)
        } } finally { release.countDown(); pool.shutdownNow(); dir.deleteRecursively() }
    }

    @Test fun requestResolverCannotCancelCallFromAnotherDispatcher() {
        val dir = Files.createTempDirectory("transfer-foreign-call").toFile()
        val active = AtomicReference<BotNativeWorkspaceTransferDispatcher.Call?>()
        val client = OkHttpClient.Builder().addInterceptor { error("unexpected network") }.build()
        try { BotNativeWorkspaceTransferDispatcher(verified, "native-context", dir, client,
            onUpstreamUnauthorized = {}, resolveRequest = { null }).use { foreign ->
            BotNativeWorkspaceTransferDispatcher(verified, "native-context", dir, client,
                onUpstreamUnauthorized = {}, resolveRequest = { active.get() }).use { owner ->
                val h = openUpload(foreign, 1)
                val call = foreign.call(envelope("upload.write", obj("""{"transfer":"$h","sequence":0,"bytesBase64":"AQ=="}""")))
                active.set(call)
                val cancel = buildJsonObject { put("v", 1); put("id", "cancel1"); put("context", "native-context"); put("op", "cancel"); put("args", obj("""{"requestId":"r1"}""")) }
                assertFalse(result(obj(owner.call(cancel).execute()))["cancelled"]!!.jsonPrimitive.boolean)
                assertTrue(obj(call.execute())["ok"]!!.jsonPrimitive.boolean)
                assertTrue(result(send(foreign, "transfer.cancel", """{"transfer":"$h"}"""))["cancelled"]!!.jsonPrimitive.boolean)
            }
        } } finally { dir.deleteRecursively() }
    }

}

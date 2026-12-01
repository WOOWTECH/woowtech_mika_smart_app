package com.wangzan101.mika.woowbot

import java.nio.file.Files
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import org.junit.Assert.*
import org.junit.Test

class BotNativeWorkspaceUploadsTest {
    private val policy = BotNativeWorkspaceRoutes.POLICY
    private val target = "/api/files?name=test.csv&uploadId=12345678-1234-1234-1234-123456789abc"
    private fun failure(block: () -> Unit): String {
        try { block(); fail("expected failure") } catch (e: BotNativeWorkspaceHttp.Failure) { return e.code }
        error("unreachable")
    }

    @Test fun chunksUploadOriginalBytesAndPreserveCreatedResponse() {
        val dir = Files.createTempDirectory("upload-unit").toFile()
        try {
            val expected = "名稱,數量\n茶,2\n".toByteArray()
            val calls = AtomicInteger()
            val client = OkHttpClient.Builder().addInterceptor { chain ->
                calls.incrementAndGet()
                assertEquals("Bearer synthetic-token", chain.request().header("Authorization"))
                assertNull(chain.request().header("Cookie"))
                assertEquals("text/csv; charset=utf-8", chain.request().body!!.contentType().toString())
                val buffer = Buffer(); chain.request().body!!.writeTo(buffer)
                assertArrayEquals(expected, buffer.readByteArray())
                Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(201).message("created")
                    .header("Content-Type", "application/json").header("Set-Cookie", "private=ignored")
                    .body("{\"id\":\"file\"}".toResponseBody()).build()
            }.build()
            BotNativeWorkspaceUploads("https://bot.example", "synthetic-token", dir, client).use { uploads ->
                val id = uploads.open(policy, target, "Text/CSV ; charset = UTF-8", expected.size.toLong())
                assertEquals(BotNativeWorkspaceUploads.Ack(1, 3), uploads.write(id, 0, expected.copyOfRange(0, 3)))
                assertEquals(BotNativeWorkspaceUploads.Ack(2, expected.size.toLong()), uploads.write(id, 1, expected.copyOfRange(3, expected.size)))
                val result = uploads.finish(id)
                assertEquals(201, result.status)
                assertFalse(result.headers.containsKey("set-cookie"))
                assertEquals(1, calls.get())
                assertEquals(0, dir.listFiles()!!.size)
            }
        } finally { dir.deleteRecursively() }
    }

    @Test fun rejectsInvalidTransfersWithoutSendingAndCleansOwnedFiles() {
        val dir = Files.createTempDirectory("upload-unit").toFile()
        try {
            val client = OkHttpClient.Builder().addInterceptor { error("network must not be reached") }.build()
            val uploads = BotNativeWorkspaceUploads("https://bot.example", "synthetic-token", dir, client)
            assertEquals("FORBIDDEN_ROUTE", failure { uploads.open(null, target, "text/csv", 1) })
            assertEquals("FORBIDDEN_ROUTE", failure { uploads.open(policy, "/api/attachments?uploadId=x", "text/csv", 1) })
            assertEquals("TOO_LARGE", failure { uploads.open(policy, target, "text/csv" + " ".repeat(2049), 1) })
            assertEquals("TOO_LARGE", failure { uploads.open(policy, target, "text/csv", 64L * 1024 * 1024 + 1) })
            val first = uploads.open(policy, target, "text/csv", 2)
            val second = uploads.open(policy, target, "text/csv", 65537)
            assertEquals("BUSY", failure { uploads.open(policy, target, "text/csv", 1) })
            assertEquals("INVALID_REQUEST", failure { uploads.write(first, 1, byteArrayOf(1)) })
            assertEquals("INVALID_REQUEST", failure { uploads.write(first, 0, byteArrayOf()) })
            assertEquals("TOO_LARGE", failure { uploads.write(first, 0, byteArrayOf(1, 2, 3)) })
            assertEquals("TOO_LARGE", failure { uploads.write(second, 0, ByteArray(65537)) })
            assertEquals(BotNativeWorkspaceUploads.Ack(1, 65536), uploads.write(second, 0, ByteArray(65536)))
            uploads.write(first, 0, byteArrayOf(1))
            assertEquals("INVALID_REQUEST", failure { uploads.finish(first) })
            assertTrue(uploads.cancel(first))
            assertFalse(uploads.cancel(first))
            assertEquals(1, dir.listFiles()!!.size)
            uploads.close()
            assertEquals(0, dir.listFiles()!!.size)
            assertEquals("SESSION_ENDED", failure { uploads.write(second, 0, byteArrayOf(1)) })
        } finally { dir.deleteRecursively() }
    }

    @Test fun preservesForbiddenStatusAndRefusesRedirect() {
        val dir = Files.createTempDirectory("upload-unit").toFile()
        try {
            val count = AtomicInteger()
            val client = OkHttpClient.Builder().addInterceptor { chain ->
                val code = if (count.getAndIncrement() == 0) 403 else 302
                Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(code).message("test")
                    .header("Content-Type", "application/json").header("Location", "/elsewhere")
                    .body("{}".toResponseBody()).build()
            }.build()
            BotNativeWorkspaceUploads("https://bot.example", "synthetic-token", dir, client).use { uploads ->
                val denied = uploads.open(policy, target, "text/csv", 0)
                assertEquals(403, uploads.finish(denied).status)
                val redirect = uploads.open(policy, target, "text/csv", 0)
                assertEquals("REDIRECT_REFUSED", failure { uploads.finish(redirect) })
                assertEquals(2, count.get())
                assertEquals(0, dir.listFiles()!!.size)
            }
        } finally { dir.deleteRecursively() }
    }

    @Test fun closingGenerationCancelsInFlightUploadAndRemovesStaging() {
        val dir = Files.createTempDirectory("upload-unit").toFile()
        val started = CountDownLatch(1)
        val release = CountDownLatch(1)
        val executor = Executors.newSingleThreadExecutor()
        try {
            val client = OkHttpClient.Builder().addInterceptor { chain ->
                started.countDown()
                check(release.await(5, TimeUnit.SECONDS))
                if (chain.call().isCanceled()) throw IOException("synthetic cancellation")
                error("upload was not cancelled")
            }.build()
            val uploads = BotNativeWorkspaceUploads("https://bot.example", "synthetic-token", dir, client)
            val id = uploads.open(policy, target, "text/csv", 1)
            uploads.write(id, 0, byteArrayOf(1))
            val result = executor.submit<String> { failure { uploads.finish(id) } }
            assertTrue(started.await(5, TimeUnit.SECONDS))
            uploads.close()
            release.countDown()
            assertEquals("CANCELLED", result.get(5, TimeUnit.SECONDS))
            assertEquals(0, dir.listFiles()!!.size)
        } finally {
            release.countDown()
            executor.shutdownNow()
            dir.deleteRecursively()
        }
    }

    @Test fun cancellingOneFinishPreservesTheOtherUpload() {
        val dir = Files.createTempDirectory("upload-single-cancel").toFile()
        val started = CountDownLatch(1); val release = CountDownLatch(1)
        val executor = Executors.newSingleThreadExecutor(); val calls = AtomicInteger()
        try {
            val client = OkHttpClient.Builder().addInterceptor { chain ->
                if (calls.getAndIncrement() == 0) {
                    started.countDown(); check(release.await(5, TimeUnit.SECONDS))
                    if (chain.call().isCanceled()) throw IOException("synthetic cancellation")
                    error("first upload was not cancelled")
                }
                Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(201).message("created")
                    .header("Content-Type", "application/json").body("{}".toResponseBody()).build()
            }.build()
            BotNativeWorkspaceUploads("https://bot.example", "synthetic-token", dir, client).use { uploads ->
                val first = uploads.open(policy, target, "text/csv", 1)
                val second = uploads.open(policy, target, "text/csv", 1)
                uploads.write(first, 0, byteArrayOf(1)); uploads.write(second, 0, byteArrayOf(2))
                val gate = BotNativeWorkspaceGate(); val view = Any()
                val binding = BotNativeWorkspaceGate.Binding("service", "profile", "https://bot.example", "env", "session", true)
                val context = gate.open(view, binding)
                gate.register(view, binding.origin, true, binding, context, "finish", cancellable = true) { uploads.cancel(first) }!!
                val result = executor.submit<String> { failure { uploads.finish(first) } }
                assertTrue(started.await(5, TimeUnit.SECONDS))
                assertTrue(gate.cancel(view, binding.origin, true, binding, context, "finish"))
                release.countDown()
                assertEquals("CANCELLED", result.get(5, TimeUnit.SECONDS))
                assertEquals(1, dir.listFiles()!!.size)
                assertEquals(201, uploads.finish(second).status)
                assertEquals(0, dir.listFiles()!!.size)
            }
        } finally {
            release.countDown(); executor.shutdownNow(); dir.deleteRecursively()
        }
    }

    @Test fun idleUploadExpiresAndReleasesItsStagingAndSlot() {
        val dir = Files.createTempDirectory("upload-unit").toFile()
        try {
            val client = OkHttpClient.Builder().addInterceptor { error("network must not be reached") }.build()
            BotNativeWorkspaceUploads("https://bot.example", "synthetic-token", dir, client, idleTimeoutMs = 60).use { uploads ->
                val handle = uploads.open(policy, target, "text/csv", 1)
                val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(3)
                while (dir.listFiles()!!.isNotEmpty() && System.nanoTime() < deadline) Thread.sleep(10)
                assertEquals(0, dir.listFiles()!!.size)
                assertEquals("INVALID_REQUEST", failure { uploads.write(handle, 0, byteArrayOf(1)) })
                val replacement = uploads.open(policy, target, "text/csv", 1)
                assertTrue(uploads.cancel(replacement))
            }
        } finally { dir.deleteRecursively() }
    }

    @Test fun quotaIsSharedWithOtherTransferTypesAndReleasedOnlyOnce() {
        val dir = Files.createTempDirectory("upload-unit").toFile()
        try {
            val client = OkHttpClient.Builder().addInterceptor { error("network must not be reached") }.build()
            val quota = BotNativeWorkspaceTransferQuota()
            BotNativeWorkspaceUploads("https://bot.example", "synthetic-token", dir, client, quota = quota).use { uploads ->
                val otherTransfer = quota.acquire()
                val upload = uploads.open(policy, target, "text/csv", 1)
                assertEquals("BUSY", failure { uploads.open(policy, target, "text/csv", 1) })
                assertTrue(uploads.cancel(upload))
                otherTransfer.close(); otherTransfer.close()
                val first = quota.acquire(); val second = quota.acquire()
                assertEquals("BUSY", failure { quota.acquire() })
                first.close(); second.close()
            }
        } finally { dir.deleteRecursively() }
    }
}

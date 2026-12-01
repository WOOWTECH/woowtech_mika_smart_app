package com.wangzan101.mika.woowbot

import java.io.IOException
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import org.junit.Assert.*
import org.junit.Test

class BotNativeWorkspaceDownloadsTest {
    private val policy = BotNativeWorkspaceRoutes.POLICY
    private fun response(chain: okhttp3.Interceptor.Chain, code: Int, bytes: ByteArray): Response.Builder =
        Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(code).message("fixture").body(bytes.toResponseBody())
    private fun failure(block: () -> Unit): BotNativeWorkspaceDownloads.Failure {
        try { block(); fail("expected failure") } catch (e: BotNativeWorkspaceDownloads.Failure) { return e }
        error("unreachable")
    }
    @Test fun streamsOriginalBytesUsingExactPostAndCleansOnCancel() {
        val dir = Files.createTempDirectory("download-test").toFile()
        try {
            val bytes = "名稱,數量\n茶,2\n".toByteArray()
            val client = OkHttpClient.Builder().addInterceptor { chain ->
                assertEquals("POST", chain.request().method)
                assertEquals("Bearer synthetic-token", chain.request().header("Authorization"))
                assertNull(chain.request().header("Cookie"))
                val body = Buffer(); chain.request().body!!.writeTo(body)
                assertEquals("{\"path\":\"sample.csv\"}", body.readUtf8())
                response(chain, 200, bytes).header("Content-Type", "text/csv; charset=utf-8")
                    .header("Content-Disposition", "attachment; filename*=UTF-8''%E6%B8%A5%E5%B1%8B.csv").build()
            }.build()
            BotNativeWorkspaceDownloads("https://bot.example", "synthetic-token", dir, client).use { downloads ->
                val opened = downloads.open(policy, "t", "m", "sample.csv", false)
                assertEquals("渥屋.csv", opened.filename); assertEquals(bytes.size.toLong(), opened.byteCount)
                val output = Buffer(); var sequence = 0L
                while (true) { val part = downloads.read(opened.transfer, 4); assertEquals(sequence++, part.sequence); output.write(part.bytes); if (part.eof) break }
                assertArrayEquals(bytes, output.readByteArray())
                assertTrue(downloads.cancel(opened.transfer)); assertEquals(0, dir.listFiles()!!.size)
            }
        } finally { dir.deleteRecursively() }
    }
    @Test fun preservesForbiddenAndRefusesRedirectAndOversize() {
        val dir = Files.createTempDirectory("download-test").toFile()
        try {
            var code = 403
            val client = OkHttpClient.Builder().addInterceptor { chain -> response(chain, code, ByteArray(9)).header("Location", "/other").build() }.build()
            BotNativeWorkspaceDownloads("https://bot.example", "synthetic-token", dir, client, fileLimit = 8).use { d ->
                val error = failure { d.open(policy, "t", "m", "file", false) }
                assertEquals("DOWNLOAD_REFUSED", error.code); assertEquals(403, error.httpStatus)
                code = 302; assertEquals("REDIRECT_REFUSED", failure { d.open(policy, "t", "m", "file", false) }.code)
                code = 200; assertEquals("TOO_LARGE", failure { d.open(policy, "t", "m", "file", false) }.code)
                assertEquals("UNSUPPORTED_OPERATION", failure { d.open(policy, "t", "m", "file", true) }.code)
                assertEquals(0, dir.listFiles()!!.size)
            }
        } finally { dir.deleteRecursively() }
    }
    @Test fun closeCancelsOpeningAndReleasesStaging() {
        val dir = Files.createTempDirectory("download-test").toFile(); val started = CountDownLatch(1); val release = CountDownLatch(1)
        val executor = Executors.newSingleThreadExecutor()
        try {
            val client = OkHttpClient.Builder().addInterceptor { chain ->
                started.countDown(); check(release.await(5, TimeUnit.SECONDS))
                if (chain.call().isCanceled()) throw IOException("cancelled")
                error("not cancelled")
            }.build()
            val d = BotNativeWorkspaceDownloads("https://bot.example", "synthetic-token", dir, client)
            val future = executor.submit<BotNativeWorkspaceDownloads.Failure> { failure { d.open(policy, "t", "m", "file", false) } }
            assertTrue(started.await(5, TimeUnit.SECONDS)); d.close(); release.countDown()
            assertEquals("CANCELLED", future.get(5, TimeUnit.SECONDS).code)
            assertEquals(0, dir.listFiles()!!.size)
        } finally { release.countDown(); executor.shutdownNow(); dir.deleteRecursively() }
    }
    @Test fun sharedQuotaAppliesAcrossUploadAndDownloadAndExpiryReleasesIt() {
        val dir = Files.createTempDirectory("download-test").toFile()
        try {
            val client = OkHttpClient.Builder().addInterceptor { chain -> response(chain, 200, "test".toByteArray()).build() }.build()
            val quota = BotNativeWorkspaceTransferQuota()
            BotNativeWorkspaceUploads("https://bot.example", "synthetic-token", dir, client, quota = quota).use { uploads ->
                BotNativeWorkspaceDownloads("https://bot.example", "synthetic-token", dir, client, quota, idleTimeoutMs = 60).use { downloads ->
                    val upload = uploads.open(policy, "/api/files?name=a.csv&uploadId=12345678-1234-1234-1234-123456789abc", "text/csv", 1)
                    val first = downloads.open(policy, "t", "m", "file", false)
                    assertEquals("BUSY", failure { downloads.open(policy, "t", "m", "other", false) }.code)
                    val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(3)
                    while (dir.listFiles()!!.size > 1 && System.nanoTime() < deadline) Thread.sleep(10)
                    assertEquals("INVALID_REQUEST", failure { downloads.read(first.transfer, 4) }.code)
                    val next = downloads.open(policy, "t", "m", "file", false)
                    assertTrue(downloads.cancel(next.transfer)); assertTrue(uploads.cancel(upload))
                    assertEquals(0, dir.listFiles()!!.size)
                }
            }
        } finally { dir.deleteRecursively() }
    }
    @Test fun rejectsIncorrectDeclaredLengthAndExcessHeaders() {
        val dir = Files.createTempDirectory("download-test").toFile()
        try {
            var huge = false
            val client = OkHttpClient.Builder().addInterceptor { chain ->
                response(chain, 200, "test".toByteArray()).apply {
                    if (huge) header("X-Test", "x".repeat(16385)) else header("Content-Length", "5")
                }.build()
            }.build()
            BotNativeWorkspaceDownloads("https://bot.example", "synthetic-token", dir, client).use { d ->
                assertEquals("NETWORK_FAILURE", failure { d.open(policy, "t", "m", "file", false) }.code)
                huge = true; assertEquals("TOO_LARGE", failure { d.open(policy, "t", "m", "file", false) }.code)
                assertEquals(0, dir.listFiles()!!.size)
            }
        } finally { dir.deleteRecursively() }
    }
    @Test fun individualPendingCancelDoesNotStopOtherDownload() {
        val dir = Files.createTempDirectory("download-test").toFile(); val started = CountDownLatch(1); val release = CountDownLatch(1)
        val executor = Executors.newSingleThreadExecutor()
        try {
            val client = OkHttpClient.Builder().addInterceptor { chain ->
                if (chain.request().url.encodedPath.contains("/first/")) {
                    started.countDown(); check(release.await(5, TimeUnit.SECONDS))
                    if (chain.call().isCanceled()) throw IOException("cancelled")
                    error("not cancelled")
                }
                response(chain, 200, "other".toByteArray()).build()
            }.build()
            BotNativeWorkspaceDownloads("https://bot.example", "synthetic-token", dir, client).use { d ->
                val pending = d.prepare(policy, "t", "first", "file", false)
                val future = executor.submit<BotNativeWorkspaceDownloads.Failure> { failure { pending.execute() } }
                assertTrue(started.await(5, TimeUnit.SECONDS))
                val other = d.open(policy, "t", "second", "file", false)
                assertTrue(pending.cancel()); release.countDown()
                assertEquals("CANCELLED", future.get(5, TimeUnit.SECONDS).code)
                assertEquals("other", d.read(other.transfer, 20).bytes.toString(Charsets.UTF_8))
                assertTrue(d.cancel(other.transfer))
                val notStarted = d.prepare(policy, "t", "third", "file", false)
                assertTrue(notStarted.cancel()); assertEquals("CANCELLED", failure { notStarted.execute() }.code)
                assertEquals(0, dir.listFiles()!!.size)
            }
        } finally { release.countDown(); executor.shutdownNow(); dir.deleteRecursively() }
    }
}

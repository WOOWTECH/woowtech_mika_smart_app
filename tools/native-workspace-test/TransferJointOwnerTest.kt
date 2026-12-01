package com.wangzan101.mika.woowbot

import java.io.IOException
import java.nio.file.Files
import java.util.Base64
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutionException
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import kotlinx.serialization.json.*
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import org.junit.Assert.*
import org.junit.Test

/** Isolated joint-owner tests with synthetic OkHttp interceptors; no Android or HA. */
class TransferJointOwnerTest {
    private val binding = BotNativeWorkspaceGate.Binding("svc", "profile", "https://fixture.example", "env", "native-session-id", true)
    private fun session() = BotNativeWorkspaceVerifiedSession(binding, "synthetic-token", BotNativeWorkspaceRoutes.POLICY)
    private val uploadPath = "/api/files?name=a.csv&uploadId=12345678-1234-1234-1234-123456789abc"
    private fun envelope(context: String, id: String, op: String, args: JsonObject) = buildJsonObject {
        put("v", 1); put("id", id); put("context", context); put("op", op); put("args", args)
    }
    private fun upload(n: Int = 1) = buildJsonObject { put("path", uploadPath); put("contentType", "text/csv"); put("byteCount", n) }
    private fun download(ref: String = "file") = buildJsonObject { put("threadId", "t"); put("messageId", "m"); put("reference", ref) }
    private fun accepted(doc: BotNativeWorkspaceTransferJointOwner.Document, id: String, op: String, args: JsonObject) =
        (doc.submit(envelope(doc.context, id, op, args)) as BotNativeWorkspaceTransferJointOwner.Admission.Accepted).operation
    private fun result(op: BotNativeWorkspaceTransferJointOwner.Operation) = Json.parseToJsonElement(op.result.toCompletableFuture().get(5, TimeUnit.SECONDS)).jsonObject
    private fun ok(obj: JsonObject) = obj["result"]!!.jsonObject
    private fun code(obj: JsonObject) = obj["error"]!!.jsonObject["code"]!!.jsonPrimitive.content
    private fun response(chain: okhttp3.Interceptor.Chain, status: Int, content: ByteArray, type: String = "application/octet-stream") =
        Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(status).message("synthetic")
            .header("Content-Type", type).body(content.toResponseBody()).build()
    private fun uploadHandle(doc: BotNativeWorkspaceTransferJointOwner.Document, id: String = "open", n: Int = 1) =
        ok(result(accepted(doc, id, "upload.open", upload(n))))["transfer"]!!.jsonPrimitive.content
    private fun transfer(handle: String) = buildJsonObject { put("transfer", handle) }
    private fun write(handle: String) = buildJsonObject { put("transfer", handle); put("sequence", 0); put("bytesBase64", "AQ==") }

    private fun retirementFailures(stage: java.util.concurrent.CompletionStage<Void>): BotNativeWorkspaceTransferJointOwner.RetirementFailures {
        try { stage.toCompletableFuture().get(5, TimeUnit.SECONDS); fail("retirement must fail") }
        catch (expected: ExecutionException) { return expected.cause as BotNativeWorkspaceTransferJointOwner.RetirementFailures }
        throw AssertionError("unreachable")
    }

    @Test fun idleTimerRemovalFailureIsRetainedByBothBrokers() {
        val dir = Files.createTempDirectory("joint-erasure-idle-").toFile()
        val uploadAttempt = CountDownLatch(1); val downloadAttempt = CountDownLatch(1)
        val uploadCleanup = BotNativeWorkspaceStagingCleanup { uploadAttempt.countDown(); false }
        val downloadCleanup = BotNativeWorkspaceStagingCleanup { downloadAttempt.countDown(); false }
        val client = OkHttpClient.Builder().addInterceptor { chain -> response(chain, 200, byteArrayOf(1)) }.build()
        val uploads = BotNativeWorkspaceUploads("https://fixture.example", "synthetic-token", dir, client,
            idleTimeoutMs = 50, cleanup = uploadCleanup)
        val downloads = BotNativeWorkspaceDownloads("https://fixture.example", "synthetic-token", dir, client,
            idleTimeoutMs = 50, cleanup = downloadCleanup)
        try {
            uploads.open(BotNativeWorkspaceRoutes.POLICY, uploadPath, "text/csv", 1)
            downloads.open(BotNativeWorkspaceRoutes.POLICY, "t", "m", "file", false)
            assertTrue(uploadAttempt.await(5, TimeUnit.SECONDS)); assertTrue(downloadAttempt.await(5, TimeUnit.SECONDS))
            // The timer holds the broker monitor until erase() records the result.
            synchronized(uploads) { }; synchronized(downloads) { }
            for (close in listOf<() -> Unit>({ uploads.close() }, { downloads.close() })) {
                try { close(); fail("timer removal failure must survive until close") }
                catch (_: StagingCleanupFailure) { }
            }
            assertEquals(2, dir.listFiles()!!.size)
        } finally { runCatching { uploads.close() }; runCatching { downloads.close() }; dir.deleteRecursively() }
    }

    @Test fun failedRemovalDuringRetirementReportsFailureAndStillClosesOtherBroker() {
        val dir = Files.createTempDirectory("joint-erasure-close-").toFile(); val attempts = AtomicInteger()
        val client = OkHttpClient.Builder().addInterceptor { chain -> response(chain, 200, byteArrayOf(1)) }.build()
        val verified = session()
        val owner = BotNativeWorkspaceTransferJointOwner(verified, client, deleteStagingForTest = { file ->
            attempts.incrementAndGet(); if (file.name.startsWith("workspace-upload-")) false else file.delete()
        })
        try {
            val doc = owner.openDocument("ctx", dir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            uploadHandle(doc)
            accepted(doc, "down", "download.open", download()).let { assertNotNull(ok(result(it))["transfer"]) }
            assertEquals(2, dir.listFiles()!!.size)
            val document = retirementFailures(doc.retire()); val retirement = retirementFailures(owner.retire())
            assertTrue(document.failures.any { it is StagingCleanupFailure })
            assertTrue(retirement.failures.any { it is StagingCleanupFailure })
            assertEquals(2, attempts.get()); assertEquals(1, dir.listFiles()!!.size)
            assertFalse(verified.isActive())
            assertEquals("SESSION_ENDED", (doc.submit(envelope("ctx", "late", "upload.open", upload())) as BotNativeWorkspaceTransferJointOwner.Admission.Rejected).code)
        } finally { runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively() }
    }

    @Test fun failedHandleRemovalFailsRequestAndQuarantinesDocument() {
        val dir = Files.createTempDirectory("joint-erasure-cancel-").toFile()
        val owner = BotNativeWorkspaceTransferJointOwner(session(), deleteStagingForTest = { throw SecurityException("synthetic") })
        try {
            val doc = owner.openDocument("ctx", dir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            val handle = uploadHandle(doc)
            for (op in listOf(accepted(doc, "cancel", "transfer.cancel", transfer(handle)))) {
                try { op.result.toCompletableFuture().get(5, TimeUnit.SECONDS); fail("removal failure must fail request") }
                catch (expected: ExecutionException) { assertTrue(expected.cause is StagingCleanupFailure) }
            }
            assertTrue(retirementFailures(doc.retire()).failures.any { it is StagingCleanupFailure })
            assertEquals("SESSION_ENDED", (doc.submit(envelope("ctx", "later", "download.open", download())) as BotNativeWorkspaceTransferJointOwner.Admission.Rejected).code)
            assertEquals(1, dir.listFiles()!!.size)
            assertTrue(retirementFailures(owner.retire()).failures.any { it is StagingCleanupFailure })
        } finally { runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively() }
    }

    @Test fun failedRemovalAfterInFlightDownloadCancellationFailsCancellationStage() {
        val dir = Files.createTempDirectory("joint-erasure-inflight-").toFile()
        val entered = CountDownLatch(1); val release = CountDownLatch(1); val cancelAction = CountDownLatch(1)
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            entered.countDown(); check(release.await(5, TimeUnit.SECONDS)); throw IOException("synthetic cancellation")
        }.build()
        val owner = BotNativeWorkspaceTransferJointOwner(session(), client, afterCancelForTest = { cancelAction.countDown() },
            deleteStagingForTest = { false })
        try {
            val doc = owner.openDocument("ctx", dir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            val operation = accepted(doc, "network", "download.open", download())
            assertTrue(entered.await(5, TimeUnit.SECONDS))
            val cancellation = operation.cancel(); assertTrue(cancelAction.await(5, TimeUnit.SECONDS))
            assertFalse(cancellation.toCompletableFuture().isDone); release.countDown()
            try { cancellation.toCompletableFuture().get(5, TimeUnit.SECONDS); fail("late removal failure must fail cancellation") }
            catch (expected: ExecutionException) { assertTrue(expected.cause is StagingCleanupFailure) }
            assertTrue(retirementFailures(owner.retire()).failures.any { it is StagingCleanupFailure })
            assertEquals(1, dir.listFiles()!!.size)
        } finally { release.countDown(); runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively() }
    }

    @Test fun failedRemovalAfterUpstream401StillRetiresSessionAndSibling() {
        val dir = Files.createTempDirectory("joint-erasure-401-").toFile(); val verified = session()
        val client = OkHttpClient.Builder().addInterceptor { chain -> response(chain, 401, byteArrayOf()) }.build()
        val owner = BotNativeWorkspaceTransferJointOwner(verified, client, deleteStagingForTest = { file ->
            if (file.name.startsWith("workspace-download-")) false else file.delete()
        })
        try {
            val first = owner.openDocument("first", dir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            val sibling = owner.openDocument("sibling", dir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            uploadHandle(sibling)
            val operation = accepted(first, "unauthorized", "download.open", download())
            try { operation.result.toCompletableFuture().get(5, TimeUnit.SECONDS); fail("401 retirement failure must surface") }
            catch (expected: ExecutionException) {
                val failure = expected.cause as BotNativeWorkspaceTransferJointOwner.UnauthorizedRetirementFailure
                assertEquals(401, failure.httpStatus)
                val report = failure.cause as BotNativeWorkspaceTransferJointOwner.RetirementFailures
                assertTrue(report.failures.any { it is StagingCleanupFailure })
            }
            assertFalse(verified.isActive()); assertTrue(owner.isStoppedForTest())
            assertEquals(1, dir.listFiles()!!.size)
            assertTrue(dir.listFiles()!!.single().name.startsWith("workspace-download-"))
            retirementFailures(owner.retire())
        } finally { runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively() }
    }

    @Test fun removalFailureCancelsInFlightSiblingAndRetriesOnlyAfterItExits() {
        val dir = Files.createTempDirectory("joint-quarantine-retry-").toFile()
        val entered = CountDownLatch(1); val release = CountDownLatch(1)
        val networkCall = AtomicReference<okhttp3.Call>(); val uploadAttempts = AtomicInteger()
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            networkCall.set(chain.call()); entered.countDown(); check(release.await(5, TimeUnit.SECONDS))
            throw IOException("synthetic cancellation")
        }.build()
        val owner = BotNativeWorkspaceTransferJointOwner(session(), client, cleanup = BotNativeWorkspaceCleanupExecutor(1, 4), retryInExclusiveDirectory = true, deleteStagingForTest = { file ->
            if (file.name.startsWith("workspace-upload-") && uploadAttempts.incrementAndGet() == 1) false else file.delete()
        })
        try {
            val doc = owner.openDocument("ctx", dir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            val handle = uploadHandle(doc)
            val request = accepted(doc, "network", "download.open", download())
            assertTrue(entered.await(5, TimeUnit.SECONDS))
            val cancel = accepted(doc, "cancel", "transfer.cancel", transfer(handle))
            try { cancel.result.toCompletableFuture().get(5, TimeUnit.SECONDS); fail("removal failure must surface") }
            catch (expected: ExecutionException) { assertTrue(expected.cause is StagingCleanupFailure) }
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
            while (!networkCall.get().isCanceled() && System.nanoTime() < deadline) Thread.yield()
            assertTrue("quarantine must cancel the in-flight call without an explicit retirement", networkCall.get().isCanceled())
            assertEquals(1, uploadAttempts.get())
            assertFalse(request.result.toCompletableFuture().isDone)
            release.countDown()
            val report = retirementFailures(doc.retire())
            assertTrue(report.failures.any { it is StagingCleanupFailure })
            assertEquals(2, uploadAttempts.get()); assertEquals(0, dir.listFiles()!!.size)
            assertTrue(retirementFailures(owner.retire()).failures.any { it is StagingCleanupFailure })
        } finally { release.countDown(); runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively() }
    }

    @Test fun failureSignalCannotCancelThe401ThatDiscoveredIt() {
        val dir = Files.createTempDirectory("joint-quarantine-401-").toFile(); val verified = session()
        val failed = CountDownLatch(1); val signalled = CountDownLatch(1); val release = CountDownLatch(1)
        val client = OkHttpClient.Builder().addInterceptor { chain -> response(chain, 401, byteArrayOf()) }.build()
        val owner = BotNativeWorkspaceTransferJointOwner(verified, client, deleteStagingForTest = { false },
            afterStagingFailureForTest = { failed.countDown(); check(release.await(5, TimeUnit.SECONDS)) },
            afterFailureSignalForTest = { signalled.countDown() })
        try {
            val doc = owner.openDocument("ctx", dir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            val request = accepted(doc, "unauthorized", "download.open", download())
            assertTrue(failed.await(5, TimeUnit.SECONDS)); assertTrue(signalled.await(5, TimeUnit.SECONDS))
            assertTrue(verified.isActive()); assertFalse(owner.isStoppedForTest())
            assertFalse(request.result.toCompletableFuture().isDone)
            release.countDown()
            try { request.result.toCompletableFuture().get(5, TimeUnit.SECONDS); fail("401 cleanup failure must surface") }
            catch (expected: ExecutionException) {
                assertEquals(401, (expected.cause as BotNativeWorkspaceTransferJointOwner.UnauthorizedRetirementFailure).httpStatus)
            }
            assertFalse(verified.isActive()); retirementFailures(owner.retire())
        } finally { release.countDown(); runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively() }
    }

    @Test fun retrySkipsReplacedFileAndIsAttemptedAtMostOnce() {
        val dir = Files.createTempDirectory("joint-retry-identity-").toFile(); val attempts = AtomicInteger()
        val cleanup = BotNativeWorkspaceStagingCleanup(retryInExclusiveDirectory = true) { attempts.incrementAndGet(); false }
        try {
            val original = java.io.File(dir, "synthetic-stage").apply { writeText("old") }
            val replacement = java.io.File(dir, "synthetic-replacement").apply { writeText("new") }
            val token = cleanup.track(original)
            assertNotNull("test filesystem needs stable file identity", token.fileKey)
            cleanup.erase(token)
            Files.move(replacement.toPath(), original.toPath(), java.nio.file.StandardCopyOption.REPLACE_EXISTING)
            cleanup.retryAfterClose(); cleanup.retryAfterClose()
            assertEquals(1, attempts.get()); assertEquals("new", original.readText())
            try { cleanup.check(); fail("initial failure remains sticky") } catch (_: StagingCleanupFailure) { }
        } finally { dir.deleteRecursively() }
    }

    @Test fun retryListIsBoundedAndStickyFailureSurvivesSuccessfulRetries() {
        val dir = Files.createTempDirectory("joint-retry-cap-").toFile()
        val attempts = AtomicInteger(); val allow = AtomicBoolean(false); val signals = AtomicInteger()
        val cleanup = BotNativeWorkspaceStagingCleanup(onFailure = { signals.incrementAndGet() }, retryInExclusiveDirectory = true, delete = { file ->
            attempts.incrementAndGet(); if (allow.get()) file.delete() else false
        })
        try {
            repeat(10) { index ->
                val file = java.io.File(dir, "synthetic-$index").apply { writeText("test") }
                val token = cleanup.track(file); assertNotNull(token.fileKey); cleanup.erase(token)
            }
            allow.set(true); cleanup.retryAfterClose(); cleanup.retryAfterClose()
            assertEquals(18, attempts.get()); assertEquals(1, signals.get()); assertEquals(2, dir.listFiles()!!.size)
            try { cleanup.check(); fail("successful retries must not clear the original failure") }
            catch (_: StagingCleanupFailure) { }
        } finally { dir.deleteRecursively() }
    }

    @Test fun idleRemovalFailureCancelsAnotherInFlightOperation() {
        val dir = Files.createTempDirectory("joint-idle-quarantine-").toFile()
        val entered = CountDownLatch(1); val release = CountDownLatch(1); val call = AtomicReference<okhttp3.Call>()
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            call.set(chain.call()); entered.countDown(); check(release.await(5, TimeUnit.SECONDS)); throw IOException("synthetic")
        }.build()
        val owner = BotNativeWorkspaceTransferJointOwner(session(), client, idleTimeoutMsForTest = 250,
            deleteStagingForTest = { file -> if (file.name.startsWith("workspace-upload-")) false else file.delete() })
        try {
            val doc = owner.openDocument("ctx", dir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            uploadHandle(doc)
            val request = accepted(doc, "network", "download.open", download())
            assertTrue(entered.await(5, TimeUnit.SECONDS))
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
            while (!call.get().isCanceled() && System.nanoTime() < deadline) Thread.yield()
            assertTrue("timer failure must cancel the active sibling", call.get().isCanceled())
            assertFalse(request.result.toCompletableFuture().isDone)
            release.countDown()
            assertTrue(retirementFailures(doc.retire()).failures.any { it is StagingCleanupFailure })
            retirementFailures(owner.retire())
        } finally { release.countDown(); runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively() }
    }

    @Test fun cleanupFailureBeforeSettlementSuppressesAlreadyReturnedSuccess() {
        val dir = Files.createTempDirectory("joint-quarantine-result-").toFile()
        val returned = CountDownLatch(1); val release = CountDownLatch(1); val blockNext = AtomicBoolean(false)
        val client = OkHttpClient.Builder().addInterceptor { chain -> response(chain, 200, byteArrayOf(1)) }.build()
        val owner = BotNativeWorkspaceTransferJointOwner(session(), client, afterCallReturnedForTest = {
            if (blockNext.compareAndSet(true, false)) { returned.countDown(); check(release.await(5, TimeUnit.SECONDS)) }
        }, deleteStagingForTest = { file -> if (file.name.startsWith("workspace-upload-")) false else file.delete() })
        try {
            val doc = owner.openDocument("ctx", dir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            val handle = uploadHandle(doc); blockNext.set(true)
            val opening = accepted(doc, "download", "download.open", download()); assertTrue(returned.await(5, TimeUnit.SECONDS))
            val failure = accepted(doc, "cancel", "transfer.cancel", transfer(handle))
            try { failure.result.toCompletableFuture().get(5, TimeUnit.SECONDS); fail("removal failure must surface") }
            catch (expected: ExecutionException) { assertTrue(expected.cause is StagingCleanupFailure) }
            release.countDown()
            try { opening.result.toCompletableFuture().get(5, TimeUnit.SECONDS); fail("poisoned document cannot publish success") }
            catch (expected: ExecutionException) { assertTrue(expected.cause is StagingCleanupFailure) }
            retirementFailures(doc.retire()); retirementFailures(owner.retire())
        } finally { release.countDown(); runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively() }
    }

    @Test fun concurrentCancellationAndCloseFailuresAreAllReportedAfterCleanupFinishes() {
        val dir = Files.createTempDirectory("joint-multiple-failures-").toFile()
        val claims = CountDownLatch(2); val releaseWorkers = CountDownLatch(1)
        val cancellations = CountDownLatch(2); val releaseCleanup = CountDownLatch(1)
        val numbers = AtomicInteger()
        val owner = BotNativeWorkspaceTransferJointOwner(session(), cleanup = BotNativeWorkspaceCleanupExecutor(3, 8),
            beforeWorkerClaimForTest = { claims.countDown(); check(releaseWorkers.await(5, TimeUnit.SECONDS)) },
            afterCancelForTest = {
                val number = numbers.incrementAndGet(); cancellations.countDown()
                check(releaseCleanup.await(5, TimeUnit.SECONDS)); throw IOException("cancel-$number")
            }, afterCloseForTest = { throw IOException("close") })
        try {
            val doc = owner.openDocument("ctx", dir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            val first = accepted(doc, "one", "upload.open", upload())
            val second = accepted(doc, "two", "upload.open", upload())
            assertTrue(claims.await(5, TimeUnit.SECONDS))
            val documentRetirement = doc.retire(); val retirement = owner.retire()
            assertTrue(cancellations.await(5, TimeUnit.SECONDS))
            assertFalse(retirement.toCompletableFuture().isDone)
            releaseCleanup.countDown(); releaseWorkers.countDown()
            val documentFailures = retirementFailures(documentRetirement)
            val sessionFailures = retirementFailures(retirement)
            for (report in listOf(documentFailures, sessionFailures)) {
                assertEquals(setOf("cancel-1", "cancel-2", "close"), report.failures.map { it.message }.toSet())
                assertEquals(3, report.failures.size); assertEquals(0L, report.omitted)
            }
            for (operation in listOf(first, second)) {
                try { operation.result.toCompletableFuture().get(5, TimeUnit.SECONDS); fail("failed cancellation must fail request") }
                catch (expected: ExecutionException) { assertTrue(expected.cause is IOException) }
            }
            assertTrue(owner.isStoppedForTest()); assertEquals(0, dir.listFiles()!!.size)
            assertEquals("SESSION_ENDED", (doc.submit(envelope("ctx", "late", "upload.open", upload())) as BotNativeWorkspaceTransferJointOwner.Admission.Rejected).code)
        } finally {
            releaseCleanup.countDown(); releaseWorkers.countDown()
            runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively()
        }
    }

    @Test fun priorDocumentFailuresAreBoundedAndOverflowIsReported() {
        val dir = Files.createTempDirectory("joint-failure-cap-").toFile(); val count = AtomicInteger()
        val owner = BotNativeWorkspaceTransferJointOwner(session(), afterCloseForTest = { throw IOException("close-${count.incrementAndGet()}") })
        try {
            repeat(20) { index ->
                val doc = owner.openDocument("ctx-$index", dir).toCompletableFuture().get(5, TimeUnit.SECONDS)
                val failure = retirementFailures(doc.retire())
                assertEquals(listOf("close-${index + 1}"), failure.failures.map { it.message })
            }
            val failure = retirementFailures(owner.retire())
            assertEquals((1..16).map { "close-$it" }, failure.failures.map { it.message })
            assertEquals(4L, failure.omitted)
            assertEquals(0, dir.listFiles()!!.size)
        } finally { runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively() }
    }

    @Test fun repeatedRequestCleanupFailuresOverflowDocumentReportButReachSessionReport() {
        val dir = Files.createTempDirectory("joint-request-failure-cap-").toFile()
        val entered = Array(10) { CountDownLatch(1) }; val releases = Array(10) { CountDownLatch(1) }
        val claim = AtomicInteger(); val cancelled = AtomicInteger()
        val owner = BotNativeWorkspaceTransferJointOwner(session(), beforeWorkerClaimForTest = {
            val index = claim.getAndIncrement(); entered[index].countDown(); check(releases[index].await(5, TimeUnit.SECONDS))
        }, afterCancelForTest = { throw IOException("cancel-${cancelled.incrementAndGet()}") })
        try {
            val doc = owner.openDocument("ctx", dir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            repeat(10) { index ->
                val operation = accepted(doc, "request-$index", "upload.open", upload())
                assertTrue(entered[index].await(5, TimeUnit.SECONDS))
                val cancellation = operation.cancel(); releases[index].countDown()
                try { cancellation.toCompletableFuture().get(5, TimeUnit.SECONDS); fail("cancellation must fail") }
                catch (expected: ExecutionException) { assertTrue(expected.cause is IOException) }
            }
            val document = retirementFailures(doc.retire())
            assertEquals((1..8).map { "cancel-$it" }, document.failures.map { it.message })
            assertEquals(2L, document.omitted)
            val session = retirementFailures(owner.retire())
            assertEquals((1..10).map { "cancel-$it" }, session.failures.map { it.message })
            assertEquals(0L, session.omitted); assertEquals(0, dir.listFiles()!!.size)
        } finally {
            releases.forEach { it.countDown() }
            runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively()
        }
    }

    @Test fun sharedQuota201Eof403AndRetirementUseOneDocumentOwner() {
        val dir = Files.createTempDirectory("joint-wire-").toFile(); val bytes = byteArrayOf(1, 2, 3)
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            if (chain.request().url.encodedPath == "/api/files") {
                val body = Buffer(); chain.request().body!!.writeTo(body); assertArrayEquals(bytes, body.readByteArray())
                response(chain, 201, "{\"id\":\"created\"}".toByteArray(), "application/json")
            } else {
                val body = Buffer(); chain.request().body!!.writeTo(body)
                if (body.readUtf8().contains("denied")) response(chain, 403, byteArrayOf()) else response(chain, 200, bytes)
            }
        }.build()
        val owner = BotNativeWorkspaceTransferJointOwner(session(), client)
        try {
            val doc = owner.openDocument("ctx", dir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            val up = uploadHandle(doc, n = 3)
            val down = ok(result(accepted(doc, "down", "download.open", download())))["transfer"]!!.jsonPrimitive.content
            assertEquals("BUSY", code(result(accepted(doc, "third", "download.open", download()))))
            val chunk = buildJsonObject { put("transfer", up); put("sequence", 0); put("bytesBase64", Base64.getEncoder().encodeToString(bytes)) }
            assertEquals(3, ok(result(accepted(doc, "write", "upload.write", chunk)))["acceptedBytes"]!!.jsonPrimitive.int)
            assertEquals(201, ok(result(accepted(doc, "finish", "upload.finish", transfer(up))))["status"]!!.jsonPrimitive.int)
            val readArgs = buildJsonObject { put("transfer", down); put("maxBytes", 65536) }
            val first = ok(result(accepted(doc, "read1", "download.read", readArgs)))
            assertArrayEquals(bytes, Base64.getDecoder().decode(first["bytesBase64"]!!.jsonPrimitive.content)); assertFalse(first["eof"]!!.jsonPrimitive.boolean)
            val eof = ok(result(accepted(doc, "read2", "download.read", readArgs)))
            assertTrue(eof["eof"]!!.jsonPrimitive.boolean); assertEquals("", eof["bytesBase64"]!!.jsonPrimitive.content)
            assertTrue(ok(result(accepted(doc, "close", "transfer.cancel", transfer(down))))["cancelled"]!!.jsonPrimitive.boolean)
            val refused = result(accepted(doc, "refused", "download.open", download("denied")))
            assertEquals("DOWNLOAD_REFUSED", code(refused)); assertEquals(403, refused["error"]!!.jsonObject["httpStatus"]!!.jsonPrimitive.int)
            owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS)
            assertEquals(0, dir.listFiles()!!.size)
        } finally { runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively() }
    }

    @Test fun blockedChunkCancellationReturnsPromptlyAndLeavesPeerUsable() {
        val dir = Files.createTempDirectory("joint-block-").toFile()
        val moved = CountDownLatch(1); val release = CountDownLatch(1)
        val owner = BotNativeWorkspaceTransferJointOwner(session(), afterChunkIo = { if (it == "upload.write") {
            moved.countDown(); check(release.await(5, TimeUnit.SECONDS))
        } })
        try {
            val doc = owner.openDocument("ctx", dir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            val target = uploadHandle(doc, "target-open"); val peer = uploadHandle(doc, "peer-open")
            val operation = accepted(doc, "write", "upload.write", write(target)); assertTrue(moved.await(5, TimeUnit.SECONDS))
            val returned = CountDownLatch(1); val cancelStage = AtomicReference<java.util.concurrent.CompletionStage<Boolean>>()
            val ui = Thread({ cancelStage.set(operation.cancel()); returned.countDown() }, "synthetic-ui")
            ui.start()
            try {
                assertTrue(returned.await(1, TimeUnit.SECONDS)); assertFalse(cancelStage.get().toCompletableFuture().isDone)
                assertFalse(operation.result.toCompletableFuture().isDone)
                assertTrue(doc.submit(envelope("ctx", "same-handle", "upload.finish", transfer(target))) is BotNativeWorkspaceTransferJointOwner.Admission.Rejected)
            } finally { release.countDown(); ui.join(5000) }
            assertTrue(cancelStage.get().toCompletableFuture().get(5, TimeUnit.SECONDS)); assertEquals("CANCELLED", code(result(operation)))
            assertEquals(1, dir.listFiles()!!.size)
            assertTrue(ok(result(accepted(doc, "peer-cancel", "transfer.cancel", transfer(peer))))["cancelled"]!!.jsonPrimitive.boolean)
            owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS); assertEquals(0, dir.listFiles()!!.size)
        } finally { release.countDown(); runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively() }
    }

    @Test fun blockedDownloadChunkCancellationIsOffCallerAndKeepsPeerUpload() {
        val dir = Files.createTempDirectory("joint-read-cancel-").toFile()
        val moved = CountDownLatch(1); val release = CountDownLatch(1)
        val client = OkHttpClient.Builder().addInterceptor { chain -> response(chain, 200, byteArrayOf(1, 2, 3)) }.build()
        val owner = BotNativeWorkspaceTransferJointOwner(session(), client, afterChunkIo = { if (it == "download.read") {
            moved.countDown(); check(release.await(5, TimeUnit.SECONDS))
        } })
        try {
            val doc = owner.openDocument("ctx", dir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            val peer = uploadHandle(doc)
            val handle = ok(result(accepted(doc, "download", "download.open", download())))["transfer"]!!.jsonPrimitive.content
            val operation = accepted(doc, "read", "download.read", buildJsonObject { put("transfer", handle); put("maxBytes", 1) })
            assertTrue(moved.await(5, TimeUnit.SECONDS))
            val returned = CountDownLatch(1); val stage = AtomicReference<java.util.concurrent.CompletionStage<Boolean>>()
            val ui = Thread({ stage.set(operation.cancel()); returned.countDown() }, "synthetic-ui")
            ui.start()
            try { assertTrue(returned.await(1, TimeUnit.SECONDS)); assertFalse(stage.get().toCompletableFuture().isDone) }
            finally { release.countDown(); ui.join(5000) }
            assertTrue(stage.get().toCompletableFuture().get(5, TimeUnit.SECONDS)); assertEquals("CANCELLED", code(result(operation)))
            assertEquals(1, dir.listFiles()!!.size)
            assertTrue(ok(result(accepted(doc, "peer-close", "transfer.cancel", transfer(peer))))["cancelled"]!!.jsonPrimitive.boolean)
            owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS); assertEquals(0, dir.listFiles()!!.size)
        } finally { release.countDown(); runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively() }
    }

    @Test fun inFlightUploadFinishCancellationDoesNotCancelPeer() {
        val dir = Files.createTempDirectory("joint-finish-cancel-").toFile()
        val entered = CountDownLatch(1); val release = CountDownLatch(1); val aborted = CountDownLatch(1)
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            entered.countDown(); check(release.await(5, TimeUnit.SECONDS))
            response(chain, 201, "{}".toByteArray(), "application/json")
        }.build()
        val owner = BotNativeWorkspaceTransferJointOwner(session(), client, afterCancelForTest = { aborted.countDown() })
        try {
            val doc = owner.openDocument("ctx", dir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            val target = uploadHandle(doc, "target", 0); val peer = uploadHandle(doc, "peer", 0)
            val finish = accepted(doc, "finish", "upload.finish", transfer(target)); assertTrue(entered.await(5, TimeUnit.SECONDS))
            val returned = CountDownLatch(1); val stage = AtomicReference<java.util.concurrent.CompletionStage<Boolean>>()
            val ui = Thread({ stage.set(finish.cancel()); returned.countDown() }, "synthetic-ui"); ui.start()
            try {
                assertTrue(returned.await(1, TimeUnit.SECONDS)); assertTrue(aborted.await(5, TimeUnit.SECONDS))
                assertFalse(stage.get().toCompletableFuture().isDone)
            } finally { release.countDown(); ui.join(5000) }
            assertTrue(stage.get().toCompletableFuture().get(5, TimeUnit.SECONDS)); assertEquals("CANCELLED", code(result(finish)))
            assertEquals(1, dir.listFiles()!!.size)
            assertTrue(ok(result(accepted(doc, "peer-close", "transfer.cancel", transfer(peer))))["cancelled"]!!.jsonPrimitive.boolean)
            owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS); assertEquals(0, dir.listFiles()!!.size)
        } finally { release.countDown(); runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively() }
    }

    @Test fun cancellationAfterWireOpenBeforeOwnerSettlementClosesTheCreatedHandle() {
        val dir = Files.createTempDirectory("joint-late-cancel-").toFile()
        val returned = CountDownLatch(1); val release = CountDownLatch(1); val cancelled = CountDownLatch(1)
        val owner = BotNativeWorkspaceTransferJointOwner(session(), afterCallReturnedForTest = {
            returned.countDown(); check(release.await(5, TimeUnit.SECONDS))
        }, afterCancelForTest = { cancelled.countDown() })
        try {
            val doc = owner.openDocument("ctx", dir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            val open = accepted(doc, "open", "upload.open", upload()); assertTrue(returned.await(5, TimeUnit.SECONDS))
            assertEquals(1, dir.listFiles()!!.size)
            val stage = open.cancel().toCompletableFuture()
            assertTrue(cancelled.await(5, TimeUnit.SECONDS)); assertFalse(stage.isDone)
            assertEquals("exact still-owned open must be cleaned", 0, dir.listFiles()!!.size)
            release.countDown(); assertTrue(stage.get(5, TimeUnit.SECONDS)); assertEquals("CANCELLED", code(result(open)))
            owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS)
        } finally { release.countDown(); runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively() }
    }

    @Test fun upstream401RetiresAllOwnedDocumentsAndClosesIdleSibling() {
        val dir = Files.createTempDirectory("joint-401-").toFile()
        val aDir = java.io.File(dir, "a").apply { check(mkdir()) }; val bDir = java.io.File(dir, "b").apply { check(mkdir()) }
        val session = session(); val client = OkHttpClient.Builder().addInterceptor { chain -> response(chain, 401, byteArrayOf()) }.build()
        val owner = BotNativeWorkspaceTransferJointOwner(session, client)
        try {
            val a = owner.openDocument("a", aDir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            val b = owner.openDocument("b", bDir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            uploadHandle(b); assertEquals(1, bDir.listFiles()!!.size)
            val denied = result(accepted(a, "expired", "download.open", download()))
            assertEquals("SESSION_ENDED", code(denied)); assertEquals(401, denied["error"]!!.jsonObject["httpStatus"]!!.jsonPrimitive.int)
            assertEquals("401 terminal result waits for sibling closure", 0, bDir.listFiles()!!.size)
            owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS)
            assertFalse(session.isActive()); assertEquals(0, bDir.listFiles()!!.size)
            val late = b.submit(envelope("b", "late", "upload.open", upload())) as BotNativeWorkspaceTransferJointOwner.Admission.Rejected
            assertEquals("SESSION_ENDED", late.code)
        } finally { runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively() }
    }

    @Test fun upstream401WithFailedCleanupKeepsStatusAndReportsFailure() {
        val dir = Files.createTempDirectory("joint-401-cleanup-failure-").toFile()
        val client = OkHttpClient.Builder().addInterceptor { chain -> response(chain, 401, byteArrayOf()) }.build()
        val owner = BotNativeWorkspaceTransferJointOwner(session(), client,
            afterCloseForTest = { throw IOException("synthetic close failure") })
        try {
            val doc = owner.openDocument("ctx", dir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            val request = accepted(doc, "expired", "download.open", download())
            try { request.result.toCompletableFuture().get(5, TimeUnit.SECONDS); fail("cleanup failure must surface") }
            catch (expected: ExecutionException) {
                val failure = expected.cause as BotNativeWorkspaceTransferJointOwner.UnauthorizedRetirementFailure
                assertEquals(401, failure.httpStatus)
                val report = failure.cause as BotNativeWorkspaceTransferJointOwner.RetirementFailures
                assertEquals(listOf("synthetic close failure"), report.failures.map { it.message })
                assertEquals(0L, report.omitted)
            }
            try { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS); fail("retirement failure must surface") }
            catch (_: ExecutionException) { }
        } finally { runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively() }
    }

    @Test fun upstream401WaitsForBlockedSiblingChunkAndItsCleanup() {
        val dir = Files.createTempDirectory("joint-401-blocked-").toFile()
        val aDir = java.io.File(dir, "a").apply { check(mkdir()) }; val bDir = java.io.File(dir, "b").apply { check(mkdir()) }
        val moved = CountDownLatch(1); val release = CountDownLatch(1)
        val client = OkHttpClient.Builder().addInterceptor { chain -> response(chain, 401, byteArrayOf()) }.build()
        val owner = BotNativeWorkspaceTransferJointOwner(session(), client, afterChunkIo = { if (it == "upload.write") {
            moved.countDown(); check(release.await(5, TimeUnit.SECONDS))
        } })
        try {
            val caller = owner.openDocument("caller", aDir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            val peer = owner.openDocument("peer", bDir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            val handle = uploadHandle(peer); val write = accepted(peer, "write", "upload.write", write(handle))
            assertTrue(moved.await(5, TimeUnit.SECONDS))
            val unauthorized = accepted(caller, "unauthorized", "download.open", download())
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
            while (!owner.isStoppedForTest() && System.nanoTime() < deadline) Thread.sleep(5)
            assertTrue(owner.isStoppedForTest())
            val returned = CountDownLatch(1); val stage = AtomicReference<java.util.concurrent.CompletionStage<Void>>()
            val ui = Thread({ stage.set(owner.retire()); returned.countDown() }, "synthetic-ui")
            ui.start()
            try {
                assertTrue(returned.await(1, TimeUnit.SECONDS)); assertFalse(stage.get().toCompletableFuture().isDone)
                assertFalse("401 result waits for sibling cleanup", unauthorized.result.toCompletableFuture().isDone)
            } finally { release.countDown(); ui.join(5000) }
            stage.get().toCompletableFuture().get(5, TimeUnit.SECONDS)
            assertEquals("CANCELLED", code(result(write)))
            assertEquals("SESSION_ENDED", code(result(unauthorized)))
            assertEquals(0, bDir.listFiles()!!.size)
        } finally { release.countDown(); runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively() }
    }

    @Test fun retirementDuringQueuedConstructionAndBeforeClaimPreventsNewTransfer() {
        val dir = Files.createTempDirectory("joint-late-").toFile(); val entered = CountDownLatch(1); val release = CountDownLatch(1)
        val owner = BotNativeWorkspaceTransferJointOwner(session(), beforeDocumentConstructionForTest = {
            entered.countDown(); check(release.await(5, TimeUnit.SECONDS))
        })
        try {
            val opening = owner.openDocument("old", dir).toCompletableFuture(); assertTrue(entered.await(5, TimeUnit.SECONDS))
            val retirement = owner.retire().toCompletableFuture(); assertFalse(retirement.isDone)
            release.countDown(); retirement.get(5, TimeUnit.SECONDS)
            try { opening.get(5, TimeUnit.SECONDS); fail("late document must be rejected") } catch (_: ExecutionException) { }
            assertEquals(0, dir.listFiles()!!.size)
        } finally { release.countDown(); runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively() }
    }

    @Test fun retirementWaitsForLateConstructedDispatcherToClose() {
        val dir = Files.createTempDirectory("joint-late-construction-").toFile()
        val constructed = CountDownLatch(1); val release = CountDownLatch(1); val closes = AtomicInteger()
        val owner = BotNativeWorkspaceTransferJointOwner(session(), afterDocumentConstructionForTest = {
            constructed.countDown(); check(release.await(5, TimeUnit.SECONDS))
        }, afterCloseForTest = { closes.incrementAndGet() })
        try {
            val opening = owner.openDocument("old", dir).toCompletableFuture(); assertTrue(constructed.await(5, TimeUnit.SECONDS))
            val retired = owner.retire().toCompletableFuture(); assertFalse(retired.isDone)
            release.countDown(); retired.get(5, TimeUnit.SECONDS)
            try { opening.get(5, TimeUnit.SECONDS); fail("late document cannot be admitted") } catch (_: ExecutionException) { }
            assertEquals(1, closes.get()); assertEquals(0, dir.listFiles()!!.size)
        } finally { release.countDown(); runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively() }
    }

    @Test fun retirementBeforeWorkerClaimPreventsQueuedOpenAndAllowsGenerationReplacement() {
        val dir = Files.createTempDirectory("joint-claim-").toFile(); val entered = CountDownLatch(1); val release = CountDownLatch(1)
        val claims = AtomicInteger()
        val owner = BotNativeWorkspaceTransferJointOwner(session(), beforeWorkerClaimForTest = {
            if (claims.getAndIncrement() == 0) { entered.countDown(); check(release.await(5, TimeUnit.SECONDS)) }
        })
        try {
            val old = owner.openDocument("old", dir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            val queued = accepted(old, "queued", "upload.open", upload()); assertTrue(entered.await(5, TimeUnit.SECONDS))
            val retired = old.retire().toCompletableFuture(); assertFalse(retired.isDone)
            release.countDown(); retired.get(5, TimeUnit.SECONDS)
            assertEquals("CANCELLED", code(result(queued))); assertEquals(0, dir.listFiles()!!.size)
            val fresh = owner.openDocument("new", dir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            val handle = uploadHandle(fresh, "fresh")
            assertTrue(ok(result(accepted(fresh, "close", "transfer.cancel", transfer(handle))))["cancelled"]!!.jsonPrimitive.boolean)
            owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS)
        } finally { release.countDown(); runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively() }
    }

    @Test fun callersCannotCompleteOwnersOperationOrRetirementBarrier() {
        val dir = Files.createTempDirectory("joint-future-isolation-").toFile()
        val entered = CountDownLatch(1); val release = CountDownLatch(1)
        val owner = BotNativeWorkspaceTransferJointOwner(session(), beforeWorkerClaimForTest = {
            entered.countDown(); check(release.await(5, TimeUnit.SECONDS))
        })
        try {
            val doc = owner.openDocument("ctx", dir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            val op = accepted(doc, "queued", "upload.open", upload()); assertTrue(entered.await(5, TimeUnit.SECONDS))
            assertTrue(op.result.toCompletableFuture().complete("fabricated"))
            assertFalse(op.result.toCompletableFuture().isDone)
            assertTrue(owner.retire().toCompletableFuture().complete(null))
            assertFalse("a forged view must not complete the owner's retirement", owner.retire().toCompletableFuture().isDone)
            release.countDown(); owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS)
            assertEquals("CANCELLED", code(result(op))); assertEquals(0, dir.listFiles()!!.size)
        } finally { release.countDown(); runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively() }
    }

    @Test fun cancelledLate401DoesNotRetireOtherOwnedDocuments() {
        val dir = Files.createTempDirectory("joint-late-401-").toFile(); val entered = CountDownLatch(1)
        val release = CountDownLatch(1); val cancelled = CountDownLatch(1)
        val verified = session()
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            entered.countDown(); check(release.await(5, TimeUnit.SECONDS))
            response(chain, 401, "late".toByteArray())
        }.build()
        val owner = BotNativeWorkspaceTransferJointOwner(verified, client, afterCancelForTest = { cancelled.countDown() })
        try {
            val first = owner.openDocument("first", dir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            val peer = owner.openDocument("peer", dir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            val call = accepted(first, "network", "download.open", download())
            assertTrue(entered.await(5, TimeUnit.SECONDS))
            val cancel = call.cancel().toCompletableFuture(); assertTrue(cancelled.await(5, TimeUnit.SECONDS))
            release.countDown(); assertTrue(cancel.get(5, TimeUnit.SECONDS)); assertEquals("CANCELLED", code(result(call)))
            assertTrue(verified.isActive())
            val handle = uploadHandle(peer, "peer-open")
            assertTrue(ok(result(accepted(peer, "peer-close", "transfer.cancel", transfer(handle))))["cancelled"]!!.jsonPrimitive.boolean)
            owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS)
        } finally { release.countDown(); runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively() }
    }

    @Test fun retireReturnsPromptlyWhileSessionLockIsHeld() {
        val dir = Files.createTempDirectory("joint-session-lock-").toFile(); val entered = CountDownLatch(1); val release = CountDownLatch(1)
        val verified = session(); val owner = BotNativeWorkspaceTransferJointOwner(verified)
        val holder = Thread { verified.runIfActive { entered.countDown(); check(release.await(5, TimeUnit.SECONDS)) } }
        try {
            owner.openDocument("ctx", dir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            holder.start(); assertTrue(entered.await(5, TimeUnit.SECONDS))
            val returned = CountDownLatch(1); val retired = AtomicReference<java.util.concurrent.CompletionStage<Void>>()
            val ui = Thread({ retired.set(owner.retire()); returned.countDown() }, "synthetic-ui")
            ui.start()
            try { assertTrue(returned.await(1, TimeUnit.SECONDS)); assertFalse(retired.get().toCompletableFuture().isDone) }
            finally { release.countDown(); ui.join(5000) }
            retired.get().toCompletableFuture().get(5, TimeUnit.SECONDS); holder.join(5000)
            assertFalse(verified.isActive())
        } finally { release.countDown(); holder.join(5000); runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively() }
    }

    @Test fun closeFailureIsNotLostWhenSessionRetiresLater() {
        val dir = Files.createTempDirectory("joint-close-failure-").toFile()
        val owner = BotNativeWorkspaceTransferJointOwner(session(), afterCloseForTest = { throw IOException("synthetic close failure") })
        try {
            val doc = owner.openDocument("ctx", dir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            uploadHandle(doc)
            try { doc.retire().toCompletableFuture().get(5, TimeUnit.SECONDS); fail("close failure must be visible") } catch (_: ExecutionException) { }
            assertEquals(0, dir.listFiles()!!.size)
            try { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS); fail("retirement must retain prior failure") } catch (_: ExecutionException) { }
        } finally { runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively() }
    }

    @Test fun workerQueueRejectionIsReportedWithoutAllocatingFiles() {
        val dir = Files.createTempDirectory("joint-worker-cap-").toFile()
        val entered = CountDownLatch(1); val release = CountDownLatch(1)
        val owner = BotNativeWorkspaceTransferJointOwner(session(), workers = 1, queued = 1, beforeWorkerClaimForTest = {
            entered.countDown(); check(release.await(5, TimeUnit.SECONDS))
        })
        try {
            val doc = owner.openDocument("ctx", dir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            val active = accepted(doc, "active", "upload.open", upload()); assertTrue(entered.await(5, TimeUnit.SECONDS))
            val queued = accepted(doc, "queued", "upload.open", upload())
            val rejected = accepted(doc, "overflow", "upload.open", upload())
            try { rejected.result.toCompletableFuture().get(5, TimeUnit.SECONDS); fail("bounded worker rejection must be visible") }
            catch (expected: ExecutionException) { assertTrue(expected.cause is RejectedExecutionException) }
            assertEquals(0, dir.listFiles()!!.size)
            val retirement = owner.retire().toCompletableFuture(); assertFalse(retirement.isDone)
            release.countDown(); retirement.get(5, TimeUnit.SECONDS)
            assertEquals("CANCELLED", code(result(active))); assertEquals("CANCELLED", code(result(queued)))
            assertEquals(0, dir.listFiles()!!.size)
        } finally { release.countDown(); runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively() }
    }

    @Test fun repeatedDocumentReplacementReleasesBoundedOwnerCapacity() {
        val dir = Files.createTempDirectory("joint-generation-reuse-").toFile()
        val owner = BotNativeWorkspaceTransferJointOwner(session())
        try {
            repeat(12) { generation ->
                val document = owner.openDocument("ctx-$generation", dir).toCompletableFuture().get(5, TimeUnit.SECONDS)
                uploadHandle(document)
                document.retire().toCompletableFuture().get(5, TimeUnit.SECONDS)
                assertEquals(0, dir.listFiles()!!.size)
            }
            owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS)
        } finally { runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively() }
    }

    @Test fun resultObserverCanWaitForRetirementWithoutWaitingOnItsOwnOperation() {
        val dir = Files.createTempDirectory("joint-observer-").toFile()
        val entered = CountDownLatch(1); val release = CountDownLatch(1); val observerFinished = CountDownLatch(1)
        val failure = AtomicReference<Throwable?>()
        val owner = BotNativeWorkspaceTransferJointOwner(session(), beforeWorkerClaimForTest = {
            entered.countDown(); check(release.await(5, TimeUnit.SECONDS))
        })
        try {
            val doc = owner.openDocument("ctx", dir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            val op = accepted(doc, "open", "upload.open", upload()); assertTrue(entered.await(5, TimeUnit.SECONDS))
            op.result.whenComplete { _, _ ->
                try { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }
                catch (error: Throwable) { failure.set(error) }
                finally { observerFinished.countDown() }
            }
            release.countDown(); assertTrue(observerFinished.await(5, TimeUnit.SECONDS)); assertNull(failure.get())
            assertEquals(0, dir.listFiles()!!.size)
        } finally { release.countDown(); runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively() }
    }

    @Test fun lateDocumentCloseFailureMakesRetirementFail() {
        val dir = Files.createTempDirectory("joint-late-close-failure-").toFile()
        val constructed = CountDownLatch(1); val release = CountDownLatch(1)
        val owner = BotNativeWorkspaceTransferJointOwner(session(), afterDocumentConstructionForTest = {
            constructed.countDown(); check(release.await(5, TimeUnit.SECONDS))
        }, afterCloseForTest = { throw IOException("late close failure") })
        try {
            val opening = owner.openDocument("old", dir).toCompletableFuture(); assertTrue(constructed.await(5, TimeUnit.SECONDS))
            val retirement = owner.retire().toCompletableFuture(); assertFalse(retirement.isDone)
            release.countDown()
            try { retirement.get(5, TimeUnit.SECONDS); fail("late cleanup failure must surface") }
            catch (_: ExecutionException) { }
            try { opening.get(5, TimeUnit.SECONDS); fail("retired opening must fail") }
            catch (_: ExecutionException) { }
            assertEquals(0, dir.listFiles()!!.size)
        } finally { release.countDown(); runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively() }
    }

    @Test fun failedOpeningCleanupCannotBeLostBeforeSessionRetirement() {
        val dir = Files.createTempDirectory("joint-failed-opening-").toFile(); val closeAttempt = CountDownLatch(1)
        val owner = BotNativeWorkspaceTransferJointOwner(session(),
            afterDocumentConstructionForTest = { throw IllegalStateException("synthetic construction failure") },
            afterCloseForTest = { closeAttempt.countDown(); throw IOException("synthetic cleanup failure") })
        try {
            val opening = owner.openDocument("old", dir).toCompletableFuture()
            try { opening.get(5, TimeUnit.SECONDS); fail("opening must fail") } catch (_: ExecutionException) { }
            assertTrue(closeAttempt.await(5, TimeUnit.SECONDS))
            try { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS); fail("cleanup failure must reach retirement") }
            catch (_: ExecutionException) { }
        } finally { runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively() }
    }

    @Test fun cleanupCapacityRejectionOccursBeforeFileAllocation() {
        val dir = Files.createTempDirectory("joint-capacity-").toFile()
        val owner = BotNativeWorkspaceTransferJointOwner(session(), cleanup = BotNativeWorkspaceCleanupExecutor(1, 2))
        try {
            val doc = owner.openDocument("ctx", dir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            val rejected = doc.submit(envelope("ctx", "no-slot", "upload.open", upload())) as BotNativeWorkspaceTransferJointOwner.Admission.Rejected
            assertEquals("BUSY", rejected.code); assertEquals(0, dir.listFiles()!!.size)
            owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS)
        } finally { runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively() }
    }

    @Test fun failedCancellationIsReportedAndRetirementStillClosesIdleTransfers() {
        val dir = Files.createTempDirectory("joint-failure-").toFile(); val moved = CountDownLatch(1); val release = CountDownLatch(1)
        val owner = BotNativeWorkspaceTransferJointOwner(session(), afterChunkIo = { if (it == "upload.write") {
            moved.countDown(); check(release.await(5, TimeUnit.SECONDS))
        } }, afterCancelForTest = { throw IllegalStateException("synthetic cleanup failure") })
        try {
            val doc = owner.openDocument("ctx", dir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            val target = uploadHandle(doc, "one"); uploadHandle(doc, "two")
            val operation = accepted(doc, "write", "upload.write", write(target)); assertTrue(moved.await(5, TimeUnit.SECONDS))
            val cancelled = operation.cancel().toCompletableFuture(); assertFalse(cancelled.isDone)
            release.countDown()
            try { cancelled.get(5, TimeUnit.SECONDS); fail("cancellation failure was hidden") } catch (_: ExecutionException) { }
            try { doc.retire().toCompletableFuture().get(5, TimeUnit.SECONDS); fail("document retirement lost cancellation failure") } catch (_: ExecutionException) { }
            try { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS); fail("retirement failure was hidden") } catch (_: ExecutionException) { }
            assertEquals(0, dir.listFiles()!!.size)
        } finally { release.countDown(); runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively() }
    }
}

package com.wangzan101.mika.woowbot

import android.webkit.WebView
import java.io.File
import java.nio.file.Files
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CompletionStage
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutionException
import java.util.concurrent.Executor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Test

/** Synthetic filesystem and independently supplied synthetic session only. */
class TransferSessionOwnershipTest {
    private val binding = BotNativeWorkspaceGate.Binding("svc", "profile", "https://fixture.example", "env", "session", true)
    private fun upload(context: String) = buildJsonObject {
        put("v", 1); put("id", "open"); put("context", context); put("op", "upload.open")
        put("args", buildJsonObject {
            put("path", "/api/files?name=a.csv&uploadId=12345678-1234-1234-1234-123456789abc")
            put("contentType", "text/csv"); put("byteCount", 1)
        })
    }
    private inner class Bound(val session: BotNativeWorkspaceVerifiedSession, val primary: (() -> CompletionStage<Void>)? = null) {
        val view = WebView(); val gate = session.gateCandidate(); val context = gate.open(view, binding)
        val source = BotNativeWorkspaceIngressCandidate.Source(view, binding.origin, true, 1)
        val identity = BotNativeWorkspaceLifecycleCandidate.Identity(view, binding.origin, true, 1)
        val life = session.lifecycleCandidate(identity) { 0L }
        val host = object : BotNativeWorkspaceIngressCandidate.Host {
            override fun admitIfAuthorized(source: BotNativeWorkspaceIngressCandidate.Source, action: () -> Unit) = false
            override fun retireAndCancelIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source) = CompletableFuture.completedFuture(false)
            override fun postToDocumentThread(action: () -> Unit) { }
            override fun freezeIfCurrent(source: BotNativeWorkspaceIngressCandidate.Source) { }
            override fun startCandidate(source: BotNativeWorkspaceIngressCandidate.Source, envelope: JsonObject) { }
            override fun onFreezeScheduleFailure(source: BotNativeWorkspaceIngressCandidate.Source) { }
            override fun onCancellationFailure(source: BotNativeWorkspaceIngressCandidate.Source, failure: Throwable) { }
        }
        val ingress = BotNativeWorkspaceIngressCandidate(source, host, Executor { it.run() },
            BotNativeWorkspaceIngressCandidate.Watchdog { _, _ -> BotNativeWorkspaceIngressCandidate.Timer { } },
            BotNativeWorkspaceIngressCandidate.Clock { 0L }, sharedLifecycle = life)
        init { check(session.attachIngress(gate, view, context, 1, life, ingress, primary)) }
        fun open(owner: BotNativeWorkspaceTransferJointOwner, dir: File, generation: Long = 1) =
            owner.openBoundDocument(view, gate, context, generation, life, ingress, dir)
        fun invalidate() = gate.invalidateIfCurrent(view, binding, context)
    }
    private fun openUpload(document: BotNativeWorkspaceTransferJointOwner.Document) {
        val operation = (document.submit(upload(document.context)) as BotNativeWorkspaceTransferJointOwner.Admission.Accepted).operation
        assertTrue(Json.parseToJsonElement(operation.result.toCompletableFuture().get(5, TimeUnit.SECONDS)).jsonObject["ok"]!!.jsonPrimitive.boolean)
    }

    @Test fun navigationRetiresOnlyExactDocumentAndAlsoClosesPrimaryResource() {
        val root = Files.createTempDirectory("transfer-bound-nav-").toFile()
        val a = root.resolve("a").apply { mkdir() }; val b = root.resolve("b").apply { mkdir() }
        val session = BotNativeWorkspaceVerifiedSession(binding, "synthetic-token", BotNativeWorkspaceRoutes.POLICY)
        val owner = BotNativeWorkspaceTransferJointOwner(session); val closed = AtomicInteger()
        try {
            val first = Bound(session) { closed.incrementAndGet(); CompletableFuture.completedFuture(null) }
            val sibling = Bound(session)
            val firstDoc = first.open(owner, a).toCompletableFuture().get(5, TimeUnit.SECONDS)
            val peerDoc = sibling.open(owner, b).toCompletableFuture().get(5, TimeUnit.SECONDS)
            openUpload(firstDoc); openUpload(peerDoc)
            first.invalidate().toCompletableFuture().get(5, TimeUnit.SECONDS)
            assertEquals(1, closed.get()); assertEquals(0, a.listFiles()!!.size); assertEquals(1, b.listFiles()!!.size)
            assertTrue(session.isActive())
            assertEquals("SESSION_ENDED", (firstDoc.submit(upload(first.context)) as BotNativeWorkspaceTransferJointOwner.Admission.Rejected).code)
            val replacement = first.gate.open(first.view, binding)
            first.invalidate().toCompletableFuture().get(5, TimeUnit.SECONDS)
            assertTrue(first.gate.isTrusted(first.view, binding.origin, true, binding, replacement))
            sibling.invalidate().toCompletableFuture().get(5, TimeUnit.SECONDS)
            assertEquals(0, b.listFiles()!!.size)
        } finally { session.invalidateBoundContextsAsync().toCompletableFuture().get(5, TimeUnit.SECONDS); root.deleteRecursively() }
    }

    @Test fun staleGenerationAndDuplicateBindingCannotAcquireResources() {
        val dir = Files.createTempDirectory("transfer-bound-stale-").toFile()
        val session = BotNativeWorkspaceVerifiedSession(binding, "synthetic-token", BotNativeWorkspaceRoutes.POLICY)
        val owner = BotNativeWorkspaceTransferJointOwner(session)
        try {
            val bound = Bound(session)
            try { bound.open(owner, dir, 2).toCompletableFuture().get(5, TimeUnit.SECONDS); fail("wrong generation") }
            catch (_: ExecutionException) { }
            val document = bound.open(owner, dir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            try { bound.open(owner, dir).toCompletableFuture().get(5, TimeUnit.SECONDS); fail("duplicate binding") }
            catch (_: ExecutionException) { }
            openUpload(document); assertEquals(1, dir.listFiles()!!.size)
            bound.invalidate().toCompletableFuture().get(5, TimeUnit.SECONDS)
            assertEquals(0, dir.listFiles()!!.size)
        } finally { session.invalidateBoundContextsAsync().toCompletableFuture().get(5, TimeUnit.SECONDS); dir.deleteRecursively() }
    }

    @Test fun navigationDuringConstructionWaitsForCloseAndPreservesFailure() {
        val dir = Files.createTempDirectory("transfer-bound-opening-").toFile()
        val constructed = CountDownLatch(1); val release = CountDownLatch(1)
        val session = BotNativeWorkspaceVerifiedSession(binding, "synthetic-token", BotNativeWorkspaceRoutes.POLICY)
        val owner = BotNativeWorkspaceTransferJointOwner(session,
            afterDocumentConstructionForTest = { constructed.countDown(); check(release.await(5, TimeUnit.SECONDS)) },
            afterCloseForTest = { throw IllegalStateException("synthetic close failure") })
        try {
            val bound = Bound(session); val opening = bound.open(owner, dir)
            assertTrue(constructed.await(5, TimeUnit.SECONDS))
            val before = System.nanoTime(); val retirement = bound.invalidate().toCompletableFuture()
            assertTrue(TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - before) < 1000)
            assertFalse(retirement.isDone); release.countDown()
            try { opening.toCompletableFuture().get(5, TimeUnit.SECONDS); fail("retired opening") } catch (_: ExecutionException) { }
            try { retirement.get(5, TimeUnit.SECONDS); fail("failed close must remain visible") } catch (_: ExecutionException) { }
            assertTrue(session.isActive()); assertEquals(0, dir.listFiles()!!.size)
            try { session.invalidateBoundContextsAsync().toCompletableFuture().get(5, TimeUnit.SECONDS); fail("session must retain failure") }
            catch (_: ExecutionException) { assertTrue(session.hadCancellationFailure()) }
        } finally { release.countDown(); runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively() }
    }

    @Test fun sessionRetirementWaitsForPrimaryAndExposesTransferErasureFailure() {
        val dir = Files.createTempDirectory("transfer-bound-failure-").toFile()
        val session = BotNativeWorkspaceVerifiedSession(binding, "synthetic-token", BotNativeWorkspaceRoutes.POLICY)
        val owner = BotNativeWorkspaceTransferJointOwner(session, deleteStagingForTest = { false })
        val primary = CompletableFuture<Void>()
        try {
            val bound = Bound(session) { primary }; val document = bound.open(owner, dir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            openUpload(document)
            val retired = session.invalidateBoundContextsAsync().toCompletableFuture()
            assertFalse(retired.isDone); primary.complete(null)
            try { retired.get(5, TimeUnit.SECONDS); fail("erasure failure must fail session retirement") } catch (_: ExecutionException) { }
            assertTrue(session.hadCancellationFailure()); assertEquals(1, dir.listFiles()!!.size)
        } finally { primary.complete(null); runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively() }
    }

    @Test fun secondOwnerIsRejectedWithoutLeakingCleanupCapacity() {
        val session = BotNativeWorkspaceVerifiedSession(binding, "synthetic-token", BotNativeWorkspaceRoutes.POLICY)
        val cleanup = BotNativeWorkspaceCleanupExecutor(1, 2)
        val owner = BotNativeWorkspaceTransferJointOwner(session, cleanup = cleanup)
        try {
            try { BotNativeWorkspaceTransferJointOwner(session, cleanup = cleanup); fail("duplicate owner") }
            catch (_: IllegalStateException) { }
            val first = assertNotNullReservation(cleanup); val second = assertNotNullReservation(cleanup)
            assertNull(cleanup.reserve()); first.close(); second.close()
        } finally { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }
    }

    @Test fun boundOpeningWithoutCleanupCapacityFailsBeforeAllocatingFiles() {
        val dir = Files.createTempDirectory("transfer-bound-capacity-").toFile()
        val session = BotNativeWorkspaceVerifiedSession(binding, "synthetic-token", BotNativeWorkspaceRoutes.POLICY)
        val cleanup = BotNativeWorkspaceCleanupExecutor(1, 2)
        val owner = BotNativeWorkspaceTransferJointOwner(session, cleanup = cleanup)
        val first = assertNotNullReservation(cleanup); val second = assertNotNullReservation(cleanup)
        try {
            val bound = Bound(session)
            try { bound.open(owner, dir).toCompletableFuture().get(5, TimeUnit.SECONDS); fail("capacity") }
            catch (_: ExecutionException) { }
            assertEquals(0, dir.listFiles()!!.size)
            bound.invalidate().toCompletableFuture().get(5, TimeUnit.SECONDS)
        } finally { first.close(); second.close(); owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS); dir.deleteRecursively() }
    }
    private fun assertNotNullReservation(cleanup: BotNativeWorkspaceCleanupExecutor) = requireNotNull(cleanup.reserve())

    @Test fun sessionEndDuringOwnerRegistrationRejectsAndReleasesReservation() {
        val session = BotNativeWorkspaceVerifiedSession(binding, "synthetic-token", BotNativeWorkspaceRoutes.POLICY)
        val cleanup = BotNativeWorkspaceCleanupExecutor(1, 2)
        val beforeRegistration = CountDownLatch(1); val release = CountDownLatch(1)
        val result = AtomicReference<Result<BotNativeWorkspaceTransferJointOwner>>()
        val constructor = Thread { result.set(runCatching { BotNativeWorkspaceTransferJointOwner(session, cleanup = cleanup,
            beforeRegistrationForTest = { beforeRegistration.countDown(); check(release.await(5, TimeUnit.SECONDS)) }) }) }
        try {
            constructor.start(); assertTrue(beforeRegistration.await(5, TimeUnit.SECONDS))
            session.invalidateBoundContextsAsync().toCompletableFuture().get(5, TimeUnit.SECONDS)
            release.countDown(); constructor.join(5000)
            assertFalse(constructor.isAlive); assertTrue(result.get().isFailure)
            val reservations = List(3) { assertNotNullReservation(cleanup) }
            assertNull(cleanup.reserve()); reservations.forEach { it.close() }
        } finally { release.countDown(); constructor.join(5000) }
    }

    @Test fun sessionRetirementMustCloseIdleOwnedSibling() {
        val dir = Files.createTempDirectory("transfer-session-owner-").toFile()
        val session = BotNativeWorkspaceVerifiedSession(binding, "synthetic-token", BotNativeWorkspaceRoutes.POLICY)
        val owner = BotNativeWorkspaceTransferJointOwner(session)
        val gate = BotNativeWorkspaceGate(); val view = WebView(); val context = gate.open(view, binding)
        assertTrue(session.attach(gate, view, context))
        try {
            val document = owner.openDocument(context, dir).toCompletableFuture().get(5, TimeUnit.SECONDS)
            val opened = (document.submit(upload(context)) as BotNativeWorkspaceTransferJointOwner.Admission.Accepted).operation
            assertTrue(Json.parseToJsonElement(opened.result.toCompletableFuture().get(5, TimeUnit.SECONDS)).jsonObject["ok"]!!.jsonPrimitive.boolean)
            assertEquals(1, dir.listFiles()!!.size)
            session.invalidateBoundContextsAsync().toCompletableFuture().get(5, TimeUnit.SECONDS)
            assertEquals("session retirement must join idle transfer cleanup", 0, dir.listFiles()!!.size)
        } finally { runCatching { owner.retire().toCompletableFuture().get(5, TimeUnit.SECONDS) }; dir.deleteRecursively() }
    }
}

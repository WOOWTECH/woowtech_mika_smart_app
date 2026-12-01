package com.wangzan101.mika.woowbot

import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.*
import org.junit.Test

/** In-memory transport and synthetic profile observations; no service, device or signed proof. */
class WorkspaceEntryCandidateTest {
    private val record = BotNativeConnection("connection-fixture", "https://fixture.invalid", "fake-token",
        """{"id":"session-fixture","scopes":["client"],"expiresAt":2000}""", "environment-fixture",
        verified = true, environmentFromPairing = true)
    private val valid = """{"kind":"session","via":"bearer","id":"session-fixture","environmentId":"environment-fixture","scopes":["client"],"expiresAt":2000}"""
    private class Queue : Executor {
        val work = ArrayDeque<Runnable>()
        override fun execute(command: Runnable) { work.add(command) }
        fun run() = work.removeFirst().run()
    }
    private inner class Fixture {
        val current = AtomicReference(BotNativeWorkspaceEntryCandidate.Selection(record, 1))
        val source = BotNativeWorkspaceEntryCandidate.NativeSelection { current.get() }
        val clock = AtomicLong(1000); val queue = Queue(); val requests = AtomicInteger(); val profiles = AtomicInteger()
        var response = valid; var code = 200; var serverHook: () -> Unit = {}
        var transform: (BotNativeWorkspaceEntryCandidate.ProfileObservation) -> BotNativeWorkspaceEntryCandidate.ProfileObservation = { it }
        var profileHook: () -> Unit = {}; var noProfile = false
        val identity = BotNativeSessionIdentity(OkHttpClient.Builder().addInterceptor { chain ->
            requests.incrementAndGet()
            assertEquals("https://fixture.invalid/api/auth/session", chain.request().url.toString())
            assertEquals("Bearer fake-token", chain.request().header("Authorization"))
            assertNull(chain.request().header("Cookie")); assertNull(chain.request().header("Origin"))
            serverHook()
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(code).message("synthetic")
                .body(response.toResponseBody()).build()
        }.build())
        val entry = BotNativeWorkspaceEntryCandidate.syntheticForTest(identity) { selected, session ->
            profiles.incrementAndGet(); profileHook()
            if (noProfile) null else transform(BotNativeWorkspaceEntryCandidate.ProfileObservation(
                session.connectionId, session.origin, session.environmentId, session.sessionId, selected.generation,
                session.scopes, 2, BotNativeWorkspaceRoutes.POLICY, 5, 1900))
        }
        fun submit() = entry.beforeRendererHello(source, { clock.get() }, queue).toCompletableFuture()
        fun check(expected: BotNativeWorkspaceEntryCandidate.Block) {
            val future = submit(); assertFalse(future.isDone); queue.run(); assertEquals(expected, future.get(1, TimeUnit.SECONDS))
        }
    }

    @Test fun defaultEntryBlocksWithoutProfileNetworkOrHello() {
        val f = Fixture(); val disabled = BotNativeWorkspaceEntryCandidate.disabled()
        assertEquals(BotNativeWorkspaceEntryCandidate.Block.PROFILE_UNAVAILABLE,
            disabled.beforeRendererHello(f.source, { 1000 }, f.queue).toCompletableFuture().get())
        assertTrue(f.queue.work.isEmpty()); assertEquals(0, f.requests.get()); assertEquals(0, f.profiles.get())
        assertEquals(BotNativeWorkspaceEntryCandidate.Block.NO_SELECTION,
            disabled.beforeRendererHello({ null }, { 1000 }, f.queue).toCompletableFuture().get())
    }

    @Test fun matchingNativeSessionAndSyntheticProfileStillCannotAuthorizeHello() {
        val f = Fixture(); f.check(BotNativeWorkspaceEntryCandidate.Block.OWNER_UNAVAILABLE)
        assertEquals(1, f.requests.get()); assertEquals(1, f.profiles.get())
    }

    @Test fun unavailableOrForgedSessionNeverReachesProfile() {
        val f = Fixture(); f.response = valid.replace("\"bearer\"", "\"cookie\"")
        f.check(BotNativeWorkspaceEntryCandidate.Block.SESSION_REJECTED); assertEquals(0, f.profiles.get())
        f.response = valid; f.code = 401
        f.check(BotNativeWorkspaceEntryCandidate.Block.SESSION_REJECTED); assertEquals(0, f.profiles.get())
        f.current.set(BotNativeWorkspaceEntryCandidate.Selection(record.copy(environmentFromPairing = false), 2))
        assertEquals(BotNativeWorkspaceEntryCandidate.Block.INVALID_SELECTION, f.submit().get())
        assertTrue(f.queue.work.isEmpty())
    }

    @Test fun syntheticProfileMustMatchEveryNativeBindingAndSupportedVersion() {
        val f = Fixture()
        val mutations = listOf<(BotNativeWorkspaceEntryCandidate.ProfileObservation) -> BotNativeWorkspaceEntryCandidate.ProfileObservation>(
            { it.copy(connectionId = "other") }, { it.copy(origin = "https://other.invalid") },
            { it.copy(environmentId = "other") }, { it.copy(sessionId = "other") },
            { it.copy(generation = 2) }, { it.copy(scopes = setOf("admin", "client")) })
        mutations.forEach { f.transform = it; f.check(BotNativeWorkspaceEntryCandidate.Block.PROFILE_MISMATCH) }
        listOf<(BotNativeWorkspaceEntryCandidate.ProfileObservation) -> BotNativeWorkspaceEntryCandidate.ProfileObservation>(
            { it.copy(manifestVersion = 3) }, { it.copy(routePolicy = BotNativeWorkspaceStartupCandidate.POLICY) },
            { it.copy(releaseCounter = 0) }).forEach { f.transform = it; f.check(BotNativeWorkspaceEntryCandidate.Block.UNSUPPORTED_VERSION) }
        f.transform = { it.copy(expiresAt = 1000) }; f.check(BotNativeWorkspaceEntryCandidate.Block.EXPIRED)
        f.noProfile = true; f.check(BotNativeWorkspaceEntryCandidate.Block.PROFILE_REJECTED)
    }

    @Test fun changedGenerationBeforeOrDuringSessionAndProfileIsRejected() {
        val f = Fixture(); val queued = f.submit()
        f.current.set(BotNativeWorkspaceEntryCandidate.Selection(record, 2)); f.queue.run()
        assertEquals(BotNativeWorkspaceEntryCandidate.Block.SELECTION_CHANGED, queued.get()); assertEquals(0, f.requests.get())
        f.current.set(BotNativeWorkspaceEntryCandidate.Selection(record, 3))
        f.serverHook = { f.current.set(BotNativeWorkspaceEntryCandidate.Selection(record, 4)) }
        f.check(BotNativeWorkspaceEntryCandidate.Block.SELECTION_CHANGED); assertEquals(0, f.profiles.get())
        f.serverHook = {}; f.profileHook = { f.current.set(BotNativeWorkspaceEntryCandidate.Selection(record, 5)) }
        f.check(BotNativeWorkspaceEntryCandidate.Block.SELECTION_CHANGED)
    }

    @Test fun lateProfileAfterRetirementAndExpiredClockCannotProceed() {
        val f = Fixture(); val entered = CountDownLatch(1); val release = CountDownLatch(1)
        f.profileHook = { entered.countDown(); check(release.await(5, TimeUnit.SECONDS)) }
        val result = f.submit(); val worker = Thread { f.queue.run() }; worker.start()
        try {
            assertTrue(entered.await(5, TimeUnit.SECONDS)); f.current.set(null); release.countDown(); worker.join(5000)
            assertEquals(BotNativeWorkspaceEntryCandidate.Block.SELECTION_CHANGED, result.get(5, TimeUnit.SECONDS))
        } finally { release.countDown(); worker.join(5000) }
        f.current.set(BotNativeWorkspaceEntryCandidate.Selection(record, 2)); f.profileHook = { f.clock.set(2000) }
        f.check(BotNativeWorkspaceEntryCandidate.Block.EXPIRED)
    }

    @Test fun queuedChecksAreBoundedAndFailedSchedulingReleasesSlot() {
        val f = Fixture(); val first = f.submit()
        assertEquals(BotNativeWorkspaceEntryCandidate.Block.BUSY, f.submit().get())
        f.queue.run(); assertEquals(BotNativeWorkspaceEntryCandidate.Block.OWNER_UNAVAILABLE, first.get())
        val rejected = f.entry.beforeRendererHello(f.source, { 1000 }, Executor { throw RejectedExecutionException() })
        assertEquals(BotNativeWorkspaceEntryCandidate.Block.SCHEDULING_FAILED, rejected.toCompletableFuture().get())
        f.check(BotNativeWorkspaceEntryCandidate.Block.OWNER_UNAVAILABLE)
    }
}

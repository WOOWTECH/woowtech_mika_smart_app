package com.wangzan101.mika.woowbot

import android.content.Context
import com.wangzan101.mika.settings.KeystoreKeyCipher
import java.nio.file.Files
import java.util.concurrent.Executor
import java.util.concurrent.atomic.AtomicInteger
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.*
import org.junit.Test

/** Actual Play store and pairing sources; filesystem, cipher and transport are synthetic. */
class PlayWorkspaceIdentityTest {
    private val origin = "https://fixture.example"
    private val session = """{"id":"paired-fixture","scopes":["client"],"expiresAt":2000}"""
    private val body = """{"token":"synthetic-token","session":$session,"environment":{"environmentId":"env-fixture"}}"""
    private val remote = """{"kind":"session","via":"bearer","id":"paired-fixture","environmentId":"env-fixture","scopes":["client"],"expiresAt":2000}"""
    private fun store() = BotNativeStore(Context(Files.createTempDirectory("play-workspace-identity-").toFile()))
    private fun redeem(response: String = body): BotPairingSession {
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            assertEquals("/api/auth/pair", chain.request().url.encodedPath)
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(200).message("synthetic")
                .body(response.toResponseBody()).build()
        }.build()
        return BotPairingAttempt(BotPairingInvite.manual(origin, "7KQ2M9XDH4TP"), client).redeem("synthetic")
    }
    private fun identity(calls: AtomicInteger, body: String = remote, hook: () -> Unit = {}) =
        BotNativeSessionIdentity(OkHttpClient.Builder().addInterceptor { chain ->
            calls.incrementAndGet(); assertEquals("Bearer synthetic-token", chain.request().header("Authorization"))
            assertNull(chain.request().header("Cookie")); hook()
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(200).message("synthetic")
                .body(body.toResponseBody()).build()
        }.build())

    @Test fun actualPlayPairAndStorePreserveBindingButEntryStillBlocks() {
        val store = store(); val pending = store.redeemAndAdd(origin) { redeem() }
        assertEquals("env-fixture", pending.environmentId); assertTrue(pending.environmentFromPairing)
        assertEquals(pending, store.pending().single())
        val verified = requireNotNull(store.verify(pending)); assertEquals(verified, store.visible().single())
        val calls = AtomicInteger(); val checked = identity(calls).check(verified, { store.visible().singleOrNull() }, { 1000 })
        assertTrue(checked is BotNativeSessionIdentity.Result.Checked); assertEquals(1, calls.get())
        val selected = BotNativeWorkspaceEntryCandidate.Selection(verified, 1)
        val candidate = BotNativeWorkspaceEntryCandidate.syntheticForTest(identity(calls)) { selection, s ->
            BotNativeWorkspaceEntryCandidate.ProfileObservation(s.connectionId, s.origin, s.environmentId, s.sessionId,
                selection.generation, s.scopes, 2, BotNativeWorkspaceRoutes.POLICY, 5, 1900)
        }
        assertEquals(BotNativeWorkspaceEntryCandidate.Block.OWNER_UNAVAILABLE,
            candidate.beforeRendererHello({ selected }, { 1000 }, Executor { it.run() }).toCompletableFuture().get())
    }

    @Test fun legacyAndPushPinnedEnvironmentsNeverGainPairingProvenance() {
        val store = store(); val legacy = store.add(origin, BotPairingSession("synthetic-token", session), verified = true)
        assertFalse(legacy.environmentFromPairing); assertNull(legacy.environmentId)
        val pinned = requireNotNull(store.pinEnvironment(legacy, "env-fixture"))
        assertFalse(pinned.environmentFromPairing); assertEquals(pinned, store.all().single())
        val calls = AtomicInteger(); val result = identity(calls).check(pinned, { store.all().singleOrNull() }, { 1000 })
        assertEquals(BotNativeSessionIdentity.Failure.LOCAL_UNAVAILABLE, (result as BotNativeSessionIdentity.Result.Rejected).reason)
        assertEquals(0, calls.get())
    }

    @Test fun malformedDuplicateOrConflictingPairingFieldsNeverBindEnvironment() {
        val inputs = listOf(body.replace(",\"environment\":{\"environmentId\":\"env-fixture\"}", ""),
            body.replace("\"environmentId\":\"env-fixture\"", "\"environmentId\":null"),
            body.replace("\"environmentId\":\"env-fixture\"", "\"environmentId\":\"env-fixture\",\"\\u0065nvironmentId\":\"other\""),
            body.replace("\"id\":\"paired-fixture\"", "\"id\":\"paired-fixture\",\"environmentId\":\"other\""),
            body.replace("\"client\"", "\"admin\""))
        val store = store()
        inputs.forEach { input ->
            val pair = redeem(input); assertNull(pair.environmentId)
            val saved = store.add(origin, pair); assertFalse(saved.environmentFromPairing); assertNull(saved.environmentId)
        }
        val wrongToken = BotPairingSession.fromResponse("other-token", session, origin, body.toByteArray())
        val wrongSession = BotPairingSession.fromResponse("synthetic-token", session.replace("paired-fixture", "other"), origin, body.toByteArray())
        assertNull(wrongToken.environmentId); assertNull(wrongSession.environmentId)
    }

    @Test fun oldOnDiskFlagsAndInconsistentProvenanceStayFailClosed() {
        val dir = Files.createTempDirectory("play-legacy-identity-").toFile()
        dir.resolve("woowbot-native-connections.enc").writeText("""[{"id":"legacy","origin":"$origin","token":"synthetic-token","session":${kotlinx.serialization.json.JsonPrimitive(session)},"environmentId":"env-fixture","verified":true}]""")
        val store = BotNativeStore(Context(dir)); val legacy = store.all().single()
        assertFalse(legacy.environmentFromPairing)
        assertEquals(legacy, store.pinEnvironment(legacy, "env-fixture"))
        val calls = AtomicInteger()
        assertEquals(BotNativeSessionIdentity.Failure.LOCAL_UNAVAILABLE,
            (identity(calls).check(legacy, { store.all().singleOrNull() }, { 1000 }) as BotNativeSessionIdentity.Result.Rejected).reason)
        assertEquals(0, calls.get())
        val other = Files.createTempDirectory("play-inconsistent-identity-").toFile()
        other.resolve("woowbot-native-connections.enc").writeText("""[{"id":"bad","origin":"$origin","token":"synthetic-token","session":${kotlinx.serialization.json.JsonPrimitive(session)},"environmentFromPairing":true}]""")
        val otherStore = BotNativeStore(Context(other)); val repaired = requireNotNull(otherStore.pinEnvironment(otherStore.all().single(), "env-fixture"))
        assertFalse(repaired.environmentFromPairing); assertFalse(otherStore.all().single().environmentFromPairing)
    }

    @Test fun actualPlayStoreRetirementDuringSessionCheckRejectsLateReply() {
        val store = store(); val verified = requireNotNull(store.verify(store.redeemAndAdd(origin) { redeem() }))
        val calls = AtomicInteger(); val result = identity(calls, hook = { store.retire(verified.id) })
            .check(verified, { store.visible().singleOrNull() }, { 1000 })
        assertEquals(BotNativeSessionIdentity.Failure.CHANGED, (result as BotNativeSessionIdentity.Result.Rejected).reason)
        assertEquals(1, calls.get())
    }

    @Test fun actualPlayStoreRejectsPairingBoundToAnotherOrigin() {
        val store = store(); val paired = redeem()
        assertTrue(runCatching { store.add("https://other.example", paired, verified = false) }.isFailure)
        assertTrue(store.all().isEmpty())
    }

    @Test fun failedSaveDoesNotPublishNewPairingProvenance() {
        val store = store(); val first = store.add(origin, redeem(), verified = false)
        assertTrue(first.environmentFromPairing)
        KeystoreKeyCipher.failNext = true
        assertTrue(runCatching { store.add(origin, redeem(), verified = false) }.isFailure)
        assertEquals(listOf(first), store.all())
    }
}

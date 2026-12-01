package com.wangzan101.mika.woowbot

import android.content.Context
import android.util.AtomicFile
import com.wangzan101.mika.settings.KeystoreKeyCipher
import com.wangzan101.mika.core.woowbot.push.*
import com.wangzan101.mika.woowbot.push.BotNativePushConnections
import com.wangzan101.mika.woowbot.push.NativePushStoreAdapter
import kotlinx.coroutines.runBlocking
import java.nio.file.Files
import okhttp3.Interceptor
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.*
import org.junit.Test

private const val SESSION = """{"id":"paired-fixture","label":"Android fixture","scopes":["client"],"createdAt":100,"lastSeenAt":100,"expiresAt":2000}"""
private const val RESPONSE = """{"token":"synthetic-pair-token","session":$SESSION,"environment":{"environmentId":"env-fixture","label":"fixture","platform":"linux","version":"test","capabilities":{"remoteSessions":true}}}"""
private fun redeem(body: String): BotPairingSession {
    val fixture = Interceptor { chain ->
        assertEquals("/api/auth/pair", chain.request().url.encodedPath)
        Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(200).message("fixture")
            .body(body.toResponseBody("application/json".toMediaType())).build()
    }
    val client = OkHttpClient.Builder().addInterceptor(fixture).build()
    return BotPairingAttempt(BotPairingInvite.manual("https://fixture.example", "7KQ2M9XDH4TP"), client).redeem("Android fixture")
}

class NativePairingStoreTest {
    private fun temp() = Files.createTempDirectory("pair-store-fixture-").toFile()
    @Test fun validResponsePersistsIdentityTogetherAndSurvivesNewProcess() {
        val dir = temp()
        try {
            val store = BotNativeStore(Context(dir)); val paired = redeem(RESPONSE)
            val entry = store.add("https://fixture.example", paired, verified = false)
            assertEquals("env-fixture", entry.environmentId); assertTrue(entry.environmentFromPairing); assertEquals(SESSION, entry.session)
            val loaded = BotNativeStore(Context(dir)).pending().single()
            assertEquals(entry, loaded)
            val java = java.io.File(System.getProperty("java.home"), "bin/java").path
            val process = ProcessBuilder(java, "-cp", System.getProperty("java.class.path"),
                "com.wangzan101.mika.woowbot.PairingRestartFixture", dir.path).redirectErrorStream(true).start()
            val output = process.inputStream.bufferedReader().readText()
            assertEquals(output, 0, process.waitFor()); assertEquals("fixture-ok", output.trim())
        } finally { dir.deleteRecursively() }
    }
    @Test fun missingAndConflictingFieldsPreserveTokenWithoutBinding() {
        val bodies = listOf(RESPONSE.replace(",\"environment\":{\"environmentId\":\"env-fixture\",\"label\":\"fixture\",\"platform\":\"linux\",\"version\":\"test\",\"capabilities\":{\"remoteSessions\":true}}", ""),
            RESPONSE.replace("\"environmentId\":\"env-fixture\"", "\"environmentId\":null"),
            RESPONSE.replace("\"id\":\"paired-fixture\",", ""),
            RESPONSE.replace("\"expiresAt\":2000", "\"expiresAt\":null"),
            RESPONSE.replace("\"id\":\"paired-fixture\"", "\"id\":\"paired-fixture\",\"environmentId\":\"different\""),
            RESPONSE.replace("\"environmentId\":\"env-fixture\"", "\"environmentId\":\"env-fixture\",\"\\u0065nvironmentId\":\"different\""))
        val dir = temp()
        try {
            val store = BotNativeStore(Context(dir))
            bodies.forEach { body ->
                val pair = redeem(body); assertEquals("synthetic-pair-token", pair.token); assertNull(pair.environmentId)
                val added = store.add("https://fixture.example", pair, verified = false)
                assertNull(added.environmentId); assertFalse(added.environmentFromPairing)
                val discovered = store.pinEnvironment(added, "env-fixture")!!
                assertEquals("env-fixture", discovered.environmentId); assertFalse(discovered.environmentFromPairing)
                assertNull(store.pinEnvironment(discovered, "other"))
            }
            assertEquals(bodies.size, BotNativeStore(Context(dir)).pending().size)
        } finally { dir.deleteRecursively() }
    }
    @Test fun provenanceRequiresSameTokenAndSessionAsResponse() {
        val wrongToken = BotPairingSession.fromResponse("different-token", SESSION, "https://fixture.example", RESPONSE.toByteArray())
        val wrongSession = BotPairingSession.fromResponse("synthetic-pair-token", SESSION.replace("paired-fixture", "other"), "https://fixture.example", RESPONSE.toByteArray())
        assertNull(wrongToken.environmentId); assertNull(wrongSession.environmentId)
    }
    @Test fun saveFailuresLeaveOriginalRecordsAndNeverPublishPartialBinding() {
        val dir = temp()
        try {
            val store = BotNativeStore(Context(dir))
            val first = store.add("https://fixture.example", redeem(RESPONSE), verified = false)
            for (fail in listOf({ KeystoreKeyCipher.failNext = true }, { AtomicFile.failNextFinish = true })) {
                fail()
                assertTrue(runCatching { store.add("https://fixture.example", redeem(RESPONSE), verified = false) }.isFailure)
                assertEquals(listOf(first), BotNativeStore(Context(dir)).all())
            }
        } finally { dir.deleteRecursively() }
    }
    @Test fun legacyPushDiscoveryWithRealStoreCannotAuthorizeWorkspaceIdentity() = runBlocking {
        val dir = temp()
        try {
            dir.resolve("woowbot-native-connections.enc").writeText("""[{"id":"11111111-1111-4111-8111-111111111111","origin":"https://fixture.example","token":"synthetic-pair-token","session":${kotlinx.serialization.json.JsonPrimitive(SESSION).toString()},"verified":true}]""")
            val store = BotNativeStore(Context(dir))
            var serverEnvironment = "env-fixture"
            var calls = 0
            var pending = emptySet<BotPushBinding>()
            val transport = BotNativePushTransport { _, method, path, _, beforeSend ->
                beforeSend(); calls++
                check(method == "GET" && path == "/api/auth/session")
                BotPushHttpResponse(200, """{"kind":"session","via":"bearer","id":"paired-fixture","environmentId":"$serverEnvironment","scopes":["client"],"cookieOnly":false,"capabilities":{"woowtechAndroidPush":1},"woowtechAndroidPush":{"nativeDevicePath":"${BotNativePushHttpApi.PATH}","nativeAuth":"bearer","nativeContractVersion":1,"payloadVersion":"1","enabled":true,"ready":true}}""")
            }
            val push = BotNativePushConnections(NativePushStoreAdapter(store), { pending }, transport)
            push.prepare()
            val discovered = BotNativeStore(Context(dir)).all().single()
            assertEquals("env-fixture", discovered.environmentId)
            assertFalse(discovered.environmentFromPairing)
            var identityRequests = 0
            val identityClient = OkHttpClient.Builder().addInterceptor { chain ->
                identityRequests++
                Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(200).message("fixture")
                    .body("{}".toResponseBody("application/json".toMediaType())).build()
            }.build()
            val identity = BotNativeSessionIdentity(identityClient).check(discovered, { store.all().single() }, { 1000 })
            assertTrue(identity is BotNativeSessionIdentity.Result.Rejected)
            assertEquals(BotNativeSessionIdentity.Failure.LOCAL_UNAVAILABLE, (identity as BotNativeSessionIdentity.Result.Rejected).reason)
            assertEquals(0, identityRequests)
            assertEquals(1, push.bindings().size)
            assertTrue(calls > 0)
            pending = push.bindings()
            serverEnvironment = "other-env"
            push.prepare()
            assertEquals(discovered, BotNativeStore(Context(dir)).all().single())
            assertTrue(push.bindings().isEmpty())
            assertEquals(pending, push.unresolvedBindings())
        } finally { dir.deleteRecursively() }
    }
    @Test fun pinCannotPromoteInconsistentMissingEnvironmentProvenance() {
        val dir = temp()
        try {
            dir.resolve("woowbot-native-connections.enc").writeText("""[{"id":"inconsistent","origin":"https://fixture.example","token":"fixture-token","session":"{}","environmentFromPairing":true}]""")
            val store = BotNativeStore(Context(dir))
            val pinned = store.pinEnvironment(store.all().single(), "env-fixture")!!
            assertEquals("env-fixture", pinned.environmentId)
            assertFalse(pinned.environmentFromPairing)
            assertFalse(BotNativeStore(Context(dir)).all().single().environmentFromPairing)
        } finally { dir.deleteRecursively() }
    }
    @Test fun oldPinnedEnvironmentHasNoPairingProvenance() {
        val dir = temp()
        try {
            dir.resolve("woowbot-native-connections.enc").writeText("""[{"id":"legacy-pinned","origin":"https://fixture.example","token":"legacy-fixture-token","session":"{}","environmentId":"old-env","verified":true}]""")
            val store = BotNativeStore(Context(dir)); val old = store.all().single()
            assertFalse(old.environmentFromPairing)
            assertEquals(old, store.pinEnvironment(old, "old-env"))
            assertNull(store.pinEnvironment(old, "other-env"))
            assertFalse(BotNativeStore(Context(dir)).all().single().environmentFromPairing)
        } finally { dir.deleteRecursively() }
    }
    @Test fun oldRecordCanPinForPushButCannotRebind() {
        val dir = temp()
        try {
            dir.resolve("woowbot-native-connections.enc").writeText("""[{"id":"legacy","origin":"https://fixture.example","token":"legacy-fixture-token","session":"{}"}]""")
            val store = BotNativeStore(Context(dir)); val legacy = store.all().single()
            assertNull(legacy.environmentId)
            val discovered = store.pinEnvironment(legacy, "env-fixture")!!
            assertFalse(discovered.environmentFromPairing)
            assertEquals(discovered, BotNativeStore(Context(dir)).all().single())
            assertNull(store.pinEnvironment(discovered, "other"))
            assertNull(store.pinEnvironment(legacy, "other"))
            assertTrue(runCatching { store.add("https://other.example", redeem(RESPONSE), verified = false) }.isFailure)
            assertEquals(listOf(discovered), store.all())
            val current = store.add("https://fixture.example", redeem(RESPONSE), verified = false)
            assertNull(store.pinEnvironment(current, "different"))
            assertEquals(current, store.pinEnvironment(current, "env-fixture"))
            assertEquals(current, BotNativeStore(Context(dir)).all().last())
        } finally { dir.deleteRecursively() }
    }
}

object PairingRestartFixture {
    @JvmStatic fun main(args: Array<String>) {
        val entry = BotNativeStore(Context(java.io.File(args.single()))).pending().single()
        check(entry.environmentFromPairing && entry.environmentId == "env-fixture" && entry.session == SESSION && entry.token == "synthetic-pair-token")
        print("fixture-ok")
    }
}

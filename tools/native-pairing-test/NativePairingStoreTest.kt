package com.wangzan101.mika.woowbot

import android.content.Context
import android.util.AtomicFile
import com.wangzan101.mika.settings.KeystoreKeyCipher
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
                assertNull(added.environmentId); assertFalse(added.environmentFromPairing); assertNull(store.pinEnvironment(added, "env-fixture"))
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
    @Test fun oldRecordIsRetainedAndCannotBeBoundOrRebound() {
        val dir = temp()
        try {
            dir.resolve("woowbot-native-connections.enc").writeText("""[{"id":"legacy","origin":"https://fixture.example","token":"legacy-fixture-token","session":"{}"}]""")
            val store = BotNativeStore(Context(dir)); val legacy = store.all().single()
            assertNull(legacy.environmentId); assertNull(store.pinEnvironment(legacy, "env-fixture"))
            assertEquals(legacy, BotNativeStore(Context(dir)).all().single())
            assertTrue(runCatching { store.add("https://other.example", redeem(RESPONSE), verified = false) }.isFailure)
            assertEquals(listOf(legacy), store.all())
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

package com.wangzan101.mika.woowbot

import java.security.KeyFactory
import java.security.spec.X509EncodedKeySpec
import java.util.Base64
import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Test

/** Public fixture keys are test data only; no test key is installed in the app. */
class BotSignedProfileVerifierTest {
    private val decoder = Base64.getDecoder()
    private fun file(name: String): JsonObject = Json.parseToJsonElement(
        requireNotNull(javaClass.classLoader!!.getResource("woowbot/signed-profile-v3/$name")).readText()
    ).jsonObject
    private fun decode(value: JsonElement?): ByteArray? = if (value == null || value is JsonNull) null else decoder.decode(value.jsonPrimitive.content)

    private fun checkVectors(name: String, raw: Boolean, count: Int) {
        val fixture = file(name)
        val keyId = fixture.getValue("keyId").jsonPrimitive.content
        val key = KeyFactory.getInstance("Ed25519").generatePublic(
            X509EncodedKeySpec(decoder.decode(fixture.getValue("publicKeySPKIBase64").jsonPrimitive.content)))
        val defaults = fixture.getValue("defaults").jsonObject
        val cases = fixture.getValue("cases").jsonArray
        assertEquals(count, cases.size)
        val failed = mutableListOf<String>()
        for (element in cases) {
            val case = element.jsonObject
            val overrides = case["overrides"]?.jsonObject ?: JsonObject(emptyMap())
            val values = defaults + overrides // explicit null overrides, never default them
            val verified = runCatching {
                val session = values.getValue("session").jsonObject
                val scopes = session.getValue("scopes").jsonArray.map { it.jsonPrimitive.content }
                val input = BotSignedProfileVerifier.Inputs(
                    origin = values.getValue("origin").jsonPrimitive.content,
                    session = BotSignedProfileVerifier.NativeSession(
                        session.getValue("origin").jsonPrimitive.content, session.getValue("environmentId").jsonPrimitive.content,
                        session.getValue("kind").jsonPrimitive.content, session.getValue("via").jsonPrimitive.content, scopes),
                    trustedKeys = if ("trustedKeyIds" in overrides) overrides.getValue("trustedKeyIds").jsonArray
                        .associate { id -> id.jsonPrimitive.content to key } else mapOf(keyId to key),
                    minimumReleaseCounter = values.getValue("minimumReleaseCounter").jsonPrimitive.long,
                    now = values.getValue("now").jsonPrimitive.long, trustedClock = true,
                    mode = values.getValue("requiredBootstrapMode").jsonPrimitive.content,
                    assets = values.getValue("assetsBase64").jsonObject.mapNotNull { (k, v) -> decode(v)?.let { k to it } }.toMap(),
                    bootstrap = decode(values["bootstrapBase64"]))
                val document = if (raw) decode(case.getValue("documentBase64"))!!
                    else case.getValue("document").toString().toByteArray()
                BotSignedProfileVerifier.verify(document, input)
            }.getOrNull()
            val expected = case.getValue("expected").jsonPrimitive.content == "verified-no-capabilities"
            if ((verified != null) != expected) failed += case.getValue("name").jsonPrimitive.content
            if (verified != null) {
                assertFalse(verified.fullWorkspace); assertTrue(verified.operations.isEmpty()); assertFalse(verified.runtimeAttestation)
            }
        }
        assertTrue("Mismatching cases: $failed", failed.isEmpty())
    }

    @Test fun rawWireCases() = checkVectors("profile-wire-v3-vectors.json", true, 76)
    @Test fun classicProfileCases() = checkVectors("profile-v2-vectors.json", false, 36)

    @Test fun counterAndGenerationAreRecheckedAtCommit() {
        val fixture = file("profile-wire-v3-vectors.json")
        val d = fixture.getValue("defaults").jsonObject
        val s = d.getValue("session").jsonObject
        val publicKey = KeyFactory.getInstance("Ed25519").generatePublic(
            X509EncodedKeySpec(decoder.decode(fixture.getValue("publicKeySPKIBase64").jsonPrimitive.content)))
        val inputs = BotSignedProfileVerifier.Inputs(
            d.getValue("origin").jsonPrimitive.content,
            BotSignedProfileVerifier.NativeSession(s.getValue("origin").jsonPrimitive.content,
                s.getValue("environmentId").jsonPrimitive.content, s.getValue("kind").jsonPrimitive.content,
                s.getValue("via").jsonPrimitive.content, s.getValue("scopes").jsonArray.map { it.jsonPrimitive.content }),
            mapOf(fixture.getValue("keyId").jsonPrimitive.content to publicKey),
            d.getValue("minimumReleaseCounter").jsonPrimitive.long, d.getValue("now").jsonPrimitive.long, true,
            d.getValue("requiredBootstrapMode").jsonPrimitive.content,
            d.getValue("assetsBase64").jsonObject.mapValues { decode(it.value)!! }, decode(d["bootstrapBase64"]))
        val document = decode(fixture.getValue("cases").jsonArray.first().jsonObject.getValue("documentBase64"))!!
        val store = object : BotProfileCounterStore {
            var floor = BotProfileCounterStore.Floor(0, 0)
            var current = 2L
            var race = false
            override fun read(connectionId: String, environmentId: String) = floor
            override fun commitIfCurrent(connectionId: String, environmentId: String, generation: Long,
                releaseCounter: Long, timeMillis: Long): Boolean {
                if (race) floor = BotProfileCounterStore.Floor(releaseCounter + 1, timeMillis)
                if (generation != current || releaseCounter < floor.releaseCounter || timeMillis < floor.timeMillis) return false
                floor = BotProfileCounterStore.Floor(releaseCounter, timeMillis)
                return true
            }
        }
        assertNull(BotProfileCommit.verifyAndCommit("conn", 1, document, inputs, store))
        assertEquals(0, store.floor.releaseCounter)
        store.race = true
        assertNull(BotProfileCommit.verifyAndCommit("conn", 2, document, inputs, store))
        assertTrue(store.floor.releaseCounter > 0)
        store.race = false
        assertNull(BotProfileCommit.verifyAndCommit("conn", 2, document, inputs, store))
        assertNull(BotProfileCommit.verifyAndCommit("conn", 2, document, inputs.copy(now = inputs.now - 1), store))
        store.floor = BotProfileCounterStore.Floor(0, 0)
        assertNotNull(BotProfileCommit.verifyAndCommit("conn", 2, document, inputs, store))
        assertTrue(store.floor.releaseCounter > 0)
        assertNull(BotProfileCommit.verifyAndCommit("conn", 2, document, inputs.copy(trustedClock = false), store))
    }
}

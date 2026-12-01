package com.wangzan101.mika.woowbot

import android.os.Build
import android.util.Log
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.security.KeyFactory
import java.security.MessageDigest
import java.security.Security
import java.security.Signature
import java.security.spec.X509EncodedKeySpec
import java.util.Base64
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import org.junit.runner.RunWith
import org.junit.runners.Parameterized

/** Test APK assets only. No network, page, handler, product key, or production trust store. */
@Suppress("UNCHECKED_CAST")
private object WireDeviceFixture {
    private const val hash = "8ecbf65a3737080ee0eced62497624237a9911bafbcd6950841f44fab0fb5268"
    private fun obj(value: Any?) = value as Map<String, Any?>
    private val decoder = Base64.getDecoder()
    fun decode(value: Any?) = decoder.decode(value as String)
    private val fixture: Map<String, Any?> by lazy {
        val bytes = InstrumentationRegistry.getInstrumentation().context.assets
            .open("woowbot/signed-profile-v3/profile-wire-v3-vectors.json").use { it.readBytes() }
        val digest = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it.toInt() and 255) }
        check(digest == hash) { "original fixture hash mismatch: $digest" }
        obj(BotProfileJson.parse(bytes, 500000)).also {
            check(it["revision"] == "20261201-signed-profile-wire-v3-vectors-1")
            check((it["cases"] as List<*>).size == 76)
        }
    }
    val cases: List<Map<String, Any?>> get() = (fixture["cases"] as List<*>).map { obj(it) }
    val key: ByteArray get() = decode(fixture["publicKeySPKIBase64"])
    fun document(case: Map<String, Any?>): ByteArray = decode(case["documentBase64"])
    fun inputs(case: Map<String, Any?>): BotSignedProfileVerifier.Inputs {
        val values = obj(fixture["defaults"]) + obj(case["overrides"])
        val session = obj(values["session"])
        return BotSignedProfileVerifier.Inputs(values["origin"] as String,
            BotSignedProfileVerifier.NativeSession(session["origin"] as String, session["environmentId"] as String,
                session["kind"] as String, session["via"] as String, (session["scopes"] as List<*>).map { it as String }),
            mapOf(fixture["keyId"] as String to key), values["minimumReleaseCounter"] as Long,
            values["now"] as Long, true, values["requiredBootstrapMode"] as String,
            obj(values["assetsBase64"]).mapValues { decode(it.value) }, decode(values["bootstrapBase64"]))
    }
    data class Probe(val usable: Boolean, val detail: String)
    fun probe(): Probe {
        val signed = obj(obj(BotProfileJson.parse(document(cases.first()), 49152))["signed"])
        val payload = decode(signed["payloadBase64"])
        val signature = decode(signed["signatureBase64"])
        val tampered = payload.copyOf().also { it[0] = (it[0].toInt() xor 1).toByte() }
        val statuses = mutableListOf<String>()
        var usable = false
        for (provider in Security.getProviders()) {
            var phase = "KeyFactory"
            val result = runCatching {
                val factory = KeyFactory.getInstance("Ed25519", provider)
                phase = "SPKI-import"
                val imported = factory.generatePublic(X509EncodedKeySpec(key))
                phase = "Signature"
                fun verify(message: ByteArray): Boolean {
                    val verifier = Signature.getInstance("Ed25519", provider)
                    verifier.initVerify(imported); verifier.update(message); return verifier.verify(signature)
                }
                val valid = verify(payload)
                val invalid = verify(tampered)
                if (valid && !invalid) usable = true
                "SPKI=ok valid=$valid tampered=$invalid"
            }.getOrElse { "$phase=${it.javaClass.simpleName}" }
            statuses.add("${provider.name}:$result")
        }
        val candidateValid = BotSignedProfileVerifier.verifyEd25519(key, payload, signature)
        val candidateTampered = BotSignedProfileVerifier.verifyEd25519(key, tampered, signature)
        usable = usable && candidateValid && !candidateTampered
        val detail = "API=${Build.VERSION.SDK_INT} candidateValid=$candidateValid candidateTampered=$candidateTampered ${statuses.joinToString("; ")}"
        Log.i("ProfileWireV3", "PROVIDER usable=$usable $detail")
        return Probe(usable, detail)
    }
}

@RunWith(AndroidJUnit4::class)
class BotSignedProfileProviderDeviceTest {
    @Test fun providerAndSpkiKnownAnswer() {
        val probe = WireDeviceFixture.probe()
        val first = WireDeviceFixture.cases.first()
        val document = WireDeviceFixture.document(first)
        val input = WireDeviceFixture.inputs(first)
        if (!probe.usable) {
            assertNull("Verifier must fail closed without a compatible provider", BotSignedProfileVerifier.verify(document, input))
            fail("NO_COMPATIBLE_ED25519_SPKI_PROVIDER: ${probe.detail}; no vectors claimed passed")
        }
        assertNotNull("Positive signed fixture must verify", BotSignedProfileVerifier.verify(document, input))
        assertNull("Missing pinned test key must reject", BotSignedProfileVerifier.verify(document, input.copy(trustedKeys = emptyMap())))
    }
}

/** Each original case is a separate instrumentation result, including its number and name. */
@RunWith(Parameterized::class)
class BotSignedProfileWireDeviceTest(private val index: Int, private val caseName: String) {
    companion object {
        @JvmStatic
        @Parameterized.Parameters(name = "{index}: {1}")
        fun parameters(): List<Array<Any>> = WireDeviceFixture.cases.mapIndexed { index, case ->
            arrayOf(index, case["name"] as String)
        }
    }
    @Test fun originalBytesAndExpected() {
        val case = WireDeviceFixture.cases[index]
        val expected = case["expected"] as String
        val probe = WireDeviceFixture.probe()
        if (!probe.usable) {
            val first = WireDeviceFixture.cases.first()
            assertNull("Verifier must fail closed", BotSignedProfileVerifier.verify(WireDeviceFixture.document(first), WireDeviceFixture.inputs(first)))
            val message = "NO_COMPATIBLE_ED25519_SPKI_PROVIDER API=${Build.VERSION.SDK_INT} vector=${index + 1} expected=$expected actual=NOT_RUN $caseName; ${probe.detail}"
            Log.e("ProfileWireV3", message)
            fail(message)
        }
        val proof = BotSignedProfileVerifier.verify(WireDeviceFixture.document(case), WireDeviceFixture.inputs(case))
        val actual = if (proof == null) "PROFILE_UNVERIFIED" else "verified-no-capabilities"
        if (proof != null) {
            assertFalse(proof.fullWorkspace); assertTrue(proof.operations.isEmpty()); assertFalse(proof.runtimeAttestation)
        }
        val result = "API=${Build.VERSION.SDK_INT} vector=${index + 1} name=$caseName expected=$expected actual=$actual"
        Log.i("ProfileWireV3", result)
        assertTrue(result, actual == expected)
    }
}

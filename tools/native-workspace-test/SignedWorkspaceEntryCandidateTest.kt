package com.wangzan101.mika.woowbot

import java.io.File
import java.security.MessageDigest
import java.util.Base64
import java.util.concurrent.Executor
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.*
import org.junit.Test

/** Test-only verifier, fixture key and interceptor; none is release trust. */
class SignedWorkspaceEntryCandidateTest {
    @Suppress("UNCHECKED_CAST") private fun obj(v: Any?) = v as Map<String, Any?>
    private fun decode(v: Any?) = Base64.getDecoder().decode(v as String)
    private fun run(tamper: Boolean, trust: Boolean): Pair<BotNativeWorkspaceEntryCandidate.Block, Int> {
        val bytes = File(System.getProperty("workspace.fixture.root"), "app/src/test/resources/woowbot/signed-profile-v3/profile-wire-v3-vectors.json").readBytes()
        assertEquals("8ecbf65a3737080ee0eced62497624237a9911bafbcd6950841f44fab0fb5268",
            MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it.toInt() and 255) })
        val fixture = obj(BotProfileJson.parse(bytes, 500000)); val defaults = obj(fixture["defaults"])
        val origin = defaults["origin"] as String; val session = obj(defaults["session"])
        val environment = session["environmentId"] as String; val now = defaults["now"] as Long
        val connection = BotNativeConnection("synthetic-connection", origin, "synthetic-token",
            """{"id":"synthetic-session","scopes":["client"],"expiresAt":${now + 100000}}""", environment,
            verified = true, environmentFromPairing = true)
        val native = BotNativeSessionIdentity(OkHttpClient.Builder().addInterceptor { chain ->
            assertEquals("Bearer synthetic-token", chain.request().header("Authorization")); assertNull(chain.request().header("Cookie"))
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(200).message("synthetic")
                .body("""{"kind":"session","via":"bearer","id":"synthetic-session","environmentId":"$environment","scopes":["client"],"expiresAt":${now + 100000}}""".toResponseBody()).build()
        }.build())
        val selection = BotNativeWorkspaceEntryCandidate.Selection(connection, 1)
        var verified = 0
        val entry = BotNativeWorkspaceEntryCandidate.syntheticForTest(native) { selected, checked ->
            val keys = if (trust) mapOf(fixture["keyId"] as String to decode(fixture["publicKeySPKIBase64"])) else emptyMap()
            val input = BotSignedProfileVerifier.Inputs(checked.origin,
                BotSignedProfileVerifier.NativeSession(checked.origin, checked.environmentId, "session", "bearer", checked.scopes.toList()),
                keys, defaults["minimumReleaseCounter"] as Long, now, true, defaults["requiredBootstrapMode"] as String,
                obj(defaults["assetsBase64"]).mapValues { decode(it.value) }, decode(defaults["bootstrapBase64"]))
            val document = decode(obj((fixture["cases"] as List<*>).first())["documentBase64"])
            if (tamper) document[document.lastIndex / 2] = (document[document.lastIndex / 2].toInt() xor 1).toByte()
            val proof = BotSignedProfileVerifier.verify(document, input)
            if (proof == null) null else {
                verified++; assertFalse(proof.fullWorkspace); assertTrue(proof.operations.isEmpty()); assertFalse(proof.runtimeAttestation)
                // The verifier checked classic-iife manifest v2 and core policy; this remains a test observation.
                BotNativeWorkspaceEntryCandidate.ProfileObservation(checked.connectionId, checked.origin, checked.environmentId,
                    checked.sessionId, selected.generation, checked.scopes, 2, BotNativeWorkspaceRoutes.POLICY,
                    proof.releaseCounter, proof.expiresAtMs)
            }
        }
        return entry.beforeRendererHello({ selection }, { now }, Executor { it.run() }).toCompletableFuture().get() to verified
    }

    @Test fun validSyntheticSignatureStillCannotAuthorizeRendererHello() {
        val (result, verified) = run(tamper = false, trust = true)
        assertEquals(1, verified); assertEquals(BotNativeWorkspaceEntryCandidate.Block.OWNER_UNAVAILABLE, result)
    }

    @Test fun tamperingAndMissingTrustFailBeforeHello() {
        for ((tamper, trust) in listOf(true to true, false to false)) {
            val (result, verified) = run(tamper, trust)
            assertEquals(0, verified); assertEquals(BotNativeWorkspaceEntryCandidate.Block.PROFILE_REJECTED, result)
        }
    }
}

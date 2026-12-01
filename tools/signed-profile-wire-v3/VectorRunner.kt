package com.wangzan101.mika.woowbot

import java.io.File
import java.security.MessageDigest
import java.util.Base64

// Offline-only harness. Reads the original fixture's documentBase64 without JSON reserialization.
@Suppress("UNCHECKED_CAST")
fun main(args: Array<String>) {
    require(args.size == 1)
    val bytes = File(args[0]).readBytes()
    val hash = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it.toInt() and 255) }
    check(hash == "8ecbf65a3737080ee0eced62497624237a9911bafbcd6950841f44fab0fb5268")
    fun obj(value: Any?) = value as Map<String, Any?>
    val fixture = obj(BotProfileJson.parse(bytes, 500000))
    val defaults = obj(fixture["defaults"])
    val keyId = fixture["keyId"] as String
    val decoder = Base64.getDecoder()
    fun decode(v: Any?) = decoder.decode(v as String)
    val publicKey = decode(fixture["publicKeySPKIBase64"])
    val cases = fixture["cases"] as List<*>
    check(cases.size == 76)
    var mismatches = 0
    cases.forEachIndexed { index, element ->
        val case = obj(element)
        val values = defaults + obj(case["overrides"])
        val session = obj(values["session"])
        val input = BotSignedProfileVerifier.Inputs(
            values["origin"] as String,
            BotSignedProfileVerifier.NativeSession(session["origin"] as String, session["environmentId"] as String,
                session["kind"] as String, session["via"] as String, (session["scopes"] as List<*>).map { it as String }),
            mapOf(keyId to publicKey), values["minimumReleaseCounter"] as Long, values["now"] as Long, true,
            values["requiredBootstrapMode"] as String,
            obj(values["assetsBase64"]).mapValues { decode(it.value) }, decode(values["bootstrapBase64"]))
        val document = decode(case["documentBase64"])
        val proof = BotSignedProfileVerifier.verify(document, input)
        val actual = if (proof == null) "PROFILE_UNVERIFIED" else "verified-no-capabilities"
        if (proof != null) check(!proof.fullWorkspace && proof.operations.isEmpty() && !proof.runtimeAttestation)
        val expected = case["expected"] as String
        val ok = actual == expected
        if (!ok) mismatches++
        println("%02d | %s | expected=%s | actual=%s | %s".format(index + 1, case["name"], expected, actual, if (ok) "PASS" else "FAIL"))
        if (index == 0) {
            check(BotSignedProfileVerifier.verify(document, input.copy(trustedKeys = emptyMap())) == null)
            check(BotSignedProfileVerifier.verify(document, input.copy(trustedClock = false)) == null)
            check(BotSignedProfileVerifier.verify(document, input.copy(bootstrap = byteArrayOf(0))) == null)
            val store = object : BotProfileCounterStore {
                var floor = BotProfileCounterStore.Floor(0, 0)
                var currentGeneration = 2L
                var race = false
                override fun read(connectionId: String, environmentId: String) = floor
                override fun commitIfCurrent(connectionId: String, environmentId: String, generation: Long,
                    releaseCounter: Long, timeMillis: Long): Boolean {
                    if (race) floor = BotProfileCounterStore.Floor(releaseCounter + 1, timeMillis)
                    if (generation != currentGeneration || releaseCounter < floor.releaseCounter || timeMillis < floor.timeMillis) return false
                    floor = BotProfileCounterStore.Floor(releaseCounter, timeMillis)
                    return true
                }
            }
            check(BotProfileCommit.verifyAndCommit("test", 1, document, input, store) == null)
            store.race = true
            check(BotProfileCommit.verifyAndCommit("test", 2, document, input, store) == null)
            store.race = false
            check(BotProfileCommit.verifyAndCommit("test", 2, document, input, store) == null)
            store.floor = BotProfileCounterStore.Floor(0, input.now + 1)
            check(BotProfileCommit.verifyAndCommit("test", 2, document, input, store) == null)
            store.floor = BotProfileCounterStore.Floor(0, 0)
            check(BotProfileCommit.verifyAndCommit("test", 2, document, input, store) != null)
        }
    }
    println("TOTAL ${cases.size} mismatches=$mismatches")
    check(mismatches == 0)
}

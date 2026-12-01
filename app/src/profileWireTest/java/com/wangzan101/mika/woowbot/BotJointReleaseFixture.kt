package com.wangzan101.mika.woowbot

import java.security.MessageDigest
import java.util.Base64

/** Parser for the immutable public synthetic vectors. Shallow overrides match the published runner. */
internal class BotJointReleaseFixture(bytes: ByteArray) {
    companion object {
        const val SHA256 = "4441bf2f3a3b3fd34da993cba52860a3fb274cef280264de04ed73eeddf2ad22"
        @Suppress("UNCHECKED_CAST") fun obj(v: Any?) = v as Map<String, Any?>
        private fun decode(v: Any?) = Base64.getDecoder().decode(v as String)
    }
    private val root: Map<String, Any?>
    val cases: List<Map<String, Any?>>
    init {
        val hash = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it.toInt() and 255) }
        require(hash == SHA256)
        root = obj(BotProfileJson.parse(bytes, 100000)); require(root["revision"] == "20261201-joint-release-v1-vectors-1")
        cases = (root["cases"] as List<*>).map { obj(it) }; require(cases.size == 43 && cases.count { it["expected"] == "verified-no-capabilities" } == 3)
    }
    fun input(index: Int): BotJointReleaseVerifier.Input {
        val v = obj(root["defaults"]) + obj(cases[index]["overrides"])
        val b = obj(v["binding"])
        val binding = BotJointReleaseVerifier.Binding(b["active"] as Boolean, b["selected"] as Boolean, b["sessionId"] as String,
            b["generation"] as Long, b["revision"] as Long, b["expiresAtMs"] as Long, b["kind"] as String, b["via"] as String,
            (b["scopes"] as List<*>).map { it as String }, b["origin"] as String, b["environmentId"] as String)
        val id = root["keyId"] as String
        val ids = (v["trustedKeyIds"] as? List<*>) ?: listOf(id)
        require(ids.all { it == id })
        val files = obj(v["filesBase64"]).mapValues { decode(it.value) }
        return BotJointReleaseVerifier.Input(decode(v["jointEnvelopeBase64"]), decode(v["packageEnvelopeBase64"]),
            decode(v["manifestBase64"]), decode(v["profileDocumentBase64"]), obj(v["sourceBase64"]).mapValues { decode(it.value) },
            v["bootstrapBase64"]?.let { decode(it) }, { name -> requireNotNull(files[name]) },
            ids.associate { id to decode(root["publicKeySPKIBase64"]) }, v["expectedServerBundleSHA256"] as String,
            v["requiredBootstrapMode"] as String, { binding }, { v["minimumReleaseCounter"] as Long }, { v["now"] as Long })
    }
}

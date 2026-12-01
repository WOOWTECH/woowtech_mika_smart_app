package com.wangzan101.mika.woowbot

import java.security.MessageDigest
import java.util.Base64

/** Test-only signed approval over the original 284 archived revision2 assets. */
internal object BotRevision2SignedAssets {
    const val SHA256 = "c9b730f81703357d8ea355cd27164cc8882d08ee0b289a79fa06b80fbb4d5b39"
    @Suppress("UNCHECKED_CAST") private fun obj(value: Any?) = value as Map<String, Any?>
    private fun decode(value: Any?) = Base64.getDecoder().decode(value as String)
    fun verify(bytes: ByteArray, files: Map<String, ByteArray>): Map<String, ByteArray> {
        val digest = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it.toInt() and 255) }
        require(bytes.size == 194259 && digest == SHA256 && files.size == 284)
        val f = obj(BotProfileJson.parse(bytes, 1048576))
        require(f["revision"] == "20261201-revision2-joint-test-1")
        val b = obj(f["binding"])
        val binding = BotJointReleaseVerifier.Binding(b["active"] as Boolean, b["selected"] as Boolean, b["sessionId"] as String,
            b["generation"] as Long, b["revision"] as Long, b["expiresAtMs"] as Long, b["kind"] as String, b["via"] as String,
            (b["scopes"] as List<*>).map { it as String }, b["origin"] as String, b["environmentId"] as String)
        require(binding.origin == "https://ha-revision2-fixture.invalid")
        val input = BotJointReleaseVerifier.Input(decode(f["jointEnvelopeBase64"]), decode(f["packageEnvelopeBase64"]),
            decode(f["manifestBase64"]), decode(f["profileDocumentBase64"]),
            obj(f["sourceBase64"]).mapValues { decode(it.value) }, f["bootstrapBase64"]?.let { decode(it) },
            { name -> requireNotNull(files[name]) }, mapOf(f["keyId"] as String to decode(f["publicKeySPKIBase64"])),
            f["expectedServerBundleSHA256"] as String, f["requiredBootstrapMode"] as String, { binding },
            { f["minimumReleaseCounter"] as Long }, { f["now"] as Long })
        val prefix = "/api/native-workspace/joint-release/v1"
        val jointHash = MessageDigest.getInstance("SHA-256").digest(input.joint).joinToString("") { "%02x".format(it.toInt() and 255) }
        val base = "$prefix/$jointHash"
        var fetchedAssets = 0
        val transport = object : BotJointReleaseAcquisition.Transport {
            override fun get(origin: String, path: String, token: String, type: String, limit: Int, remainingMs: Long): ByteArray {
                check(origin == binding.origin && token == "synthetic-token" && remainingMs > 0)
                val result = when {
                    path == prefix -> ("""{"v":1,"jointEnvelopeBase64":"${f["jointEnvelopeBase64"]}","packageEnvelopeBase64":"${f["packageEnvelopeBase64"]}","profileDocumentBase64":"${f["profileDocumentBase64"]}"}""").toByteArray()
                    path == "$base/candidate.json" -> input.manifest
                    path.startsWith("$base/sources/") -> requireNotNull(input.sources[path.substringAfterLast('/')])
                    path == "$base/bootstrap-iife.js" -> requireNotNull(input.bootstrap)
                    path.startsWith("$base/assets/") -> { fetchedAssets++; requireNotNull(files[path.removePrefix("$base/assets/")]) }
                    else -> error("unexpected synthetic route")
                }
                check(type == if (path == prefix || path.endsWith("candidate.json")) "application/json" else "application/octet-stream")
                check(result.size <= limit)
                return result.copyOf()
            }
        }
        val config = BotJointReleaseAcquisition.Config({ BotJointReleaseAcquisition.Authority(binding, "synthetic-token") },
            input.clock, input.floor, input.keys, input.bundle, input.mode, transport)
        val verified = checkNotNull(BotJointReleaseAcquisition.acquire(config))
        check(fetchedAssets == 284)
        check(!verified.productEnabled && !verified.fullWorkspace && verified.operations.isEmpty())
        val result = files.mapValues { (name, original) ->
            requireNotNull(verified.asset(name)).also { check(it.contentEquals(original)) }
        }
        val corrupt = files.getValue("web/index.html").copyOf().apply { this[0] = (this[0].toInt() xor 1).toByte() }
        check(BotJointReleaseVerifier.verify(input.copy(readAsset = { name ->
            if (name == "web/index.html") corrupt else requireNotNull(files[name])
        })) == null)
        return result
    }
}

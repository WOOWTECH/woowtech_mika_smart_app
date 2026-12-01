package com.wangzan101.mika.woowbot

import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.security.KeyFactory
import java.security.Security
import java.security.Signature
import java.security.spec.X509EncodedKeySpec
import java.util.Base64

/** Offline candidate only. No endpoint, trust roots, counter store, or product handler is installed. */
internal object BotSignedProfileVerifier {
    data class NativeSession(val origin: String, val environmentId: String, val kind: String,
        val via: String, val scopes: List<String>)
    data class Inputs(val origin: String, val session: NativeSession, val trustedKeys: Map<String, ByteArray>,
        val minimumReleaseCounter: Long, val now: Long, val trustedClock: Boolean,
        val mode: String, val assets: Map<String, ByteArray>, val bootstrap: ByteArray?)
    class Proof internal constructor(val releaseCounter: Long, val expiresAtMs: Long,
        val verifiedBootstrapSource: String?, private val sourceSnapshots: Map<String, ByteArray>) {
        val fullWorkspace: Boolean = false
        val operations: List<String> = emptyList()
        val runtimeAttestation: Boolean = false

        /** Return a defensive copy of the exact source bytes whose digest was verified. */
        fun sourceAsset(name: String): ByteArray? = sourceSnapshots[name]?.copyOf()
    }
    private val sourceNames = listOf("bootstrap.mjs", "file-fetch.mjs", "renderer-client.mjs")
    private val digestPattern = Regex("[a-f0-9]{64}")
    private val keyPattern = Regex("[A-Za-z0-9][A-Za-z0-9._-]{0,63}")
    private const val maxSafe = 9007199254740991L

    /** Call with response bytes. Caller must independently validate session, time and selected generation;
     * atomically recheck and persist the counter before using this proof. */
    fun verify(documentBytes: ByteArray, inputs: Inputs): Proof? = runCatching {
        require(inputs.trustedClock && inputs.now in 0..maxSafe && inputs.minimumReleaseCounter in 1..maxSafe)
        require(inputs.mode == "source-modules" || inputs.mode == "classic-iife")
        require(BotOrigin.parse(inputs.origin).value == inputs.origin && inputs.origin.startsWith("https://"))
        val session = inputs.session
        require(session.origin == inputs.origin && session.kind == "session" && session.via == "bearer" && "client" in session.scopes)
        require(session.environmentId.isNotEmpty() && BotProfileJson.wellFormed(session.environmentId) &&
            session.environmentId.toByteArray(StandardCharsets.UTF_8).size <= 256)
        val document = obj(BotProfileJson.parse(documentBytes, 49152), "environmentId", "signed")
        require(document["environmentId"] == session.environmentId)
        val signed = obj(document["signed"], "v", "algorithm", "keyId", "payloadBase64", "signatureBase64")
        require(signed["v"] == 1L && signed["algorithm"] == "Ed25519")
        val keyId = signed["keyId"] as String
        require(keyPattern.matches(keyId))
        val key = requireNotNull(inputs.trustedKeys[keyId])
        val payload = decode(signed["payloadBase64"], 32768)
        val signature = decode(signed["signatureBase64"], 64); require(signature.size == 64)
        // Signature is over the exact decoded bytes, without prehash or reserialization.
        require(verifyEd25519(key, payload, signature))
        val version = if (inputs.mode == "classic-iife") 2L else 1L
        val required = mutableListOf("manifestVersion", "releaseCounter", "expiresAtMs", "routePolicy",
            "serverBundleSHA256", "assets", "fullWorkspace", "operations")
        if (version == 2L) required.add("bootstrap")
        val manifest = obj(BotProfileJson.parse(payload, 32768), *required.toTypedArray())
        require(manifest["manifestVersion"] == version && manifest["routePolicy"] == "woow.native-workspace.core.v1.2")
        require(manifest["fullWorkspace"] == false && manifest["operations"] == emptyList<Any>())
        val counter = manifest["releaseCounter"] as Long
        require(counter >= inputs.minimumReleaseCounter)
        val expiresAtMs = manifest["expiresAtMs"] as Long
        require(expiresAtMs > inputs.now)
        require(digestPattern.matches(manifest["serverBundleSHA256"] as String))
        val assets = obj(manifest["assets"], *sourceNames.toTypedArray())
        val sourceSnapshots = mutableMapOf<String, ByteArray>()
        for (name in sourceNames) {
            val expected = assets[name] as String; require(digestPattern.matches(expected))
            val bytes = requireNotNull(inputs.assets[name]); require(bytes.size <= 2097152)
            val snapshot = bytes.copyOf()
            require(sha(snapshot) == expected)
            sourceSnapshots[name] = snapshot
        }
        val source = if (version == 2L) {
            val b = obj(manifest["bootstrap"], "format", "name", "bytes", "sha256", "globalName", "sourceAssets")
            require(b["format"] == "classic-iife" && b["name"] == "bootstrap-iife.js" && b["globalName"] == "WorkspaceBootstrapCandidate")
            require(b["sourceAssets"] == sourceNames)
            val length = b["bytes"] as Long; require(length in 1..65536)
            val hash = b["sha256"] as String; require(digestPattern.matches(hash))
            val bytes = requireNotNull(inputs.bootstrap)
            require(bytes.size <= 65536 && bytes.size.toLong() == length)
            val snapshot = bytes.copyOf()
            require(sha(snapshot) == hash)
            StandardCharsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT).decode(ByteBuffer.wrap(snapshot)).toString()
        } else null
        Proof(counter, expiresAtMs, source, sourceSnapshots)
    }.getOrNull()

    @Suppress("UNCHECKED_CAST")
    private fun obj(value: Any?, vararg keys: String): Map<String, Any?> {
        val v = value as? Map<*, *> ?: error("not an object")
        require(v.keys == keys.toSet())
        return v as Map<String, Any?>
    }
    private fun decode(value: Any?, max: Int): ByteArray {
        val text = value as String
        require(text.length <= 4 * ((max + 2) / 3))
        val bytes = Base64.getDecoder().decode(text)
        require(bytes.size <= max && Base64.getEncoder().encodeToString(bytes) == text)
        return bytes
    }
    /** Accept only the canonical RFC 8410 Ed25519 SubjectPublicKeyInfo encoding. */
    internal fun verifyEd25519(spki: ByteArray, payload: ByteArray, signature: ByteArray): Boolean = runCatching {
        val prefix = byteArrayOf(0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0x00)
        require(spki.size == 44 && spki.copyOfRange(0, 12).contentEquals(prefix) && signature.size == 64)
        // A provider must support both SPKI import and verification. Android's
        // default factory can be Keystore-only; do not infer support from API level.
        Security.getProviders().any { provider ->
            runCatching {
                val key = KeyFactory.getInstance("Ed25519", provider).generatePublic(X509EncodedKeySpec(spki))
                val verifier = Signature.getInstance("Ed25519", provider)
                verifier.initVerify(key)
                verifier.update(payload)
                verifier.verify(signature)
            }.getOrDefault(false)
        }
    }.getOrDefault(false)
    private fun sha(bytes: ByteArray): String = MessageDigest.getInstance("SHA-256").digest(bytes)
        .joinToString("") { "%02x".format(it.toInt() and 0xff) }
}

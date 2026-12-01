package com.wangzan101.mika.woowbot

import java.io.File
import java.security.KeyFactory
import java.security.Security
import java.security.Signature
import java.util.Base64

// Original fixture's first signature and exact payload bytes. Offline JVM only.
@Suppress("UNCHECKED_CAST")
fun main(args: Array<String>) {
    fun obj(value: Any?) = value as Map<String, Any?>
    fun decode(value: Any?) = Base64.getDecoder().decode(value as String)
    val fixture = obj(BotProfileJson.parse(File(args.single()).readBytes(), 500000))
    val key = decode(fixture["publicKeySPKIBase64"])
    val first = obj((fixture["cases"] as List<*>).first())
    val document = obj(BotProfileJson.parse(decode(first["documentBase64"]), 49152))
    val signed = obj(document["signed"])
    val payload = decode(signed["payloadBase64"])
    val signature = decode(signed["signatureBase64"])
    fun checkVerify(k: ByteArray, m: ByteArray, s: ByteArray) = BotSignedProfileVerifier.verifyEd25519(k, m, s)
    check(checkVerify(key, payload, signature))
    check(!checkVerify(key, payload.copyOf().also { it[0] = (it[0].toInt() xor 1).toByte() }, signature))
    check(!checkVerify(key, payload, signature.copyOf().also { it[0] = (it[0].toInt() xor 1).toByte() }))
    check(!checkVerify(key.copyOf().also { it[43] = (it[43].toInt() xor 1).toByte() }, payload, signature))
    for (i in 0 until 12) {
        check(!checkVerify(key.copyOf().also { it[i] = (it[i].toInt() xor 1).toByte() }, payload, signature))
    }
    check(!checkVerify(key.copyOf(43), payload, signature))
    check(!checkVerify(key + byteArrayOf(0), payload, signature))
    check(!checkVerify(key, payload, signature.copyOf(63)))
    check(!checkVerify(key, payload, signature + byteArrayOf(0)))
    val providers = Security.getProviders().toList()
    fun hasPlatformEd25519() = Security.getProviders().any { provider ->
        runCatching { KeyFactory.getInstance("Ed25519", provider) }.isSuccess ||
            runCatching { Signature.getInstance("Ed25519", provider) }.isSuccess
    }
    try {
        providers.filter { provider ->
            runCatching { KeyFactory.getInstance("Ed25519", provider) }.isSuccess ||
                runCatching { Signature.getInstance("Ed25519", provider) }.isSuccess
        }.forEach { Security.removeProvider(it.name) }
        check(!hasPlatformEd25519())
        check(checkVerify(key, payload, signature))
        check(!checkVerify(key, payload, signature.copyOf().also { it[0] = (it[0].toInt() xor 1).toByte() }))
    } finally {
        providers.forEachIndexed { i, provider ->
            if (Security.getProvider(provider.name) == null) Security.insertProviderAt(provider, i + 1)
        }
    }
    println("PASS Tink NO_PREFIX known answer without JCA Ed25519; tampering, SPKI and lengths rejected")
}

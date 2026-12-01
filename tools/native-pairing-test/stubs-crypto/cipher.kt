package com.wangzan101.mika.settings

import java.io.IOException
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/** Synthetic fixed key for a JVM integrity fixture; never use for real data. */
class KeystoreKeyCipher(@Suppress("UNUSED_PARAMETER") alias: String, @Suppress("UNUSED_PARAMETER") createIfMissing: Boolean = true) {
    private val key = SecretKeySpec(ByteArray(16) { (it + 1).toByte() }, "AES")
    fun encrypt(bytes: ByteArray): ByteArray {
        if (failNext) { failNext = false; throw IOException("synthetic encryption failure") }
        lastPlainSize = bytes.size
        val nonce = ByteArray(12).also { SecureRandom().nextBytes(it) }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key, GCMParameterSpec(128, nonce))
        return (nonce + cipher.doFinal(bytes) + ByteArray(extraBytes)).also { lastCipherSize = it.size }
    }
    fun decrypt(bytes: ByteArray): ByteArray {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, bytes, 0, 12))
        return cipher.doFinal(bytes, 12, bytes.size - 12)
    }
    companion object { var failNext = false; var extraBytes = 0; var lastPlainSize = 0; var lastCipherSize = 0 }
}
fun ensureKeystoreKey(@Suppress("UNUSED_PARAMETER") alias: String, @Suppress("UNUSED_PARAMETER") createIfMissing: Boolean) = Unit
fun existingKeystoreKeyCipher(alias: String) = KeystoreKeyCipher(alias, createIfMissing = false)

package com.wangzan101.mika.settings
import java.io.IOException
/** Deliberately non-cryptographic: synthetic fixtures only. */
class KeystoreKeyCipher(@Suppress("UNUSED_PARAMETER") alias: String, private val createIfMissing: Boolean = true) {
    fun encrypt(bytes: ByteArray): ByteArray {
        resolveKey(createIfMissing)
        if (failNext) { failNext = false; throw IOException("fixture encryption failure") }
        lastPlainSize = bytes.size
        val encrypted = bytes + ByteArray(extraBytes)
        lastCipherSize = encrypted.size
        return encrypted
    }
    fun decrypt(bytes: ByteArray): ByteArray {
        resolveKey(createIfMissing)
        return if (extraBytes > 0 && bytes.size >= extraBytes &&
            bytes.takeLast(extraBytes).all { it == 0.toByte() }) bytes.copyOf(bytes.size - extraBytes) else bytes
    }
    companion object {
        var failNext = false; var extraBytes = 0; var lastPlainSize = 0; var lastCipherSize = 0
        @Volatile var keyAvailable = true
        @Volatile var keyGenerations = 0
        @Synchronized fun resolveKey(createIfMissing: Boolean) {
            if (!keyAvailable) {
                if (!createIfMissing) throw IOException("synthetic missing key")
                keyAvailable = true; keyGenerations++
            }
        }
    }
}
fun ensureKeystoreKey(@Suppress("UNUSED_PARAMETER") alias: String, createIfMissing: Boolean) =
    KeystoreKeyCipher.resolveKey(createIfMissing)
fun existingKeystoreKeyCipher(alias: String) = KeystoreKeyCipher(alias, createIfMissing = false)

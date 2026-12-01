package com.wangzan101.mika.settings
import java.io.IOException
/** Deliberately non-cryptographic: synthetic fixtures only. */
class KeystoreKeyCipher(@Suppress("UNUSED_PARAMETER") alias: String, private val existingOnly: Boolean = false) {
    fun encrypt(bytes: ByteArray): ByteArray {
        resolveKey(!existingOnly, existingOnly)
        encryptHook?.invoke()
        if (failNext) { failNext = false; throw IOException("fixture encryption failure") }
        lastPlainSize = bytes.size
        val encrypted = bytes + ByteArray(extraBytes)
        lastCipherSize = encrypted.size
        return encrypted
    }
    fun decrypt(bytes: ByteArray): ByteArray {
        resolveKey(!existingOnly, existingOnly)
        decryptHook?.invoke()
        return if (extraBytes > 0 && bytes.size >= extraBytes &&
            bytes.takeLast(extraBytes).all { it == 0.toByte() }) bytes.copyOf(bytes.size - extraBytes) else bytes
    }
    companion object {
        var failNext = false; var extraBytes = 0; var lastPlainSize = 0; var lastCipherSize = 0
        @Volatile var encryptHook: (() -> Unit)? = null; @Volatile var decryptHook: (() -> Unit)? = null
        @Volatile var keyAvailable = true; @Volatile var invalidAlias = false; @Volatile var keyGenerations = 0
        @Synchronized fun resolveKey(create: Boolean, strict: Boolean) {
            if (invalidAlias && strict) throw IOException("synthetic invalid alias")
            if (!keyAvailable || invalidAlias) {
                if (!create) throw IOException("synthetic missing key")
                keyAvailable = true; invalidAlias = false; keyGenerations++
            }
        }
    }
}
fun ensureKeystoreKey(@Suppress("UNUSED_PARAMETER") alias: String, createIfMissing: Boolean) =
    KeystoreKeyCipher.resolveKey(createIfMissing, true)
fun existingKeystoreKeyCipher(alias: String) = KeystoreKeyCipher(alias, existingOnly = true)

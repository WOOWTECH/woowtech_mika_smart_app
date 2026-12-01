package com.wangzan101.mika.settings
import java.io.IOException
/** Deliberately non-cryptographic: synthetic fixtures only. */
class KeystoreKeyCipher(@Suppress("UNUSED_PARAMETER") alias: String) {
    fun encrypt(bytes: ByteArray): ByteArray {
        encryptHook?.invoke()
        if (failNext) { failNext = false; throw IOException("fixture encryption failure") }
        lastPlainSize = bytes.size
        val encrypted = bytes + ByteArray(extraBytes)
        lastCipherSize = encrypted.size
        return encrypted
    }
    fun decrypt(bytes: ByteArray) = if (extraBytes > 0 && bytes.size >= extraBytes &&
        bytes.takeLast(extraBytes).all { it == 0.toByte() }) bytes.copyOf(bytes.size - extraBytes) else bytes
    companion object { var failNext = false; var extraBytes = 0; var lastPlainSize = 0; var lastCipherSize = 0; @Volatile var encryptHook: (() -> Unit)? = null }
}

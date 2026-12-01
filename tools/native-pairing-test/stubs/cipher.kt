package com.wangzan101.mika.settings
import java.io.IOException
/** Deliberately non-cryptographic: synthetic fixtures only. */
class KeystoreKeyCipher(@Suppress("UNUSED_PARAMETER") alias: String) {
    fun encrypt(bytes: ByteArray): ByteArray {
        if (failNext) { failNext = false; throw IOException("fixture encryption failure") }
        return bytes
    }
    fun decrypt(bytes: ByteArray) = bytes
    companion object { var failNext = false }
}

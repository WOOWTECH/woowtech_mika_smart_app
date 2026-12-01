package com.wangzan101.mika.woowbot

import androidx.test.ext.junit.runners.AndroidJUnit4
import java.security.KeyFactory
import java.security.Signature
import java.security.spec.X509EncodedKeySpec
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/** RFC 8032 public test vector; provider support is required, no test key is trusted by production. */
@RunWith(AndroidJUnit4::class)
class BotSignedProfileCryptoDeviceTest {
    @Test fun ed25519VerifiesExactBytesAndRejectsTampering() {
        fun hex(s: String) = s.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
        val key = KeyFactory.getInstance("Ed25519").generatePublic(X509EncodedKeySpec(hex(
            "302a300506032b6570032100d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a")))
        val signature = hex("e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e06522490155" +
            "5fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b")
        fun verifyMessage(message: ByteArray): Boolean = Signature.getInstance("Ed25519").run {
            initVerify(key); update(message); verify(signature)
        }
        assertTrue(verifyMessage(byteArrayOf()))
        assertFalse(verifyMessage(byteArrayOf(1)))
    }
}

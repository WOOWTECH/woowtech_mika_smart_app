package com.wangzan101.mika.settings

import java.security.Security
import org.junit.Assert.*
import org.junit.Before
import org.junit.BeforeClass
import org.junit.Test

/** Actual KeyCipher.kt against an in-memory provider; not Android Keystore. */
class KeyCipherProviderTest {
    companion object {
        @JvmStatic @BeforeClass fun install() {
            check(Security.getProvider("AndroidKeyStore") == null)
            check(Security.addProvider(SyntheticAndroidKeyStore()) != -1)
        }
    }
    @Before fun reset() = SyntheticAndroidKeyStore.reset()

    @Test fun firstCreationRoundTripsAndNeverRegeneratesExistingKey() {
        ensureKeystoreKey("synthetic", true)
        val cipher = existingKeystoreKeyCipher("synthetic")
        val bytes = byteArrayOf(1, 2, 3)
        assertArrayEquals(bytes, cipher.decrypt(cipher.encrypt(bytes)))
        ensureKeystoreKey("synthetic", false)
        assertEquals(1, SyntheticAndroidKeyStore.generations)
    }

    @Test fun lostKeyIsNeverRecreatedForExistingOnlyOperations() {
        ensureKeystoreKey("synthetic", true)
        val cipher = existingKeystoreKeyCipher("synthetic")
        val encrypted = cipher.encrypt(byteArrayOf(1))
        SyntheticAndroidKeyStore.remove("synthetic")
        assertTrue(runCatching { ensureKeystoreKey("synthetic", false) }.isFailure)
        assertTrue(runCatching { cipher.encrypt(byteArrayOf(2)) }.isFailure)
        assertTrue(runCatching { cipher.decrypt(encrypted) }.isFailure)
        assertEquals(1, SyntheticAndroidKeyStore.generations)
    }

    @Test fun unreadableWrongTypeOrThrowingAliasIsNeverReplaced() {
        for (mode in listOf(SyntheticAndroidKeyStore.UNREADABLE, SyntheticAndroidKeyStore.WRONG_TYPE, SyntheticAndroidKeyStore.THROWS)) {
            SyntheticAndroidKeyStore.reset(); SyntheticAndroidKeyStore.mode("synthetic", mode)
            assertTrue(runCatching { ensureKeystoreKey("synthetic", true) }.isFailure)
            assertTrue(runCatching { existingKeystoreKeyCipher("synthetic").encrypt(byteArrayOf(1)) }.isFailure)
            assertEquals(0, SyntheticAndroidKeyStore.generations)
        }
    }

    @Test fun legacyCipherRetainsItsExistingLazyCreationContract() {
        val cipher = KeystoreKeyCipher("synthetic-legacy")
        val bytes = byteArrayOf(4, 5)
        assertArrayEquals(bytes, cipher.decrypt(cipher.encrypt(bytes)))
        assertEquals(1, SyntheticAndroidKeyStore.generations)
    }
}

package com.wangzan101.mika.woowbot

import android.content.Context
import com.wangzan101.mika.settings.SyntheticAndroidKeyStore
import com.wangzan101.mika.settings.KeystoreKeyCipher
import java.nio.file.Files
import java.security.KeyStore
import java.security.Security
import org.junit.Assert.*
import org.junit.Before
import org.junit.BeforeClass
import org.junit.Test

/** Real Play store and KeyCipher.kt, synthetic JCA provider and filesystem only. */
class PlayStoreProviderTest {
    companion object {
        private const val ALIAS = "mika-woowbot-native-pairings-v1"
        private const val BASE = "woowbot-native-connections.enc"
        @JvmStatic @BeforeClass fun install() {
            if (Security.getProvider("AndroidKeyStore") == null) check(Security.addProvider(SyntheticAndroidKeyStore()) != -1)
            check(Security.getProvider("AndroidKeyStore") is SyntheticAndroidKeyStore)
        }
    }
    @Before fun reset() = SyntheticAndroidKeyStore.reset()

    @Test fun missingExistingKeyPreservesCiphertextAndBlocksExchange() {
        val dir = Files.createTempDirectory("play-provider-old-").toFile()
        val store = BotNativeStore(Context(dir))
        store.add("https://fixture.example", BotPairingSession("synthetic-old-secret", "{}"))
        val old = dir.resolve(BASE).readBytes()
        assertFalse(old.toString(Charsets.ISO_8859_1).contains("synthetic-old-secret"))
        SyntheticAndroidKeyStore.remove(ALIAS)
        var exchanges = 0
        assertTrue(runCatching { store.all() }.isFailure)
        assertTrue(runCatching { store.redeemAndAdd("https://fixture.example") {
            exchanges++; BotPairingSession("synthetic-new", "{}")
        } }.isFailure)
        assertEquals(0, exchanges); assertEquals(1, SyntheticAndroidKeyStore.generations)
        assertArrayEquals(old, dir.resolve(BASE).readBytes())
    }

    @Test fun lossDuringExchangeRetainsCiphertextAndEmptyRecoveryWithoutReplay() {
        val dir = Files.createTempDirectory("play-provider-exchange-").toFile()
        val store = BotNativeStore(Context(dir))
        store.add("https://fixture.example", BotPairingSession("synthetic-old-secret", "{}"))
        val old = dir.resolve(BASE).readBytes(); var exchanges = 0
        val failure = runCatching { store.redeemAndAdd("https://fixture.example") {
            exchanges++; SyntheticAndroidKeyStore.remove(ALIAS); BotPairingSession("synthetic-new", "{}")
        } }.exceptionOrNull()
        assertTrue(failure is BotNativeStoreOutcomeUnknown)
        assertEquals(1, exchanges); assertEquals(1, SyntheticAndroidKeyStore.generations)
        assertArrayEquals(old, dir.resolve(BASE).readBytes())
        assertEquals(0L, dir.listFiles()!!.single { it.name.startsWith("$BASE.recovery-") }.length())
    }

    @Test fun orphanArchivePreventsKeyCreationAndExchange() {
        val dir = Files.createTempDirectory("play-provider-archive-").toFile()
        val archive = dir.resolve("woowbot-native-archive-synthetic").apply { check(mkdir()) }
        val retained = archive.resolve("staging").apply { writeBytes(byteArrayOf(1, 2, 3)) }
        var exchanges = 0
        assertTrue(runCatching { BotNativeStore(Context(dir)).redeemAndAdd("https://fixture.example") {
            exchanges++; BotPairingSession("synthetic", "{}")
        } }.isFailure)
        assertEquals(0, exchanges); assertEquals(0, SyntheticAndroidKeyStore.generations)
        assertArrayEquals(byteArrayOf(1, 2, 3), retained.readBytes())
    }

    @Test fun suppliedFixtureAliasIsUsedForLegacyFileAndNeverTouchesDefaultAlias() {
        val dir = Files.createTempDirectory("play-provider-test-alias-").toFile()
        val alias = "synthetic-owned-alias"
        val legacy = """[{"id":"synthetic","origin":"https://fixture.example","token":"synthetic","session":"{}"}]"""
        val bytes = KeystoreKeyCipher(alias).encrypt(legacy.toByteArray())
        val base = dir.resolve(BASE).apply { writeBytes(bytes) }
        val store = BotNativeStore(Context(dir), keyAlias = alias)
        assertEquals(1, store.all().size)
        val keys = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        assertFalse(keys.containsAlias(ALIAS)); assertTrue(keys.containsAlias(alias))
        SyntheticAndroidKeyStore.remove(alias)
        var exchanges = 0
        assertTrue(runCatching { store.redeemAndAdd("https://fixture.example") {
            exchanges++; BotPairingSession("synthetic-new", "{}")
        } }.isFailure)
        assertEquals(0, exchanges); assertFalse(keys.containsAlias(alias)); assertFalse(keys.containsAlias(ALIAS))
        assertArrayEquals(bytes, base.readBytes())
    }
}

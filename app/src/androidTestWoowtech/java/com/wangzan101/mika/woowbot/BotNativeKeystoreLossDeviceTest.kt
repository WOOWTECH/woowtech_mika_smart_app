package com.wangzan101.mika.woowbot

import android.content.ContextWrapper
import android.os.Build
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.BuildConfig
import com.wangzan101.mika.settings.KeystoreKeyCipher
import java.io.File
import java.security.KeyStore
import java.util.UUID
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

/** Disposable emulator only: each case owns its random alias and synthetic directory. */
@RunWith(AndroidJUnit4::class)
class BotNativeKeystoreLossDeviceTest {
    private fun fixture(block: (BotNativeStore, KeyStore, String, File, ByteArray) -> Unit) {
        check(BuildConfig.DEBUG)
        check(Build.HARDWARE.contains("ranchu") || Build.HARDWARE.contains("goldfish"))
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val directory = File(context.cacheDir, "synthetic-play-key-loss-${UUID.randomUUID()}")
        check(directory.mkdir())
        val isolated = object : ContextWrapper(context) {
            override fun getNoBackupFilesDir(): File = directory
        }
        val alias = "mika-synthetic-play-key-loss-${UUID.randomUUID()}"
        val keys = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        check(!keys.containsAlias(alias))
        var created = false
        try {
            // The original Play JSON shape encrypted with its original AES-GCM format.
            val legacy = """[{"id":"synthetic-old","origin":"https://fixture.example","token":"synthetic-only-token","session":"{}"}]"""
            val encrypted = KeystoreKeyCipher(alias).encrypt(legacy.toByteArray(Charsets.UTF_8))
            check(keys.containsAlias(alias)); created = true
            val base = File(directory, "woowbot-native-connections.enc")
            base.outputStream().use { it.write(encrypted); it.fd.sync() }
            val store = BotNativeStore(isolated, keyAlias = alias)
            assertEquals("synthetic-old", store.all().single().id)
            assertFalse(encrypted.toString(Charsets.ISO_8859_1).contains("synthetic-only-token"))
            block(store, keys, alias, base, encrypted)
        } finally {
            // Never enumerate or delete any other alias; directories contain only this case's synthetic data.
            if (created && keys.containsAlias(alias)) keys.deleteEntry(alias)
        }
    }

    @Test fun deletedOldKeyIsNotRecreatedAndNoExchangeStarts() = fixture { store, keys, alias, base, old ->
        keys.deleteEntry(alias)
        assertFalse(keys.containsAlias(alias))
        var exchanges = 0
        assertTrue(runCatching { store.all() }.isFailure)
        assertTrue(runCatching { store.redeemAndAdd("https://fixture.example") {
            exchanges++; BotPairingSession("synthetic-new", "{}")
        } }.isFailure)
        assertEquals(0, exchanges)
        assertFalse(keys.containsAlias(alias))
        assertArrayEquals(old, base.readBytes())
        assertTrue(base.parentFile!!.listFiles()!!.none { it.name.startsWith(base.name + ".recovery-") })
    }

    @Test fun deletedKeyAfterExchangeIsUnknownAndNeverReplayed() = fixture { store, keys, alias, base, old ->
        var exchanges = 0
        val failure = runCatching { store.redeemAndAdd("https://fixture.example") {
            exchanges++
            keys.deleteEntry(alias)
            check(!keys.containsAlias(alias))
            BotPairingSession("synthetic-new", "{}")
        } }.exceptionOrNull()
        assertTrue(failure is BotNativeStoreOutcomeUnknown)
        assertEquals(1, exchanges)
        assertFalse(keys.containsAlias(alias))
        assertArrayEquals(old, base.readBytes())
        val recovery = base.parentFile!!.listFiles()!!.single { it.name.startsWith(base.name + ".recovery-") }
        assertEquals(0L, recovery.length())
        assertTrue(runCatching { store.all() }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
    }
}

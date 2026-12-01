package com.wangzan101.mika.woowbot

import android.content.ContextWrapper
import android.os.Build
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.security.KeyStore
import java.util.UUID
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

/** A clean disposable emulator only; no server, real credentials, or existing user data. */
@RunWith(AndroidJUnit4::class)
class BotNativeStoreRiskDeviceTest {
    @Test fun keyIsReadyBeforeExchangeAndPartialRecoveryIsUnknown() {
        check(Build.HARDWARE.contains("ranchu") || Build.HARDWARE.contains("goldfish"))
        val target = InstrumentationRegistry.getInstrumentation().targetContext
        val directory = File(target.cacheDir, "synthetic-store-risk-${UUID.randomUUID()}").apply { check(mkdirs()) }
        val isolated = object : ContextWrapper(target) { override fun getNoBackupFilesDir(): File = directory }
        val alias = "mika-woowbot-native-pairings-v1"
        fun keystore() = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        check(!keystore().containsAlias(alias)) { "fixture requires a clean emulator keystore" }
        val store = BotNativeStore(isolated)
        var calls = 0
        val first = store.redeemAndAdd("https://fixture.example") {
            calls++
            assertNotNull(keystore().getKey(alias, null))
            BotPairingSession("synthetic-first", "{}")
        }
        assertEquals(1, calls)
        assertEquals(first, BotNativeStore(isolated).pending().single())
        val base = File(directory, "woowbot-native-connections.enc")
        val before = base.readBytes()
        val io = object : BotNativeStoreFileIo by BotNativeStoreSystemFileIo {
            override fun open(file: File): FileOutputStream {
                if (file.name.endsWith(".staging")) throw IOException("synthetic staging failure")
                if (file.name.contains(".recovery-")) return object : FileOutputStream(file) {
                    override fun write(bytes: ByteArray) { super.write(bytes, 0, 3); throw IOException("synthetic partial") }
                }
                return BotNativeStoreSystemFileIo.open(file)
            }
        }
        val failure = runCatching { BotNativeStore(isolated, io).redeemAndAdd("https://fixture.example") {
            calls++; BotPairingSession("synthetic-second", "{}")
        } }.exceptionOrNull()
        assertTrue(failure is BotNativeStoreOutcomeUnknown)
        assertEquals(2, calls)
        assertArrayEquals(before, base.readBytes())
        assertEquals(3L, directory.listFiles()!!.single { it.name.startsWith(base.name + ".recovery-") }.length())
        assertTrue(runCatching { store.all() }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
    }
}

package com.wangzan101.mika.woowbot

import android.os.Build
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.R
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.security.KeyStore
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** A clean disposable emulator only; no server, real credentials, or existing user data. */
@RunWith(AndroidJUnit4::class)
class BotNativeStoreRiskDeviceTest {
    @get:Rule val compose = createEmptyComposeRule()

    @Test fun keyIsReadyBeforeExchangeAndPartialRecoveryIsUnknown() {
        check(Build.HARDWARE.contains("ranchu") || Build.HARDWARE.contains("goldfish"))
        val target = InstrumentationRegistry.getInstrumentation().targetContext
        val directory = target.noBackupFilesDir
        check(directory.listFiles()!!.none {
            it.name.startsWith("woowbot-native-") && it.name != "woowbot-native-connections.lock"
        }) { "fixture requires a clean emulator store" }
        val alias = "mika-woowbot-native-pairings-v1"
        fun keystore() = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        check(!keystore().containsAlias(alias)) { "fixture requires a clean emulator keystore" }
        val store = BotNativeStore(target)
        var calls = 0
        val first = store.redeemAndAdd("https://fixture.example") {
            calls++
            assertNotNull(keystore().getKey(alias, null))
            BotPairingSession("synthetic-first", "{}")
        }
        assertEquals(1, calls)
        assertEquals(first, BotNativeStore(target).pending().single())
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
        val failure = runCatching { BotNativeStore(target, io).redeemAndAdd("https://fixture.example") {
            calls++; BotPairingSession("synthetic-second", "{}")
        } }.exceptionOrNull()
        assertTrue(failure is BotNativeStoreOutcomeUnknown)
        assertEquals(2, calls)
        assertArrayEquals(before, base.readBytes())
        val recovery = directory.listFiles()!!.single { it.name.startsWith(base.name + ".recovery-") }
        val partial = recovery.readBytes()
        assertEquals(3, partial.size)
        assertTrue(runCatching { store.all() }.exceptionOrNull() is BotNativeStoreRecoveryRequired)

        // Website migration keeps native pairing closed. The recovery-only UI must
        // retain ambiguous bytes and refuse automatic recovery, without an exchange.
        PairingExchangeAudit.reset()
        ActivityScenario.launch<BotNativeActivity>(BotNativeActivity.recoveryIntent(target)).use {
            val context = com.wangzan101.mika.i18n.AppLanguage.wrap(target)
            compose.waitUntil(10_000) {
                compose.onAllNodesWithText(context.getString(R.string.bot_native_recovery_review)).fetchSemanticsNodes().isNotEmpty()
            }
            compose.onNodeWithText(context.getString(R.string.bot_native_recovery_review)).performScrollTo().performClick()
            compose.waitUntil(10_000) {
                compose.onAllNodesWithText(context.getString(R.string.bot_native_recovery_unavailable)).fetchSemanticsNodes().isNotEmpty()
            }
            compose.onNodeWithContentDescription(context.getString(R.string.bot_native_code)).assertDoesNotExist()
            compose.onNodeWithText(context.getString(R.string.bot_native_refresh_local)).assertDoesNotExist()
            assertArrayEquals(before, base.readBytes())
            assertArrayEquals(partial, recovery.readBytes())
            assertTrue(runCatching { store.all() }.exceptionOrNull() is BotNativeStoreRecoveryRequired)
            assertEquals(0 to 0, PairingExchangeAudit.counts())
        }
    }
}

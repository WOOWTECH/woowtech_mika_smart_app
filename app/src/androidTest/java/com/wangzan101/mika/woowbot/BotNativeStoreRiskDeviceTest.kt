package com.wangzan101.mika.woowbot

import android.content.ContextWrapper
import android.os.Build
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.R
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.security.KeyStore
import java.util.UUID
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

        // Reserved .invalid DNS name and synthetic code: no server or real pairing code.
        PairingExchangeAudit.reset()
        ActivityScenario.launch(BotNativeActivity::class.java).use {
            val context = com.wangzan101.mika.i18n.AppLanguage.wrap(target)
            compose.onNodeWithContentDescription(context.getString(R.string.bot_services_address)).performScrollTo()
                .performTextInput("https://store-fixture.invalid")
            compose.onNodeWithContentDescription(context.getString(R.string.bot_native_code)).performScrollTo()
                .performTextInput("7KQ2M9XDH4TP")
            compose.onNodeWithText(context.getString(R.string.bot_native_continue)).performScrollTo().performClick()
            compose.waitUntil(10_000) {
                compose.onAllNodesWithText(context.getString(R.string.bot_services_connect)).fetchSemanticsNodes().isNotEmpty()
            }
            compose.onNodeWithText(context.getString(R.string.bot_services_connect)).performClick()
            compose.waitUntil(35_000) {
                compose.onAllNodesWithText(context.getString(R.string.bot_native_refresh_local)).fetchSemanticsNodes().isNotEmpty()
            }
            val beforeRefresh = PairingExchangeAudit.counts()
            compose.onNodeWithText(context.getString(R.string.bot_native_refresh_local)).performScrollTo().performClick()
            compose.waitUntil(10_000) {
                compose.onAllNodesWithText(context.getString(R.string.bot_native_refresh_local_done)).fetchSemanticsNodes().isNotEmpty()
            }
            compose.onNodeWithText(context.getString(R.string.bot_native_continue)).performScrollTo().assertIsEnabled()
            assertEquals(beforeRefresh, PairingExchangeAudit.counts())
        }
    }
}

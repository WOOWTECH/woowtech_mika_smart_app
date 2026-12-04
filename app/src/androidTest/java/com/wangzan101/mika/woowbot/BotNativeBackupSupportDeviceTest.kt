package com.wangzan101.mika.woowbot

import android.os.Build
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.R
import com.wangzan101.mika.i18n.AppLanguage
import java.io.File
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** Only for a fresh disposable emulator with synthetic bytes. */
@RunWith(AndroidJUnit4::class)
class BotNativeBackupSupportDeviceTest {
    @get:Rule val compose = createEmptyComposeRule()

    @Test fun loneBackupIsNotRestoredBySupportEntry() {
        check(Build.HARDWARE.contains("ranchu") || Build.HARDWARE.contains("goldfish"))
        val target = InstrumentationRegistry.getInstrumentation().targetContext
        val dir = target.noBackupFilesDir
        val entries = dir.listFiles() ?: error("synthetic-preexisting listing-unavailable")
        val unexpected = entries.filter { it.name.startsWith("woowbot-native-") && it.name != "woowbot-native-connections.lock" }
        // Fixed presence categories only: never emit names, suffixes, paths, or contents.
        var flags = 0
        for (entry in unexpected) {
            val name = entry.name
            flags = flags or when {
                name == "woowbot-native-connections.enc" -> 1
                name == "woowbot-native-connections.enc.staging" -> 2
                name == "woowbot-native-connections.enc.new" -> 4
                name == "woowbot-native-connections.enc.bak" -> 8
                name.startsWith("woowbot-native-connections.enc.recovery-") -> 16
                name.startsWith("woowbot-native-reservation-") -> 32
                name.startsWith("woowbot-native-archive-") -> 64
                name == "woowbot-native-publication.lock" -> 128
                else -> 256
            }
        }
        check(unexpected.isEmpty()) { "synthetic-preexisting categories=%03X".format(java.util.Locale.ROOT, flags) }
        val base = File(dir, "woowbot-native-connections.enc")
        val backup = File(dir, base.name + ".bak")
        val synthetic = byteArrayOf(1, 2, 3)
        check(backup.createNewFile())
        backup.writeBytes(synthetic)
        PairingExchangeAudit.reset()
        val context = AppLanguage.wrap(target)
        fun waitText(text: String) = compose.waitUntil(20_000) {
            compose.onAllNodesWithText(text).fetchSemanticsNodes().isNotEmpty()
        }
        ActivityScenario.launch<BotNativeActivity>(BotNativeActivity.recoveryIntent(target)).use {
            val button = context.getString(R.string.bot_native_support_button)
            waitText(button)
            compose.onNodeWithText(button).performScrollTo().performClick()
            waitText(context.getString(R.string.bot_native_support_code, "NRS-08"))
            assertFalse(base.exists())
            assertArrayEquals(synthetic, backup.readBytes())
            assertEquals(0 to 0, PairingExchangeAudit.counts())
        }
    }
}

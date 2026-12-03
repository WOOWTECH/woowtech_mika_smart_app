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

/** Fresh disposable emulator and synthetic data only. */
@RunWith(AndroidJUnit4::class)
class BotNativeSupportDeviceTest {
    @get:Rule val compose = createEmptyComposeRule()

    @Test fun partialCopyShowsOnlySupportClassificationWithoutMutationOrExchange() {
        check(Build.HARDWARE.contains("ranchu") || Build.HARDWARE.contains("goldfish"))
        val target = InstrumentationRegistry.getInstrumentation().targetContext
        val dir = target.noBackupFilesDir
        check(dir.listFiles()!!.none { it.name.startsWith("woowbot-native-") && it.name != "woowbot-native-connections.lock" })
        val store = BotNativeStore(target)
        store.add("https://support-fixture.invalid", BotPairingSession("synthetic-support-secret", "{}"))
        val base = File(dir, "woowbot-native-connections.enc")
        val stage = File(dir, base.name + ".staging")
        val baseBefore = base.readBytes()
        val stageBefore = byteArrayOf(1, 2, 3)
        check(stage.createNewFile())
        stage.writeBytes(stageBefore)
        PairingExchangeAudit.reset()
        val context = AppLanguage.wrap(target)
        fun waitText(text: String) = compose.waitUntil(20_000) {
            compose.onAllNodesWithText(text).fetchSemanticsNodes().isNotEmpty()
        }
        ActivityScenario.launch<BotNativeActivity>(BotNativeActivity.recoveryIntent(target)).use {
            val review = context.getString(R.string.bot_native_recovery_review)
            waitText(review)
            compose.onNodeWithText(review).performScrollTo().performClick()
            waitText(context.getString(R.string.bot_native_recovery_unavailable))
            compose.onNodeWithText(context.getString(R.string.bot_native_support_button)).performScrollTo().performClick()
            waitText(context.getString(R.string.bot_native_support_help))
            waitText(context.getString(R.string.bot_native_support_code, "NRS-03"))
            assertTrue(compose.onAllNodesWithText("synthetic-support-secret", substring = true).fetchSemanticsNodes().isEmpty())
            assertEquals(0 to 0, PairingExchangeAudit.counts())
            assertArrayEquals(baseBefore, base.readBytes())
            assertArrayEquals(stageBefore, stage.readBytes())
            assertTrue(compose.onAllNodesWithText("support-fixture.invalid", substring = true).fetchSemanticsNodes().isEmpty())
            assertArrayEquals(baseBefore, base.readBytes())
            assertArrayEquals(stageBefore, stage.readBytes())
            assertEquals(0, PairingExchangeAudit.counts().first)
        }
    }
}

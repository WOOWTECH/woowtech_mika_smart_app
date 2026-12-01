package com.wangzan101.mika.woowbot

import android.os.Build
import androidx.compose.ui.test.assertIsDisplayed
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
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** Disposable emulator only, reserved synthetic DNS name, never a real service or credential. */
@RunWith(AndroidJUnit4::class)
class BotNativeUnknownDeviceTest {
    @get:Rule val compose = createEmptyComposeRule()

    @Test fun uncertainNetworkRefreshAndReadOnlySupportDoNotReplayOrDiscard() {
        check(Build.HARDWARE.contains("ranchu") || Build.HARDWARE.contains("goldfish"))
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val labels = mutableMapOf<Int, String>()
        val ids = listOf(R.string.bot_services_address, R.string.bot_native_code, R.string.bot_native_continue,
            R.string.bot_services_pair_confirm, R.string.bot_services_connect, R.string.bot_services_cancel,
            R.string.bot_native_store_unknown, R.string.bot_native_unknown_refresh, R.string.bot_native_unknown_refreshed,
            R.string.bot_native_recovery_review, R.string.bot_native_recovery_support)
        fun waitText(id: Int) = compose.waitUntil(45_000) {
            compose.onAllNodesWithText(labels.getValue(id)).fetchSemanticsNodes().isNotEmpty()
        }
        fun click(id: Int) {
            val node = compose.onNodeWithText(labels.getValue(id))
            if (id != R.string.bot_services_connect && id != R.string.bot_services_cancel) node.performScrollTo()
            node.performClick()
        }
        PairingExchangeAudit.reset()
        ActivityScenario.launch(BotNativeActivity::class.java).use { scenario ->
            scenario.onActivity { activity -> ids.forEach { labels[it] = activity.getString(it) } }
            waitText(R.string.bot_native_continue)
            compose.onNodeWithContentDescription(labels.getValue(R.string.bot_services_address)).performScrollTo()
                .performTextInput("https://synthetic-recovery.invalid")
            compose.onNodeWithContentDescription(labels.getValue(R.string.bot_native_code)).performScrollTo()
                .performTextInput("7KQ2M9XDH4TP")
            click(R.string.bot_native_continue)
            waitText(R.string.bot_services_pair_confirm)
            click(R.string.bot_services_connect)
            waitText(R.string.bot_native_store_unknown)
            val before = PairingExchangeAudit.counts()
            assertTrue(compose.onAllNodesWithText("7KQ2M9XDH4TP").fetchSemanticsNodes().isEmpty())
            click(R.string.bot_native_unknown_refresh)
            waitText(R.string.bot_native_unknown_refreshed)
            assertEquals(before, PairingExchangeAudit.counts())
            compose.onNodeWithContentDescription(labels.getValue(R.string.bot_native_code)).performScrollTo()
                .performTextInput("8LQ3N9XDH4TP")
            click(R.string.bot_native_continue)
            waitText(R.string.bot_services_pair_confirm)
            click(R.string.bot_services_cancel)
            assertEquals(before, PairingExchangeAudit.counts())
        }
        val marker = File(context.noBackupFilesDir, "woowbot-native-connections.enc.new")
        check(!marker.exists())
        val contents = "synthetic-partial-marker".toByteArray()
        marker.writeBytes(contents)
        ActivityScenario.launch(BotNativeActivity::class.java).use {
            waitText(R.string.bot_native_recovery_review)
            click(R.string.bot_native_recovery_review)
            waitText(R.string.bot_native_recovery_support)
            compose.onNodeWithText(labels.getValue(R.string.bot_native_recovery_support)).performScrollTo().assertIsDisplayed()
            assertArrayEquals(contents, marker.readBytes())
        }
    }
}

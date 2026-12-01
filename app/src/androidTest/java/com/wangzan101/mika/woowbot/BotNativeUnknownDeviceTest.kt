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
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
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
        val address = "https://synthetic-recovery.invalid"
        val firstCode = "7KQ2M9XDH4TP"
        val freshCode = "8LQ3N9XDH4TP"
        // Fail at the fixture, rather than timing out at the confirmation dialog, if either code is invalid.
        check(firstCode != freshCode)
        BotPairingInvite.manual(address, firstCode)
        BotPairingInvite.manual(address, freshCode)
        val labels = mutableMapOf<Int, String>()
        val ids = listOf(R.string.bot_services_address, R.string.bot_native_code, R.string.bot_native_continue,
            R.string.bot_services_pair_confirm, R.string.bot_services_connect, R.string.bot_services_cancel,
            R.string.bot_native_store_unknown, R.string.bot_native_unknown_refresh, R.string.bot_native_unknown_refreshed,
            R.string.bot_native_recovery_review, R.string.bot_native_recovery_support, R.string.bot_native_invalid)
        fun waitText(id: Int) = compose.waitUntil(45_000) {
            compose.onAllNodesWithText(labels.getValue(id)).fetchSemanticsNodes().isNotEmpty()
        }
        fun click(id: Int) {
            val node = compose.onNodeWithText(labels.getValue(id))
            if (id != R.string.bot_services_connect && id != R.string.bot_services_cancel) node.performScrollTo()
            node.performClick()
        }
        fun fieldMatches(id: Int, expected: String): Boolean =
            compose.onNodeWithContentDescription(labels.getValue(id)).fetchSemanticsNode()
                .config.getOrNull(SemanticsProperties.EditableText)?.text == expected
        PairingExchangeAudit.reset()
        ActivityScenario.launch(BotNativeActivity::class.java).use { scenario ->
            scenario.onActivity { activity -> ids.forEach { labels[it] = activity.getString(it) } }
            waitText(R.string.bot_native_continue)
            compose.onNodeWithContentDescription(labels.getValue(R.string.bot_services_address)).performScrollTo()
                .performTextInput(address)
            compose.onNodeWithContentDescription(labels.getValue(R.string.bot_native_code)).performScrollTo()
                .performTextInput(firstCode)
            click(R.string.bot_native_continue)
            waitText(R.string.bot_services_pair_confirm)
            click(R.string.bot_services_connect)
            waitText(R.string.bot_native_store_unknown)
            val before = PairingExchangeAudit.counts()
            assertTrue(compose.onAllNodesWithText(firstCode).fetchSemanticsNodes().isEmpty())
            click(R.string.bot_native_unknown_refresh)
            waitText(R.string.bot_native_unknown_refreshed)
            assertEquals(before, PairingExchangeAudit.counts())
            assertTrue("synthetic code field was not cleared", fieldMatches(R.string.bot_native_code, ""))
            compose.onNodeWithContentDescription(labels.getValue(R.string.bot_native_code)).performScrollTo()
                .performTextInput(freshCode)
            assertTrue("synthetic fresh code did not reach the field", fieldMatches(R.string.bot_native_code, freshCode))
            assertTrue("synthetic address changed", fieldMatches(R.string.bot_services_address, address))
            click(R.string.bot_native_continue)
            try {
                waitText(R.string.bot_services_pair_confirm)
            } catch (failure: Throwable) {
                fun visible(id: Int) = runCatching {
                    compose.onAllNodesWithText(labels.getValue(id)).fetchSemanticsNodes().isNotEmpty()
                }.getOrDefault(false)
                val diagnostic = "synthetic-unknown-diagnostic invalid=${visible(R.string.bot_native_invalid)} " +
                    "unknown=${visible(R.string.bot_native_store_unknown)} " +
                    "refreshed=${visible(R.string.bot_native_unknown_refreshed)} " +
                    "addressMatches=${runCatching { fieldMatches(R.string.bot_services_address, address) }.getOrDefault(false)} " +
                    "codeMatches=${runCatching { fieldMatches(R.string.bot_native_code, freshCode) }.getOrDefault(false)} " +
                    "activityState=${scenario.state.name}"
                throw AssertionError(diagnostic, failure)
            }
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

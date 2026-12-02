package com.wangzan101.mika.woowbot

import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.isDisplayed
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onLast
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.BuildConfig
import com.wangzan101.mika.R
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** Emulator-only cancellation coverage; this does not substitute for a real camera or HA server. */
@RunWith(AndroidJUnit4::class)
class PlayNativePairingDeviceTest {
    @get:Rule val compose = createEmptyComposeRule()

    @Test fun pairingScreenDoesNotListOrDeleteSavedServices() {
        assumeTrue(BuildConfig.WOOWTECHBOT_ENABLED && BuildConfig.DEBUG)
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val store = BotNativeStore(context)
        val saved = store.add("https://saved-pairing-fixture.example", BotPairingSession("fixture-token", "{}"))
        try {
            ActivityScenario.launch<BotNativeActivity>(BotServicesActivity.nativeRecoveryIntent(context)).use { scenario ->
                var title = ""
                scenario.onActivity { title = it.getString(R.string.bot_native_recovery_title) }
                compose.waitUntil(10_000) { compose.onAllNodesWithText(title).fetchSemanticsNodes().isNotEmpty() }
                assertTrue(compose.onAllNodesWithText(saved.origin).fetchSemanticsNodes().isEmpty())
                assertTrue(store.all().any { it.id == saved.id })
            }
        } finally {
            store.retire(saved.id)
            store.forgetRetired(saved.id)
        }
    }

    @Test fun manualConfirmationCanBeCancelledWithoutAnExchangeOrNewConnection() {
        assumeTrue(BuildConfig.WOOWTECHBOT_ENABLED && BuildConfig.DEBUG)
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val store = BotNativeStore(context)
        val before = store.all().map { it.id }.toSet()
        PairingExchangeAudit.reset()
        ActivityScenario.launch(BotServicesActivity::class.java).use { scenario ->
            // The activity wraps its context in the selected app locale; the instrumentation application context may differ.
            val labels = mutableMapOf<Int, String>()
            val ids = listOf(R.string.bot_services_add, R.string.bot_web_pair_continue, R.string.bot_services_scan_qr,
                R.string.bot_services_address, R.string.bot_native_code, R.string.bot_services_pair_confirm, R.string.bot_services_cancel)
            scenario.onActivity { activity -> ids.forEach { id -> labels[id] = activity.getString(id) } }
            compose.waitUntil(15_000) {
                compose.onAllNodes(androidx.compose.ui.test.hasText(labels.getValue(R.string.bot_services_add))).fetchSemanticsNodes().isNotEmpty()
            }
            compose.onNodeWithText(labels.getValue(R.string.bot_services_add)).performScrollTo().performClick()
            compose.waitUntil(10_000) {
                compose.onAllNodes(androidx.compose.ui.test.hasText(labels.getValue(R.string.bot_web_pair_continue)))
                    .fetchSemanticsNodes().isNotEmpty()
            }
            compose.onNodeWithText(labels.getValue(R.string.bot_services_scan_qr)).assertIsDisplayed()
            compose.onNodeWithContentDescription(labels.getValue(R.string.bot_services_address)).performScrollTo().performTextInput("https://bot.example")
            compose.onNodeWithContentDescription(labels.getValue(R.string.bot_native_code)).performScrollTo().performTextInput("7KQ2M9XDH4TP")
            compose.onNodeWithText(labels.getValue(R.string.bot_web_pair_continue)).performScrollTo().performClick()
            compose.waitUntil(10_000) {
                compose.onNodeWithText(labels.getValue(R.string.bot_services_pair_confirm)).isDisplayed()
            }
            compose.onNodeWithText(labels.getValue(R.string.bot_services_pair_confirm)).assertIsDisplayed()
            compose.onAllNodesWithText(labels.getValue(R.string.bot_services_cancel)).onLast().performClick()
            compose.waitForIdle()
            compose.onNodeWithText(labels.getValue(R.string.bot_services_pair_confirm)).assertDoesNotExist()
            assertEquals(0 to 0, PairingExchangeAudit.counts())
            assertEquals(before, store.all().map { entry -> entry.id }.toSet())
        }
    }
}

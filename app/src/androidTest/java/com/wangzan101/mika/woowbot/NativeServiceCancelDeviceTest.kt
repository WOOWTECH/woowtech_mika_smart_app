package com.wangzan101.mika.woowbot

import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.isDisplayed
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onAllNodesWithText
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
class NativeServiceCancelDeviceTest {
    @get:Rule val compose = createEmptyComposeRule()

    @Test fun pairingScreenDoesNotShowOrDeleteSavedServices() {
        assumeTrue(BuildConfig.WOOWTECHBOT_ENABLED && BuildConfig.DEBUG)
        val context = com.wangzan101.mika.i18n.AppLanguage.wrap(InstrumentationRegistry.getInstrumentation().targetContext)
        val store = BotNativeStore(context)
        val saved = store.add("https://saved-pairing-fixture.example", BotPairingSession("fixture-token", "{}"))
        try {
            ActivityScenario.launch(BotNativeActivity::class.java).use {
                compose.waitUntil(10_000) {
                    compose.onAllNodesWithText(context.getString(R.string.bot_pair_title)).fetchSemanticsNodes().isNotEmpty()
                }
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
        val context = com.wangzan101.mika.i18n.AppLanguage.wrap(InstrumentationRegistry.getInstrumentation().targetContext)
        val store = BotNativeStore(context)
        val before = store.all().map { it.id }.toSet()
        PairingExchangeAudit.reset()
        ActivityScenario.launch(BotServicesActivity::class.java).use {
            compose.waitUntil(10_000) { compose.onAllNodes(androidx.compose.ui.test.hasTestTag("bot_services_add")).fetchSemanticsNodes().isNotEmpty() }
            compose.onNodeWithTag("bot_services_add").performClick()
            compose.waitUntil(10_000) {
                compose.onAllNodes(androidx.compose.ui.test.hasText(context.getString(R.string.bot_native_continue)))
                    .fetchSemanticsNodes().isNotEmpty()
            }
            compose.onNodeWithText(context.getString(R.string.bot_services_scan_qr)).assertIsDisplayed()
            compose.onNodeWithContentDescription(context.getString(R.string.bot_services_address)).performScrollTo().performTextInput("https://bot.example")
            compose.onNodeWithContentDescription(context.getString(R.string.bot_native_code)).performScrollTo().performTextInput("7KQ2M9XDH4TP")
            compose.onNodeWithText(context.getString(R.string.bot_native_continue)).performScrollTo().performClick()
            compose.waitUntil(10_000) {
                runCatching { compose.onNodeWithText(context.getString(R.string.bot_services_pair_confirm)).isDisplayed() }.getOrDefault(false)
            }
            compose.onNodeWithText(context.getString(R.string.bot_services_pair_confirm)).assertIsDisplayed()
            compose.onNodeWithText(context.getString(R.string.bot_services_cancel)).performClick()
            compose.waitForIdle()
            assertEquals(0 to 0, PairingExchangeAudit.counts())
            assertEquals(before, store.all().map { entry -> entry.id }.toSet())
        }
    }

    @Test fun pastedLinkAlsoRequiresConfirmationAndCanBeCancelled() {
        assumeTrue(BuildConfig.WOOWTECHBOT_ENABLED && BuildConfig.DEBUG)
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val store = BotNativeStore(context)
        val before = store.all().map { it.id }.toSet()
        PairingExchangeAudit.reset()
        ActivityScenario.launch(BotNativeActivity::class.java).use {
            compose.onNodeWithContentDescription(context.getString(R.string.bot_pair_link_placeholder)).performScrollTo()
                .performTextInput("https://bot.example/pair#code=7KQ2M9XDH4TP")
            compose.onNodeWithText(context.getString(R.string.bot_pair_link_continue)).performScrollTo().performClick()
            compose.waitUntil(10_000) {
                runCatching { compose.onNodeWithText(context.getString(R.string.bot_services_pair_confirm)).isDisplayed() }.getOrDefault(false)
            }
            compose.onNodeWithText(context.getString(R.string.bot_services_pair_confirm)).assertIsDisplayed()
            compose.onNodeWithText(context.getString(R.string.bot_services_cancel)).performClick()
            compose.waitForIdle()
            assertEquals(0 to 0, PairingExchangeAudit.counts())
            assertEquals(before, store.all().map { entry -> entry.id }.toSet())
        }
    }
}

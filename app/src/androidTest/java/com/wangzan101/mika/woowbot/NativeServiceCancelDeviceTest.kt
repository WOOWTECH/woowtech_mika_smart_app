package com.wangzan101.mika.woowbot

import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.isDisplayed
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
import com.wangzan101.mika.BuildConfig
import com.wangzan101.mika.R
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** Website entry cancellation; the historical class name preserves existing CI selectors.
 * Synthetic invitations only. Native pairing/chat admission remains closed in production.
 */
@RunWith(AndroidJUnit4::class)
class NativeServiceCancelDeviceTest {
    @get:Rule val compose = createEmptyComposeRule()
    private val context get() = com.wangzan101.mika.i18n.AppLanguage.wrap(
        InstrumentationRegistry.getInstrumentation().targetContext)

    private fun label(id: Int) = context.getString(id)
    private fun setupVisible() = compose.waitUntil(15_000) {
        compose.onAllNodesWithText(label(R.string.bot_web_setup_title)).fetchSemanticsNodes().isNotEmpty()
    }
    private fun confirmationVisible() = compose.waitUntil(15_000) {
        runCatching { compose.onNodeWithText(label(R.string.bot_services_pair_confirm)).isDisplayed() }.getOrDefault(false)
    }
    private fun launchSetup() = ActivityScenario.launch<BotServicesActivity>(
        BotServicesActivity.intent(context).putExtra(BotServicesActivity.EXTRA_ADD, true)).also {
            setupVisible()
            compose.waitForIdle()
        }

    private fun profilesBeforeSetup(): BotRegistryState {
        val registry = BotServices.registry(context)
        val retired = registry.add("Retired website fixture", "https://retired-web-fixture.example")
        registry.remove(retired.id)
        return registry.state.value.also { assertTrue(it.retiredProfiles.isNotEmpty()) }
    }

    private fun profilesAfterSetup(beforeLaunch: BotRegistryState): BotRegistryState = compose.runOnIdle {
        BotServices.registry(context).state.value.also {
            // Opening the switcher can clean old retired WebView profiles.
            // Active services must survive, and cancellation must preserve the
            // full state captured after that initial cleanup.
            assertEquals(beforeLaunch.services, it.services)
            if (BotServices.supportsIsolation()) {
                assertTrue("initial retired-profile cleanup must be exercised",
                    (beforeLaunch.retiredProfiles - it.retiredProfiles.toSet()).isNotEmpty())
            }
        }
    }

    @Test fun websiteSetupCancellationPreservesNativeCredentialsAndProfiles() {
        check(BuildConfig.WOOWTECHBOT_ENABLED && BuildConfig.DEBUG)
        val store = BotNativeStore(context)
        val saved = store.add("https://saved-pairing-fixture.example", BotPairingSession("fixture-token", "{}"))
        val registry = BotServices.registry(context)
        val website = registry.add("Saved website fixture", "https://saved-web-fixture.example")
        try {
            val nativeBefore = store.all()
            val profilesBeforeLaunch = profilesBeforeSetup()
            PairingExchangeAudit.reset()
            launchSetup().use {
                val profilesBefore = profilesAfterSetup(profilesBeforeLaunch)
                compose.onNodeWithContentDescription(label(R.string.bot_web_pair_link)).assertIsDisplayed()
                compose.onNodeWithContentDescription(label(R.string.bot_native_code)).assertDoesNotExist()
                compose.onNodeWithText(label(R.string.bot_services_cancel)).performClick()
                compose.onNodeWithText(label(R.string.bot_web_setup_title)).assertDoesNotExist()
                assertEquals(nativeBefore, store.all())
                assertEquals(profilesBefore, BotServices.registry(context).state.value)
                assertEquals(0 to 0, PairingExchangeAudit.counts())
            }
        } finally {
            registry.remove(website.id)
            store.retire(saved.id)
            store.forgetRetired(saved.id)
        }
    }

    @Test fun emailWebsiteConfirmationCanBeCancelledWithoutExchangeOrProfile() {
        check(BuildConfig.WOOWTECHBOT_ENABLED && BuildConfig.DEBUG)
        val store = BotNativeStore(context)
        val nativeBefore = store.all()
        val profilesBeforeLaunch = profilesBeforeSetup()
        PairingExchangeAudit.reset()
        launchSetup().use {
            val profilesBefore = profilesAfterSetup(profilesBeforeLaunch)
            compose.onNodeWithContentDescription(label(R.string.bot_services_address)).performScrollTo()
                .performTextInput("https://email-entry.example")
            compose.onNodeWithText(label(R.string.bot_web_email_open)).performScrollTo().performClick()
            confirmationVisible()
            compose.onNodeWithText(label(R.string.bot_services_cancel)).performClick()
            setupVisible()
            compose.onNodeWithText(label(R.string.bot_services_cancel)).performClick()
            compose.waitForIdle()
            assertEquals(0 to 0, PairingExchangeAudit.counts())
            assertEquals(nativeBefore, store.all())
            assertEquals(profilesBefore, BotServices.registry(context).state.value)
        }
    }

    @Test fun pastedWebsiteInvitationRequiresConfirmationAndCanBeCancelled() {
        check(BuildConfig.WOOWTECHBOT_ENABLED && BuildConfig.DEBUG)
        val store = BotNativeStore(context)
        val nativeBefore = store.all()
        val profilesBeforeLaunch = profilesBeforeSetup()
        PairingExchangeAudit.reset()
        launchSetup().use {
            val profilesBefore = profilesAfterSetup(profilesBeforeLaunch)
            compose.onNodeWithContentDescription(label(R.string.bot_web_pair_link)).performScrollTo()
                .performTextInput("https://bot.example/pair#code=7KQ2M9XDH4TP")
            compose.onNodeWithText(label(R.string.bot_web_pair_continue)).performScrollTo().performClick()
            confirmationVisible()
            compose.onNodeWithText("7KQ2M9XDH4TP", substring = true).assertDoesNotExist()
            compose.onNodeWithText(label(R.string.bot_services_cancel)).performClick()
            setupVisible()
            compose.onNodeWithContentDescription(label(R.string.bot_web_pair_link)).assertIsDisplayed()
            compose.onNodeWithText(label(R.string.bot_services_cancel)).performClick()
            compose.waitForIdle()
            assertEquals(0 to 0, PairingExchangeAudit.counts())
            assertEquals(nativeBefore, store.all())
            assertEquals(profilesBefore, BotServices.registry(context).state.value)
        }
    }
}

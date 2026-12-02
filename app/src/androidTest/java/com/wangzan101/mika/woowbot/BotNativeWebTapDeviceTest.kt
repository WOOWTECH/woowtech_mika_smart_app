package com.wangzan101.mika.woowbot

import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.BuildConfig
import com.wangzan101.mika.R
import com.wangzan101.mika.core.woowbot.push.BotPushTarget
import org.junit.Assert.assertFalse
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.util.UUID

/** A nonexistent fixture cannot become a website or native chat; no service or network is needed. */
@RunWith(AndroidJUnit4::class)
class BotNativeWebTapDeviceTest {
    @get:Rule val compose = createEmptyComposeRule()

    @Test fun missingNativeConnectionFailsClosedWithoutExposingTargetInIntent() {
        assumeTrue(BuildConfig.WOOWTECHBOT_ENABLED)
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val target = BotPushTarget(UUID.randomUUID().toString(), "fixturebot", "fixturethread", "fixtureevent", "attention", "a".repeat(64))
        val ticket = requireNotNull(BotNativeWebTapHandoff.offer(target))
        val intent = BotNativeWebTapActivity.intent(context, ticket)
        assertFalse(intent.extras.toString().contains(target.botId))
        assertFalse(intent.extras.toString().contains(target.authIdentity!!))
        ActivityScenario.launch<BotNativeWebTapActivity>(intent).use {
            compose.waitUntil(10_000) {
                compose.onAllNodes(androidx.compose.ui.test.hasText(context.getString(R.string.bot_web_tap_unavailable))).fetchSemanticsNodes().isNotEmpty()
            }
            compose.onNodeWithText(context.getString(R.string.bot_web_tap_unavailable)).assertIsDisplayed()
        }
    }
}

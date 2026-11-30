package com.wangzan101.mika.woowbot

import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.BuildConfig
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith

/** Synthetic intents only: no server, Firebase, or paired credentials are required. */
@RunWith(AndroidJUnit4::class)
class BotNativeTapRecreationTest {
    @Test fun acknowledgedTapDoesNotFinishActivityOnRecreation() {
        assumeTrue(BuildConfig.WOOWTECHBOT_ENABLED)
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        ActivityScenario.launch(BotNativeActivity::class.java).use { scenario ->
            scenario.onActivity { activity ->
                // Simulate the already-verified and acknowledged branch, without a real session.
                val handled = BotNativeActivity.intent(context, "synthetic-service", "bot", "thread", "a".repeat(64), "delivery")
                assertFalse(BotNativeActivity.invalidTapIntent(handled))
                BotNativeActivity.clearAcknowledgedTap(handled)
                assertFalse(BotNativeActivity.invalidTapIntent(handled))
                assertEquals("synthetic-service", handled.getStringExtra("native_connection_id"))
                assertNull(handled.getStringExtra("native_bot_id"))
                assertNull(handled.getStringExtra("native_thread_id"))
                assertNull(handled.getStringExtra("native_tap_identity"))
                assertNull(handled.getStringExtra("native_tap_delivery_key"))
                activity.intent = handled
            }
            scenario.recreate()
            scenario.onActivity { activity ->
                assertFalse(activity.isFinishing)
                assertFalse(BotNativeActivity.invalidTapIntent(activity.intent))
            }
        }
    }

    @Test fun unverifiedTargetIsStillRejectedAtEntry() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val stale = BotNativeActivity.intent(context, "service", "bot", "thread", "a".repeat(64), "delivery")
        // Reproduce the old post-acknowledgement intent that made recreation finish.
        stale.removeExtra("native_tap_identity")
        stale.removeExtra("native_tap_delivery_key")
        assertTrue(BotNativeActivity.invalidTapIntent(stale))
        assertTrue(BotNativeActivity.invalidTapIntent(BotNativeActivity.intent(context, "service", "bot", "thread")))
        assertTrue(BotNativeActivity.invalidTapIntent(BotNativeActivity.intent(context, "service", "bot", "thread", "a".repeat(64))))
        assertFalse(BotNativeActivity.invalidTapIntent(BotNativeActivity.intent(context, "service")))
    }
}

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
            var original: BotNativeActivity? = null
            scenario.onActivity { activity ->
                original = activity
                // Simulate the already-verified and acknowledged branch, without a real session.
                val handled = BotNativeActivity.intent(context, "synthetic-service", "bot", "thread", "a".repeat(64), "delivery")
                // Preserve the launch intent's action, category and component for ActivityScenario's lifecycle matching.
                activity.intent.putExtras(requireNotNull(handled.extras))
                assertFalse(BotNativeActivity.invalidTapIntent(activity.intent))
                BotNativeActivity.clearAcknowledgedTap(activity.intent)
                assertFalse(BotNativeActivity.invalidTapIntent(activity.intent))
                assertEquals("synthetic-service", activity.intent.getStringExtra("native_connection_id"))
                assertNull(activity.intent.getStringExtra("native_bot_id"))
                assertNull(activity.intent.getStringExtra("native_thread_id"))
                assertNull(activity.intent.getStringExtra("native_tap_identity"))
                assertNull(activity.intent.getStringExtra("native_tap_delivery_key"))
            }
            scenario.recreate()
            scenario.onActivity { activity ->
                assertNotSame(original, activity)
                assertFalse(activity.isFinishing)
                assertFalse(BotNativeActivity.invalidTapIntent(activity.intent))
                assertEquals("synthetic-service", activity.intent.getStringExtra("native_connection_id"))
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

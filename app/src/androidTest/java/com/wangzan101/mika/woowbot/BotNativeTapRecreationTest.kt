package com.wangzan101.mika.woowbot

import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.BuildConfig
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

/** Synthetic intents only: no server, Firebase, or paired credentials are required. */
@RunWith(AndroidJUnit4::class)
class BotNativeTapRecreationTest {
    @Test fun acknowledgedTapClearsTargetWithoutReopeningRetiredNativeEntry() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val handled = BotNativeActivity.intent(context, "synthetic-service", "bot", "thread", "a".repeat(64), "delivery")
        assertFalse(BotNativeActivity.invalidTapIntent(handled))
        BotNativeActivity.clearAcknowledgedTap(handled)
        assertFalse(BotNativeActivity.invalidTapIntent(handled))
        assertEquals("synthetic-service", handled.getStringExtra("native_connection_id"))
        assertNull(handled.getStringExtra("native_bot_id"))
        assertNull(handled.getStringExtra("native_thread_id"))
        assertNull(handled.getStringExtra("native_tap_identity"))
        assertNull(handled.getStringExtra("native_tap_delivery_key"))
        // Clearing acknowledgement fields is not admission to the retired native chat.
        assertFalse(BotNativeActivity.recoveryEntryAllowed(handled))
        val forgedRecovery = BotNativeActivity.recoveryIntent(context)
            .putExtras(requireNotNull(handled.extras))
        assertFalse(BotNativeActivity.recoveryEntryAllowed(forgedRecovery))
    }

    @Test fun explicitRecoveryEntrySurvivesActivityRecreation() {
        check(BuildConfig.WOOWTECHBOT_ENABLED && BuildConfig.DEBUG)
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        check(context.packageName in setOf("io.woowtech.agent", "io.woowtech.agent.pocomediaqa"))
        check(android.os.Build.HARDWARE.contains("ranchu") || android.os.Build.HARDWARE.contains("goldfish"))
        // Exercise only the remaining product recovery screen; no fake acknowledgement
        // is inserted into an Activity to bypass its entry policy.
        ActivityScenario.launch<BotNativeActivity>(BotNativeActivity.recoveryIntent(context)).use { scenario ->
            var original: BotNativeActivity? = null
            scenario.onActivity { activity ->
                original = activity
                assertTrue(BotNativeActivity.recoveryEntryAllowed(activity.intent))
                assertNull(activity.intent.getStringExtra("native_connection_id"))
            }
            scenario.recreate()
            scenario.onActivity { activity ->
                assertNotSame(original, activity)
                assertFalse(activity.isFinishing)
                assertTrue(BotNativeActivity.recoveryEntryAllowed(activity.intent))
                assertFalse(BotNativeActivity.invalidTapIntent(activity.intent))
                assertNull(activity.intent.getStringExtra("native_connection_id"))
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
        assertFalse(BotNativeActivity.recoveryEntryAllowed(stale))
        assertTrue(BotNativeActivity.invalidTapIntent(BotNativeActivity.intent(context, "service", "bot", "thread")))
        assertTrue(BotNativeActivity.invalidTapIntent(BotNativeActivity.intent(context, "service", "bot", "thread", "a".repeat(64))))
        assertFalse(BotNativeActivity.invalidTapIntent(BotNativeActivity.intent(context, "service")))
    }
}

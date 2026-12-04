package com.wangzan101.mika.woowbot

import android.app.Activity
import android.app.Application
import android.content.Intent
import android.os.Bundle
import android.view.WindowManager
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.BuildConfig
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

/** Old native intents remain rejected after the website-entry migration. Synthetic data only. */
@RunWith(AndroidJUnit4::class)
class BotNativeTapRecreationTest {
    @Test fun recoveryOnlyEntrySurvivesRecreationWithoutAChatTarget() {
        check(BuildConfig.WOOWTECHBOT_ENABLED)
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        ActivityScenario.launch<BotNativeActivity>(BotNativeActivity.recoveryIntent(context)).use { scenario ->
            var original: BotNativeActivity? = null
            scenario.onActivity { activity ->
                original = activity
                assertTrue(BotNativeActivity.recoveryEntryAllowed(activity.intent))
                assertTrue(activity.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE != 0)
            }
            scenario.recreate()
            scenario.onActivity { activity ->
                assertNotSame(original, activity)
                assertFalse(activity.isFinishing)
                assertTrue(BotNativeActivity.recoveryEntryAllowed(activity.intent))
                assertNull(activity.intent.getStringExtra("native_connection_id"))
                assertTrue(activity.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE != 0)
            }
        }
    }

    @Test fun acknowledgedNativeTargetCannotReopenChatAfterUpdate() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val handled = BotNativeActivity.intent(context, "synthetic-service", "bot", "thread", "a".repeat(64), "delivery")
        assertFalse(BotNativeActivity.invalidTapIntent(handled))
        BotNativeActivity.clearAcknowledgedTap(handled)
        assertFalse(BotNativeActivity.invalidTapIntent(handled))
        assertEquals("synthetic-service", handled.getStringExtra("native_connection_id"))
        for (key in listOf("native_bot_id", "native_thread_id", "native_tap_identity", "native_tap_delivery_key"))
            assertNull(handled.getStringExtra(key))
        assertFalse(BotNativeActivity.recoveryEntryAllowed(handled))
        // ActivityScenario expects a resumed activity, but this rejected legacy
        // intent must finish during onCreate, before any UI can be resumed.
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val application = context.applicationContext as Application
        val destroyed = CountDownLatch(1)
        val created = AtomicBoolean(false)
        val resumed = AtomicBoolean(false)
        val callbacks = object : Application.ActivityLifecycleCallbacks {
            private fun matches(activity: Activity) = activity is BotNativeActivity &&
                activity.intent.getStringExtra("native_connection_id") == "synthetic-service"
            override fun onActivityCreated(activity: Activity, state: Bundle?) {
                if (matches(activity)) created.set(true)
            }
            override fun onActivityStarted(activity: Activity) = Unit
            override fun onActivityResumed(activity: Activity) {
                if (matches(activity)) resumed.set(true)
            }
            override fun onActivityPaused(activity: Activity) = Unit
            override fun onActivityStopped(activity: Activity) = Unit
            override fun onActivitySaveInstanceState(activity: Activity, state: Bundle) = Unit
            override fun onActivityDestroyed(activity: Activity) {
                if (matches(activity)) destroyed.countDown()
            }
        }
        instrumentation.runOnMainSync { application.registerActivityLifecycleCallbacks(callbacks) }
        try {
            context.startActivity(handled.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            val ended = destroyed.await(10, TimeUnit.SECONDS)
            assertTrue("rejected native target must finish; created=${created.get()} resumed=${resumed.get()}", ended)
            assertFalse("rejected native target must never resume", resumed.get())
        } finally {
            instrumentation.runOnMainSync { application.unregisterActivityLifecycleCallbacks(callbacks) }
        }
    }

    @Test fun recoveryEntryRejectsEveryInjectedNativeTarget() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        for (key in listOf("native_connection_id", "native_bot_id", "native_thread_id", "native_tap_identity", "native_tap_delivery_key")) {
            assertFalse(key, BotNativeActivity.recoveryEntryAllowed(
                BotNativeActivity.recoveryIntent(context).putExtra(key, "synthetic")))
        }
    }

    @Test fun unverifiedTargetIsStillRejectedAtEntry() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val stale = BotNativeActivity.intent(context, "service", "bot", "thread", "a".repeat(64), "delivery")
        stale.removeExtra("native_tap_identity")
        stale.removeExtra("native_tap_delivery_key")
        assertTrue(BotNativeActivity.invalidTapIntent(stale))
        assertFalse(BotNativeActivity.recoveryEntryAllowed(stale))
        assertTrue(BotNativeActivity.invalidTapIntent(BotNativeActivity.intent(context, "service", "bot", "thread")))
        assertTrue(BotNativeActivity.invalidTapIntent(BotNativeActivity.intent(context, "service", "bot", "thread", "a".repeat(64))))
        assertFalse(BotNativeActivity.invalidTapIntent(BotNativeActivity.intent(context, "service")))
        assertFalse(BotNativeActivity.recoveryEntryAllowed(BotNativeActivity.intent(context, "service")))
    }
}

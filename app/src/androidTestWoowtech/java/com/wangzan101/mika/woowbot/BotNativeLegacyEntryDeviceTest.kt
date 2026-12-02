package com.wangzan101.mika.woowbot

import android.app.Activity
import android.app.Application
import android.content.Intent
import android.os.Bundle
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import androidx.lifecycle.Lifecycle
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class BotNativeLegacyEntryDeviceTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context = instrumentation.targetContext

    @Test fun recoveryRequiresAnExplicitTargetFreeIntent() {
        val recovery = BotServicesActivity.nativeRecoveryIntent(context)
        assertTrue(BotNativeActivity.recoveryEntryAllowed(recovery))
        for (key in listOf("native_connection_id", "native_bot_id", "native_thread_id", "native_tap_identity", "native_tap_delivery_key")) {
            assertFalse(key, BotNativeActivity.recoveryEntryAllowed(Intent(recovery).putExtra(key, "synthetic")))
            assertFalse("non-string $key", BotNativeActivity.recoveryEntryAllowed(Intent(recovery).putExtra(key, 17)))
        }
        assertFalse(BotNativeActivity.recoveryEntryAllowed(BotNativeActivity.intent(context)))
        assertFalse(BotNativeActivity.recoveryEntryAllowed(BotNativeActivity.intent(context, connectionId = "synthetic")))
        assertFalse(BotNativeActivity.recoveryEntryAllowed(BotNativeActivity.intent(context, connectionId = "synthetic", botId = "bot", threadId = "thread", tapIdentity = "identity", deliveryKey = "delivery")))
        ActivityScenario.launch<BotNativeActivity>(recovery).use { assertEquals(Lifecycle.State.RESUMED, it.state) }
    }

    @Test fun oldNativeTargetFinishesWithoutChangingNativeStore() {
        val store = BotNativeStore(context)
        val record = store.add("https://legacy-entry-fixture.invalid", BotPairingSession("synthetic-token", """{"id":"synthetic-session"}"""))
        val before = store.allForPairingEntry()
        assertTrue(before.contains(record))
        val created = CountDownLatch(1)
        val launched = AtomicReference<Activity>()
        val application = context.applicationContext as Application
        val callbacks = object : Application.ActivityLifecycleCallbacks {
            override fun onActivityCreated(activity: Activity, state: Bundle?) {
                if (activity is BotNativeActivity) { launched.set(activity); created.countDown() }
            }
            override fun onActivityStarted(activity: Activity) = Unit
            override fun onActivityResumed(activity: Activity) = Unit
            override fun onActivityPaused(activity: Activity) = Unit
            override fun onActivityStopped(activity: Activity) = Unit
            override fun onActivitySaveInstanceState(activity: Activity, state: Bundle) = Unit
            override fun onActivityDestroyed(activity: Activity) = Unit
        }
        instrumentation.runOnMainSync { application.registerActivityLifecycleCallbacks(callbacks) }
        try {
            context.startActivity(BotNativeActivity.intent(context, connectionId = record.id).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            assertTrue("legacy activity did not launch", created.await(10, TimeUnit.SECONDS))
            instrumentation.waitForIdleSync()
            val activity = launched.get()
            assertTrue("legacy target must finish before showing native chat", activity.isFinishing || activity.isDestroyed)
            assertEquals(before, store.allForPairingEntry())
        } finally {
            instrumentation.runOnMainSync { application.unregisterActivityLifecycleCallbacks(callbacks) }
            store.retire(record.id)
            store.forgetRetired(record.id)
        }
    }
}

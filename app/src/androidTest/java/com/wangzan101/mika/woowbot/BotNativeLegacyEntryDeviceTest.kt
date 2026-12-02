package com.wangzan101.mika.woowbot

import android.content.Intent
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
        val recovery = BotNativeActivity.recoveryIntent(context)
        assertTrue(BotNativeActivity.recoveryEntryAllowed(recovery))
        for (key in listOf("native_connection_id", "native_bot_id", "native_thread_id", "native_tap_identity", "native_tap_delivery_key")) {
            assertFalse(key, BotNativeActivity.recoveryEntryAllowed(Intent(recovery).putExtra(key, "synthetic")))
        }
        assertFalse(BotNativeActivity.recoveryEntryAllowed(BotNativeActivity.intent(context, connectionId = "synthetic")))
        assertFalse(BotNativeActivity.recoveryEntryAllowed(BotNativeActivity.intent(context, connectionId = "synthetic", botId = "bot", threadId = "thread", tapIdentity = "identity", deliveryKey = "delivery")))
        ActivityScenario.launch<BotNativeActivity>(recovery).use { assertEquals(Lifecycle.State.RESUMED, it.state) }
    }

    @Test fun oldNativeTargetFinishesWithoutChangingNativeStore() {
        val store = BotNativeStore(context)
        val record = store.add("https://legacy-entry-fixture.invalid", BotPairingSession("synthetic-token", """{"id":"synthetic-session"}"""))
        val before = store.allForPairingEntry()
        assertTrue(before.contains(record))
        val monitor = instrumentation.addMonitor(BotNativeActivity::class.java.name, null, false)
        try {
            context.startActivity(BotNativeActivity.intent(context, connectionId = record.id, botId = "bot", threadId = "thread", tapIdentity = "identity", deliveryKey = "delivery").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            val activity = monitor.waitForActivityWithTimeout(10000)
            assertNotNull("legacy activity did not launch", activity)
            instrumentation.waitForIdleSync()
            assertTrue("legacy target must finish before showing native chat", activity!!.isFinishing || activity.isDestroyed)
            assertEquals(before, BotNativeStore(context).allForPairingEntry())
        } finally {
            instrumentation.removeMonitor(monitor)
            store.retire(record.id)
            store.forgetRetired(record.id)
        }
    }
}

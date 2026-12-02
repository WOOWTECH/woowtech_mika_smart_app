package com.wangzan101.mika.woowbot

import android.os.Build
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.BuildConfig
import com.wangzan101.mika.R
import java.io.File
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** Disposable emulator, synthetic records only: recovery entry must not replay or discard data. */
@RunWith(AndroidJUnit4::class)
class BotNativeUnknownDeviceTest {
    @get:Rule val compose = createEmptyComposeRule()

    @Test fun recoveryOnlySupportPreservesUnconfirmedMarkerWithoutExchange() {
        check(BuildConfig.DEBUG && BuildConfig.PLAY_EDITION && BuildConfig.WOOWTECHBOT_ENABLED)
        check(Build.HARDWARE.contains("ranchu") || Build.HARDWARE.contains("goldfish"))
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val store = BotNativeStore(context)
        val record = store.add("https://synthetic-recovery.invalid", BotPairingSession("synthetic-only-token", "{}"))
        val before = store.all()
        val base = File(context.noBackupFilesDir, "woowbot-native-connections.enc")
        val original = base.readBytes()
        val marker = File(context.noBackupFilesDir, base.name + ".new")
        check(!marker.exists())
        val contents = "synthetic-unconfirmed-marker".toByteArray()
        marker.writeBytes(contents)
        PairingExchangeAudit.reset()
        try {
            ActivityScenario.launch<BotNativeActivity>(BotServicesActivity.nativeRecoveryIntent(context)).use { scenario ->
                val labels = mutableMapOf<Int, String>()
                val ids = listOf(R.string.bot_native_recovery_review, R.string.bot_native_recovery_support,
                    R.string.bot_services_scan_qr, R.string.bot_native_continue)
                scenario.onActivity { a -> ids.forEach { labels[it] = a.getString(it) } }
                fun waitText(id: Int) = compose.waitUntil(30_000) {
                    compose.onAllNodesWithText(labels.getValue(id)).fetchSemanticsNodes().isNotEmpty()
                }
                waitText(R.string.bot_native_recovery_review)
                compose.onNodeWithText(labels.getValue(R.string.bot_services_scan_qr)).assertDoesNotExist()
                compose.onNodeWithText(labels.getValue(R.string.bot_native_continue)).assertDoesNotExist()
                compose.onNodeWithText(labels.getValue(R.string.bot_native_recovery_review)).performScrollTo().performClick()
                waitText(R.string.bot_native_recovery_support)
                compose.onNodeWithText(labels.getValue(R.string.bot_native_recovery_support)).performScrollTo().assertIsDisplayed()
                assertArrayEquals(contents, marker.readBytes())
                assertArrayEquals(original, base.readBytes())
                assertEquals(0 to 0, PairingExchangeAudit.counts())
            }
        } finally {
            marker.delete() // Only the synthetic marker made by this disposable-emulator test.
            assertEquals(before, store.all())
            store.retire(record.id); store.forgetRetired(record.id)
        }
    }
}

package com.wangzan101.mika.woowbot

import android.os.Build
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
import com.wangzan101.mika.woowbot.push.BotPushRuntime
import java.io.File
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** A fresh disposable emulator and synthetic bytes only; never a user's device or data. */
@RunWith(AndroidJUnit4::class)
class BotNativeBackupSupportDeviceTest {
    @get:Rule val compose = createEmptyComposeRule()

    @Test fun loneBackupRemainsUntouchedThroughSupportAndRecreation() {
        check(BuildConfig.DEBUG)
        check(Build.HARDWARE.contains("ranchu") || Build.HARDWARE.contains("goldfish"))
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        check(context.packageName != BuildConfig.WOOWTECHBOT_FIREBASE_PACKAGE)
        // Drain the initial synthetic push refresh before placing the fixture.
        runBlocking { withTimeout(15_000) { BotPushRuntime.controller?.refresh() } }
        val dir = context.noBackupFilesDir
        val allowed = setOf("woowbot-native-connections.lock", "woowbot-native-publication.lock")
        check(dir.listFiles()!!.none { it.name.startsWith("woowbot-native-") && it.name !in allowed })
        val base = File(dir, "woowbot-native-connections.enc")
        val backup = File(dir, base.name + ".bak")
        val synthetic = "synthetic-private-fixture".toByteArray()
        check(backup.createNewFile())
        backup.outputStream().use { it.write(synthetic); it.fd.sync() }
        PairingExchangeAudit.reset()
        val labels = mutableMapOf<Int, String>()
        val ids = listOf(R.string.bot_native_store_recovery, R.string.bot_native_recovery_review,
            R.string.bot_native_recovery_support, R.string.bot_native_recovery_support_code)
        fun waitText(value: String) = compose.waitUntil(30_000) {
            compose.onAllNodesWithText(value).fetchSemanticsNodes().isNotEmpty()
        }
        fun verifySupport() {
            waitText(labels.getValue(R.string.bot_native_store_recovery))
            waitText(labels.getValue(R.string.bot_native_recovery_review))
            compose.onNodeWithText(labels.getValue(R.string.bot_native_recovery_review)).performScrollTo().performClick()
            waitText(labels.getValue(R.string.bot_native_recovery_support))
            waitText(labels.getValue(R.string.bot_native_recovery_support_code) + " NRS-08")
            assertFalse(base.exists())
            assertArrayEquals(synthetic, backup.readBytes())
            assertEquals(0 to 0, PairingExchangeAudit.counts())
            assertTrue(compose.onAllNodesWithText("synthetic-private-fixture", substring = true).fetchSemanticsNodes().isEmpty())
            assertTrue(compose.onAllNodesWithText("woowbot-native-connections", substring = true).fetchSemanticsNodes().isEmpty())
        }
        ActivityScenario.launch(BotNativeActivity::class.java).use { scenario ->
            scenario.onActivity { activity -> ids.forEach { labels[it] = activity.getString(it) } }
            verifySupport()
            scenario.recreate()
            verifySupport()
        }
        assertFalse(base.exists()); assertArrayEquals(synthetic, backup.readBytes())
    }
}

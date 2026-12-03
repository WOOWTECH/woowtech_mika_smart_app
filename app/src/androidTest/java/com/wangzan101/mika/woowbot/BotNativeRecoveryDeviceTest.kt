package com.wangzan101.mika.woowbot

import android.app.KeyguardManager
import android.os.Build
import android.view.accessibility.AccessibilityNodeInfo
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.R
import java.io.File
import java.nio.file.Files
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** Disposable emulator and synthetic data only. Never run on a user's device. */
@RunWith(AndroidJUnit4::class)
class BotNativeRecoveryDeviceTest {
    @get:Rule val compose = createEmptyComposeRule()

    @Test fun screenLockCancellationRecreationAndAuthenticatedArchive() {
        check(Build.HARDWARE.contains("ranchu") || Build.HARDWARE.contains("goldfish"))
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val context = instrumentation.targetContext
        val directory = context.noBackupFilesDir
        val base = File(directory, "woowbot-native-connections.enc")
        val stage = File(directory, base.name + ".staging")
        // Application startup may already have created the stable, credential-free lock inode.
        check(directory.listFiles()!!.none {
            it.name.startsWith("woowbot-native-") && it.name != "woowbot-native-connections.lock"
        })
        check(!context.getSystemService(KeyguardManager::class.java).isDeviceSecure)
        fun shell(command: String): String = instrumentation.uiAutomation.executeShellCommand(command).use {
            it.fileDescriptor.let { fd -> java.io.FileInputStream(fd).bufferedReader().readText() }
        }
        shell("locksettings set-pin 864200")
        check(context.getSystemService(KeyguardManager::class.java).isDeviceSecure)

        val store = BotNativeStore(context)
        store.add("https://recovery.example", BotPairingSession("synthetic-only-recovery-token", "{}"))
        val original = base.readBytes()
        Files.copy(base.toPath(), stage.toPath())
        val label: (Int) -> String = context::getString
        fun waitText(text: String) = compose.waitUntil(20_000) {
            compose.onAllNodesWithText(text).fetchSemanticsNodes().isNotEmpty()
        }
        fun review() {
            waitText(label(R.string.bot_native_recovery_review))
            compose.onNodeWithText(label(R.string.bot_native_recovery_review)).performScrollTo().performClick()
            waitText(label(R.string.bot_native_recovery_archive))
        }
        fun editable(node: AccessibilityNodeInfo?): Boolean {
            if (node == null) return false
            if (node.isEditable) return true
            return (0 until node.childCount).any { editable(node.getChild(it)) }
        }
        val systemPackages = setOf("com.android.systemui", "com.android.settings")
        fun systemRoot(node: AccessibilityNodeInfo?) = node?.packageName?.toString() in systemPackages
        fun credentialInputVisible(): Boolean {
            val automation = instrumentation.uiAutomation
            // Focus may move to the keyboard; inspect the remaining interactive windows as well.
            val roots = listOfNotNull(automation.rootInActiveWindow) + automation.windows.mapNotNull { it.root }
            return roots.any { systemRoot(it) && editable(it) }
        }
        fun authenticate(scenario: ActivityScenario<BotNativeActivity>) {
            compose.onNodeWithText(label(R.string.bot_native_recovery_archive)).performClick()
            try {
                compose.waitUntil(20_000) { credentialInputVisible() }
            } catch (failure: Throwable) {
                val automation = instrumentation.uiAutomation
                val active = automation.rootInActiveWindow
                val windows = automation.windows.mapNotNull { it.root }
                fun visible(id: Int) = runCatching {
                    compose.onAllNodesWithText(label(id)).fetchSemanticsNodes().isNotEmpty()
                }.getOrDefault(false)
                val diagnostic = "synthetic-auth-diagnostic stageExists=${stage.exists()} " +
                    "activeSystem=${systemRoot(active)} activeEditable=${editable(active)} " +
                    "systemWindow=${windows.any { systemRoot(it) }} credentialInputVisible=${credentialInputVisible()} " +
                    "authFailed=${visible(R.string.bot_native_recovery_auth_failed)} activityState=${scenario.state.name}"
                throw AssertionError(diagnostic, failure)
            }
        }

        ActivityScenario.launch<BotNativeActivity>(BotNativeActivity.recoveryIntent(context)).use { scenario ->
            review()
            scenario.recreate()
            assertTrue(stage.exists())
            review()
            authenticate(scenario)
            shell("input keyevent KEYCODE_BACK")
            val dismissed = try {
                compose.waitUntil(4_000) {
                    compose.onAllNodesWithText(label(R.string.bot_native_recovery_auth_failed)).fetchSemanticsNodes().isNotEmpty()
                }
                true
            } catch (_: androidx.compose.ui.test.ComposeTimeoutException) { false }
            if (!dismissed) {
                // Back may first dismiss the keyboard; do not send Back to the app.
                check(credentialInputVisible())
                shell("input keyevent KEYCODE_BACK")
                waitText(label(R.string.bot_native_recovery_auth_failed))
            }
            assertTrue(stage.exists())
            assertArrayEquals(original, base.readBytes())
            review()
            authenticate(scenario)
            shell("input text 864200")
            shell("input keyevent KEYCODE_ENTER")
            try {
                waitText(label(R.string.bot_native_recovery_done))
            } catch (failure: Throwable) {
                // Do not print screen content, fixture values, or credential input.
                fun visible(id: Int) = runCatching {
                    compose.onAllNodesWithText(label(id)).fetchSemanticsNodes().isNotEmpty()
                }.getOrDefault(false)
                val editableActive = runCatching { credentialInputVisible() }.getOrDefault(false)
                val diagnostic = "synthetic-recovery-diagnostic stageExists=${stage.exists()} " +
                    "credentialInputVisible=$editableActive authFailed=${visible(R.string.bot_native_recovery_auth_failed)} " +
                    "unavailable=${visible(R.string.bot_native_recovery_unavailable)} " +
                    "reviewVisible=${visible(R.string.bot_native_recovery_review)}"
                throw AssertionError(diagnostic, failure)
            }
            assertFalse(stage.exists())
            assertArrayEquals(original, base.readBytes())
            val archived = directory.listFiles()!!.single { it.name.startsWith("woowbot-native-archive-") }
            assertArrayEquals(original, File(archived, "staging").readBytes())
            assertEquals(1, store.all().size)
            assertFalse(original.toString(Charsets.ISO_8859_1).contains("synthetic-only-recovery-token"))
        }
    }
}

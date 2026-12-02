package com.wangzan101.mika.woowbot

import android.app.KeyguardManager
import android.os.Build
import android.os.Bundle
import android.view.accessibility.AccessibilityNodeInfo
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onNodeWithContentDescription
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
        var phase = "preflight"
        try {
        check(Build.HARDWARE.contains("ranchu") || Build.HARDWARE.contains("goldfish"))
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        fun markPhase(next: String) {
            phase = next
            instrumentation.sendStatus(2, Bundle().apply { putString("synthetic-recovery-phase", next) })
        }
        markPhase(phase)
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
        markPhase("set-screen-lock")
        shell("locksettings set-pin 864200")
        check(context.getSystemService(KeyguardManager::class.java).isDeviceSecure)

        markPhase("prepare-duplicate")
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
        fun credentialInputVisible(): Boolean {
            val root = instrumentation.uiAutomation.rootInActiveWindow ?: return false
            // The activity also contains editable pairing fields; they are not the PIN prompt.
            val packageName = root.packageName?.toString()
            return packageName in setOf("com.android.systemui", "com.android.settings") && editable(root)
        }
        fun authenticate() {
            compose.onNodeWithText(label(R.string.bot_native_recovery_archive)).performClick()
            compose.waitUntil(20_000) { credentialInputVisible() }
        }

        ActivityScenario.launch<BotNativeActivity>(BotServicesActivity.nativeRecoveryIntent(context)).use { scenario ->
            markPhase("first-review")
            waitText(label(R.string.bot_native_recovery_review))
            compose.onNodeWithText(label(R.string.bot_services_scan_qr)).assertDoesNotExist()
            compose.onNodeWithContentDescription(label(R.string.bot_pair_link_placeholder)).assertDoesNotExist()
            compose.onNodeWithContentDescription(label(R.string.bot_native_code)).assertDoesNotExist()
            review()
            markPhase("recreate")
            scenario.recreate()
            assertTrue(stage.exists())
            markPhase("review-after-recreate")
            review()
            markPhase("cancel-authentication")
            authenticate()
            shell("input keyevent KEYCODE_BACK")
            try {
                // Back can first dismiss the PIN keyboard. Never send another Back to the app.
                val dismissed = runCatching { compose.waitUntil(4_000) {
                    compose.onAllNodesWithText(label(R.string.bot_native_recovery_auth_failed)).fetchSemanticsNodes().isNotEmpty()
                } }.isSuccess
                if (!dismissed) {
                    check(credentialInputVisible())
                    shell("input keyevent KEYCODE_BACK")
                    waitText(label(R.string.bot_native_recovery_auth_failed))
                }
            } catch (failure: Throwable) {
                val diagnostic = "synthetic-cancel-diagnostic stageExists=${stage.exists()} " +
                    "credentialInputVisible=${credentialInputVisible()} activityState=${scenario.state.name}"
                throw AssertionError(diagnostic, failure)
            }
            assertTrue(stage.exists())
            assertArrayEquals(original, base.readBytes())
            markPhase("review-after-cancel")
            review()
            markPhase("confirm-authentication")
            authenticate()
            shell("input text 864200")
            shell("input keyevent KEYCODE_ENTER")
            markPhase("wait-for-archive")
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
                    "reviewVisible=${visible(R.string.bot_native_recovery_review)} " +
                    "unknown=${visible(R.string.bot_native_store_unknown)} " +
                    "archiveExists=${directory.listFiles()?.any { it.name.startsWith("woowbot-native-archive-") } == true} " +
                    "activityState=${scenario.state.name}"
                throw AssertionError(diagnostic, failure)
            }
            markPhase("verify-archive")
            compose.onNodeWithText(label(R.string.bot_services_scan_qr)).assertDoesNotExist()
            compose.onNodeWithContentDescription(label(R.string.bot_native_code)).assertDoesNotExist()
            assertFalse(stage.exists())
            assertArrayEquals(original, base.readBytes())
            val archived = directory.listFiles()!!.single { it.name.startsWith("woowbot-native-archive-") }
            assertArrayEquals(original, File(archived, "staging").readBytes())
            assertEquals(1, store.all().size)
            assertFalse(original.toString(Charsets.ISO_8859_1).contains("synthetic-only-recovery-token"))
        }
        } catch (failure: Throwable) {
            throw AssertionError("synthetic-recovery-phase=$phase", failure)
        }
    }
}

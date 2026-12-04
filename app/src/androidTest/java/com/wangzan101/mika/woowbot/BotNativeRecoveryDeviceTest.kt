package com.wangzan101.mika.woowbot

import android.app.KeyguardManager
import android.app.UiAutomation
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.view.accessibility.AccessibilityNodeInfo
import androidx.lifecycle.Lifecycle
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.R
import com.wangzan101.mika.BuildConfig
import java.io.File
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import org.json.JSONArray
import org.json.JSONObject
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

        fun snapshot(phase: String, scenario: ActivityScenario<BotNativeActivity>, primary: Throwable? = null) {
            // This observer cannot authorize authentication or change the original test result.
            try {
                val state = runCatching { scenario.state }.getOrNull()
                val eligible = BuildConfig.DEBUG && BuildConfig.WOOWTECHBOT_ENABLED &&
                    context.packageName in setOf("io.woowtech.agent", "io.woowtech.agent.pocomediaqa") &&
                    (Build.HARDWARE.contains("ranchu") || Build.HARDWARE.contains("goldfish"))
                val record = RecoveryInputSnapshot.collect(
                    { instrumentation.uiAutomation }, phase, eligible, stage.exists(),
                    state != null, state == Lifecycle.State.RESUMED,
                    state?.isAtLeast(Lifecycle.State.STARTED) == true, state == Lifecycle.State.DESTROYED)
                val encoded = record.toString()
                check(encoded.toByteArray(Charsets.UTF_8).size <= 6144)
                instrumentation.sendStatus(2, Bundle().apply { putString("synthetic_recovery_input_snapshot", encoded) })
            } catch (_: Throwable) {
                // No exception message, credential, or arbitrary payload is emitted on diagnostic failure.
                primary?.addSuppressed(IllegalStateException("Recovery input snapshot unavailable"))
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
            snapshot("before_input", scenario)
            shell("input text 864200")
            shell("input keyevent KEYCODE_ENTER")
            snapshot("after_enter", scenario)
            try {
                waitText(label(R.string.bot_native_recovery_done))
            } catch (failure: Throwable) {
                snapshot("timeout", scenario, failure)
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

/** Passive, non-atomic AX aggregates only. Never reads text, descriptions, resource IDs, or a credential. */
private object RecoveryInputSnapshot {
    private val inFlight = AtomicBoolean(false)
    private val poisoned = AtomicBoolean(false)
    private val systemPackages = setOf("com.android.systemui", "com.android.settings")

    fun collect(automation: () -> UiAutomation, phase: String, eligible: Boolean, stage: Boolean,
                stateKnown: Boolean, resumed: Boolean, started: Boolean, destroyed: Boolean): JSONObject {
        val start = SystemClock.elapsedRealtime()
        fun record(reason: String) = JSONObject().apply {
            put("schema", 1); put("phase", phase); put("elapsedRealtimeMs", start)
            put("durationMs", SystemClock.elapsedRealtime() - start)
            put("syntheticOnly", eligible); put("stageExists", stage); put("stateKnown", stateKnown)
            put("activityResumed", resumed); put("activityStarted", started); put("activityDestroyed", destroyed)
            put("status", "unknown"); put("reason", reason); put("queryComplete", false); put("truncated", false)
            put("inFlight", inFlight.get()); put("uncertainWork", poisoned.get())
            put("activeRootWindowId", -1); put("activeRootSystem", false)
            for (key in listOf("windowIds", "systemWindowIds", "activeWindowIds", "focusedWindowIds")) put(key, JSONArray())
            for (key in listOf("nodeVisits", "editableNodes", "visibleEditableNodes", "enabledEditableNodes",
                "focusedEditableNodes", "readyEditableNodes", "editableWindowMismatchNodes")) put(key, 0)
        }
        if (!eligible) return record("not_eligible")
        if (poisoned.get() || !inFlight.compareAndSet(false, true)) return record("busy")
        val auto = try { automation() } catch (_: Throwable) {
            inFlight.set(false)
            return record("query_exception")
        }
        val active = AtomicBoolean(true)
        val done = CountDownLatch(1)
        val result = AtomicReference<JSONObject?>()
        val worker = Thread({
            val data = record("incomplete")
            val deadline = SystemClock.elapsedRealtime() + 500
            var complete = true
            var truncated = false
            var visits = 0
            val seenRoots = mutableSetOf<Int>()
            fun budget(depth: Int): Boolean {
                if (!active.get() || depth > 16 || visits >= 96 || SystemClock.elapsedRealtime() >= deadline) {
                    truncated = true
                    return false
                }
                return true
            }
            fun increment(key: String) { data.put(key, data.getInt(key) + 1) }
            fun walk(node: AccessibilityNodeInfo, rootWindow: Int, depth: Int) {
                if (!budget(depth)) return
                visits++
                if (node.packageName?.toString() !in systemPackages) return
                if (node.isEditable) {
                    increment("editableNodes")
                    val visible = node.isVisibleToUser
                    val enabled = node.isEnabled
                    val focused = node.isFocused
                    if (visible) increment("visibleEditableNodes")
                    if (enabled) increment("enabledEditableNodes")
                    if (focused) increment("focusedEditableNodes")
                    val sameWindow = rootWindow >= 0 && node.windowId == rootWindow
                    if (!sameWindow) increment("editableWindowMismatchNodes")
                    if (visible && enabled && focused && sameWindow) increment("readyEditableNodes")
                }
                for (index in 0 until node.childCount) {
                    if (!budget(depth + 1)) break
                    val child = node.getChild(index)
                    if (child == null) { complete = false; continue }
                    try { walk(child, rootWindow, depth + 1) } finally { child.recycle() }
                }
            }
            fun root(node: AccessibilityNodeInfo?) {
                if (node == null) { complete = false; return }
                val id = node.windowId
                if (id >= 0 && !seenRoots.add(id)) return
                if (node.packageName?.toString() in systemPackages) {
                    if (id >= 0) data.getJSONArray("systemWindowIds").put(id)
                    walk(node, id, 0)
                }
            }
            try {
                val activeRoot = auto.rootInActiveWindow
                try {
                    data.put("activeRootWindowId", activeRoot?.windowId ?: -1)
                    data.put("activeRootSystem", activeRoot?.packageName?.toString() in systemPackages)
                    root(activeRoot)
                } finally { activeRoot?.recycle() }
                val windows = auto.windows
                try {
                    if (windows.size > 8) truncated = true
                    for (window in windows.take(8)) {
                        if (!budget(0)) break
                        val id = window.id
                        if (id < 0) complete = false else {
                            data.getJSONArray("windowIds").put(id)
                            if (window.isActive) data.getJSONArray("activeWindowIds").put(id)
                            if (window.isFocused) data.getJSONArray("focusedWindowIds").put(id)
                        }
                        val node = window.root
                        try {
                            if (node != null && (id < 0 || node.windowId != id)) complete = false
                            root(node)
                        } finally { node?.recycle() }
                    }
                } finally { windows.forEach { it.recycle() } }
                data.put("truncated", truncated)
                data.put("queryComplete", complete && !truncated)
                data.put("status", if (complete && !truncated) "observed" else "unknown")
                data.put("reason", if (complete && !truncated) "none" else "incomplete")
            } catch (_: Throwable) {
                data.put("status", "unknown"); data.put("reason", "query_exception")
            } finally {
                data.put("nodeVisits", visits)
                data.put("durationMs", SystemClock.elapsedRealtime() - start)
                inFlight.set(false)
                data.put("inFlight", false); data.put("uncertainWork", poisoned.get())
                if (active.get()) result.set(data)
                done.countDown()
            }
        }, "synthetic-recovery-observer").apply { isDaemon = true }
        try {
            worker.start()
            // The caller wait is bounded; a public AX IPC itself is not a hard wall-clock bound.
            if (done.await(750, TimeUnit.MILLISECONDS)) return result.get() ?: record("query_exception")
        } catch (_: Throwable) {
            if (worker.state == Thread.State.NEW) inFlight.set(false)
        }
        active.set(false)
        poisoned.set(true) // Never accumulate another worker after an uncertain or timed-out query.
        return record("deadline")
    }
}

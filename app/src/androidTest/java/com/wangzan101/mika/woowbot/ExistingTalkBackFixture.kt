package com.wangzan101.mika.woowbot

import android.accessibilityservice.AccessibilityServiceInfo
import android.app.UiAutomation
import android.content.ComponentName
import android.os.Bundle
import android.provider.Settings
import android.view.accessibility.AccessibilityManager
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue

/** Observe an owner-enabled TalkBack. Never enable, disable, or replace any service. */
internal class ExistingTalkBackFixture {
    private val inst = InstrumentationRegistry.getInstrumentation()
    private val context = inst.targetContext
    private var baseline: Map<String, String?>? = null

    fun setUp(beforePhase: String = "before-WebView") {
        assertEquals("Owner must enable TalkBack first and explicitly select this cohort", "true",
            InstrumentationRegistry.getArguments().getString("observeExistingTalkBack"))
        assertTrue("Only isolated QA packages may run the TalkBack fixture",
            context.packageName in setOf("io.woowtech.agent.pocomediaqa", "io.woowtech.assistant.dev"))
        baseline = settings()
        // Connecting ordinary UiAutomation would suppress the service being measured.
        inst.getUiAutomation(AUTOMATION_FLAGS)
        assertReady(beforePhase)
    }

    fun assertReady(phase: String) {
        val manager = context.getSystemService(AccessibilityManager::class.java)
        val talkBack = manager.getEnabledAccessibilityServiceList(AccessibilityServiceInfo.FEEDBACK_ALL_MASK)
            .singleOrNull { ComponentName.unflattenFromString(it.id) == TALKBACK }
        val usable = manager.isEnabled && manager.isTouchExplorationEnabled && talkBack != null &&
            talkBack.feedbackType and AccessibilityServiceInfo.FEEDBACK_SPOKEN != 0 &&
            talkBack.capabilities and AccessibilityServiceInfo.CAPABILITY_CAN_RETRIEVE_WINDOW_CONTENT != 0
        // Only booleans: unrelated user services and their settings never enter the log.
        inst.sendStatus(2, Bundle().apply {
            putString("existing_talkback_phase", phase)
            putBoolean("talkback_visible_to_app", talkBack != null)
            putBoolean("touch_exploration_enabled", manager.isTouchExplorationEnabled)
            putBoolean("talkback_ready", usable)
            putInt("automation_flags", AUTOMATION_FLAGS)
        })
        assertTrue("Existing TalkBack with touch exploration must remain enabled; no automatic fallback", usable)
    }

    fun verifyUnchanged() {
        baseline?.let { before ->
            val after = settings()
            assertTrue("User accessibility/keyboard settings changed during the test", before == after)
        }
    }

    private fun settings() = listOf(Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES,
        Settings.Secure.ACCESSIBILITY_ENABLED, Settings.Secure.DEFAULT_INPUT_METHOD)
        .associateWith { Settings.Secure.getString(context.contentResolver, it) }

    companion object {
        const val AUTOMATION_FLAGS = UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES
        private val TALKBACK = ComponentName("com.google.android.marvin.talkback",
            "com.google.android.marvin.talkback.TalkBackService")
    }
}

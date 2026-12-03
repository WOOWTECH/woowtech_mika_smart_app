package com.wangzan101.mika.woowbot

import android.os.Bundle
import android.os.SystemClock
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.json.JSONObject
import org.junit.AfterClass
import org.junit.BeforeClass
import org.junit.FixMethodOrder
import org.junit.Test
import org.junit.runner.RunWith
import org.junit.runners.MethodSorters
import org.junit.runners.model.MultipleFailureException

/** Fixed, balanced A/B trials, not retries. Every trial has a fresh host and isolated profile.
 * The same first action and strict DOM assertions run in both arms. No failed trial is replaced.
 * Synthetic OS reader on disposable emulators only; this is not physical TalkBack evidence.
 */
@RunWith(AndroidJUnit4::class)
@FixMethodOrder(MethodSorters.NAME_ASCENDING)
class BotWebNavigationComparisonDeviceTest {
    @Test fun editorFirstClick() = compare("editor_click") { contrastEditorActionClick() }
    @Test fun textareaFirstClick() = compare("textarea_click") { contrastTextareaActionClick() }
    @Test fun textareaFirstFocus() = compare("textarea_focus") { contrastTextareaActionFocus() }

    private fun compare(actionName: String, action: BotWebImeAccessibilityDeviceTest.() -> Unit) {
        check(!cleanupInvalidated) { "A prior navigation trial did not clean up; no further hosts may start" }
        val inst = InstrumentationRegistry.getInstrumentation()
        val failures = mutableListOf<Throwable>()
        // Four pairs per action, AB/BA/AB/BA. Record all eight attempts even after an
        // assertion failure, but stop if cleanup fails because the next trial is not independent.
        repeat(4) { pair ->
            val arms = if (pair % 2 == 0) listOf(false, true) else listOf(true, false)
            for ((position, delayed) in arms.withIndex()) {
                val navigation = AttachedLayoutNavigationFixture(waitForLayout = delayed)
                val fixture = BotWebImeAccessibilityDeviceTest().apply {
                    automationFlags = ReaderLikeServiceFixture.AUTOMATION_FLAGS
                    expectedWebViewClass = BotInputPreservingWebView::class.java
                }
                val started = SystemClock.elapsedRealtime()
                val observation = JSONObject().put("action", actionName).put("pair", pair)
                    .put("position", position).put("arm", if (delayed) "attached_layout" else "immediate")
                var phase = "reader_admission"
                var trialFailure: Throwable? = null
                var cleanupFailure: Throwable? = null
                try {
                    binding.beforeMethod()
                    navigation.install()
                    phase = "host_setup"
                    fixture.setUp()
                    fixture.requireExpectedHost()
                    navigation.assertLoadedOnce()
                    binding.service.assertVisible("paired-navigation-ready")
                    phase = "first_action"
                    fixture.action()
                } catch (failure: Throwable) {
                    trialFailure = failure
                    failures += AssertionError("$actionName pair=$pair delayed=$delayed phase=$phase").apply {
                        initCause(failure)
                    }
                } finally {
                    try {
                        binding.afterMethod(
                            "cancel navigation" to {
                                BotServiceActivity.debugInitialNavigationForFixture = null
                                inst.runOnMainSync { navigation.close() }
                            },
                            "close paired host" to { fixture.tearDown() },
                        )
                    } catch (failure: Throwable) {
                        cleanupInvalidated = true
                        cleanupFailure = failure
                        failures += failure
                    }
                    observation.put("passed", trialFailure == null && cleanupFailure == null)
                        .put("phase", phase).put("cleanupPassed", cleanupFailure == null)
                        .put("elapsedMs", SystemClock.elapsedRealtime() - started)
                    if (trialFailure != null) observation.put("failure", trialFailure.toString().take(2048))
                    if (cleanupFailure != null) observation.put("cleanupFailure", cleanupFailure.toString().take(2048))
                    inst.sendStatus(2, Bundle().apply { putString("navigation_trial", observation.toString()) })
                }
                if (cleanupFailure != null) MultipleFailureException.assertEmpty(failures)
            }
        }
        MultipleFailureException.assertEmpty(failures)
    }

    companion object {
        private val binding = ReaderLikeClassBinding("paired-navigation")
        private var cleanupInvalidated = false
        @BeforeClass @JvmStatic fun bind() {
            cleanupInvalidated = false
            binding.setUp()
        }
        @AfterClass @JvmStatic fun restore() = binding.tearDown()
    }
}

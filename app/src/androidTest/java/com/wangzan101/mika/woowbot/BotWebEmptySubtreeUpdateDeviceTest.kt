package com.wangzan101.mika.woowbot

import android.os.Bundle
import android.os.SystemClock
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.json.JSONObject
import org.junit.AfterClass
import org.junit.BeforeClass
import org.junit.Test
import org.junit.runner.RunWith
import org.junit.runners.model.MultipleFailureException

/** Eight fixed fresh-host/profile trials. A=sham, B=title only, AB/BA/AB/BA.
 * All original first-click assertions remain required. A failed trial stays failed even if its
 * diagnostic observes controls later. No eligible failure means no recovery evidence, not a fix.
 */
@RunWith(AndroidJUnit4::class)
class BotWebEmptySubtreeUpdateDeviceTest {
    @Test fun editorFirstClick() = runTrials("editor_first_click") { contrastEditorActionClick() }
    @Test fun textareaFirstClick() = runTrials("textarea_first_click") { contrastTextareaActionClick() }

    private fun runTrials(actionName: String, action: BotWebImeAccessibilityDeviceTest.() -> Unit) {
        val inst = InstrumentationRegistry.getInstrumentation()
        val registry = BotServices.registry(inst.targetContext)
        val failures = mutableListOf<Throwable>()
        val seenProfiles = mutableSetOf<String>()
        var completed = 0
        var eligible = 0
        var stop = false
        try {
            repeat(4) { pair ->
                val arms = if (pair % 2 == 0) listOf(FailedEditableTitleProbe.Arm.SHAM, FailedEditableTitleProbe.Arm.TITLE_ONLY)
                    else listOf(FailedEditableTitleProbe.Arm.TITLE_ONLY, FailedEditableTitleProbe.Arm.SHAM)
                for ((position, arm) in arms.withIndex()) {
                    if (stop) break
                    val probe = FailedEditableTitleProbe(arm, pair, position)
                    val fixture = BotWebImeAccessibilityDeviceTest().apply {
                        automationFlags = ReaderLikeServiceFixture.AUTOMATION_FLAGS
                        expectedWebViewClass = BotInputPreservingWebView::class.java
                        readinessFailureProbe = probe::recordAfterFailure
                    }
                    val baseline = registry.state.value.services.map { it.id }.toSet()
                    val start = SystemClock.elapsedRealtime()
                    var phase = "reader_admission"
                    var original: Throwable? = null
                    var cleanup: Throwable? = null
                    var freshProfile = false
                    try {
                        binding.beforeMethod()
                        check(BotServiceActivity.debugInitialNavigationForFixture == null)
                        phase = "host_setup"
                        fixture.setUp()
                        fixture.requireExpectedHost()
                        val added = registry.state.value.services.filter { it.id !in baseline }
                        check(added.size == 1 && seenProfiles.add(added.single().profileName)) { "Fresh isolated profile required" }
                        freshProfile = true
                        binding.service.assertVisible("empty-subtree-trial-ready")
                        phase = "first_action"
                        fixture.action()
                    } catch (failure: Throwable) {
                        original = failure
                        // Preserve the actual original exception, including suppressed probe errors.
                        failures += failure
                    } finally {
                        try {
                            binding.afterMethod(
                                "probe completed" to { probe.assertQuiescent() },
                                "close fresh host" to { fixture.readinessFailureProbe = null; fixture.tearDown() },
                                "registry cleanup" to { check(registry.state.value.services.map { it.id }.toSet() == baseline) },
                                "fixture cleared" to { check(BotServiceActivity.debugWebFixture == null &&
                                    BotServiceActivity.debugInitialNavigationForFixture == null) },
                            )
                        } catch (failure: Throwable) { cleanup = failure; failures += failure; stop = true }
                        val observation = probe.summary()
                        if (observation.optBoolean("eligible")) eligible++
                        val trial = JSONObject().put("schema", 1).put("pair", pair).put("position", position)
                            .put("arm", if (arm == FailedEditableTitleProbe.Arm.SHAM) "sham" else "title_only")
                            .put("action", actionName).put("phase", phase).put("freshProfile", freshProfile)
                            .put("passed", original == null && cleanup == null).put("cleanupPassed", cleanup == null)
                            .put("elapsedMs", SystemClock.elapsedRealtime() - start).put("probe", observation)
                            .put("originalFailureRetained", original != null)
                        original?.let { trial.put("failureType", it.javaClass.simpleName) }
                        cleanup?.let { trial.put("cleanupFailureType", it.javaClass.simpleName) }
                        completed++
                        try { inst.sendStatus(2, Bundle().apply { putString("empty_subtree_update_trial", trial.toString()) }) }
                        catch (failure: Throwable) { original?.addSuppressed(failure); failures += failure; stop = true }
                    }
                }
            }
        } finally {
            val summary = JSONObject().put("schema", 1).put("plannedTrials", 8).put("completedTrials", completed)
                .put("eligibleFailures", eligible).put("stoppedEarly", stop)
                .put("status", if (eligible == 0) "notEligible" else "failure_observations")
                .put("recoveryIsTestPass", false).put("nativeLeafCacheHitProven", false)
            try { inst.sendStatus(2, Bundle().apply { putString("empty_subtree_update_summary", summary.toString()) }) }
            catch (failure: Throwable) { failures += failure }
        }
        MultipleFailureException.assertEmpty(failures)
    }

    companion object {
        private val binding = ReaderLikeClassBinding("empty-subtree-update")
        @BeforeClass @JvmStatic fun bind() {
            FailedEditableTitleProbe.requireEnvironment()
            binding.setUp()
        }
        @AfterClass @JvmStatic fun restore() = binding.tearDown()
    }
}

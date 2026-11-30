package com.wangzan101.mika.woowbot

import android.app.UiAutomation
import android.graphics.Bitmap
import android.os.SystemClock
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertWidthIsEqualTo
import androidx.compose.ui.test.isRoot
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.printToLog
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.BuildConfig
import com.wangzan101.mika.MikaApp
import com.wangzan101.mika.cap.phone.PhoneServices
import com.wangzan101.mika.core.agent.Turn
import com.wangzan101.mika.ui.MainActivity
import com.wangzan101.mika.ui.components.Adaptive
import org.junit.After
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * Owner 2026-11-29: like woowtechbot's site, the inbox docks beside the chat from a 768 dp window, 280 dp wide. On the
 * workflow's phone emulator (Pixel 6, 411 x 914 dp) this checks that landscape docks the inbox beside the chat and portrait
 * keeps one page at a time, and saves both screenshots for the owner (files/tablet-shots, pulled into the run's evidence).
 *
 * Waits go through the compose rule (its clock only moves while the test synchronises), as in [BotTabletLayoutDeviceTest].
 */
@RunWith(AndroidJUnit4::class)
class BotPhoneLandscapeDeviceTest {
    @get:Rule val compose = createEmptyComposeRule()
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context = instrumentation.targetContext
    private var service: BotService? = null
    private var scenario: ActivityScenario<MainActivity>? = null
    private val shots by lazy { File(context.getExternalFilesDir(null), "tablet-shots").apply { mkdirs() } }
    private val store by lazy { (context.applicationContext as MikaApp).conversations }
    // A few conversations, so the docked inbox shows rows as it does in use.
    private val samples = listOf(
        "phone-qa-trip" to "整理本週行程",
        "phone-qa-lights" to "關掉客廳的燈",
        "phone-qa-report" to "整理月報重點",
    )

    @Before fun setUp() {
        assumeTrue(BuildConfig.WOOWTECHBOT_ENABLED)
        assumeTrue("not a phone", context.resources.configuration.smallestScreenWidthDp < 600)
        // A saved service skips the welcome page (Q18) and a seen guide skips the phone step: the app opens on the inbox.
        service = BotServices.registry(context).add("Phone QA", "https://phone-qa.example.com")
        PhoneServices.of(context).setupPrompt.markGuideSeen()
        samples.forEach { (id, title) ->
            store.append(id, Turn(title, "好的。", "succeeded"))
            store.rename(id, title)
        }
    }

    @After fun tearDown() {
        scenario?.close()
        instrumentation.uiAutomation.setRotation(UiAutomation.ROTATION_UNFREEZE)
        service?.let { s -> runCatching { BotServices.registry(context).remove(s.id) } }
        samples.forEach { (id, _) -> runCatching { store.delete(id) } }
    }

    private fun settle() {
        runCatching { compose.waitForIdle() }
        instrumentation.waitForIdleSync()
        SystemClock.sleep(1500)
    }

    private fun shot(name: String) {
        settle()
        val bitmap = instrumentation.uiAutomation.takeScreenshot() ?: return
        File(shots, "$name.png").outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }

    private fun rotate(rotation: Int) {
        assertTrue("the system must accept the requested rotation", instrumentation.uiAutomation.setRotation(rotation))
        settle()
    }

    private fun windowWidthDp(): Int {
        var width = 0
        scenario!!.onActivity { width = it.resources.configuration.screenWidthDp }
        return width
    }

    private fun awaitTag(tag: String) =
        compose.waitUntil(20_000) { compose.onAllNodesWithTag(tag).fetchSemanticsNodes(atLeastOneRootRequired = false).isNotEmpty() }

    @Test fun inboxDocksInLandscapeAndNotInPortrait() {
        try {
            walk()
        } catch (t: Throwable) {
            runCatching { shot("phone-fail") }
            runCatching { compose.onAllNodes(isRoot()).printToLog("PhoneLandscape") }
            throw t
        }
    }

    private fun walk() {
        // A phone's natural orientation is portrait; a quarter turn makes it landscape.
        scenario = ActivityScenario.launch(MainActivity::class.java)
        // Rotate the resumed app: launching an activity after freezing the launcher can restore the previous orientation
        // on API 35, leaving the test waiting for a dock that cannot exist in a portrait window.
        rotate(UiAutomation.ROTATION_FREEZE_90)
        compose.waitUntil(20_000) { windowWidthDp() >= Adaptive.DockMin.value }
        awaitTag("bot_ui_history")
        val landscape = windowWidthDp()
        assertTrue("landscape $landscape dp should reach the dock threshold", landscape >= Adaptive.DockMin.value)
        compose.onNodeWithTag("bot_ui_history").assertIsDisplayed().assertWidthIsEqualTo(Adaptive.DockWidth)
        awaitTag("composer-field")
        compose.onNodeWithTag("composer-field").assertIsDisplayed()
        // The conversations sit below the assistant header in a 411 dp tall window, off screen until scrolled.
        shot("phone-1-landscape-inbox-and-chat")

        // Portrait: one page at a time; coming from docked the chat shows, not the inbox.
        rotate(UiAutomation.ROTATION_FREEZE_0)
        awaitTag("composer-field")
        val portrait = windowWidthDp()
        assertTrue("portrait $portrait dp should be narrower than the dock threshold", portrait < Adaptive.DockMin.value)
        assertTrue("the inbox should not stay on screen in portrait", compose.onAllNodesWithTag("bot_ui_history").fetchSemanticsNodes().isEmpty())
        shot("phone-2-portrait-chat")
    }
}

package com.wangzan101.mika.woowbot

import android.app.UiAutomation
import android.graphics.Bitmap
import android.os.SystemClock
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertWidthIsEqualTo
import androidx.compose.ui.test.click
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.isRoot
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.printToLog
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.width
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.BuildConfig
import com.wangzan101.mika.MikaApp
import com.wangzan101.mika.R
import com.wangzan101.mika.cap.phone.PhoneServices
import com.wangzan101.mika.core.agent.Turn
import com.wangzan101.mika.ui.MainActivity
import com.wangzan101.mika.ui.components.Adaptive
import com.wangzan101.mika.ui.components.PanelMode
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * Owner 2026-11-29: tapping the chat header's name pill opens woowtechbot's bot panel at the right. Where it goes follows
 * [Adaptive.panel]: on the workflow's phone emulator (Pixel 6, 411 x 914 dp) it covers the chat in portrait and floats over it
 * in landscape; on its tablet (Pixel Tablet, 1280 x 800 dp) it docks beside the chat in landscape and floats in portrait. Each
 * step checks the mode, the tabs switch, a suggestion sends at once, and screenshots are saved for the owner (files/tablet-shots,
 * pulled into the run's evidence).
 *
 * Waits go through the compose rule (its clock only moves while the test synchronises), as in [BotTabletLayoutDeviceTest].
 */
@RunWith(AndroidJUnit4::class)
class BotPanelDeviceTest {
    @get:Rule val compose = createEmptyComposeRule()
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val context = instrumentation.targetContext
    private var service: BotService? = null
    private var scenario: ActivityScenario<MainActivity>? = null
    private val shots by lazy { File(context.getExternalFilesDir(null), "tablet-shots").apply { mkdirs() } }
    private val app by lazy { context.applicationContext as MikaApp }
    // A few conversations, so the panel lists rows as it does in use.
    private val samples = listOf(
        "panel-qa-trip" to "整理本週行程",
        "panel-qa-lights" to "關掉客廳的燈",
        "panel-qa-report" to "整理月報重點",
    )

    @Before fun setUp() {
        assumeTrue(BuildConfig.WOOWTECHBOT_ENABLED)
        // A saved service skips the welcome page (Q18) and a seen guide skips the phone step: the app opens on the inbox.
        service = BotServices.registry(context).add("Panel QA", "https://panel-qa.example.com")
        PhoneServices.of(context).setupPrompt.markGuideSeen()
        samples.forEach { (id, title) ->
            app.conversations.append(id, Turn(title, "好的。", "succeeded"))
            app.conversations.rename(id, title)
        }
    }

    @After fun tearDown() {
        scenario?.close()
        instrumentation.uiAutomation.setRotation(UiAutomation.ROTATION_UNFREEZE)
        // The suggestion sent without a model leaves the "can't start" card on the shared chat; the next test starts clean.
        instrumentation.runOnMainSync { runCatching { app.chat.dismissBlocked() } }
        service?.let { s -> runCatching { BotServices.registry(context).remove(s.id) } }
        samples.forEach { (id, _) -> runCatching { app.conversations.delete(id) } }
    }

    private fun settle() {
        runCatching { compose.waitForIdle() }
        instrumentation.waitForIdleSync()
        // The CI tablet emulator draws about one frame a second at 2560 x 1600.
        SystemClock.sleep(1500)
    }

    private fun shot(name: String) {
        settle()
        val bitmap = instrumentation.uiAutomation.takeScreenshot() ?: return
        File(shots, "$name.png").outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }

    private fun rotate(rotation: Int) {
        instrumentation.uiAutomation.setRotation(rotation)
        settle()
    }

    private fun windowWidthDp(): Int {
        var width = 0
        scenario!!.onActivity { width = it.resources.configuration.screenWidthDp }
        return width
    }

    // While activities swap or relaunch there can be no resumed compose root at all; that is "not yet", not a failure.
    private fun awaitTag(tag: String) =
        compose.waitUntil(20_000) { compose.onAllNodesWithTag(tag).fetchSemanticsNodes(atLeastOneRootRequired = false).isNotEmpty() }

    private fun awaitGone(tag: String) =
        compose.waitUntil(20_000) { compose.onAllNodesWithTag(tag).fetchSemanticsNodes(atLeastOneRootRequired = false).isEmpty() }

    private fun awaitText(text: String) =
        compose.waitUntil(20_000) { compose.onAllNodesWithText(text, substring = true).fetchSemanticsNodes(atLeastOneRootRequired = false).isNotEmpty() }

    @Test fun panelOpensFromTheChatHeaderWhereTheWindowLetsIt() {
        try {
            if (context.resources.configuration.smallestScreenWidthDp >= 600) tablet() else phone()
        } catch (t: Throwable) {
            // What was on screen and in the tree when it failed, for the run's evidence.
            runCatching { shot("panel-fail") }
            runCatching { compose.onAllNodes(isRoot()).printToLog("BotPanel") }
            throw t
        }
    }

    private fun phone() {
        // A phone's natural orientation is portrait; it opens on the full-page inbox, so back to the chat first.
        rotate(UiAutomation.ROTATION_FREEZE_0)
        scenario = ActivityScenario.launch(MainActivity::class.java)
        awaitTag("bot_ui_history")
        compose.onNodeWithText(context.getString(R.string.bot_ui_back)).performClick()
        openPanel()
        assertMode(PanelMode.FullScreen, "phone portrait")
        // The inbox's conversations are listed (the seeded ones are the latest, so among the first five).
        compose.waitUntil(20_000) {
            samples.any { (_, title) -> compose.onAllNodesWithText(title).fetchSemanticsNodes(atLeastOneRootRequired = false).isNotEmpty() }
        }
        shot("panel-phone-1-portrait-details")
        tabs("panel-phone", "portrait")

        // Landscape: beside the docked inbox the chat would keep less than 400 dp, so the panel, still open, floats over it.
        rotate(UiAutomation.ROTATION_FREEZE_90)
        assertMode(PanelMode.Floating, "phone landscape")
        shot("panel-phone-4-landscape-floating")
        // A tap on the chat beside it closes it (24 dp in from the chat's start, well clear of the panel at the end).
        compose.onNodeWithTag("bot_panel_outside").performTouchInput { click(Offset(24.dp.toPx(), centerY)) }
        awaitGone("bot_panel")

        // Portrait again: a suggestion sends at once and the panel makes way for the chat. There is no model on the emulator,
        // so the chat answers with its "can't start" card, which shows the suggestion went the way the composer's text does.
        rotate(UiAutomation.ROTATION_FREEZE_0)
        openPanel()
        compose.onNodeWithTag("bot_panel_list").performScrollToNode(hasTestTag("bot_panel_suggestion_0"))
        // A semantic click: the sticky tabs may sit over the top of a row the list has just scrolled to.
        compose.onNodeWithTag("bot_panel_suggestion_0").performSemanticsAction(SemanticsActions.OnClick)
        awaitGone("bot_panel")
        awaitText(context.getString(R.string.chat_cannot_start))
        shot("panel-phone-5-portrait-suggestion-sent")
    }

    private fun tablet() {
        // The Pixel Tablet's natural orientation is landscape (1280 dp): the panel docks and the chat narrows beside it.
        rotate(UiAutomation.ROTATION_FREEZE_0)
        scenario = ActivityScenario.launch(MainActivity::class.java)
        awaitTag("bot_ui_history")
        openPanel()
        assertMode(PanelMode.Docked, "tablet landscape")
        shot("panel-tablet-1-landscape-docked")
        tabs("panel-tablet", "landscape")

        // Portrait (800 dp): beside the docked inbox the chat would keep less than 400 dp, so the panel floats over it.
        rotate(UiAutomation.ROTATION_FREEZE_90)
        assertMode(PanelMode.Floating, "tablet portrait")
        shot("panel-tablet-4-portrait-floating")
        compose.onNodeWithTag("bot_panel_close").performClick()
        awaitGone("bot_panel")
        awaitTag("composer-field")
    }

    private fun openPanel() {
        awaitTag("bot_ui_name_capsule")
        compose.onNodeWithTag("bot_ui_name_capsule").performClick()
        awaitTag("bot_panel")
        awaitTag("bot_panel_model")
    }

    // Library and Computer with their rows, then back to Details (the panel keeps its tab through a rotation).
    private fun tabs(prefix: String, orientation: String) {
        compose.onNodeWithTag("bot_panel_tab_library").performClick()
        awaitTag("bot_panel_memory")
        awaitTag("bot_panel_skills")
        shot("$prefix-2-$orientation-library")
        compose.onNodeWithTag("bot_panel_tab_computer").performClick()
        awaitTag("bot_panel_web_logins")
        awaitTag("bot_panel_mcp")
        awaitText(context.getString(R.string.bot_ui_panel_computer_note).take(12))
        shot("$prefix-3-$orientation-computer")
        compose.onNodeWithTag("bot_panel_tab_details").performClick()
        awaitTag("bot_panel_model")
    }

    // The mode the window calls for, and the panel laid out that way: 320 dp beside the chat (whose composer ends where the
    // panel begins), 320 dp over it with the tap-outside layer, or as wide as the window.
    private fun assertMode(expected: PanelMode, where: String) {
        val width = windowWidthDp()
        assertEquals("$where: a $width dp window", expected, Adaptive.panel(width.dp, Adaptive.docked(width.dp)))
        awaitTag("bot_panel")
        val panel = compose.onNodeWithTag("bot_panel").assertIsDisplayed()
        val outside = compose.onAllNodesWithTag("bot_panel_outside").fetchSemanticsNodes(atLeastOneRootRequired = false).isNotEmpty()
        when (expected) {
            PanelMode.Docked -> {
                panel.assertWidthIsEqualTo(Adaptive.PanelWidth)
                assertFalse("$where: a docked panel has nothing to tap outside it", outside)
                awaitTag("composer-field")
                val composer = compose.onNodeWithTag("composer-field").assertIsDisplayed().getUnclippedBoundsInRoot()
                val start = panel.getUnclippedBoundsInRoot().left
                assertTrue("$where: the composer ends at ${composer.right}, under the panel from $start", composer.right <= start + 1.dp)
            }
            PanelMode.Floating -> {
                panel.assertWidthIsEqualTo(Adaptive.PanelWidth)
                assertTrue("$where: a floating panel closes on a tap beside it", outside)
            }
            PanelMode.FullScreen -> {
                val shown = panel.getUnclippedBoundsInRoot().width
                assertTrue("$where: the panel is $shown wide in a $width dp window", shown >= (width - 1).dp)
                assertFalse("$where: a full-screen panel has nothing beside it", outside)
            }
        }
    }
}

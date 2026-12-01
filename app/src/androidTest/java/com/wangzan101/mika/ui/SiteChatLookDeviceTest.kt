package com.wangzan101.mika.ui

import androidx.activity.ComponentActivity
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material3.Text
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performImeAction
import androidx.compose.ui.test.performScrollToIndex
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.dp
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.wangzan101.mika.R
import com.wangzan101.mika.chat.BotUiProfile
import com.wangzan101.mika.task.SteerNote
import com.wangzan101.mika.task.SteerState
import com.wangzan101.mika.ui.theme.MikaTheme
import com.wangzan101.mika.woowtech.BrandChatFont
import com.wangzan101.mika.woowtech.BrandLicenses
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** Executed by the existing Play emulator workflow on the woowtech flavor. */
@RunWith(AndroidJUnit4::class)
class SiteChatLookDeviceTest {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()
    @get:Rule(order = Int.MAX_VALUE) val closeActivity = com.wangzan101.mika.CloseComposeActivity(compose)
    private val context get() = compose.activity
    private fun string(id: Int) = context.getString(id)

    private fun waitForMenuItem(label: String) {
        compose.waitUntil(5_000) { compose.onAllNodesWithText(label).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText(label).assertIsDisplayed()
    }

    private fun waitForMenuToClose(label: String) {
        compose.waitUntil(5_000) { compose.onAllNodesWithText(label).fetchSemanticsNodes().isEmpty() && compose.activity.hasWindowFocus() }
    }

    @Before fun waitForWindowFocus() { compose.waitUntil(15_000) { compose.activity.hasWindowFocus() } }

    @Test fun composerKeepsAttachmentsModelsVoiceAndSend() {
        var sent = ""
        var models = 0
        var voice = 0
        compose.setContent {
            MikaTheme {
                var text by remember { mutableStateOf("") }
                Box(Modifier.fillMaxSize()) {
                    Composer(Modifier.align(Alignment.BottomCenter), text, { text = it }, ComposerMode.Idle, false, { sent = text }, {},
                        attachPanel = { Text("attachment picker", Modifier.testTag("site-attachment-panel")) },
                        siteName = "Assistant", siteModels = { models++ }, onPickSpeech = { voice++ })
                }
            }
        }
        compose.onNodeWithText(context.getString(R.string.bot_ui_message_to, "Assistant")).assertIsDisplayed()
        compose.onNodeWithTag("composer-plus").performClick()
        waitForMenuItem(string(R.string.settings_model))
        compose.onNodeWithText(string(R.string.settings_model)).performClick()
        compose.runOnIdle { assertEquals(1, models) }
        waitForMenuToClose(string(R.string.settings_model))
        compose.onNodeWithTag("composer-plus").performClick()
        waitForMenuItem(string(R.string.bot_ui_attach_files))
        compose.onNodeWithText(string(R.string.bot_ui_attach_files)).performClick()
        compose.onNodeWithTag("site-attachment-panel").assertIsDisplayed()
        waitForMenuToClose(string(R.string.bot_ui_attach_files))
        compose.onNodeWithTag("composer-plus").performClick()
        compose.onNodeWithTag("composer-mic").performClick()
        compose.runOnIdle { assertEquals(1, voice) }
        compose.onNodeWithTag("composer-field").performTextInput("hello")
        compose.onNodeWithTag("composer-send").performClick()
        compose.runOnIdle { assertEquals("hello", sent) }
    }

    @Test fun busyComposerRetainsStopAndInterjection() {
        var stopped = 0
        var sent = ""
        compose.setContent {
            MikaTheme {
                var text by remember { mutableStateOf("") }
                Composer(Modifier, text, { text = it }, ComposerMode.Busy, true, { sent = text }, { stopped++ }, siteName = "Assistant")
            }
        }
        compose.onNodeWithContentDescription(string(R.string.chat_stop)).performClick()
        compose.onNodeWithTag("composer-field").performTextInput("update")
        compose.onNodeWithTag("composer-send").performClick()
        compose.runOnIdle { assertEquals(1, stopped); assertEquals("update", sent) }
    }

    @Test fun longBubbleExpandsAndStillOffersMessageActions() {
        val message = "long message ".repeat(60)
        var target: MessageTarget? = null
        compose.setContent {
            MikaTheme {
                CompositionLocalProvider(LocalSiteChatProfile provides BotUiProfile(palette = 2, color = 7),
                    LocalMessageMenu provides MessageMenuHost(null) { target = it }) {
                    UserBubble(message, null, key = "u0")
                }
            }
        }
        compose.onNodeWithTag("bot_ui_show_full").assertIsDisplayed().performClick()
        compose.onNodeWithText(string(R.string.bot_ui_show_less)).assertIsDisplayed()
        compose.onNodeWithTag("message-u0").performTouchInput { longClick() }
        compose.runOnIdle { assertNotNull(target); assertEquals(message.trim(), target?.text?.trim()) }
    }

    @Test fun headerNameOpensPanelAndCanBeRenamed() {
        var opened = 0
        var saved: String? = null
        compose.setContent {
            MikaTheme {
                var renaming by remember { mutableStateOf(false) }
                SiteNamePill("Assistant", BotUiProfile(), renaming, onOpen = { opened++ },
                    onRename = { renaming = true }, onRenamed = { saved = it; renaming = false })
            }
        }
        compose.onNodeWithTag("bot_ui_name_capsule").performClick()
        compose.runOnIdle { assertEquals(1, opened) }
        compose.onNodeWithTag("bot_ui_rename").performClick()
        compose.onNodeWithTag("bot_ui_rename_field").performTextReplacement("New name")
        compose.onNodeWithTag("bot_ui_rename_field").performImeAction()
        compose.runOnIdle { assertEquals("New name", saved) }
    }

    @Test fun geistIsBundledWithItsCompleteLicenseAndPlayOmissionsRemain() {
        assertNotNull(BrandChatFont.sans)
        var entries: List<Licenses.Entry> = emptyList()
        compose.setContent {
            MikaTheme {
                entries = BrandLicenses.thirdParty(listOf(Licenses.Entry("PRoot", "license", "note")), emptyList())
            }
        }
        compose.runOnIdle {
            val geist = entries.single { it.license == "SIL Open Font License 1.1" }
            assertTrue(geist.note.contains("SIL OPEN FONT LICENSE Version 1.1"))
            assertTrue(geist.note.contains("The Geist Project Authors"))
            assertTrue(entries.none { it.name == "PRoot" })
        }
    }

    @Test fun dateErrorAndWorkDigestKeepTheirActions() {
        var retries = 0
        var toggles = 0
        var traces = 0
        compose.setContent {
            MikaTheme(reduceMotion = true) {
                Column {
                    BotUiDaySeparator(System.currentTimeMillis())
                    BotUiErrorCard("Example failure", onRetry = { retries++ })
                    BotUiDigestChip("Worked 4 seconds", { toggles++ }, "Expand steps", { traces++ })
                }
            }
        }
        compose.onNodeWithTag("bot_ui_day").assertIsDisplayed()
        compose.onNodeWithTag("bot_ui_error_card").assertIsDisplayed()
        compose.onNodeWithText(string(R.string.bot_ui_retry)).performClick()
        compose.onNodeWithText("Worked 4 seconds").performClick()
        compose.onNodeWithTag("bot_ui_view_trace").performClick()
        compose.runOnIdle { assertEquals(1, retries); assertEquals(1, toggles); assertEquals(1, traces) }
    }

    @Test fun jumpToLatestScrollsToBottomAndReappearsWhenReadingHistory() {
        var followed = 0
        compose.setContent {
            MikaTheme(reduceMotion = true) {
                val state = rememberLazyListState()
                Box {
                    LazyColumn(Modifier.height(180.dp).testTag("timeline"), state = state) {
                        items(40) { Text("Row $it", Modifier.height(50.dp).testTag("row-$it")) }
                    }
                    SiteChatJumpToLatest(state, 0, hasMessages = true, reduceMotion = true, onFollow = { followed++ })
                }
            }
        }
        compose.onNodeWithTag("bot_ui_jump_latest").assertIsDisplayed().performClick()
        compose.onNodeWithTag("row-39").assertIsDisplayed()
        compose.runOnIdle { assertEquals(1, followed) }
        compose.onNodeWithTag("timeline").performScrollToIndex(0)
        compose.onNodeWithTag("bot_ui_jump_latest").assertIsDisplayed()
    }

    @Test fun failedStepKeepsItsExplanationAndExpandableActions() {
        compose.setContent {
            MikaTheme(reduceMotion = true) {
                BotUiSteps(listOf(StepRow(1, "Open page", "Connection failed", StepState.Dim)),
                    mapOf(1 to listOf(StepAction("Open", "example.org", "failed", true))),
                    live = false, paused = false, reduceMotion = true)
            }
        }
        compose.onNodeWithText("Connection failed").assertIsDisplayed()
        compose.onNodeWithText("Open page").performClick()
        compose.onNodeWithText("example.org", substring = true).assertIsDisplayed()
    }

    @Test fun uncertainSteerOrderIsVisibleToTheUser() {
        compose.setContent {
            MikaTheme {
                UserBubble("Additional message", null,
                    siteSteerLabel(SteerNote("live", "Additional message", SteerState.Next, relativeOrderUnknown = true)))
            }
        }
        compose.onNodeWithText(string(R.string.bot_ui_steer_order_unknown), substring = true).assertIsDisplayed()
    }
}

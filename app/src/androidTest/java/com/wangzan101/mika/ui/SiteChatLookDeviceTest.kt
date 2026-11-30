package com.wangzan101.mika.ui

import androidx.activity.ComponentActivity
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.Text
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performImeAction
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.performTouchInput
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.R
import com.wangzan101.mika.chat.BotUiProfile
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
    private val context get() = InstrumentationRegistry.getInstrumentation().targetContext
    private fun string(id: Int) = context.getString(id)

    @Before fun waitForWindowFocus() { compose.waitUntil(15_000) { compose.activity.hasWindowFocus() } }

    @Test fun composerKeepsAttachmentsModelsVoiceAndSend() {
        var sent = ""
        var models = 0
        var voice = 0
        compose.setContent {
            MikaTheme {
                var text by remember { mutableStateOf("") }
                Box(Modifier.fillMaxSize()) {
                    Composer(Modifier, text, { text = it }, ComposerMode.Idle, false, { sent = text }, {},
                        attachPanel = { Text("attachment picker", Modifier.testTag("site-attachment-panel")) },
                        siteName = "Assistant", siteModels = { models++ }, onPickSpeech = { voice++ })
                }
            }
        }
        compose.onNodeWithText(context.getString(R.string.bot_ui_message_to, "Assistant")).assertIsDisplayed()
        compose.onNodeWithTag("composer-plus").performClick()
        compose.onNodeWithText(string(R.string.settings_model)).performClick()
        compose.runOnIdle { assertEquals(1, models) }
        compose.onNodeWithTag("composer-plus").performClick()
        compose.onNodeWithText(string(R.string.bot_ui_attach_files)).performClick()
        compose.onNodeWithTag("site-attachment-panel").assertIsDisplayed()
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
}

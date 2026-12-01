package com.wangzan101.mika.ui

import android.content.ClipboardManager
import android.content.Context
import androidx.activity.ComponentActivity
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.longClick
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.R
import com.wangzan101.mika.core.agent.QuoteMessage
import com.wangzan101.mika.ui.theme.MikaTheme
import com.wangzan101.mika.ui.theme.MikaType
import androidx.compose.runtime.CompositionLocalProvider
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class SiteChatMarkdownTest {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()
    @get:Rule(order = Int.MAX_VALUE) val closeActivity = com.wangzan101.mika.CloseComposeActivity(compose)

    private val context get() = InstrumentationRegistry.getInstrumentation().targetContext
    private val markdown = "# Heading\n\n- item\n\n```kotlin\nval x = 1\n```"

    @Before fun waitForWindowFocus() {
        // Android restricts clipboard reads to the focused app; boot completion alone does not guarantee focus on API 36.
        compose.waitUntil(15_000) { compose.activity.hasWindowFocus() }
    }

    @Test fun siteCodeCopiesAndMessageStillOpensItsActions() {
        var target: MessageTarget? = null
        compose.setContent {
            MikaTheme {
                CompositionLocalProvider(LocalMessageMenu provides MessageMenuHost(null) { target = it }) {
                    MessageArea("reply", QuoteMessage.From.Mika, markdown, "selectable-answer", lifted = {}) {
                        MarkdownText(markdown, MikaType.Body, site = true)
                    }
                }
            }
        }
        compose.onNodeWithText("Heading").assertIsDisplayed()
        compose.onNodeWithText("item").assertIsDisplayed()
        compose.onNodeWithText("kotlin").assertIsDisplayed()
        compose.onNodeWithText(context.getString(R.string.chat_copy)).performClick()
        compose.runOnIdle {
            val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            assertEquals("val x = 1", clipboard.primaryClip?.getItemAt(0)?.text.toString())
        }
        compose.onNodeWithTag("message-reply").performTouchInput { longClick() }
        compose.runOnIdle { assertNotNull(target) }
    }

    @Test fun defaultMarkdownKeepsExistingCodePresentation() {
        compose.setContent { MikaTheme { MarkdownText(markdown, MikaType.Body) } }
        compose.onNodeWithText("val x = 1").assertIsDisplayed()
        compose.onNodeWithText(context.getString(R.string.chat_copy)).assertDoesNotExist()
        compose.onNodeWithText("kotlin").assertDoesNotExist()
    }
}

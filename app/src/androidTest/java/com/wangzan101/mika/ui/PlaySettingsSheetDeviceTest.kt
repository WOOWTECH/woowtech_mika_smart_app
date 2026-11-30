package com.wangzan101.mika.ui

import androidx.compose.material3.Text
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.wangzan101.mika.ui.components.SubPage
import com.wangzan101.mika.ui.theme.MikaTheme
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class PlaySettingsSheetDeviceTest {
    @get:Rule val compose = createComposeRule()
    @get:Rule(order = Int.MAX_VALUE) val closeActivity = com.wangzan101.mika.CloseComposeActivity(compose)

    @Test fun settingsSheetDisplaysContentAndCloses() {
        val calls = mutableListOf<String>()
        compose.setContent {
            MikaTheme(dark = true, reduceMotion = true) {
                BotUiSettingsSheet(backLabel = "Settings", canPop = true, onPop = { calls += "back" },
                    onBeforeDismiss = { calls += "before" }, onDismissed = { calls += "dismissed" }) {
                    SubPage(title = "Models", onBack = {}) { Text("Settings content") }
                }
            }
        }
        compose.onNodeWithTag("bot_settings_sheet").assertIsDisplayed()
        compose.onNodeWithText("Settings content").assertIsDisplayed()
        compose.onNodeWithTag("bot_settings_close").performClick()
        compose.waitUntil(5_000) { calls.contains("dismissed") }
        assertEquals(listOf("before", "dismissed"), calls)
    }
}

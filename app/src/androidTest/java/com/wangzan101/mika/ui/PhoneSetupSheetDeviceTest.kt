package com.wangzan101.mika.ui

import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.wangzan101.mika.core.shell.BuiltinShellStatus
import com.wangzan101.mika.core.shell.PhoneSetupFlow
import com.wangzan101.mika.core.shell.SetupInputs
import com.wangzan101.mika.ui.theme.MikaTheme
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class PhoneSetupSheetDeviceTest {
    @get:Rule val compose = createComposeRule()
    @get:Rule(order = Int.MAX_VALUE) val closeActivity = com.wangzan101.mika.CloseComposeActivity(compose)

    @Test fun closingPhoneSetupSheetCleansUpBeforeDismissing() {
        val calls = mutableListOf<String>()
        compose.setContent {
            MikaTheme(dark = true) {
                BotUiSettingsSheet(backLabel = "Settings", canPop = true, onPop = { calls += "back" },
                    onBeforeDismiss = { calls += "cleanup" }, onDismissed = { calls += "dismissed" }) {
                    PhoneSetupContent(
                        view = PhoneSetupFlow.view(SetupInputs(true, true, BuiltinShellStatus.NotPaired)),
                        onStepAction = {}, onFailureFix = {}, onAllowNotifications = {}, onConfirmStep = {},
                        onSubmit = { _, _ -> }, onClose = { calls += "close" },
                    )
                }
            }
        }
        compose.onNodeWithTag("bot_settings_sheet").assertIsDisplayed()
        compose.onNodeWithTag("setup-later").assertIsDisplayed()
        compose.onNodeWithTag("bot_settings_close").performClick()
        compose.waitUntil(5_000) { calls.contains("dismissed") }
        assertEquals(listOf("cleanup", "dismissed"), calls)
    }
}

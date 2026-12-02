package com.wangzan101.mika.woowbot

import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.wangzan101.mika.ui.theme.MikaTheme
import androidx.test.platform.app.InstrumentationRegistry
import com.wangzan101.mika.R
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class NativeServiceListDeviceTest {
    @get:Rule val compose = createComposeRule()

    @Test fun existingAndNativeServicesRemainVisibleAndNativeOpens() {
        var raw: String? = null
        val registry = BotServiceRegistry(object : BotServiceRegistry.Storage {
            override fun read() = raw
            override fun write(value: String) { raw = value }
        })
        val old = registry.add("Existing service", "https://old.example")
        var opened: String? = null
        compose.setContent {
            MikaTheme(dark = false) {
                BotServicesScreen(registry, onLocal = {}, nativeServices = listOf("a9fca501-15bd-495d-86d8-f5033e4a901b" to "https://new.example"),
                    onOpen = { opened = it })
            }
        }
        compose.waitUntil(10_000) { compose.onAllNodes(androidx.compose.ui.test.hasText("Existing service")).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("Existing service").performScrollTo().assertIsDisplayed()
        compose.onNodeWithText("https://new.example · 4a901b").performScrollTo().assertIsDisplayed().performClick()
        compose.onNodeWithText(InstrumentationRegistry.getInstrumentation().targetContext.getString(R.string.bot_web_setup_title)).assertIsDisplayed()
        compose.runOnIdle { assertEquals(null, opened); assertEquals(old.id, registry.state.value.services.single().id) }
    }
}

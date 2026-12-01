package com.wangzan101.mika.ui

import com.wangzan101.mika.chat.BotUiProfile
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SiteChatLookTest {
    @Test fun onlyWoowtechPlayGetsTheNewConversationLook() {
        assertTrue(siteChatEnabled(true, "woowtech"))
        assertFalse(siteChatEnabled(true, "apporoplay"))
        assertFalse(siteChatEnabled(false, "woowtech"))
        assertFalse(siteChatEnabled(false, "upstream"))
    }

    @Test fun conversationPaletteAndFoldingUseTheDirectEditionRules() {
        assertEquals(BotUiBubblePalette[7], botUiBubbleColors(BotUiProfile(palette = 2, color = 7)))
        assertEquals(BotUiBubblePalette[8], botUiBubbleColors(BotUiProfile(color = 1)))
        assertFalse(BotUiFormat.collapsible("short message"))
        assertTrue(BotUiFormat.collapsible("x".repeat(601)))
        assertTrue(BotUiFormat.collapsible((1..9).joinToString("\n")))
    }
}

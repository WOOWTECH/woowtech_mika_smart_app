package com.wangzan101.mika.ui.components

import androidx.compose.ui.unit.dp
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** WOOWTECH fork: the large-screen rules shared with the iPad app (owner 2026-11-28). */
class AdaptiveTest {
    @Test fun contentIsAtMost720AndCentred() {
        // A phone keeps its 16 dp margins; a tablet centres a 720 dp column.
        assertEquals(16.dp, Adaptive.side(411.dp, 16.dp))
        assertEquals(16.dp, Adaptive.side(740.dp, 16.dp))
        assertEquals(40.dp, Adaptive.side(800.dp, 16.dp))
        assertEquals(280.dp, Adaptive.side(1280.dp, 16.dp))
        // Beside a docked inbox (1280 − 280 − 1 dp of hairline), and on a phone in landscape (800 − 280 − 1).
        assertEquals(139.5.dp, Adaptive.side(999.dp, 16.dp))
        assertEquals(16.dp, Adaptive.side(519.dp, 16.dp))
    }

    @Test fun inboxDocksFrom768LikeTheSite() {
        // woowtechbot's site shows its sidebar from 768 px, 280 wide (owner 2026-11-29): a phone in landscape (POCO 800 dp)
        // and a tablet in portrait (Pixel Tablet 800 dp) dock; a phone in portrait and the iPad mini in portrait (744 pt) do not.
        assertTrue(Adaptive.docked(768.dp))
        assertTrue(Adaptive.docked(800.dp))
        assertTrue(Adaptive.docked(1280.dp))
        assertFalse(Adaptive.docked(767.dp))
        assertFalse(Adaptive.docked(744.dp))
        assertFalse(Adaptive.docked(411.dp))
        assertEquals(280.dp, Adaptive.DockWidth)
    }

    @Test fun sheetsBecomeWindowsFrom600() {
        assertTrue(Adaptive.sheetWindow(600.dp))
        assertTrue(Adaptive.sheetWindow(640.dp))
        assertFalse(Adaptive.sheetWindow(411.dp))
    }
}

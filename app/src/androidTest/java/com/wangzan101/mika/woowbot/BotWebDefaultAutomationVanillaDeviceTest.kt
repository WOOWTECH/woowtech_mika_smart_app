package com.wangzan101.mika.woowbot

import android.webkit.WebView
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.After
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** Same product host with plain WebView and ordinary UiAutomation. No service settings
 * writes or ReaderLikeService opt-in. Physical comparisons stay distinct from TalkBack.
 */
@RunWith(AndroidJUnit4::class)
class BotWebDefaultAutomationVanillaDeviceTest {
    private val fixture = BotWebImeAccessibilityDeviceTest().apply {
        expectedWebViewClass = WebView::class.java
        usePlatformWebViewForFixture = true
    }
    @Before fun setUp() { fixture.setUp(); fixture.requireExpectedHost() }
    @After fun tearDown() = fixture.tearDown()
    @Test fun contrastTextareaTouch() = fixture.contrastTextareaTouch()
    @Test fun contrastTextareaActionClick() = fixture.contrastTextareaActionClick()
    @Test fun contrastEditorTouch() = fixture.contrastEditorTouch()
    @Test fun contrastEditorActionClick() = fixture.contrastEditorActionClick()
}

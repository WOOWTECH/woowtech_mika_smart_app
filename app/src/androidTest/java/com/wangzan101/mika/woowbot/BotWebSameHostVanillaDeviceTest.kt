package com.wangzan101.mika.woowbot

import android.webkit.WebView
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.After
import org.junit.AfterClass
import org.junit.Before
import org.junit.BeforeClass
import org.junit.Test
import org.junit.runner.RunWith

/** Differential diagnostic: plain WebView in the product Activity/Compose/profile-first host.
 * Each method gets the original fresh synthetic fixture and strict initial-action assertions.
 * This control does not replace the product acceptance or the independent vanilla Activity.
 */
@RunWith(AndroidJUnit4::class)
class BotWebSameHostVanillaDeviceTest {
    private val fixture = BotWebImeAccessibilityDeviceTest().apply {
        automationFlags = ReaderLikeServiceFixture.AUTOMATION_FLAGS
        expectedWebViewClass = WebView::class.java
        usePlatformWebViewForFixture = true
    }

    @Before fun setUp() {
        classBinding.beforeMethod()
        fixture.setUp()
        fixture.requireExpectedHost()
        classBinding.service.assertVisible("same-host-vanilla-ready")
    }

    @After fun tearDown() = classBinding.afterMethod(
        "close same-host vanilla fixture" to { fixture.tearDown() }
    )

    @Test fun contrastTextareaTouch() = fixture.contrastTextareaTouch()
    @Test fun contrastTextareaActionFocus() = fixture.contrastTextareaActionFocus()
    @Test fun contrastTextareaActionClick() = fixture.contrastTextareaActionClick()
    @Test fun contrastEditorTouch() = fixture.contrastEditorTouch()
    @Test fun contrastEditorActionFocus() = fixture.contrastEditorActionFocus()
    @Test fun contrastEditorActionClick() = fixture.contrastEditorActionClick()

    companion object {
        private val classBinding = ReaderLikeClassBinding("same-host-vanilla")
        @BeforeClass @JvmStatic fun bindReaderForClass() = classBinding.setUp()
        @AfterClass @JvmStatic fun restoreReaderAfterClass() = classBinding.tearDown()
    }
}

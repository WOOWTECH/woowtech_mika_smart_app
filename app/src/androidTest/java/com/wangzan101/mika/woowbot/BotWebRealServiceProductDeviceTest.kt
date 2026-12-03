package com.wangzan101.mika.woowbot

import android.webkit.WebView
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertTrue
import org.junit.After
import org.junit.AfterClass
import org.junit.Before
import org.junit.BeforeClass
import org.junit.Test
import org.junit.runner.RunWith

/** Identical strict assertions, new service mode and independent JUnit IDs. */
@RunWith(AndroidJUnit4::class)
class BotWebRealServiceProductDeviceTest {
    private val service get() = classBinding.service
    private val fixture = BotWebImeAccessibilityDeviceTest().apply {
        automationFlags = ReaderLikeServiceFixture.AUTOMATION_FLAGS
    }
    @Before fun setUp() {
        classBinding.beforeMethod()
        val host = InstrumentationRegistry.getArguments().getString("expectedProductWebView", "platform")
        assertTrue("expectedProductWebView must be platform, candidate, or preserving",
            host in listOf("platform", "candidate", "preserving"))
        fixture.expectedWebViewClass = when (host) {
            "platform" -> WebView::class.java
            "preserving" -> BotInputPreservingWebView::class.java
            else -> BotAccessibleWebView::class.java // Historical first-click experiment only.
        }
        fixture.setUp()
        fixture.requireExpectedHost()
        service.assertVisible("product-ready")
    }
    @After fun tearDown() {
        classBinding.afterMethod("close product fixture" to { fixture.tearDown() })
    }
    companion object {
        private val classBinding = ReaderLikeClassBinding("product")
        @BeforeClass @JvmStatic fun bindReaderForClass() = classBinding.setUp()
        @AfterClass @JvmStatic fun restoreReaderAfterClass() = classBinding.tearDown()
    }
    @Test fun contrastTextareaTouch() = fixture.contrastTextareaTouch()
    @Test fun contrastTextareaActionFocus() = fixture.contrastTextareaActionFocus()
    @Test fun contrastTextareaActionClick() = fixture.contrastTextareaActionClick()
    @Test fun contrastEditorTouch() = fixture.contrastEditorTouch()
    @Test fun contrastEditorActionFocus() = fixture.contrastEditorActionFocus()
    @Test fun contrastEditorActionClick() = fixture.contrastEditorActionClick()
    @Test fun chineseCompositionAndReplacementReachTextarea() = fixture.chineseCompositionAndReplacementReachTextarea()
    @Test fun chineseCompositionReachesContentEditable() = fixture.chineseCompositionReachesContentEditable()
    @Test fun touchChineseCompositionAndReplacementReachTextarea() = fixture.touchChineseCompositionAndReplacementReachTextarea()
    @Test fun touchChineseCompositionReachesContentEditable() = fixture.touchChineseCompositionReachesContentEditable()
    @Test fun accessibleControlsExposeStateAndCanSubmitChineseText() = fixture.accessibleControlsExposeStateAndCanSubmitChineseText()
    @Test fun repeatedTextareaActionClickPreservesComposition() = fixture.repeatedActivationDuringComposition("訊息輸入", "composer")
    @Test fun repeatedEditorActionClickPreservesComposition() = fixture.repeatedActivationDuringComposition("富文字輸入", "editor")
    @Test fun nonEditableButtonActionClickActivatesExactlyOnce() = fixture.independentButtonActivation(false)
    @Test fun nonEditableButtonTouchActivatesExactlyOnce() = fixture.independentButtonActivation(true)
    @Test fun committedTextareaDraftSurvivesImeReopen() = fixture.committedDraftSurvivesImeReopen("訊息輸入", "composer")
    @Test fun committedEditorDraftSurvivesImeReopen() = fixture.committedDraftSurvivesImeReopen("富文字輸入", "editor")
    @Test fun focusedTextareaActionClickReopensIme() = fixture.focusedActionClickReopensIme("訊息輸入", "composer")
    @Test fun focusedEditorActionClickReopensIme() = fixture.focusedActionClickReopensIme("富文字輸入", "editor")
}

package com.wangzan101.mika.woowbot

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.After
import org.junit.AfterClass
import org.junit.Before
import org.junit.BeforeClass
import org.junit.Test
import org.junit.runner.RunWith

/** Same host/profile/actions as the required cohort; only first-load timing differs. */
@RunWith(AndroidJUnit4::class)
class BotWebAttachedNavigationDeviceTest {
    private val navigation = AttachedLayoutNavigationFixture()
    private val fixture = BotWebImeAccessibilityDeviceTest().apply {
        automationFlags = ReaderLikeServiceFixture.AUTOMATION_FLAGS
        expectedWebViewClass = BotInputPreservingWebView::class.java
    }
    @Before fun setUp() {
        binding.beforeMethod()
        navigation.install()
        fixture.setUp()
        fixture.requireExpectedHost()
        navigation.assertLoadedOnce()
        binding.service.assertVisible("attached-layout-ready")
    }
    @After fun tearDown() = binding.afterMethod(
        "cancel first navigation" to {
            BotServiceActivity.debugInitialNavigationForFixture = null
            InstrumentationRegistry.getInstrumentation().runOnMainSync { navigation.close() }
        },
        "close attached fixture" to { fixture.tearDown() },
    )
    @Test fun textareaActionClickFocuses() = fixture.contrastTextareaActionClick()
    @Test fun editorActionClickFocuses() = fixture.contrastEditorActionClick()
    @Test fun textareaChineseCompositionAndReplacement() = fixture.chineseCompositionAndReplacementReachTextarea()
    @Test fun editorChineseComposition() = fixture.chineseCompositionReachesContentEditable()
    @Test fun textareaDraftSurvivesKeyboardReopen() = fixture.committedDraftSurvivesImeReopen("訊息輸入", "composer")
    @Test fun editorDraftSurvivesKeyboardReopen() = fixture.committedDraftSurvivesImeReopen("富文字輸入", "editor")
    companion object {
        private val binding = ReaderLikeClassBinding("attached-layout")
        @BeforeClass @JvmStatic fun bind() = binding.setUp()
        @AfterClass @JvmStatic fun restore() = binding.tearDown()
    }
}

package com.wangzan101.mika.woowbot

import androidx.test.ext.junit.runners.AndroidJUnit4
import com.wangzan101.mika.BuildConfig
import org.junit.After
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.junit.runners.model.MultipleFailureException

/** Actual owner-enabled TalkBack stays running, while UiAutomation issues the actions.
 * This is not evidence of spoken output, TalkBack gestures, or a complete keyboard UI.
 * Not included in automatic CI: a missing service must fail, never silently skip/pass.
 */
@RunWith(AndroidJUnit4::class)
class BotWebExistingTalkBackDeviceTest {
    private val reader = ExistingTalkBackFixture()
    private val fixture = BotWebImeAccessibilityDeviceTest().apply {
        automationFlags = ExistingTalkBackFixture.AUTOMATION_FLAGS
        expectedWebViewClass = BotInputPreservingWebView::class.java
    }
    private var started = false

    @Before fun setUp() {
        assertTrue("This cohort requires the Play APK variant", BuildConfig.PLAY_EDITION)
        reader.setUp()
        started = true
        fixture.setUp()
        fixture.requireExpectedHost()
        reader.assertReady("product-ready")
    }

    @After fun tearDown() {
        val failures = mutableListOf<Throwable>()
        fun attempt(action: () -> Unit) { try { action() } catch (e: Throwable) { failures += e } }
        if (started) {
            attempt { reader.assertReady("after-assertions") }
            attempt { fixture.tearDown() }
            attempt { reader.assertReady("after-WebView-cleanup") }
        }
        attempt { reader.verifyUnchanged() }
        MultipleFailureException.assertEmpty(failures)
    }

    @Test fun textareaActionClickFocuses() = fixture.contrastTextareaActionClick()
    @Test fun editorActionClickFocuses() = fixture.contrastEditorActionClick()
    @Test fun textareaChineseCompositionAndReplacement() = fixture.chineseCompositionAndReplacementReachTextarea()
    @Test fun editorChineseComposition() = fixture.chineseCompositionReachesContentEditable()
    @Test fun buttonActivationSubmitsOnce() = fixture.accessibleControlsExposeStateAndCanSubmitChineseText()
    @Test fun repeatedTextareaClickPreservesComposition() = fixture.repeatedActivationDuringComposition("訊息輸入", "composer")
    @Test fun repeatedEditorClickPreservesComposition() = fixture.repeatedActivationDuringComposition("富文字輸入", "editor")
    @Test fun textareaDraftSurvivesKeyboardReopen() = fixture.committedDraftSurvivesImeReopen("訊息輸入", "composer")
    @Test fun editorDraftSurvivesKeyboardReopen() = fixture.committedDraftSurvivesImeReopen("富文字輸入", "editor")

    @Test fun actualGboardTraditionalChineseEditorEditing() = fixture.gboardLanguageSettingsInventory(
        chinese = true, editing = true)
    @Test fun actualGboardTraditionalChineseTextareaEditing() = fixture.gboardLanguageSettingsInventory(
        chinese = true, target = BotWebImeAccessibilityDeviceTest.GboardChineseTarget.TEXTAREA, editing = true)

    @Test fun actualGboardEditorClipboardPanel() = fixture.gboardPanelInput(false)
    @Test fun actualGboardTextareaClipboardPanel() = fixture.gboardPanelInput(false,
        BotWebImeAccessibilityDeviceTest.GboardChineseTarget.TEXTAREA)
    @Test fun actualGboardEditorEmojiPanel() = fixture.gboardPanelInput(true)
    @Test fun actualGboardTextareaEmojiPanel() = fixture.gboardPanelInput(true,
        BotWebImeAccessibilityDeviceTest.GboardChineseTarget.TEXTAREA)

    // Separate App draft flow; no claim that Gboard's private history was removed.
    @Test fun actualGboardEditorClipboardDraft() = fixture.gboardPanelInput(false, verifyOwnedHistory = false)
    @Test fun actualGboardTextareaClipboardDraft() = fixture.gboardPanelInput(false,
        BotWebImeAccessibilityDeviceTest.GboardChineseTarget.TEXTAREA, verifyOwnedHistory = false)

    // Independent body-onboarding control; toolbar failure/history results stay separate.
    @Test fun actualGboardTextareaClipboardDraftViaOnboardingButton() = fixture.gboardPanelInput(false,
        BotWebImeAccessibilityDeviceTest.GboardChineseTarget.TEXTAREA,
        verifyOwnedHistory = false, onboardingButton = true)

    @Test fun playLoginNoticeCancelPreservesDraft() = fixture.playLoginNoticeScrollAndCancelPreservesDraft(requireScroll = false)

    @Test fun playLoginNoticeScrollAndCancelPreservesDraft() = fixture.playLoginNoticeScrollAndCancelPreservesDraft()

    @Test fun playLoginNoticePickerCancelAndHomeReturnPreserveDraft() = fixture.playLoginNoticePickerCancelAndHomeReturnPreserveDraft()

}

package com.wangzan101.mika.woowbot

import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.After
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.junit.runners.model.MultipleFailureException

/** Actual enabled TalkBack stays running, while UiAutomation issues the actions.
 * Physical runs require owner-enabled TalkBack. Selected CI methods use a fresh AVD.
 * A missing service must fail, never silently skip/pass. This is not evidence of
 * spoken output, TalkBack gestures, or keyboard features outside the selected case.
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

    // Six additional controls: original nine methods/expectations remain intact.
    // External InputConnection injection plus installed IME is not Gboard typing.
    @Test fun textareaCompositionWithoutAnotherAction() = fixture.compositionActivationExperiment("訊息輸入", "composer", false, false)
    @Test fun editorCompositionWithoutAnotherAction() = fixture.compositionActivationExperiment("富文字輸入", "editor", false, false)
    @Test fun startedImeTextareaCompositionWithoutAnotherAction() = fixture.compositionActivationExperiment("訊息輸入", "composer", false, true)
    @Test fun startedImeEditorCompositionWithoutAnotherAction() = fixture.compositionActivationExperiment("富文字輸入", "editor", false, true)
    @Test fun startedImeTextareaRepeatPreservesComposition() = fixture.compositionActivationExperiment("訊息輸入", "composer", true, true)
    @Test fun startedImeEditorRepeatPreservesComposition() = fixture.compositionActivationExperiment("富文字輸入", "editor", true, true)

    // Independent minimal contrast; never substituted for any of the previous 15.
    @Test fun editorCompositionIdleWithoutLabelQuery() = fixture.editorCompositionLabelQueryControl(false)
    @Test fun editorCompositionIdleWithOneLabelQuery() = fixture.editorCompositionLabelQueryControl(true)

    @Test fun editorCompositionWithManualConnectionAndTestIme() = fixture.editorCompositionTestImeControl(false)
    @Test fun editorCompositionWithCurrentTestImeConnection() = fixture.editorCompositionTestImeControl(true)

    // Additional actual-bound IME cases; the preceding 19 methods remain independent.
    @Test fun boundImeTextareaRepeatPreservesComposition() = fixture.boundImeActivationRegression("訊息輸入", "composer", false)
    @Test fun boundImeEditorRepeatPreservesComposition() = fixture.boundImeActivationRegression("富文字輸入", "editor", false)
    @Test fun boundImeTextareaCommittedDraftReopens() = fixture.boundImeActivationRegression("訊息輸入", "composer", true)
    @Test fun boundImeEditorCommittedDraftReopens() = fixture.boundImeActivationRegression("富文字輸入", "editor", true)

    // Exposure candidate only; all preceding 23 methods remain independent and unchanged.
    @Test fun gboardKeyboardExposureOnSyntheticEditor() = fixture.gboardKeyboardExposureOnSyntheticEditor()

    // Separate actual-key candidate; description/character are required inventory-derived args.
    @Test fun gboardSingleCharacterReachesSyntheticEditor() = fixture.gboardSingleCharacterReachesSyntheticEditor()

    // Independent candidates; the original 25 methods and their receipts stay unchanged.
    @Test fun actualGboardEditorRepeatPreservesComposition() = fixture.actualGboardEditorActivation(false)
    @Test fun actualGboardEditorCommittedDraftReopens() = fixture.actualGboardEditorActivation(true)
    // Settings/catalog inventory only, not Chinese input or layout selection.
    @Test fun gboardLanguageSettingsInventory() = fixture.gboardLanguageSettingsInventory()
    @Test fun actualGboardTraditionalChineseAndDraftReopen() = fixture.gboardLanguageSettingsInventory(chinese = true)
    @Test fun actualGboardTraditionalChineseTextareaAndDraftReopen() = fixture.gboardLanguageSettingsInventory(
        chinese = true, target = BotWebImeAccessibilityDeviceTest.GboardChineseTarget.TEXTAREA)

    // Distinct new cases: AX selection/paste plus real Gboard replacement; no gesture claim.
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
    @Test fun actualGboardEditorClipboardDraftViaOnboardingButton() =
        fixture.gboardPanelInput(false, verifyOwnedHistory = false, onboardingButton = true)
    @Test fun actualGboardTextareaClipboardDraftViaOnboardingButton() = fixture.gboardPanelInput(false,
        BotWebImeAccessibilityDeviceTest.GboardChineseTarget.TEXTAREA,
        verifyOwnedHistory = false, onboardingButton = true)
    @Test fun actualGboardTextareaClipboardDraft() = fixture.gboardPanelInput(false,
        BotWebImeAccessibilityDeviceTest.GboardChineseTarget.TEXTAREA, verifyOwnedHistory = false)
}

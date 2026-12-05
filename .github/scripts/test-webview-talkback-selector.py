"""Play-only selection/admission tests. No adb or native process is started."""
import importlib.util
from pathlib import Path
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location('play_runner', Path(__file__).with_name('webview-talkback-emulator.py'))
runner = importlib.util.module_from_spec(spec)
spec.loader.exec_module(runner)


def raw(method, completion=0):
    def event(code):
        return (f'INSTRUMENTATION_STATUS: class={runner.CLASS}\n'
                f'INSTRUMENTATION_STATUS: test={method}\nINSTRUMENTATION_STATUS: numtests=1\n'
                f'INSTRUMENTATION_STATUS_CODE: {code}\n')
    return event(1) + event(completion) + 'INSTRUMENTATION_CODE: -1\n'


class PlaySelectionTests(unittest.TestCase):
    def test_twelve_exact_methods(self):
        observed = {runner.selected_method(field, scenario)
                    for field in ('editor', 'textarea') for scenario in runner.SCENARIOS
                    if scenario not in (*runner.NOTICE_SCALES, 'clipboard-onboarding') or field == 'textarea'}
        self.assertEqual(observed, {
            'actualGboardTraditionalChineseEditorEditing', 'actualGboardTraditionalChineseTextareaEditing',
            'actualGboardEditorEmojiPanel', 'actualGboardTextareaEmojiPanel',
            'actualGboardEditorClipboardPanel', 'actualGboardTextareaClipboardPanel',
            'actualGboardEditorClipboardDraft', 'actualGboardTextareaClipboardDraft',
            'playLoginNoticeScrollAndCancelPreservesDraft','playLoginNoticeCancelPreservesDraft',
            'playLoginNoticePickerCancelAndHomeReturnPreserveDraft',
            'actualGboardTextareaClipboardDraftViaOnboardingButton'})
        with self.assertRaises(ValueError): runner.selected_method('editor', 'viewport')

    def test_unknown_or_old_scenarios_fail_before_device_admission(self):
        for scenario in ('basic', 'unknown', '', None):
            with self.subTest(scenario=scenario), patch.object(runner, 'adb') as adb:
                with self.assertRaises(ValueError): runner.main('unused', 'editor', scenario)
                adb.assert_not_called()
        with self.assertRaises(KeyError): runner.main('unused', 'unknown', 'editing')

    def test_onboarding_is_exact_textarea_only_before_adb(self):
        self.assertEqual(runner.selected_method('textarea','clipboard-onboarding'),
                         'actualGboardTextareaClipboardDraftViaOnboardingButton')
        for field in ('editor','both','unknown','',None):
            with self.subTest(field=field), patch.object(runner,'adb') as adb:
                with self.assertRaises(ValueError): runner.main('unused',field,'clipboard-onboarding')
                adb.assert_not_called()

    def test_onboarding_source_guard_flag_and_single_cohort(self):
        root=Path(__file__).parents[2]
        workflow=(root/'.github/workflows/webview-empty-subtree-emulator.yml').read_text()
        self.assertIn("inputs.cohort == 'textarea-clipboard-onboarding' ||",workflow)
        self.assertIn("inputs.cohort == 'textarea-clipboard-onboarding' && '[\"clipboard-onboarding\"]'",workflow)
        code=(root/'app/src/androidTest/java/com/wangzan101/mika/woowbot/BotWebImeAccessibilityDeviceTest.kt').read_text()
        self.assertIn('check(!emoji && !verifyOwnedHistory && target == GboardChineseTarget.TEXTAREA)',code)
        self.assertIn('check(args.getString("gboardClipboardOnboardingButton") == "true")',code)
        self.assertIn('else check(args.getString("gboardClipboardOnboardingButton") == null)',code)
        self.assertIn('BotWebExistingTalkBackDeviceTest#actualGboardTextareaClipboardDraftViaOnboardingButton',code)
        source=(root/'.github/scripts/webview-talkback-emulator.py').read_text()
        self.assertIn("if scenario == 'clipboard-onboarding':\n            ime_args.extend(['-e', 'gboardClipboardOnboardingButton', 'true'])",source)
        wrapper=(root/'app/src/androidTest/java/com/wangzan101/mika/woowbot/BotWebExistingTalkBackDeviceTest.kt').read_text()
        self.assertIn('BuildConfig.PLAY_EDITION',wrapper)
        self.assertNotIn('actualGboardEditorClipboardDraftViaOnboardingButton',wrapper)

    def test_local_execution_refused_without_device_calls(self):
        with patch.dict(runner.os.environ, {'GITHUB_ACTIONS': 'false'}), patch.object(runner, 'adb') as adb:
            with self.assertRaises(RuntimeError): runner.main('unused', 'editor', 'emoji')
            adb.assert_not_called()

    def test_only_exact_play_instrumentation_target(self):
        line = 'instrumentation:io.woowtech.assistant.dev.test/androidx.test.runner.AndroidJUnitRunner (target=io.woowtech.assistant.dev)'
        self.assertEqual(len(runner.instrumentation_targets(line)), 1)
        for target in ('io.woowtech.agent.pocomediaqa', 'io.woowtech.assistant', 'ioXwoowtechXassistantXdev'):
            self.assertEqual(runner.instrumentation_targets(line.replace('target=io.woowtech.assistant.dev', 'target=' + target)), [])

    def test_junit_alone_never_substitutes_for_keyboard_receipts(self):
        for field in ('editor', 'textarea'):
            other = 'textarea' if field == 'editor' else 'editor'
            for scenario in runner.SCENARIOS:
                if scenario in (*runner.NOTICE_SCALES, 'clipboard-onboarding') and field == 'editor': continue
                wrong = runner.selected_method(other, 'editing' if scenario in (*runner.NOTICE_SCALES, 'clipboard-onboarding') else scenario)
                for output in ('', raw(runner.selected_method(field, scenario)),
                               raw(runner.selected_method(field, scenario), -2),
                               raw(wrong)):
                    with self.subTest(field=field, scenario=scenario, output=output):
                        self.assertTrue(runner.parse_output(output, field, scenario)['problems'])

    def test_font_restore_exact_namespace_and_failure(self):
        for old in ('null','1.0','1.3'):
            with patch.object(runner,'adb',side_effect=['',old]) as cmd:
                self.assertEqual(runner.restore_font_scale(old), [])
                if old == 'null': cmd.assert_any_call('shell','settings','delete','system','font_scale')
                else: cmd.assert_any_call('shell','settings','put','system','font_scale',old)
                cmd.assert_any_call('shell','settings','get','system','font_scale')
        with patch.object(runner,'adb',side_effect=['','2.0']):
            self.assertTrue(runner.restore_font_scale('1.0'))
        with patch.object(runner,'adb',side_effect=RuntimeError):
            self.assertTrue(runner.restore_font_scale('1.0'))

    def test_play_identity_and_no_synthetic_ime(self):
        self.assertEqual(runner.QA, 'io.woowtech.assistant.dev')
        self.assertEqual(runner.PRODUCT_BASELINE, 'c61401664d9b3041e43879a2c1c0fa28050b5431')
        self.assertFalse(runner.USE_TEST_IME)


if __name__ == '__main__':
    unittest.main()

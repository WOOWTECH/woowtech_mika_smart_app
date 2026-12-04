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
    def test_eleven_exact_methods(self):
        observed = {runner.selected_method(field, scenario)
                    for field in ('editor', 'textarea') for scenario in runner.SCENARIOS
                    if scenario not in runner.NOTICE_SCALES or field == 'textarea'}
        self.assertEqual(observed, {
            'actualGboardTraditionalChineseEditorEditing', 'actualGboardTraditionalChineseTextareaEditing',
            'actualGboardEditorEmojiPanel', 'actualGboardTextareaEmojiPanel',
            'actualGboardEditorClipboardPanel', 'actualGboardTextareaClipboardPanel',
            'actualGboardEditorClipboardDraft', 'actualGboardTextareaClipboardDraft',
            'playLoginNoticeScrollAndCancelPreservesDraft','playLoginNoticeCancelPreservesDraft',
            'playLoginNoticePickerCancelAndHomeReturnPreserveDraft'})
        with self.assertRaises(ValueError): runner.selected_method('editor', 'viewport')

    def test_unknown_or_old_scenarios_fail_before_device_admission(self):
        for scenario in ('basic', 'unknown', '', None):
            with self.subTest(scenario=scenario), patch.object(runner, 'adb') as adb:
                with self.assertRaises(ValueError): runner.main('unused', 'editor', scenario)
                adb.assert_not_called()
        with self.assertRaises(KeyError): runner.main('unused', 'unknown', 'editing')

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
                if scenario in runner.NOTICE_SCALES and field == 'editor': continue
                wrong = runner.selected_method(other, 'editing' if scenario in runner.NOTICE_SCALES else scenario)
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

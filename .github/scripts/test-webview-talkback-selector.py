"""Pure receipt selection checks; importing the runner never connects to a device."""
import importlib.util
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location('talkback_runner', Path(__file__).with_name('webview-talkback-emulator.py'))
runner = importlib.util.module_from_spec(spec)
spec.loader.exec_module(runner)


def raw(method, completion=0):
    def event(code):
        return (f'INSTRUMENTATION_STATUS: class={runner.CLASS}\n'
                f'INSTRUMENTATION_STATUS: test={method}\n'
                f'INSTRUMENTATION_STATUS: numtests=1\nINSTRUMENTATION_STATUS_CODE: {code}\n')
    return event(1) + event(completion) + 'INSTRUMENTATION_CODE: -1\n'


class FieldSelectionTests(unittest.TestCase):
    def test_event_trace_exclusive_editor_draft_opt_in(self):
        expected = ['-e', 'gboardPanelEventTrace', 'true',
                    '-e', 'gboardPanelEventTraceOwnsUiAutomation', 'true']
        for field in runner.CHINESE_METHODS:
            for scenario in runner.SCENARIOS:
                with self.subTest(field=field, scenario=scenario):
                    self.assertEqual(runner.panel_event_trace_args(field, scenario),
                                     expected if (field, scenario) == ('editor', 'clipboard-draft') else [])

    def test_nontrace_selectors_do_not_invoke_trace_auditor(self):
        for field in runner.CHINESE_METHODS:
            for scenario in runner.SCENARIOS:
                if (field, scenario) == ('editor', 'clipboard-draft') or (field == 'textarea' and scenario == 'clipboard-onboarding'):
                    continue
                parsed = runner.parse_output(raw(runner.selected_method(field, scenario)), field, scenario)
                self.assertNotIn('panelEventTraceAudit', parsed)

    def test_onboarding_control_is_independent_and_editor_only(self):
        self.assertEqual(runner.selected_method('editor', 'clipboard-onboarding'),
                         'actualGboardEditorClipboardDraftViaOnboardingButton')
        with self.assertRaises(KeyError):
            runner.selected_method('textarea', 'clipboard-onboarding')
        self.assertTrue(runner.parse_output(raw('actualGboardEditorClipboardDraft'),
                                          'editor', 'clipboard-onboarding')['problems'])

    def test_selected_field_only(self):
        for field, method in runner.CHINESE_METHODS.items():
            with self.subTest(field=field):
                self.assertEqual(runner.parse_output(raw(method), field)['problems'], [])

    def test_other_field_cannot_substitute(self):
        for field in runner.CHINESE_METHODS:
            other = 'textarea' if field == 'editor' else 'editor'
            with self.subTest(field=field):
                self.assertTrue(runner.parse_output(raw(runner.CHINESE_METHODS[other]), field)['problems'])

    def test_missing_and_failed_methods_remain_failures(self):
        for field, method in runner.CHINESE_METHODS.items():
            for output in ('', raw(method, -2)):
                with self.subTest(field=field, missing=not output):
                    self.assertTrue(runner.parse_output(output, field)['problems'])

    def test_unknown_field_fails_before_device_admission(self):
        with self.assertRaises(KeyError):
            runner.main('unused', 'unknown')

    def test_old_pass_cannot_substitute_for_editing_receipt(self):
        for field, method in runner.CHINESE_METHODS.items():
            with self.subTest(field=field):
                result = runner.parse_output(raw(method), field, 'editing')
                self.assertTrue(result['problems'])
                self.assertFalse(result['editingAudit']['valid'])

    def test_editing_junit_pass_without_runtime_receipt_fails(self):
        for field, method in runner.EDITING_METHODS.items():
            with self.subTest(field=field):
                self.assertTrue(runner.parse_output(raw(method), field, 'editing')['problems'])

    def test_panel_selector_and_receipt_are_required(self):
        for panel, fields in runner.PANEL_METHODS.items():
            for field, method in fields.items():
                with self.subTest(panel=panel, field=field):
                    self.assertEqual(runner.selected_method(field, panel), method)
                    for output in (raw(method), raw(runner.CHINESE_METHODS[field])):
                        result = runner.parse_output(output, field, panel)
                        self.assertTrue(result['problems'])
                        self.assertFalse(result['panelAudit']['valid'])

    def test_unknown_scenario_fails_before_device_admission(self):
        with self.assertRaises(ValueError):
            runner.main('unused', 'editor', 'unknown')


if __name__ == '__main__':
    unittest.main()

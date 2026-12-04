"""Pure receipt selection checks; importing the runner never connects to a device."""
import importlib.util
from pathlib import Path
import re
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
                if (field, scenario) == ('editor', 'clipboard-draft'):
                    continue
                parsed = runner.parse_output(raw(runner.selected_method(field, scenario)), field, scenario)
                self.assertNotIn('panelEventTraceAudit', parsed)

    def test_onboarding_control_is_independent_for_each_field(self):
        expected = {'editor': 'actualGboardEditorClipboardDraftViaOnboardingButton',
                    'textarea': 'actualGboardTextareaClipboardDraftViaOnboardingButton'}
        for field, method in expected.items():
            other = 'textarea' if field == 'editor' else 'editor'
            with self.subTest(field=field):
                self.assertEqual(runner.selected_method(field, 'clipboard-onboarding'), method)
                for wrong in (expected[other], runner.selected_method(field, 'clipboard-draft')):
                    parsed = runner.parse_output(raw(wrong), field, 'clipboard-onboarding')
                    self.assertTrue(parsed['problems'])
                    self.assertIn(runner.CLASS + '#' + method, parsed['missingMethods'])

    def test_onboarding_kotlin_admission_and_wrapper_match_runner(self):
        root = Path(__file__).resolve().parents[2]
        kt = root / 'app/src/androidTest/java/com/wangzan101/mika/woowbot'
        fixture = (kt / 'BotWebImeAccessibilityDeviceTest.kt').read_text()
        wrapper = (kt / 'BotWebExistingTalkBackDeviceTest.kt').read_text()
        admission = fixture.split('if (onboardingButton) {', 1)[1].split(
            'assertEquals("explicit panel opt-in required"', 1)[0]
        mapped = dict(re.findall(r'GboardChineseTarget\.(EDITOR|TEXTAREA) -> "([^"]+)"', admission))
        self.assertEqual(mapped, {k.upper(): v for k, v in runner.PANEL_METHODS['clipboard-onboarding'].items()})
        self.assertIn('check(!emoji && !verifyOwnedHistory)', admission)
        self.assertIn('check(args.getString("gboardClipboardOnboardingButton") == "true")', admission)
        self.assertIn('check(args.getString("class") == "' + runner.CLASS + '#$method")', admission)
        self.assertIn('check(args.getString("gboardPanelEventTrace") == null)', admission)
        for field, method in runner.PANEL_METHODS['clipboard-onboarding'].items():
            calls = re.findall(r'@Test fun ' + method + r'\(\)\s*=\s*fixture\.gboardPanelInput\(([^)]*)\)', wrapper)
            self.assertEqual(len(calls), 1)
            call = calls[0]
            self.assertTrue(call.strip().startswith('false,'))
            self.assertIn('verifyOwnedHistory = false', call)
            self.assertIn('onboardingButton = true', call)
            self.assertEqual('GboardChineseTarget.TEXTAREA' in call, field == 'textarea')

    def test_panel_workflow_honors_selected_field_without_onboarding_override(self):
        root = Path(__file__).resolve().parents[2]
        workflow = (root / '.github/workflows/webview-empty-subtree-emulator.yml').read_text()
        job = workflow.split('  gboard-panels:\n', 1)[1].split('  host-lifecycle:\n', 1)[0]
        field_line = next(line.strip() for line in job.splitlines() if line.strip().startswith('field:'))
        self.assertEqual(field_line, "field: ${{ fromJSON(inputs.panel-field == 'both' && '[\"editor\",\"textarea\"]' || format('[\"{0}\"]', inputs.panel-field)) }}")
        self.assertIn('--chinese-field ${{ matrix.field }} --scenario ${{ matrix.panel }}', job)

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

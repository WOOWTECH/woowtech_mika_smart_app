"""Pure Python delivery gates; no Xcode, Simulator, device or network calls."""
import copy
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest import mock

import ci_team_thirty_delivery as ci


DEVICE = '11111111-1111-1111-1111-111111111111'
SELECTOR = 'AssistantBrowserIntegrationTests/ExampleTests/testExample'


def evidence():
    summary = {'result': 'Passed', 'totalTestCount': 1, 'passedTests': 1,
               'failedTests': 0, 'skippedTests': 0, 'expectedFailures': 0}
    case = {'nodeType': 'Test Case', 'nodeIdentifierURL': 'test://com.apple.xcode/App/' + SELECTOR,
            'result': 'Passed'}
    tree = {'testNodes': [{'nodeType': 'Test Suite', 'children': [case]}],
            'devices': [{'deviceId': DEVICE, 'architecture': 'x86_64', 'modelName': 'iPad (A16)',
                         'osVersion': '26.2', 'platform': 'iOS Simulator'}]}
    log = ("Test Case '-[AssistantBrowserIntegrationTests.ExampleTests testExample]' started.\n"
           "Test Case '-[AssistantBrowserIntegrationTests.ExampleTests testExample]' passed (0.1 seconds).\n")
    return summary, tree, log


class TeamDeliveryTests(unittest.TestCase):
    def source_plan(self):
        original = ci.methods

        def selected(name, count):
            # Product helper is integrated separately. All other methods come
            # from the actual repository; no test creates or modifies Swift.
            if name == 'BotWebFixedEditorFocusCaptureTests':
                return [f'AssistantBrowserIntegrationTests/{name}/testCapture{i}' for i in range(4)]
            return original(name, count)

        with mock.patch.object(ci, 'methods', side_effect=selected):
            return ci.make_plan()

    def test_source_union_preserves_all_team_and_candidate_methods_once(self):
        plan = self.source_plan()
        self.assertEqual(set(plan['scopes']), set(ci.SCOPES))
        self.assertEqual([len(plan['scopes'][s]) for s in ci.SCOPES], [9, 159, 21])
        actual = [s for scope in ci.SCOPES for s in plan['scopes'][scope]]
        team = {s for name, count in ci.TEAM.items() for s in ci.methods(name, count)}
        candidate = ci.candidate.plan()['scopes']
        expected = team | set(candidate['wk']) | set(candidate['ui']) | set(plan['scopes']['focused'])
        self.assertEqual(set(actual), expected)
        self.assertEqual(len(actual), len(set(actual)))
        self.assertEqual(plan['expected_count'], 189)
        self.assertEqual(len(team & (set(candidate['wk']) | set(candidate['ui']))), 18)

    def test_missing_duplicate_or_wrong_count_source_fails_before_build(self):
        with tempfile.TemporaryDirectory() as folder, mock.patch.object(ci, 'ROOT', Path(folder)):
            p = Path(folder) / 'Tests/AssistantBrowserIntegrationTests/ExampleTests.swift'
            with self.assertRaises(FileNotFoundError):
                ci.methods('ExampleTests', 2)
            p.parent.mkdir(parents=True)
            for source in ('    func testOne() {}\n',
                           '    func testOne() {}\n    func testOne() {}\n'):
                p.write_text(source)
                with self.assertRaises(ValueError):
                    ci.methods('ExampleTests', 2)

    def test_wrong_dispatched_head_and_changed_plan_are_rejected(self):
        with mock.patch.dict(os.environ, {'GITHUB_SHA': '0' * 40}):
            with self.assertRaisesRegex(ValueError, 'dispatched SHA'):
                ci.make_plan()
        plan = self.source_plan()
        with tempfile.TemporaryDirectory() as folder, mock.patch.object(ci, 'make_plan', return_value=plan):
            root = Path(folder)
            ci.initialize(root)
            self.assertEqual(ci.checked_plan(root), plan)
            with self.assertRaises(ValueError):
                ci.initialize(root)
            bad = copy.deepcopy(plan)
            bad['scopes']['remaining-wk'].pop()
            ci.save(root / 'plan.json', bad)
            with self.assertRaisesRegex(ValueError, 'plan changed'):
                ci.checked_plan(root)

    def test_raw_and_xcresult_must_agree_on_one_pass_without_skips(self):
        summary, tree, log = evidence()
        self.assertTrue(ci.completion([SELECTOR], summary, tree, log, DEVICE)['verified'])
        mutations = []
        for key, value in (('totalTestCount', 0), ('passedTests', True), ('failedTests', 1),
                           ('skippedTests', 1), ('expectedFailures', 1), ('result', 'Failed')):
            bad = dict(summary, **{key: value})
            mutations.append((bad, tree, log))
        mutations += [(summary, tree, ''), (summary, tree, log + log),
                      (summary, tree, log + log.splitlines()[0] + '\n'),
                      (summary, tree, log.replace('passed (', 'skipped ('))]
        missing = copy.deepcopy(tree)
        missing['testNodes'] = []
        mutations.append((summary, missing, log))
        repeated = copy.deepcopy(tree)
        repeated['testNodes'] *= 2
        mutations.append((summary, repeated, log))
        wrong_device = copy.deepcopy(tree)
        wrong_device['devices'][0]['architecture'] = 'arm64'
        mutations.append((summary, wrong_device, log))
        for data in mutations:
            with self.subTest(data=data):
                self.assertFalse(ci.completion([SELECTOR], *data, DEVICE)['verified'])

    def test_focused_failure_blocks_remainder_and_cannot_be_retried(self):
        plan = self.source_plan()
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root / 'simulator-id.txt').write_text(DEVICE)

            def fail(command, log, seconds):
                log.write_text('App failed to launch\n')
                return 65

            with mock.patch.object(ci, 'check_build', return_value=plan), \
                    mock.patch.object(ci, 'bounded_process', side_effect=fail) as process:
                ci.save(root / 'plan.json', plan)
                report = ci.run_scope(root, root / 'DerivedData', 'focused')
                self.assertFalse(report['verified'])
                self.assertEqual(report['exit_code'], 65)
                for scope in ('focused', 'remaining-wk', 'remaining-ui'):
                    with self.assertRaises(ValueError):
                        ci.run_scope(root, root / 'DerivedData', scope)
                self.assertEqual(process.call_count, 1)

    def test_same_build_and_saved_plan_binding_cannot_change(self):
        plan = self.source_plan()
        with tempfile.TemporaryDirectory() as folder, mock.patch.object(ci, 'make_plan', return_value=plan):
            root = Path(folder)
            derived = root / 'DerivedData'
            products = derived / 'Build/Products'
            (products / 'Debug-iphonesimulator/WoowAssistant.app').mkdir(parents=True)
            run = products / 'App.xctestrun'
            run.write_text('original test products')
            ci.initialize(root)
            (root / 'build.log').write_text('build succeeded')
            ci.bind_build(root, derived)
            self.assertEqual(ci.check_build(root, derived), plan)
            with self.assertRaises(ValueError):
                ci.bind_build(root, derived)
            run.write_text('different test products')
            with self.assertRaisesRegex(ValueError, 'binding changed'):
                ci.check_build(root, derived)

    def test_commands_keep_existing_limits_same_products_and_no_retry(self):
        for scope in ci.SCOPES:
            cmd = ci.command(scope, [SELECTOR], Path('/evidence'), Path('/same/DerivedData'), DEVICE)
            self.assertIn('test-without-building', cmd)
            self.assertNotIn('build-for-testing', cmd)
            self.assertEqual(cmd[cmd.index('-derivedDataPath') + 1], '/same/DerivedData')
            self.assertEqual(cmd[cmd.index('-parallel-testing-enabled') + 1], 'NO')
            self.assertEqual(cmd[cmd.index('-collect-test-diagnostics') + 1], 'never')
            self.assertEqual(cmd[cmd.index('-default-test-execution-time-allowance') + 1], '180')
            self.assertEqual(cmd[cmd.index('-maximum-test-execution-time-allowance') + 1],
                             '240' if scope == 'remaining-wk' else '300')
            self.assertFalse(any('retry' in arg or 'iterations' in arg for arg in cmd))


if __name__ == '__main__':
    unittest.main()

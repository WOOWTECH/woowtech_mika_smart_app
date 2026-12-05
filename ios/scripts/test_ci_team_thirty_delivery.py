"""Pure Python delivery gates; no Xcode, Simulator, device or network calls."""
import copy
import contextlib
import io
import json
import os
from pathlib import Path
import re
import sys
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
        self.assertEqual([len(plan['scopes'][s]) for s in ci.SCOPES], [18, 160, 18])
        actual = [s for scope in ci.SCOPES for s in plan['scopes'][scope]]
        team = {s for name, count in ci.TEAM.items() for s in ci.methods(name, count)}
        team.add(ci.RELEASE_UI)
        candidate = ci.candidate.plan()['scopes']
        expected = team | set(candidate['wk']) | set(candidate['ui']) | set(plan['scopes']['focused'])
        self.assertEqual(set(actual), expected)
        self.assertEqual(len(actual), len(set(actual)))
        self.assertEqual(plan['expected_count'], 196)
        self.assertIn(ci.RELEASE_UI, plan['scopes']['remaining-ui'])
        self.assertIn(ci.DELAYED_CANCEL_UI, plan['scopes']['focused'])
        self.assertNotIn(ci.DELAYED_CANCEL_UI, plan['scopes']['remaining-ui'])
        self.assertIn(ci.DELAYED_LEAVE_UI, plan['scopes']['focused'])
        self.assertNotIn(ci.DELAYED_LEAVE_UI, plan['scopes']['remaining-ui'])
        self.assertTrue(set(ci.NATIVE_PAIRING_UI).issubset(plan['scopes']['focused']))
        self.assertTrue(set(ci.NATIVE_PAIRING_UI).isdisjoint(plan['scopes']['remaining-ui']))
        focused_ui = [s for s in plan['scopes']['focused'] if s.startswith('WoowAssistantUITests/')]
        self.assertEqual(focused_ui[:3], sorted(ci.NATIVE_PAIRING_UI))
        compatibility = ci.methods('BotWebRequestCompatibilityTests', 4)
        self.assertTrue(set(compatibility).issubset(plan['scopes']['focused']))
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

    def test_group_budget_leaves_finalization_room_without_extending_a_case(self):
        self.assertEqual(ci.BUDGET, {'focused': 37 * 60, 'remaining-wk': 15 * 60,
                                    'remaining-ui': 48 * 60})
        self.assertEqual(ci.MAXIMUM, {'focused': 300, 'remaining-wk': 240, 'remaining-ui': 300})
        from test_release_workflow_guard import jobs
        workflow = ci.ROOT.parent / '.github/workflows/ios-mobile-capability-audit.yml'
        job = jobs(workflow.read_text())['team-delivery-simulator']
        # The job must outlive its bounded boot/frontend/build/test/cleanup
        # stages and reserve time to publish failure evidence.
        minutes = int(re.search(r'^    timeout-minutes: (\d+)$', job, re.M).group(1))
        self.assertGreaterEqual(minutes * 60, sum(ci.BUDGET.values()) + (10 + 3 + 45 + 4 + 10) * 60)
        summary, tree, log = evidence()
        # A longer group window cannot turn incomplete or repeated evidence
        # into a passing delivery, including a runner restart after timeout.
        self.assertFalse(ci.completion([SELECTOR], summary, tree, log + log, DEVICE)['verified'])
        self.assertFalse(ci.completion([SELECTOR], summary, tree, log.splitlines()[0], DEVICE)['verified'])

    def test_unusable_frontend_stops_before_build_and_keeps_failure_evidence(self):
        from test_release_workflow_guard import jobs, steps, condition

        workflow = ci.ROOT.parent / '.github/workflows/ios-mobile-capability-audit.yml'
        job = jobs(workflow.read_text())['team-delivery-simulator']
        ordered = steps(job)
        select = lambda text: next(s for s in ordered if text in s.splitlines()[0])
        prepare = select("Prepare this job's disposable iPad A16")
        frontend = select('Start the owned Simulator frontend')
        build = select('Build Simulator app and tests exactly once')
        focused = select('Gate on native pairing3')
        cleanup = select('Delete only the owned simulator')
        evidence = select('Preserve complete Simulator evidence')
        self.assertLess(ordered.index(prepare), ordered.index(frontend))
        self.assertLess(ordered.index(frontend), ordered.index(build))
        self.assertLess(ordered.index(build), ordered.index(focused))
        for step, minutes in ((prepare, 10), (frontend, 3), (build, 45)):
            self.assertIsNone(condition(step, 8), 'Keep implicit success() gating')
            self.assertNotIn('continue-on-error', step)
            self.assertIn(f'timeout-minutes: {minutes}', step)
        self.assertNotIn('prepare_simulator_webkit.py', prepare)
        self.assertIn('verify_booted(live.stdout, owned)', build)
        self.assertIn("assert device == owned['simulator_id']", build)
        self.assertIn('-destination "$destination"', build)
        self.assertIn('ONLY_ACTIVE_ARCH=YES', build)
        self.assertNotIn('generic/platform=iOS Simulator', build)
        self.assertLess(build.index('bind-build'), build.index('prepare_simulator_webkit.py'))
        self.assertEqual(condition(cleanup, 8), 'always()')
        self.assertEqual(condition(evidence, 8), 'always()')
        self.assertLess(ordered.index(focused), ordered.index(cleanup))
        self.assertLess(ordered.index(cleanup), ordered.index(evidence))


class CandidatePlatformSliceTests(unittest.TestCase):
    def test_only_simulator_guarded_method_moves_out_of_mac_core(self):
        candidate = ci.candidate
        slices = candidate.core_method_slices()
        self.assertEqual(len(slices['macos']), 168)
        self.assertEqual(slices['simulator'], [candidate.SIMULATOR_ONLY])
        self.assertNotIn(candidate.SIMULATOR_ONLY, slices['macos'])
        # Reconstruct the previous platform-blind inventory from the same
        # source files: exactly one declaration moves, none disappears.
        files = {tuple(s.split('/')[:2]) for group in slices.values() for s in group}
        previous = set()
        for target, name in files:
            source = (candidate.ROOT / 'Tests' / target / (name + '.swift')).read_text()
            previous.update(f'{target}/{name}/{method}' for method in
                            re.findall(r'^    (?:@MainActor )?func (test\w+)\(', source, re.M))
        self.assertEqual(len(previous), 169)
        self.assertEqual(previous - set(slices['macos']), {candidate.SIMULATOR_ONLY})
        self.assertEqual(set(slices['macos']) | set(slices['simulator']), previous)
        plan = ci.make_plan()
        self.assertEqual(plan['scopes']['remaining-wk'].count(candidate.SIMULATOR_ONLY), 1)
        self.assertEqual(plan['candidate_counts'], {'wk': 130, 'ui': 20})
        self.assertEqual(plan['expected_count'], 196)

    def test_missing_changed_nested_and_unknown_declaration_guards_fail_closed(self):
        candidate = ci.candidate
        target, name, method = candidate.SIMULATOR_ONLY.split('/')
        path = candidate.ROOT / 'Tests' / target / (name + '.swift')
        source = path.read_text()
        prefix = '    #if DEBUG && targetEnvironment(simulator)\n    func ' + method
        self.assertEqual(source.count(prefix), 1)
        variants = [source.replace(prefix, '    #if ' + guard + '\n    func ' + method)
                    for guard in ('DEBUG', 'DEBUG && os(macOS)', 'targetEnvironment(simulator)',
                                  'DEBUG && targetEnvironment(simulator) && NEW_FLAG')]
        variants += [source.replace(method, 'testRenamedProtectionRequirement'),
                     '#if NEW_FLAG\n' + source + '\n#endif\n',
                     source.replace(prefix, '    #if DEBUG && targetEnvironment(simulator)\n'
                                            '    #else\n    func ' + method),
                     source + '\n#if UNKNOWN_PLATFORM\n    func testNewGuardedMethod() {}\n#endif\n',
                     source + '\n#if DEBUG && targetEnvironment(simulator)\n'
                              '    func testNewSimulatorOnlyMethod() {}\n#endif\n',
                     source + '\n#if UNFINISHED\n']
        original = Path.read_text
        for changed in variants:
            def read(p, *args, **kwargs):
                return changed if p == path else original(p, *args, **kwargs)
            with self.subTest(changed=changed[-80:]), mock.patch.object(Path, 'read_text', read):
                with self.assertRaises(ValueError):
                    candidate.core_method_slices()
                with self.assertRaises(ValueError):
                    candidate.plan()

    def test_core_verifier_requires_all_other_methods_and_rejects_skips_repeats(self):
        candidate = ci.candidate
        required = candidate.core_method_slices()['macos']

        def event(selector, status='passed'):
            target, name, method = selector.split('/')
            return f"Test Case '-[{target}.{name} {method}]' {status} (0.1 seconds).\n"

        passed = ''.join(event(s) for s in required)
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            output = root / 'core-receipt.json'
            with mock.patch.object(candidate, 'EVIDENCE', root), \
                    mock.patch.object(candidate, 'plan', return_value={'source_sha': 'a' * 40}), \
                    mock.patch.object(sys, 'argv', ['candidate', 'core-verify', '--output', str(output)]), \
                    contextlib.redirect_stdout(io.StringIO()):
                for log, valid in ((passed, True),
                                   (passed.replace(event(required[0]), ''), False),
                                   (passed.replace(event(required[0]), event(required[0], 'skipped')), False),
                                   (passed + event(required[0]), False)):
                    (root / 'swift-tests.log').write_text(log)
                    if valid:
                        candidate.main()
                    else:
                        with self.assertRaises(SystemExit):
                            candidate.main()
                    report = json.loads(output.read_text())
                    self.assertEqual(report['required_count'], 168)
                    self.assertEqual(report['verified'], valid)

    def test_simulator_verifier_rejects_absent_protection_method(self):
        expected = ci.make_plan()['scopes']['remaining-wk']
        observed = [s for s in expected if s != ci.candidate.SIMULATOR_ONLY]
        log = ''
        for selector in observed:
            target, name, method = selector.split('/')
            log += f"Test Case '-[{target}.{name} {method}]' passed (0.1 seconds).\n"
        summary = {'result': 'Passed', 'totalTestCount': len(observed), 'passedTests': len(observed),
                   'failedTests': 0, 'skippedTests': 0, 'expectedFailures': 0}
        report = ci.candidate.completion(expected, summary, log)
        self.assertFalse(report['verified'])
        self.assertEqual(report['missing'], [ci.candidate.SIMULATOR_ONLY])


if __name__ == '__main__':
    unittest.main()

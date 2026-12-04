"""Offline orchestration/integrity tests. All native processes are mocked."""
import copy
import json
import os
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest import mock

import ci_microphone_files_diagnostics as ci

SHA = 'a' * 40
DEVICES = ['11111111-1111-1111-1111-111111111111',
           '22222222-2222-2222-2222-222222222222']
SOURCE = '33333333-3333-3333-3333-333333333333'


def evidence(selector, device, passed=True):
    target, cls, method = selector.split('/')
    observed = {'deviceId': device, 'architecture': 'arm64', 'modelName': ci.DEVICE,
                'osVersion': '26.2', 'platform': 'iOS Simulator'}
    summary = {'result': 'Passed' if passed else 'Failed', 'totalTestCount': 1,
               'passedTests': int(passed), 'failedTests': int(not passed),
               'skippedTests': 0, 'expectedFailures': 0,
               'devicesAndConfigurations': [{'device': observed}]}
    case = {'nodeType': 'Test Case', 'nodeIdentifierURL': 'test://com.apple.xcode/App/' + selector,
            'result': 'Passed' if passed else 'Failed'}
    tree = {'testNodes': [case], 'devices': [observed]}
    log = (f"Test Case '-[{target}.{cls} {method}]' started.\n"
           f"Test Case '-[{target}.{cls} {method}]' {'passed' if passed else 'failed'} (1 seconds).\n")
    return summary, tree, log


class MicrophoneFilesDiagnosticsTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.output = self.root / 'evidence'
        self.output.mkdir()
        self.derived = self.root / 'DerivedData'
        self.products = self.derived / 'Build/Products'
        self.products.mkdir(parents=True)
        (self.products / 'WoowAssistant.xctestrun').write_bytes(b'original test plan')
        bundles = ['Debug-iphonesimulator/WoowAssistant.app',
                   'Debug-iphonesimulator/WoowAssistantUITests-Runner.app/PlugIns/WoowAssistantUITests.xctest']
        self.binaries = []
        for name in bundles:
            bundle = self.products / name
            bundle.mkdir(parents=True)
            executable = bundle.stem
            (bundle / 'Info.plist').write_bytes(plistlib.dumps({'CFBundleExecutable': executable}))
            self.binaries.extend([bundle / executable, bundle / (executable + '.debug.dylib')])
            for binary in self.binaries[-2:]:
                binary.write_bytes(binary.name.encode())
        ci.save(self.output / 'expected.json', [s for _, s in ci.ARMS])
        (self.output / 'source-sha.txt').write_text(SHA + '\n')
        (self.output / 'build.log').write_text('one original build-for-testing\n')
        self.source = mock.patch.object(ci, 'source_identity', return_value={
            'source_sha': SHA, 'source_files_sha256': 'b' * 64})
        self.source.start()
        self.addCleanup(self.source.stop)
        self.toolchain = mock.patch.object(ci, 'toolchain_identity', return_value={
            'architecture': 'arm64', 'xcode': 'Xcode 26.2\nBuild version 17C52'})
        self.toolchain.start()
        self.addCleanup(self.toolchain.stop)
        self.events = []
        self.test_commands = []
        self.fail_test = set()
        self.fail_cleanup = set()
        self.fail_setup = set()
        self.fail_trace = set()
        self.mutate_after_test = None

    def process(self, command, log, seconds):
        folder = log.parent
        arm = folder.name
        if 'prepare' in command:
            self.events.append(('prepare', arm))
            self.assertIn('--fresh', command)
            self.assertEqual(command[command.index('--runtime') + 1], ci.RUNTIME)
            self.assertEqual(command[command.index('--device') + 1], ci.DEVICE)
            if arm in self.fail_setup:
                log.write_text('prepare failed\n')
                return 1
            ci.save(folder / 'simulator.json', {
                'owner': ci.simulator.OWNER, 'mode': 'fresh', 'creation_attempted': True,
                'phase': 'ready_to_boot', 'simulator_id': DEVICES[[a for a, _ in ci.ARMS].index(arm)],
                'source_simulator_id': SOURCE, 'runtime_identifier': 'com.apple.CoreSimulator.SimRuntime.' + ci.RUNTIME,
                'runtime_version': '26.2', 'device_name': ci.DEVICE})
        elif 'bootstatus' in command:
            self.events.append(('boot', arm))
        elif command[0] == 'xcodebuild':
            self.events.append(('test', arm))
            self.assertEqual(seconds, 480)
            self.test_commands.append(command)
            self.assertIn('test-without-building', command)
            self.assertNotIn('build-for-testing', command)
            selector = dict(ci.ARMS)[arm]
            device = DEVICES[[a for a, _ in ci.ARMS].index(arm)]
            _, _, text = evidence(selector, device, arm not in self.fail_test)
            log.write_text(text)
            (folder / 'mobile.xcresult').mkdir()
            if self.mutate_after_test:
                self.mutate_after_test()
            return 65 if arm in self.fail_test else 0
        elif 'cleanup' in command:
            self.events.append(('cleanup', arm))
            if arm in self.fail_cleanup:
                log.write_text('cleanup failed\n')
                return 1
            state = folder / 'simulator.json'
            if state.exists():
                ci.save(state, dict(ci.read(state), cleanup='deleted'))
        else:
            self.fail('Unexpected native command: ' + repr(command))
        log.write_text('mocked native process\n')
        return 0

    def trace_process(self, command, *, stdout, stderr, start_new_session):
        arm = Path(stdout.name).parent.name
        self.events.append(('trace', arm))
        self.assertEqual(command[:3], ['xcrun', 'simctl', 'spawn'])
        self.assertEqual(command[3], DEVICES[[a for a, _ in ci.ARMS].index(arm)])
        self.assertEqual(command[-1], 'eventMessage BEGINSWITH "BOT_MEDIA_DIAG_V1"')
        self.assertTrue(start_new_session)
        events = [] if arm in self.fail_trace else [{'eventMessage': 'BOT_MEDIA_DIAG_V1 fixture event'}]
        stdout.write(json.dumps(events).encode())
        stderr.write(b'getpwuid_r did not find a match for uid 501\n')
        return mock.Mock(wait=mock.Mock(return_value=0))

    def exports(self, folder):
        arm = folder.name
        self.events.append(('export', arm))
        summary, tree, _ = evidence(dict(ci.ARMS)[arm], DEVICES[[a for a, _ in ci.ARMS].index(arm)],
                                    arm not in self.fail_test)
        ci.save(folder / 'summary.json', summary)
        ci.save(folder / 'tests.json', tree)
        return {'summary': True, 'tests': True}

    def execute(self):
        with mock.patch.object(ci, 'bounded_process', side_effect=self.process), \
                mock.patch.object(ci.subprocess, 'Popen', side_effect=self.trace_process), \
                mock.patch.object(ci, 'export_results', side_effect=self.exports), \
                mock.patch.object(ci.subprocess, 'run', side_effect=AssertionError('Unmocked native call')):
            return ci.run(self.output, self.derived)

    def test_fresh_serial_arms_share_build_and_cleanup_is_idempotent(self):
        report = self.execute()
        self.assertTrue(report['verified'])
        self.assertEqual(self.events, [(stage, arm) for arm, _ in ci.ARMS
                                      for stage in ('prepare', 'boot', 'test', 'export', 'trace', 'cleanup')])
        self.assertEqual(len(self.test_commands), 2)
        for command in self.test_commands:
            self.assertNotIn('-collect-test-diagnostics', command)
            self.assertEqual(command[command.index('-derivedDataPath') + 1], str(self.derived))
            for flag, value in [('-parallel-testing-enabled', 'NO'),
                                ('-default-test-execution-time-allowance', '180'),
                                ('-maximum-test-execution-time-allowance', '300')]:
                self.assertEqual(command[command.index(flag) + 1], value)
            self.assertEqual(sum(x.startswith('-only-testing:') for x in command), 1)
        with mock.patch.object(ci, 'bounded_process', side_effect=AssertionError('Repeated cleanup')):
            self.assertTrue(ci.cleanup(self.output))

    def test_missing_trace_is_incomplete_without_rewriting_test_outcome(self):
        self.fail_trace.add('cold-files')
        report = self.execute()
        self.assertTrue(report['tests_verified'])
        self.assertTrue(report['arms']['cold-files']['tests_verified'])
        self.assertFalse(report['diagnostics_complete'])
        self.assertFalse(report['verified'])
        self.assertEqual(self.events.count(('test', 'live-microphone')), 1)

    def test_failed_A_exports_cleans_and_continues_B_once_without_retry(self):
        self.fail_test.add('cold-files')
        report = self.execute()
        self.assertFalse(report['verified'])
        self.assertFalse(report['arms']['cold-files']['verified'])
        self.assertTrue(report['arms']['live-microphone']['verified'])
        self.assertEqual(self.events.count(('test', 'cold-files')), 1)
        self.assertEqual(self.events.count(('test', 'live-microphone')), 1)
        self.assertTrue((self.output / 'cold-files/summary.json').is_file())

    def test_A_cleanup_failure_blocks_B(self):
        self.fail_cleanup.add('cold-files')
        report = self.execute()
        self.assertFalse(report['verified'])
        self.assertNotIn('live-microphone', report['arms'])
        self.assertFalse((self.output / 'live-microphone').exists())
        self.assertEqual(self.events[-1], ('cleanup', 'cold-files'))

    def test_A_setup_failure_cleans_and_blocks_B(self):
        self.fail_setup.add('cold-files')
        report = self.execute()
        self.assertFalse(report['verified'])
        self.assertEqual(self.events, [('prepare', 'cold-files'), ('cleanup', 'cold-files')])

    def test_changed_product_after_A_blocks_B_and_preserves_evidence(self):
        self.mutate_after_test = lambda: self.binaries[1].write_bytes(b'replaced implementation')
        report = self.execute()
        self.assertFalse(report['verified'])
        self.assertNotIn('live-microphone', report['arms'])
        self.assertIn('changed', report['arms']['cold-files']['error'])
        self.assertTrue((self.output / 'cold-files/tests.json').is_file())
        self.assertEqual(self.events[-1], ('cleanup', 'cold-files'))

    def test_binding_rejects_source_expected_buildlog_plan_and_binary_changes(self):
        binding = ci.build_binding(self.output, self.derived)
        paths = [self.output / 'build.log', self.products / 'WoowAssistant.xctestrun', *self.binaries]
        for path in paths:
            old = path.read_bytes()
            path.write_bytes(b'changed')
            with self.subTest(path=path), self.assertRaises(ValueError):
                ci.check_binding(self.output, self.derived, binding)
            path.write_bytes(old)
        for expected in ([ci.ARMS[0][1]], [ci.ARMS[0][1]] * 2, list(reversed([s for _, s in ci.ARMS]))):
            ci.save(self.output / 'expected.json', expected)
            with self.assertRaises(ValueError):
                ci.build_binding(self.output, self.derived)
        ci.save(self.output / 'expected.json', [s for _, s in ci.ARMS])
        (self.output / 'source-sha.txt').write_text('c' * 40)
        with self.assertRaises(ValueError):
            ci.build_binding(self.output, self.derived)

    def test_missing_or_wrong_GITHUB_SHA_and_dirty_checkout_rejected(self):
        self.source.stop()
        for environment, dirty in [({}, ''), ({'GITHUB_SHA': 'c' * 40}, ''),
                                   ({'GITHUB_SHA': SHA}, ' M ios/Sources/Changed.swift')]:
            with mock.patch.dict(os.environ, environment, clear=True), \
                    mock.patch.object(ci, 'git', side_effect=[SHA, dirty]):
                with self.assertRaises(ValueError):
                    ci.source_identity()
        self.source.start()

    def test_recollection_and_preexisting_arm_are_rejected_before_native_calls(self):
        (self.output / 'cold-files').mkdir()
        with mock.patch.object(ci, 'bounded_process', side_effect=AssertionError('Reused arm')):
            with self.assertRaises(ValueError):
                ci.run(self.output, self.derived)
        (self.output / 'cold-files').rmdir()
        self.execute()
        with mock.patch.object(ci, 'bounded_process', side_effect=AssertionError('Repeated run')):
            with self.assertRaises(ValueError):
                ci.run(self.output, self.derived)

    def test_reused_UUID_is_rejected_before_B_boot_or_test(self):
        with mock.patch.object(ci, 'bounded_process') as native, \
                mock.patch.object(ci.subprocess, 'Popen', side_effect=self.trace_process), \
                mock.patch.object(ci, 'export_results', side_effect=self.exports):
            def process(command, log, seconds):
                code = self.process(command, log, seconds)
                if 'prepare' in command and log.parent.name == 'live-microphone':
                    state = log.parent / 'simulator.json'
                    ci.save(state, dict(ci.read(state), simulator_id=DEVICES[0]))
                return code
            native.side_effect = process
            report = ci.run(self.output, self.derived)
        self.assertFalse(report['verified'])
        self.assertNotIn(('boot', 'live-microphone'), self.events)
        self.assertNotIn(('test', 'live-microphone'), self.events)

    def test_wrong_native_toolchain_is_rejected(self):
        self.toolchain.stop()
        for arch, version in [('x86_64', b'Xcode 26.2\nBuild version 17C52'),
                              ('arm64', b'Xcode 27.0\nBuild version other')]:
            with mock.patch.object(ci.platform, 'machine', return_value=arch), \
                    mock.patch.object(ci.subprocess, 'check_output', return_value=version):
                with self.assertRaises(ValueError):
                    ci.toolchain_identity()
        self.toolchain.start()

    def test_skip_repeat_wrong_device_and_missing_result_cannot_pass(self):
        selector = ci.ARMS[0][1]
        summary, tree, log = evidence(selector, DEVICES[0])
        self.assertTrue(ci.completion(selector, summary, tree, log, DEVICES[0])['verified'])
        variants = [(summary, tree, log + log), (summary, tree, log + log.splitlines()[0] + '\n'),
                    (summary, tree, log.replace('passed (', 'skipped ('))]
        for field, value in [('skippedTests', 1), ('expectedFailures', 1), ('passedTests', True)]:
            variants.append((dict(summary, **{field: value}), tree, log))
        for key, value in [('architecture', 'x86_64'), ('deviceId', DEVICES[1]), ('osVersion', '27.0')]:
            wrong = copy.deepcopy(tree)
            wrong['devices'][0][key] = value
            variants.append((summary, wrong, log))
        missing = copy.deepcopy(tree)
        missing['testNodes'] = []
        variants.append((summary, missing, log))
        repeated = copy.deepcopy(tree)
        repeated['testNodes'] *= 2
        variants.append((summary, repeated, log))
        for data in variants:
            with self.subTest(data=data):
                self.assertFalse(ci.completion(selector, *data, DEVICES[0])['verified'])


class NativeMediaTraceTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.valid = json.dumps([{'eventMessage': 'BOT_MEDIA_DIAG_V1 fixture event'}]).encode()
        self.warning = b'getpwuid_r did not find a match for uid 501\n'
        self.count = 0

    def collect(self, stdout_bytes, stderr_bytes, code=0, waits=None):
        self.count += 1
        folder = self.root / str(self.count)
        folder.mkdir()
        process = mock.Mock(pid=12345)
        process.wait.return_value = code
        process.wait.side_effect = waits

        def launch(command, *, stdout, stderr, start_new_session):
            self.assertEqual(command, ['xcrun', 'simctl', 'spawn', DEVICES[0], 'log', 'show',
                                      '--style', 'json', '--last', '15m', '--predicate',
                                      'eventMessage BEGINSWITH "BOT_MEDIA_DIAG_V1"'])
            self.assertTrue(start_new_session)
            self.assertIsNot(stdout, stderr)
            stdout.write(stdout_bytes)
            stderr.write(stderr_bytes)
            return process

        with mock.patch.object(ci.subprocess, 'Popen', side_effect=launch) as native, \
                mock.patch.object(ci.os, 'killpg') as kill, \
                mock.patch.object(ci.subprocess, 'run', side_effect=AssertionError('Unmocked native call')):
            report = ci.collect_trace(folder, DEVICES[0])
        native.assert_called_once()
        self.assertEqual(process.wait.call_args_list[0], mock.call(timeout=90))
        self.assertEqual((folder / 'native-media-trace.log').read_bytes(), stdout_bytes)
        self.assertEqual((folder / 'native-media-trace-stderr.log').read_bytes(), stderr_bytes)
        self.assertEqual(ci.read(folder / 'native-media-trace-receipt.json'), report)
        return report, process, kill

    def test_stderr_warning_and_valid_stdout_complete_without_altering_streams(self):
        report, process, kill = self.collect(self.valid, self.warning)
        self.assertTrue(report['complete'])
        self.assertEqual(report['exit_code'], 0)
        self.assertEqual(report['matching_events'], 1)
        self.assertEqual(report['stderr_file'], 'native-media-trace-stderr.log')
        process.wait.assert_called_once_with(timeout=90)
        kill.assert_not_called()

    def test_invalid_or_nonmatching_stdout_is_rejected_verbatim(self):
        for payload in [self.warning + self.valid, self.valid[:-1], b'[]', b'{}',
                        b'[{"eventMessage":"OTHER"}]',
                        self.valid[:-1] + b',{"eventMessage":"OTHER"}]']:
            with self.subTest(payload=payload):
                report, _, kill = self.collect(payload, self.warning)
                self.assertFalse(report['complete'])
                kill.assert_not_called()

    def test_nonzero_exit_rejects_valid_json(self):
        for code in [1, 65]:
            with self.subTest(code=code):
                report, _, kill = self.collect(self.valid, self.warning, code=code)
                self.assertEqual(report['exit_code'], code)
                self.assertEqual(report['matching_events'], 1)
                self.assertFalse(report['complete'])
                kill.assert_not_called()

    def test_timeout_keeps_streams_and_cannot_become_success_after_group_termination(self):
        for hard_kill in [False, True]:
            with self.subTest(hard_kill=hard_kill):
                waits = [ci.subprocess.TimeoutExpired('log show', 90)]
                if hard_kill:
                    waits.append(ci.subprocess.TimeoutExpired('log show', 10))
                waits.append(0)
                report, process, kill = self.collect(self.valid, self.warning, waits=waits)
                self.assertIsNone(report['exit_code'])
                self.assertFalse(report['complete'])
                self.assertEqual(process.wait.call_args_list[:2], [mock.call(timeout=90), mock.call(timeout=10)])
                expected = [mock.call(12345, ci.signal.SIGTERM)]
                if hard_kill:
                    expected.append(mock.call(12345, ci.signal.SIGKILL))
                    self.assertEqual(process.wait.call_args_list[-1], mock.call())
                self.assertEqual(kill.call_args_list, expected)


if __name__ == '__main__':
    unittest.main()

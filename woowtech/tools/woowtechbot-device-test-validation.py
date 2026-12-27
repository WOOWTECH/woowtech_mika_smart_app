#!/usr/bin/env python3
"""Regression checks for interpreting Android instrumentation results."""
import importlib.util
import json
from pathlib import Path
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location('device_test', Path(__file__).with_name('woowtechbot-device-test.py'))
device_test = importlib.util.module_from_spec(spec)
spec.loader.exec_module(device_test)


def result(cls, name, status, count=1):
    return (f'INSTRUMENTATION_STATUS: class={cls}\n'
            f'INSTRUMENTATION_STATUS: numtests={count}\n'
            f'INSTRUMENTATION_STATUS: test={name}\n'
            f'INSTRUMENTATION_STATUS_CODE: {status}\n')


class ResultValidationTest(unittest.TestCase):
    def parse(self, body, selectors, finish=True):
        return device_test.parse_instrumentation(body + ('INSTRUMENTATION_CODE: -1\n' if finish else ''), selectors)

    def test_success_and_method_selector(self):
        body = result('one.Example', 'works', 1) + result('one.Example', 'works', 0)
        tests, problems = self.parse(body, ['one.Example#works'])
        self.assertEqual({'one.Example#works': 'passed'}, tests)
        self.assertEqual([], problems)

    def test_missing_class_and_unfinished_test_fail(self):
        body = result('one.Example', 'works', 1) + result('one.Example', 'works', 0)
        body += result('two.Example', 'unfinished', 1, 2)
        _, problems = self.parse(body, ['one.Example', 'two.Example'])
        self.assertTrue(any('missing requested' in p for p in problems))
        self.assertTrue(any('without a final result' in p for p in problems))
        self.assertTrue(any('expected 2' in p for p in problems))

    def test_skips_failures_and_unknown_status_are_not_passes(self):
        for code in (-1, -2, -3, -4, -9):
            with self.subTest(code=code):
                body = result('one.Example', 'works', code) + result('one.Example', 'works', 0)
                tests, problems = self.parse(body, ['one.Example'])
                self.assertNotEqual('passed', tests['one.Example#works'])
                self.assertTrue(problems)

    def test_duplicate_short_class_names_are_distinct(self):
        body = result('one.Example', 'works', 0, 2) + result('two.Example', 'works', 0, 2)
        tests, problems = self.parse(body, ['one.Example', 'two.Example'])
        self.assertEqual(2, len(tests))
        self.assertEqual([], problems)

    def test_missing_finish_or_no_results_fails(self):
        _, problems = self.parse(result('one.Example', 'works', 0), ['one.Example'], finish=False)
        self.assertTrue(problems)
        _, problems = self.parse('', ['one.Example'])
        self.assertTrue(problems)


class ServiceErrorPageDefaultTestListTest(unittest.TestCase):
    root = Path(__file__).resolve().parents[2]

    def source(self, selector):
        cls = selector.split('#')[0]
        return self.root / 'app/src/androidTest/java' / (cls.replace('.', '/') + '.kt')

    def test_default_list_is_unique_and_every_class_exists(self):
        self.assertEqual(len(device_test.TESTS), len(set(device_test.TESTS)))
        for selector in device_test.TESTS:
            with self.subTest(selector=selector):
                self.assertTrue(self.source(selector).is_file(), selector)

    def test_service_error_page_device_test_runs_by_default(self):
        selector = 'com.wangzan101.mika.woowbot.BotServiceErrorPageDeviceTest'
        self.assertIn(selector, device_test.TESTS)
        source = self.source(selector).read_text()
        for name in ['unreachableServiceShowsTheErrorPageWithTheHostOnlyAndThreeWaysOn', 'serviceUnavailableCoversThePage',
                     'cloudflareChallengeIsNotCovered', 'notFoundIsNotCovered',
                     'retryAfterTheServiceIsBackRemovesTheErrorPage',
                     'websiteReloadOfTheSameAddressThatFailsKeepsTheErrorPage']:
            self.assertIn('@Test fun ' + name + '()', source)
        # Disposable emulator and synthetic websites only; strings from R.string, never hard-coded.
        self.assertIn('Build.HARDWARE.contains("ranchu") || Build.HARDWARE.contains("goldfish")', source)
        self.assertIn('R.string.bot_service_error_title', source)
        self.assertNotIn('@Ignore', source)

    def test_service_error_page_retry_waits_for_the_overlay_and_then_the_request(self):
        # CI 2026-12-27: Retry was tapped while the opening overlay (moved by the compose test clock) still took the taps.
        # Every Retry tap waits for the overlay to go first, then checks the request reached the website before the title,
        # and a timeout says what it saw.
        source = self.source('com.wangzan101.mika.woowbot.BotServiceErrorPageDeviceTest').read_text()
        tests = source.split('@Test fun ')[1:]
        taps = 0
        for test in tests:
            lines = test.splitlines()
            for index, line in enumerate(lines):
                if line.strip() != 'tapRetry()':
                    continue
                taps += 1
                self.assertIn('awaitOverlayGone(', '\n'.join(lines[:index]), test.split('(')[0])
                self.assertTrue(any('awaitRootRequestAfter(' in after for after in lines[index + 1:index + 4]), test.split('(')[0])
        self.assertEqual(2, taps)
        # The Retry button is tapped through tapRetry() only.
        self.assertEqual(1, source.count('hasText(str(R.string.bot_services_retry), substring = false) and hasClickAction()'))
        self.assertIn('timed out waiting for the website page $title; " + diagnosis()', source)
        self.assertIn('compose.waitUntil(20_000) { overlayGone() }', source)
        self.assertIn('printToString(maxDepth = Int.MAX_VALUE)', source)
        for field in ['rootRequests=', 'errorPageShown=', 'overlayUp=', 'webViewFound=', 'url=', 'document.title=']:
            self.assertIn(field, source)


class ShareInDefaultTestListTest(unittest.TestCase):
    """The default emulator run (device tests on API 35/36) only runs what TESTS names; a missing class fails the run."""
    root = Path(__file__).resolve().parents[2]

    def source(self, selector):
        rel = selector.split('#', 1)[0].replace('.', '/')
        return [p for p in self.root.glob('app/src/androidTest*/java/' + rel + '.*') if p.suffix in ('.kt', '.java')]

    def test_every_listed_class_has_a_device_test_source(self):
        self.assertEqual(len(device_test.TESTS), len(set(device_test.TESTS)))
        for selector in device_test.TESTS:
            with self.subTest(selector=selector):
                self.assertEqual(1, len(self.source(selector)), selector)

    def test_share_in_device_test_runs_by_default_on_emulators_only(self):
        selector = 'com.wangzan101.mika.woowbot.BotShareInDeviceTest'
        self.assertIn(selector, device_test.TESTS)
        source = self.source(selector)[0].read_text()
        self.assertIn('Build.HARDWARE.contains("ranchu") || Build.HARDWARE.contains("goldfish")', source)
        for case in ('sharedTextShowsBothTargetsAndGoesIntoTheComposerHandOff',
                     'twoSharedFilesAreCopiedIntoTheAppCacheAndDroppedWhenClosedWithoutATarget',
                     'fileUrisAndInstallersAreRefusedAndNeverReachTheStore',
                     'textOverTheLimitIsCutWithANoticeAndNeverStored',
                     'ownSharesAndOtherActionsAreNotTakenIn'):
            self.assertIn('@Test fun ' + case + '()', source)


class SourceProvenanceTest(unittest.TestCase):
    def test_pr_merge_is_recorded_separately_from_checkout(self):
        with patch.object(device_test.subprocess, 'check_output', return_value='a' * 40 + '\n'), \
             patch.dict(device_test.os.environ, {'GITHUB_SHA': 'b' * 40}):
            self.assertEqual(dict(source_sha='a' * 40, workflow_sha='b' * 40, expected_source_sha='a' * 40),
                             device_test.source_provenance('a' * 40))

    def test_stale_or_invalid_expected_source_is_rejected(self):
        with patch.object(device_test.subprocess, 'check_output', return_value='a' * 40):
            for expected in ('b' * 40, '', 'a' * 7, 'main'):
                with self.subTest(expected=expected), self.assertRaises(ValueError):
                    device_test.source_provenance(expected)

    def test_unavailable_or_invalid_source_cannot_be_reported_as_verified(self):
        with patch.object(device_test.subprocess, 'check_output', side_effect=RuntimeError('git unavailable')):
            with self.assertRaises(RuntimeError):
                device_test.source_provenance()
        with patch.object(device_test.subprocess, 'check_output', return_value='not-a-commit'):
            with self.assertRaises(ValueError):
                device_test.source_provenance()

    def test_local_run_has_no_workflow_sha(self):
        with patch.object(device_test.subprocess, 'check_output', return_value='a' * 40), \
             patch.dict(device_test.os.environ, {}, clear=True):
            self.assertEqual(dict(source_sha='a' * 40, workflow_sha=None, expected_source_sha=None),
                             device_test.source_provenance())


class RecoveryInputDiagnosticsTest(unittest.TestCase):
    cls = device_test.RECOVERY_CLASS
    method = device_test.RECOVERY_METHOD.split('#')[1]

    def snapshot(self, phase='before_input', time=100):
        return dict(schema=1, phase=phase, elapsedRealtimeMs=time, durationMs=8,
                    syntheticOnly=True, stageExists=True, stateKnown=True,
                    activityResumed=False, activityStarted=False, activityDestroyed=False,
                    status='observed', reason='none', queryComplete=True, truncated=False,
                    inFlight=False, uncertainWork=False, activeRootWindowId=7, activeRootSystem=True,
                    windowIds=[7, 8], systemWindowIds=[7], activeWindowIds=[7], focusedWindowIds=[7],
                    nodeVisits=20, editableNodes=1, visibleEditableNodes=1, enabledEditableNodes=1,
                    focusedEditableNodes=1, readyEditableNodes=1, editableWindowMismatchNodes=0)

    def event(self, data, code=2):
        payload = data if isinstance(data, str) else json.dumps(data)
        return f'INSTRUMENTATION_STATUS: {device_test.RECOVERY_KEY}={payload}\nINSTRUMENTATION_STATUS_CODE: {code}\n'

    def log(self, events, code=0, cls=None):
        cls = cls or self.cls
        return result(cls, self.method, 1) + events + result(cls, self.method, code) + 'INSTRUMENTATION_CODE: -1\n'

    def reject(self, raw):
        d = device_test.recovery_input_diagnostics(raw)
        self.assertEqual('invalid', d['status'])
        self.assertEqual([], d['records'])
        self.assertTrue(d['errors'])
        self.assertNotIn('private-value', json.dumps(d))

    def test_success_observations_do_not_change_functional_parse(self):
        events = self.event(self.snapshot()) + self.event(self.snapshot('after_enter', 120))
        raw = self.log(events)
        d = device_test.recovery_input_diagnostics(raw)
        self.assertEqual('observed', d['status'])
        self.assertTrue(d['complete'])
        self.assertTrue(d['completePhaseSet'])
        self.assertEqual(['before_input', 'after_enter'], d['phaseCoverage'])
        self.assertEqual([], d['missingPhases'])
        self.assertEqual(['before_input', 'after_enter'], [x['phase'] for x in d['records']])
        self.assertEqual(device_test.parse_instrumentation(self.log(''), [self.cls]),
                         device_test.parse_instrumentation(raw, [self.cls]))
        self.assertLess(len(json.dumps(d).encode()), 20 * 1024)

    def test_timeout_observation_preserves_failed_test(self):
        events = ''.join(self.event(self.snapshot(phase, 100 + i * 100))
                         for i, phase in enumerate(['before_input', 'after_enter', 'timeout']))
        raw = self.log(events, -2)
        d = device_test.recovery_input_diagnostics(raw)
        self.assertEqual('observed', d['status'])
        self.assertTrue(d['complete'])
        self.assertEqual(['before_input', 'after_enter', 'timeout'], d['phaseCoverage'])
        self.assertEqual([], d['missingPhases'])
        self.assertEqual('failed', d['methodResult'])
        self.assertEqual(3, len(d['records']))
        self.assertEqual(device_test.parse_instrumentation(self.log('', -2), [self.cls]),
                         device_test.parse_instrumentation(raw, [self.cls]))

    def test_old_failure_without_diagnostics_stays_failed_and_unavailable(self):
        raw = self.log('', -2)
        self.assertEqual('unavailable', device_test.recovery_input_diagnostics(raw)['status'])
        self.assertEqual('failed', device_test.parse_instrumentation(raw, [self.cls])[0][device_test.RECOVERY_METHOD])

    def test_unknown_and_inflight_are_not_claimed_observed(self):
        d = self.snapshot()
        d.update(status='unknown', reason='deadline', queryComplete=False, inFlight=True, uncertainWork=True)
        parsed = device_test.recovery_input_diagnostics(self.log(self.event(d), -2))
        self.assertEqual('unknown', parsed['records'][0]['status'])
        self.assertTrue(parsed['records'][0]['uncertainWork'])
        d['status'] = 'observed'
        self.reject(self.log(self.event(d)))

    def test_missing_and_truncated_samples_cannot_claim_normal_observation(self):
        first = self.event(self.snapshot())
        only_first = device_test.recovery_input_diagnostics(self.log(first))
        self.assertEqual('partial', only_first['status'])
        self.assertFalse(only_first['complete'])
        self.assertFalse(only_first['completePhaseSet'])
        self.assertEqual(['before_input'], only_first['phaseCoverage'])
        self.assertEqual(['after_enter'], only_first['missingPhases'])
        second = self.snapshot('after_enter', 120)
        failed_one = device_test.recovery_input_diagnostics(self.log(first, -2))
        self.assertFalse(failed_one['completePhaseSet'])
        self.assertEqual(['after_enter'], failed_one['missingPhases'])
        no_samples = device_test.recovery_input_diagnostics(self.log('', -2))
        self.assertFalse(no_samples['completePhaseSet'])
        self.assertEqual(['before_input', 'after_enter'], no_samples['missingPhases'])
        missing_middle = device_test.recovery_input_diagnostics(self.log(first + self.event(self.snapshot('timeout', 140)), -2))
        self.assertEqual('invalid', missing_middle['status'])
        self.assertFalse(missing_middle['completePhaseSet'])
        self.assertEqual(['before_input', 'timeout'], missing_middle['phaseCoverage'])
        self.assertEqual(['after_enter'], missing_middle['missingPhases'])
        second.update(status='unknown', reason='incomplete', queryComplete=False, truncated=True)
        bounded = device_test.recovery_input_diagnostics(self.log(first + self.event(second)))
        self.assertEqual('unknown', bounded['status'])
        self.assertTrue(bounded['complete'])
        self.assertTrue(bounded['records'][1]['truncated'])

    def test_extra_missing_and_arbitrary_string_fields_are_rejected_without_copy(self):
        for mutation in [lambda d: d.update(pin='private-value'), lambda d: d.pop('stageExists'),
                         lambda d: d.update(reason='private-value'), lambda d: d.update(phase='private-value'),
                         lambda d: d.update(syntheticOnly=False), lambda d: d.update(errorMessage='private-value')]:
            with self.subTest(mutation=mutation):
                d = self.snapshot(); mutation(d); self.reject(self.log(self.event(d)))

    def test_partial_or_invalid_diagnostics_leave_original_result_unchanged(self):
        first = self.event(self.snapshot())
        for code in (0, -2):
            baseline = device_test.parse_instrumentation(self.log('', code), [self.cls])
            for events in ('', first, first + first,
                           first + self.event(self.snapshot('timeout', 140))):
                with self.subTest(code=code, events=bool(events)):
                    raw = self.log(events, code)
                    self.assertFalse(device_test.recovery_input_diagnostics(raw)['completePhaseSet'])
                    self.assertEqual(baseline, device_test.parse_instrumentation(raw, [self.cls]))

    def test_boolean_and_numeric_types_and_ranges_are_strict(self):
        for key, value in [('schema', True), ('stageExists', 1), ('activityResumed', 'false'),
                           ('editableNodes', True), ('nodeVisits', 97), ('durationMs', -1),
                           ('activeRootWindowId', -2), ('elapsedRealtimeMs', 1.5), ('windowIds', [True]),
                           ('focusedWindowIds', [99]), ('systemWindowIds', [99]), ('windowIds', [7, 7]),
                           ('windowIds', list(range(9))), ('readyEditableNodes', 2)]:
            with self.subTest(key=key, value=value):
                d = self.snapshot(); d[key] = value; self.reject(self.log(self.event(d)))

    def test_state_and_unknown_consistency(self):
        for mutation in [dict(activityResumed=True), dict(stateKnown=False, activityStarted=True),
                         dict(activityStarted=True, activityDestroyed=True), dict(truncated=True),
                         dict(status='unknown', reason='query_exception')]:
            d = self.snapshot(); d.update(mutation); self.reject(self.log(self.event(d)))

    def test_wrong_method_prestart_postterminal_and_wrong_code_rejected(self):
        event = self.event(self.snapshot())
        cases = [event + self.log(''), self.log('') + event,
                 result(self.cls, self.method, 1) + result(self.cls, self.method, 0) + event + 'INSTRUMENTATION_CODE: -1\n',
                 self.log(event, cls='other.Untrusted'), self.log(self.event(self.snapshot(), 0)),
                 self.log(self.event(self.snapshot(), 1)),
                 self.log('INSTRUMENTATION_STATUS: class=other.Untrusted\n' + event)]
        for raw in cases:
            with self.subTest(raw=raw): self.reject(raw)

    def test_duplicate_json_malformed_size_and_status_field_rejected(self):
        payload = json.dumps(self.snapshot())
        cases = [payload[:-1] + ',"schema":1}', '{invalid', '"private-value"',
                 payload[:-1] + ',"value":"' + 'x' * 6144 + '"}',
                 payload.replace('100', 'NaN', 1)]
        for value in cases:
            with self.subTest(size=len(value)): self.reject(self.log(self.event(value)))
        self.reject(self.log(f'INSTRUMENTATION_STATUS: {device_test.RECOVERY_KEY}={payload}\n' + self.event(payload)))

    def test_phase_order_duplicate_start_and_unfinished_framing_rejected(self):
        first = self.event(self.snapshot())
        for events in [self.event(self.snapshot('after_enter')), first + first,
                       first + self.event(self.snapshot('after_enter', 99)),
                       first + result(self.cls, self.method, 1),
                       first + self.event(self.snapshot('after_enter', 120)) + self.event(self.snapshot('timeout', 140))]:
            self.reject(self.log(events))
        self.reject(result(self.cls, self.method, 1) + first)

    def test_no_credential_or_node_text_apis_in_new_observer(self):
        path = Path(__file__).resolve().parents[2] / 'app/src/androidTest/java/com/wangzan101/mika/woowbot/BotNativeRecoveryDeviceTest.kt'
        source = path.read_text()
        helper = source.split('private object RecoveryInputSnapshot {', 1)[1]
        for forbidden in ['.text', '.contentDescription', '.hintText', '.viewIdResourceName',
                          '.extras', 'performAction', 'requestFocus', 'setServiceInfo', 'clearCache']:
            self.assertNotIn(forbidden, helper)
        self.assertEqual(1, source.count('shell("input text 864200")'))
        self.assertEqual(1, source.count('shell("input keyevent KEYCODE_ENTER")'))
        self.assertIn('compose.waitUntil(20_000)', source)


if __name__ == '__main__':
    unittest.main()

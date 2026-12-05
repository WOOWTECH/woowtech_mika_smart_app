#!/usr/bin/env python3
"""Adversarial receipt cases; synthetic journals are not emulator evidence."""
import copy
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import os
import unittest

PATH = Path(__file__).with_name('web-process-lifetime.py')
spec = importlib.util.spec_from_file_location('process_lifetime', PATH)
runner = importlib.util.module_from_spec(spec)
spec.loader.exec_module(runner)


def fixture(arm='warm', passed=True):
    reader = dict(pid=10, processToken='a' * 36, serviceToken='b' * 36, generation=1,
                  connected=True, readerProcess=True)
    rows = []
    for i in range(1, 13):
        reset = arm == 'reset' and i == 12
        row = dict(index=i, role='target' if i == 12 else 'predecessor',
            status='passed' if passed or i < 12 else 'failed', manualConnections=0,
            actionAttempts=1 if i == 12 and passed else 0,
            identity=dict(pid=21 if reset else 20, processToken=('d' if reset else 'c') * 36,
                instance=f'{i:036x}', savedStateNull=True, exitAfterClose=arm == 'reset' and i == 11,
                distinctFromInstrumentationAndReader=True),
            cleanup=dict(status='passed', ackCount=1, identityMatched=True, callbacksRemoved=True,
                receiverRemoved=True, viewDetached=True, webDestroyed=True, superDestroyed=True),
            ready=dict(complete=True, truncated=False, rootPackageMatched=True, nativeWindowMatched=True,
                readerVisibleToHost=True, fixtureSha256='e' * 64, windowId=i, nodes=12,
                native=dict(attached=True, shown=True, windowFocus=True, imeKnown=True,
                    windowId=i, width=100, height=100, imeVisible=False),
                dom=dict(ready=True, active='BODY', composerEmpty=True, editorEmpty=True,
                    events=0, trace=0, submitCount=0, buttonCount=0),
                providerPackage='com.android.webview', providerVersion='124.fixture'))
        if i == 12 and passed:
            row['afterAction'] = dict(complete=True, nativeWindowMatched=True, dom=dict(active='composer',
                hasFocus=True, composerFocusin=1, composerEmpty=True, editorEmpty=True, events=0,
                focusout=0, submitCount=0, buttonCount=0))
        rows.append(row)
    result = dict(schema=1, arm=arm, scope='eleven_no_input_hosts_not_original_method_replay',
        status='passed' if passed else 'failed', targetStatus='passed' if passed else 'failed',
        manualConnections=0, settingsSha256='f' * 64, fixtureSha256='e' * 64,
        instrumentationPid=1, readerBefore=reader, readerAfter=copy.deepcopy(reader), cycles=rows,
        boundary=dict(verified=True, quietDelayMs=2000, actualDelayMs=2001, polls=20,
            after=dict(pid=20, processToken='c' * 36, deathCount=1 if arm == 'reset' else 0,
                binderAlive=arm == 'warm', deathAtElapsedRealtimeMs=100 if arm == 'reset' else -1)),
        originalFailureRetained=not passed, actionAttempts=1 if passed else 0,
        actionAccepted=True if passed else None, errorTypes=[] if passed else ['AssertionError'])
    for k in ('contrastEligible', 'predecessorsAllPassed', 'allCycleCleanupPassed', 'sameReaderLifetime',
              'processBoundaryVerified', 'settingsUnchanged', 'replyCountsVerified', 'watcherCleanup',
              'methodCleanup', 'targetProcessAliveAfterCleanup'):
        result[k] = True
    return result


def journal(record, junit_pass=True):
    klass, method = runner.SELECTOR.split('#')
    status = f'INSTRUMENTATION_STATUS: class={klass}\nINSTRUMENTATION_STATUS: test={method}\nINSTRUMENTATION_STATUS: numtests=1\n'
    return (status + 'INSTRUMENTATION_STATUS_CODE: 1\n' +
        'INSTRUMENTATION_STATUS: webview_process_lifetime=' + json.dumps(record) + '\nINSTRUMENTATION_STATUS_CODE: 2\n' +
        status + ('INSTRUMENTATION_STATUS_CODE: 0\n' if junit_pass else 'INSTRUMENTATION_STATUS_CODE: -2\nFAILURES!!!\n') +
        'INSTRUMENTATION_CODE: -1\n')


class Receipts(unittest.TestCase):
    def test_both_fixed_arms(self):
        for arm in ('warm', 'reset'):
            out = runner.validate_output(journal(fixture(arm)), arm)
            self.assertTrue(out['contrastEligible'])
            self.assertTrue(out['targetPassed'])
            self.assertEqual([], out['problems'])

    def test_valid_target_failure_stays_failed(self):
        out = runner.validate_output(journal(fixture('reset', False), False), 'reset')
        self.assertTrue(out['contrastEligible'])
        self.assertFalse(out['targetPassed'])
        self.assertTrue(out['problems'])

    def rejected(self, r):
        out = runner.validate_output(journal(r, r.get('targetStatus') == 'passed'), r['arm'])
        self.assertFalse(out['contrastEligible'])
        self.assertTrue(out['problems'])

    def test_reader_restart_not_host_reset(self):
        for key, value in [('pid', 11), ('generation', 2), ('serviceToken', 'd' * 36), ('processToken', 'd' * 36)]:
            r = fixture('reset'); r['readerAfter'][key] = value
            self.rejected(r)

    def test_reset_requires_death_not_only_new_pid(self):
        r = fixture('reset'); r['boundary']['after']['deathCount'] = 0
        self.rejected(r)

    def test_reset_requires_new_lifetime_and_pid(self):
        for key in ('pid', 'processToken'):
            r = fixture('reset'); r['cycles'][-1]['identity'][key] = r['cycles'][0]['identity'][key]
            self.rejected(r)

    def test_warm_unexpected_process_recreation(self):
        r = fixture(); r['cycles'][6]['identity']['processToken'] = 'd' * 36
        self.rejected(r)

    def test_missing_or_duplicate_cleanup_ack(self):
        for value in (0, 2, True):
            r = fixture(); r['cycles'][4]['cleanup']['ackCount'] = value
            self.rejected(r)

    def test_predecessor_input_and_failed_cleanup_rejected(self):
        r = fixture(); r['cycles'][0]['ready']['dom']['events'] = 1
        self.rejected(r)
        r = fixture(); r['cycles'][0]['cleanup']['webDestroyed'] = False
        self.rejected(r)

    def test_provider_and_fixture_must_not_change(self):
        for key in ('providerVersion', 'fixtureSha256'):
            r = fixture(); r['cycles'][-1]['ready'][key] = 'changed'
            self.rejected(r)

    def test_complete_ordered_cycles_and_fresh_instances(self):
        r = fixture(); r['cycles'].pop()
        self.rejected(r)
        r = fixture(); r['cycles'][1]['index'] = 1
        self.rejected(r)
        r = fixture(); r['cycles'][1]['identity']['instance'] = r['cycles'][0]['identity']['instance']
        self.rejected(r)

    def test_false_eligibility_and_truncated_tree(self):
        r = fixture(); r['contrastEligible'] = False
        self.rejected(r)
        r = fixture(); r['cycles'][-1]['ready']['complete'] = False
        self.rejected(r)

    def test_no_retries_or_altered_focus_result(self):
        r = fixture(); r['actionAttempts'] = 2; r['cycles'][-1]['actionAttempts'] = 2
        self.rejected(r)
        r = fixture(); r['cycles'][-1]['afterAction']['dom']['composerFocusin'] = 2
        self.rejected(r)

    def test_missing_duplicate_or_truncated_journal(self):
        good = journal(fixture())
        for bad in ('', good + good, good.replace('INSTRUMENTATION_CODE: -1\n', ''),
                    good.replace('INSTRUMENTATION_STATUS: webview_process_lifetime=', 'missing=')):
            out = runner.validate_output(bad, 'warm')
            self.assertFalse(out['contrastEligible'])

    def test_pass_receipt_cannot_override_failed_junit(self):
        self.assertFalse(runner.validate_output(journal(fixture(), False), 'warm')['contrastEligible'])
        self.assertFalse(runner.validate_output(journal(fixture(passed=False)), 'warm')['contrastEligible'])

    def test_diagnostic_must_belong_to_active_method(self):
        good = journal(fixture())
        line = next(line for line in good.splitlines(True) if line.startswith('INSTRUMENTATION_STATUS: webview_process_lifetime='))
        block = line + 'INSTRUMENTATION_STATUS_CODE: 2\n'
        without = good.replace(block, '')
        for output in (line + without, without + line, block + without, without + block):
            self.assertFalse(runner.validate_output(output, 'warm')['contrastEligible'])

    def test_diagnostic_requires_code_two(self):
        good = journal(fixture())
        bad = good.replace('INSTRUMENTATION_STATUS_CODE: 2\n', '')
        self.assertFalse(runner.validate_output(bad, 'warm')['contrastEligible'])

    def test_local_invocation_refused_before_adb(self):
        env = {k: v for k, v in os.environ.items() if k != 'GITHUB_ACTIONS'}
        env['PATH'] = ''
        p = subprocess.run([sys.executable, str(PATH), '/not/an/apk', 'warm'], env=env,
                           capture_output=True, text=True, timeout=10)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn('Disposable GitHub Actions emulator required', p.stderr)


if __name__ == '__main__':
    unittest.main()

#!/usr/bin/env python3
"""Synthetic offline mutation tests; none is OS/runtime evidence."""
import copy
import hashlib
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest

HERE = Path(__file__).resolve().parent

def load(name):
    spec = importlib.util.spec_from_file_location('dwell_test_' + name, HERE / name)
    result = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(result)
    return result

A = load('web-ax-host-dwell-results.py')
R = load('web-ax-host-dwell.py')
OLD = load('test-web-process-lifetime.py')
SOURCE = 'a' * 40


def fixture(arm='immediate', passed=True):
    r = OLD.fixture('warm', passed)
    r.update(arm=arm, scope=A.SCOPE, fixtureSha256=A.FIXTURE_SHA, targetObservationComplete=True)
    now = 1000
    def snap(template, at):
        out = copy.deepcopy(template)
        out.update(elapsedRealtimeMs=at, durationMs=10, fixtureSha256=A.FIXTURE_SHA,
                   webNodes=2, webChildren=[1, 6], editableNodes=2, buttonNodes=2,
                   textareaMatches=1, providerVersion='124.0.6367.219')
        out['native']['viewFocus'] = False
        out['dom'].update(hasFocus=False, composerFocusin=0, focusout=0)
        return out
    def observation(s, deadline=35000, elapsed=10, met=True, missing=False):
        result = dict(startMs=s['elapsedRealtimeMs'], endMs=s['elapsedRealtimeMs'] + elapsed,
                      elapsedMs=elapsed, timeoutMs=deadline, polls=1, completedPolls=1,
                      incompletePolls=0, loadingPolls=0, missingPolls=0, conditionMet=met)
        if missing:
            s.update(webChildren=[1, 0], editableNodes=0, buttonNodes=0, textareaMatches=0)
            result.update(missingPolls=1, firstMissing=copy.deepcopy(s), lastMissing=copy.deepcopy(s))
        return result
    for i, c in enumerate(r['cycles'], 1):
        c['startMs'] = now
        c['ready'] = snap(c['ready'], now+100)
        c['observations'] = {'ready': observation(c['ready'])}
        # Preserve a complete per-predecessor missing subtree observation, not just target.
        if i == 2:
            c['observations']['ready'] = observation(c['ready'], missing=True)
        if i < 12:
            duration = 9000 if arm == 'dwell9000' else 0
            c['dwell'] = dict(requestedMs=duration, startMs=now+110, endMs=now+110+duration,
                              actualMs=duration, pollsBefore=1, pollsAfter=1)
            end = c['dwell']['endMs'] + 100
        else:
            c['beforeAction'] = snap(c['ready'], now+120)
            c['observations']['beforeAction'] = observation(c['beforeAction'], elapsed=10 if passed else 35000,
                                                            met=passed, missing=not passed)
            if passed:
                c['actionAccepted'] = True
                c['afterAction'] = snap(c['ready'], now+140)
                c['afterAction']['dom'].update(active='composer', hasFocus=True, composerFocusin=1, trace=1)
                c['afterAction']['native']['viewFocus'] = True
                c['observations']['afterAction'] = observation(c['afterAction'], deadline=8000)
                end = now+250
            else:
                c.update(failurePhase='target_readiness', errorType='AssertionError')
                c.pop('afterAction', None)
                end = now+35220
        c.update(endMs=end, elapsedMs=end-now, pollCount=sum(o['polls'] for o in c['observations'].values()))
        now = end+50
        if i == 11:
            r['boundary'].update(startElapsedRealtimeMs=now, actualDelayMs=2000,
                                 before=copy.deepcopy(r['boundary']['after']))
            now += 2000
    return r


def journal(r, passed=None):
    passed = r['targetStatus'] == 'passed' if passed is None else passed
    klass, method = A.SELECTOR.split('#')
    header = f'INSTRUMENTATION_STATUS: class={klass}\nINSTRUMENTATION_STATUS: test={method}\nINSTRUMENTATION_STATUS: numtests=1\n'
    return (header + 'INSTRUMENTATION_STATUS_CODE: 1\n' +
            f'INSTRUMENTATION_STATUS: {A.KEY}=' + json.dumps(r) + '\nINSTRUMENTATION_STATUS_CODE: 2\n' +
            header + ('INSTRUMENTATION_STATUS_CODE: 0\n' if passed else 'INSTRUMENTATION_STATUS_CODE: -2\nFAILURES!!!\n') +
            'INSTRUMENTATION_CODE: -1\n')


def runner_receipt(arm='immediate', passed=True):
    raw = journal(fixture(arm, passed))
    replay = A.audit(raw, arm)
    apks = [dict(package=p, bytes=10+i, sha256=str(i+1)*64) for i, p in enumerate((A.PACKAGE, A.PACKAGE+'.test'))]
    result = dict(source=SOURCE, arm=arm, rawSHA256=hashlib.sha256(raw.encode()).hexdigest(), exitCode=0,
                  runnerErrors=[], priorSettingsCaptured=True, methodAuditValid=True,
                  environment=dict(sdk='35', fingerprint='fixed-synthetic-emulator',
                      webview='Current WebView package (name, version): (com.android.webview, 124.0.6367.219)'),
                  apks=apks, cleanup=dict(verified=True, processesStopped=True, errors=[], settingsRestored={
                      k: dict(attempted=True, verified=True) for k in R.SETTINGS}), **replay)
    result['build'] = dict(schema=1, source=SOURCE, runId='123', runAttempt='1', apks=copy.deepcopy(apks))
    return result, raw


class DwellReceipts(unittest.TestCase):
    def reject(self, r, arm=None):
        out = A.audit(journal(r), arm or r['arm'])
        self.assertFalse(out['valid'], out)
        self.assertFalse(out['contrastEligible'])

    def test_both_arms_and_target_failure(self):
        for arm in A.ARMS:
            for passed in (True, False):
                out = A.audit(journal(fixture(arm, passed)), arm)
                self.assertTrue(out['valid'], out['errors'])
                self.assertTrue(out['contrastEligible'])
                self.assertIs(out['targetPassed'], passed)
                self.assertEqual(out['observed'], {A.SELECTOR: 'passed' if passed else 'failed'})

    def test_missing_predecessor_observation_is_retained(self):
        r = fixture()
        self.assertEqual(1, r['cycles'][1]['observations']['ready']['missingPolls'])
        self.assertTrue(A.audit(journal(r), 'immediate')['valid'])
        r['cycles'][1]['observations']['ready'].pop('firstMissing')
        self.reject(r)

    def test_wait_is_not_target_recovery(self):
        r = fixture(passed=False)
        r['cycles'][-1]['dwell'] = copy.deepcopy(r['cycles'][0]['dwell'])
        self.reject(r)

    def test_arm_scope_and_boolean_types(self):
        for key, value in [('schema', True), ('scope', 'old'), ('arm', 'warm'), ('targetObservationComplete', 1)]:
            r = fixture(); r[key] = value; self.reject(r, 'immediate')
        self.reject(fixture(), 'dwell9000')

    def test_wrong_or_short_dwell(self):
        for key, value in [('requestedMs', 0), ('actualMs', 8999), ('endMs', 1), ('pollsAfter', 2), ('pollsBefore', True)]:
            r = fixture('dwell9000'); r['cycles'][0]['dwell'][key] = value; self.reject(r)

    def test_additional_or_unaccounted_poll(self):
        for key in ('pollCount',):
            r = fixture(); r['cycles'][0][key] += 1; self.reject(r)
        for key in ('polls', 'completedPolls'):
            r = fixture(); r['cycles'][0]['observations']['ready'][key] += 1; self.reject(r)

    def test_missing_poll_and_missing_controls_not_conflated(self):
        for mutation in ('unrecorded', 'controls', 'order', 'count'):
            r = fixture(); o = r['cycles'][1]['observations']['ready']
            if mutation == 'unrecorded': o['missingPolls'] = 0
            if mutation == 'controls': o['firstMissing']['editableNodes'] = 1
            if mutation == 'order': o['firstMissing']['elapsedRealtimeMs'] += 1
            if mutation == 'count': o['missingPolls'] = True
            self.reject(r)

    def test_predecessor_failure_not_eligible(self):
        r = fixture(); r['cycles'][4]['status'] = 'failed'; self.reject(r)
        r = fixture(); r['predecessorsAllPassed'] = False; self.reject(r)

    def test_incomplete_loading_target_cannot_be_eligible(self):
        for field, value in [('complete', False), ('truncated', True), ('nativeWindowMatched', False), ('nodes', 257)]:
            r = fixture(passed=False); r['cycles'][-1]['beforeAction'][field] = value; self.reject(r)
        r = fixture(passed=False); r['cycles'][-1]['beforeAction']['dom'] = dict(ready=False, status='loading'); self.reject(r)

    def test_cycle_order_saved_state_and_process_lifetime(self):
        for key, value in [('savedStateNull', False), ('pid', 10), ('exitAfterClose', True), ('processToken', 'd'*36)]:
            r = fixture(); r['cycles'][2]['identity'][key] = value; self.reject(r)
        r = fixture(); r['cycles'][2]['identity']['instance'] = r['cycles'][1]['identity']['instance']; self.reject(r)
        r = fixture(); r['cycles'].reverse(); self.reject(r)

    def test_reader_and_settings_change(self):
        for key in ('pid', 'generation'):
            r = fixture(); r['readerAfter'][key] += 1; self.reject(r)
        r = fixture(); r['settingsUnchanged'] = False; self.reject(r)

    def test_cleanup_unknown_and_duplicate_ack(self):
        for key in ('callbacksRemoved', 'receiverRemoved', 'viewDetached', 'webDestroyed', 'superDestroyed'):
            r = fixture(); r['cycles'][2]['cleanup'][key] = False; self.reject(r)
        for value in (0, 2, True):
            r = fixture(); r['cycles'][2]['cleanup']['ackCount'] = value; self.reject(r)

    def test_boundary_must_be_unchanged_and_after_close(self):
        for key, value in [('polls', 19), ('actualDelayMs', 1999), ('startElapsedRealtimeMs', 0)]:
            r = fixture(); r['boundary'][key] = value; self.reject(r)
        r = fixture(); r['boundary']['before']['binderAlive'] = False; self.reject(r)

    def test_target_original_result_and_no_extra_action(self):
        r = fixture(); r['cycles'][-1]['afterAction']['dom']['composerFocusin'] = 2; self.reject(r)
        r = fixture(); r['actionAttempts'] = 2; r['cycles'][-1]['actionAttempts'] = 2; self.reject(r)
        r = fixture(passed=False); r['originalFailureRetained'] = False; self.reject(r)
        for passed in (True, False):
            r = fixture(passed=passed)
            self.assertFalse(A.audit(journal(r, not passed), r['arm'])['valid'])

    def test_first_unique_click_and_no_shortened_readiness(self):
        r = fixture(); r['cycles'][-1]['beforeAction']['textareaMatches'] = 2; self.reject(r)
        r = fixture(passed=False); o = r['cycles'][-1]['observations']['beforeAction']; o['timeoutMs'] = 1000; self.reject(r)
        r = fixture(passed=False); r['cycles'][-1]['failurePhase'] = 'cycle_12_host_ready'; self.reject(r)

    def test_provider_fixture_and_sample_types(self):
        for key, value in [('providerVersion', '161.0.8199.0'), ('fixtureSha256', '0'*64), ('windowId', True),
                           ('textareaMatches', True), ('webChildren', [0]), ('durationMs', 1000)]:
            r = fixture(); r['cycles'][0]['ready'][key] = value; self.reject(r)
        r = fixture(); r['cycles'][0]['ready']['dom']['hasFocus'] = 0; self.reject(r)

    def test_missing_phase_and_coverage(self):
        r = fixture(); r['cycles'][0].pop('observations'); self.reject(r)
        r = fixture(); r['cycles'][-1]['observations'].pop('beforeAction'); self.reject(r)
        r = fixture(); r['cycles'][-1]['observations']['afterAction']['conditionMet'] = False; self.reject(r)

    def test_receipt_missing_duplicate_and_wrong_json(self):
        raw = journal(fixture())
        line = next(s for s in raw.splitlines(True) if s.startswith('INSTRUMENTATION_STATUS: '+A.KEY+'='))
        for bad in ('', raw.replace(line, ''), raw.replace(line, line+line),
                    raw.replace('"schema": 1', '"schema": 1, "schema": 1'),
                    raw.replace('"schema": 1', '"schema": NaN'), raw.replace(line, line[:-3]+'\n')):
            self.assertFalse(A.audit(bad, 'immediate')['valid'])

    def test_framing_active_method_code_and_terminal(self):
        raw = journal(fixture())
        line = next(s for s in raw.splitlines(True) if s.startswith('INSTRUMENTATION_STATUS: '+A.KEY+'='))
        block = line+'INSTRUMENTATION_STATUS_CODE: 2\n'
        without = raw.replace(block, '')
        for bad in (block+without, without+block, raw.replace('CODE: 2', 'CODE: 3'),
                    raw.replace('CODE: 2\n', ''), raw.replace('INSTRUMENTATION_CODE: -1\n', ''),
                    raw.replace(A.SELECTOR.split('#')[0], 'WrongClass'), raw+block, raw+raw):
            self.assertFalse(A.audit(bad, 'immediate')['valid'])

    def test_receipt_size_cap(self):
        r = fixture(); r['padding'] = 'x'*A.CAP
        self.assertFalse(A.audit(journal(r), 'immediate')['valid'])

    def test_runner_cross_arm_replay_preserves_failure(self):
        a, ar = runner_receipt(passed=False); b, br = runner_receipt('dwell9000')
        self.assertEqual(dict(comparisonEligible=True, immediateTargetPassed=False, dwellTargetPassed=True),
                         A.compare_receipts(a, ar, b, br, SOURCE))

    def test_runner_source_hash_apk_env_cleanup_fail_closed(self):
        good, raw = runner_receipt()
        for key, value in [('source', 'b'*40), ('rawSHA256', '0'*64), ('arm', 'warm'), ('exitCode', 1),
                           ('targetPassed', False), ('methodAuditValid', False), ('priorSettingsCaptured', False)]:
            r = copy.deepcopy(good); r[key] = value
            with self.assertRaises(ValueError): A.audit_receipt(r, raw, 'immediate', SOURCE)
        for mutate in (lambda r: r['cleanup'].update(processesStopped=False),
                       lambda r: r['cleanup']['settingsRestored'].pop('accessibility_enabled'),
                       lambda r: r['environment'].update(sdk='36'),
                       lambda r: r['environment'].update(webview='unknown'),
                       lambda r: r['apks'][0].update(package='io.woowtech.agent'),
                       lambda r: r['record'].update(targetStatus='failed')):
            r = copy.deepcopy(good); mutate(r)
            with self.assertRaises(ValueError): A.audit_receipt(r, raw, 'immediate', SOURCE)

    def test_cross_arm_cannot_mix_artifacts_or_fingerprint(self):
        a, ar = runner_receipt(); good, br = runner_receipt('dwell9000')
        for mutate in (lambda b: b['apks'][0].update(sha256='8'*64),
                       lambda b: b['environment'].update(fingerprint='other')):
            b = copy.deepcopy(good); mutate(b)
            with self.assertRaises(ValueError): A.compare_receipts(a, ar, b, br, SOURCE)

    def test_build_manifest_bound_before_install(self):
        receipt, _ = runner_receipt()
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)/'host-dwell-build-source.json'
            path.write_text(json.dumps(receipt['build']))
            self.assertEqual(receipt['build'], R.verify_build(Path(directory), SOURCE, '123', '1', receipt['apks']))
            for key, value in [('source', 'b'*40), ('runId', '124'), ('runAttempt', '2'), ('schema', True)]:
                bad = copy.deepcopy(receipt['build']); bad[key] = value; path.write_text(json.dumps(bad))
                with self.assertRaises(ValueError): R.verify_build(Path(directory), SOURCE, '123', '1', receipt['apks'])

    def test_build_manifest_and_observed_status_cannot_be_relabelled(self):
        good, raw = runner_receipt(passed=False)
        for mutate in (lambda r: r['build'].update(runId='unknown'),
                       lambda r: r['build'].update(source='b'*40),
                       lambda r: r['build']['apks'][0].update(sha256='8'*64),
                       lambda r: r['observed'].update({A.SELECTOR: 'passed'}),
                       lambda r: r.update(problems=[])):
            r = copy.deepcopy(good); mutate(r)
            with self.assertRaises(ValueError): A.audit_receipt(r, raw, 'immediate', SOURCE)

    def test_cross_host_sample_not_accepted_as_current(self):
        r = fixture(); sample = r['cycles'][-1]['afterAction']
        sample['windowId'] += 1; sample['native']['windowId'] += 1
        self.reject(r)

    def test_source_contract_no_snapshot_sidechannel_or_history_edits(self):
        root = HERE.parent.parent
        source = (root/'app/src/androidTest/java/com/wangzan101/mika/woowbot/BotWebHostDwellDeviceTest.kt').read_text()
        self.assertNotIn('axQueryHistoryOptIn', source)
        self.assertNotIn('putExtra("operation", "snapshot")', source)
        self.assertEqual(1, source.count('.performAction(AccessibilityNodeInfo.ACTION_CLICK)'))
        dwell = source.split('if (index < 12) {', 1)[1].split('if (index == 12) {', 1)[0]
        self.assertNotIn('sample(', dwell)
        self.assertNotIn('automation.', dwell)
        self.assertIn('SystemClock.sleep(requested)', dwell)
        self.assertIn('Host(index, false, row)', source)
        self.assertIn('"beforeAction", 35_000', source)
        self.assertTrue(R.cleanup.__code__.co_filename.endswith('web-ax-query-history.py'))
        self.assertEqual(A.SELECTOR, R.SELECTOR)
        self.assertEqual(hashlib.sha256((root/'app/src/androidTest/assets/web-focus-control/reader-like-ime.html').read_bytes()).hexdigest(), A.FIXTURE_SHA)


if __name__ == '__main__':
    unittest.main(verbosity=2)

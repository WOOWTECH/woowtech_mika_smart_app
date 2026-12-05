import copy
import importlib.util
import json
import os
from pathlib import Path
import shlex
import subprocess
import tempfile
from types import SimpleNamespace
import unittest
from unittest import mock

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location('query_audit', HERE / 'web-ax-query-history-results.py')
audit = importlib.util.module_from_spec(spec)
spec.loader.exec_module(audit)


def sample(at, request=1, window=9, queried=False, focused=False, missing=False):
    tree = dict(startMs=at + 20, durationMs=20, windowId=window, rootPackageMatched=True,
                nativeWindowMatched=True, nodes=14 if not missing else 8, webNodes=2,
                webChildren=[1, 6 if not missing else 0], editableNodes=0 if missing else 2,
                buttonNodes=0 if missing else 2, textareaMatches=0 if missing else 1,
                complete=True, truncated=False)
    return dict(snapshot=dict(status='observed', requestNumber=request, sampleNumber=request,
                              requestAtMs=at, replyAtMs=at + 10, receivedAtMs=at + 20,
                              sampleAtMs=at, ageAtReceiveMs=20),
                axQueried=queried, ax=tree if queried else None, fixtureSha256='a' * 64,
                providerPackage='com.android.webview', providerVersion='124.0.6367.219', readerVisibleToHost=True,
                native=dict(attached=True, shown=True, windowFocus=True, viewFocus=focused,
                            width=320, height=520, windowId=window, imeKnown=True, imeVisible=False),
                dom=dict(ready=True, active='composer' if focused else 'BODY', hasFocus=focused,
                         composerEmpty=True, editorEmpty=True, events=0, trace=int(focused),
                         composerFocusin=int(focused), focusout=0, submitCount=0, buttonCount=0))


def record(arm='traverse', passed=True):
    identity = dict(pid=30, processToken='1' * 36, savedStateNull=True, exitAfterClose=False,
                    distinctFromInstrumentationAndReader=True)
    reader = dict(pid=20, processToken='2' * 36, serviceToken='3' * 36, generation=1, connected=True, readerProcess=True)
    cycles = []
    for index in range(1, 13):
        at, window = index * 20_000, 7 + index * 2
        c = dict(index=index, role='predecessor' if index < 12 else 'target', status='passed',
                 manualConnections=0, actionAttempts=0, identity=dict(identity, instance=f'{index:036x}'),
                 ready=sample(at, window=window), cleanup=dict(status='passed', ackCount=1,
                    identityMatched=True, callbacksRemoved=True, receiverRemoved=True, viewDetached=True,
                    webDestroyed=True, superDestroyed=True))
        if index < 12:
            start = at + 50
            c['sampling'] = dict(startMs=start, elapsedMs=9000, verified=True, slots=[
                dict(index=number, offsetMs=offset, actualStartMs=offset, actualEndMs=offset + 40,
                     sample=sample(start + offset, number + 2, window, queried=arm == 'traverse'))
                for number, offset in enumerate((0, 3000, 6000))])
        elif passed:
            c.update(actionAttempts=1, actionAccepted=True, beforeAction=sample(at + 500, 2, window, True),
                     afterAction=sample(at + 800, 3, window, True, focused=True))
        else:
            c.update(status='failed', failurePhase='target_readiness', errorType='AssertionError',
                     beforeAction=sample(at + 35_000, 2, window, True, missing=True))
        cycles.append(c)
    alive = dict(pid=30, processToken='1' * 36, binderAlive=True, deathCount=0, deathAtElapsedRealtimeMs=-1)
    r = dict(schema=1, arm=arm, status='passed' if passed else 'failed', targetStatus='passed' if passed else 'failed',
             scope='explicit_predecessor_ax_traversal_not_all_system_queries', schedule=copy.deepcopy(audit.SCHEDULE),
             fixtureSha256='a'*64, settingsSha256='b'*64, instrumentationPid=10,
             readerBefore=reader, readerAfter=copy.deepcopy(reader), manualConnections=0,
             actionAttempts=1 if passed else 0, actionAccepted=True if passed else None, originalFailureRetained=not passed,
             explicitPredecessorTraversals=33 if arm == 'traverse' else 0, targetTraversals=2,
             cycles=cycles, boundary=dict(verified=True, quietDelayMs=2000, polls=20, actualDelayMs=2000, startElapsedRealtimeMs=230000,
                 before=copy.deepcopy(alive), after=copy.deepcopy(alive)), errorTypes=[] if passed else ['AssertionError'])
    for key in ('contrastEligible', 'predecessorsAllPassed', 'allCycleCleanupPassed', 'sameReaderLifetime',
                'processBoundaryVerified', 'settingsUnchanged', 'replyCountsVerified', 'watcherCleanup',
                'methodCleanup', 'targetProcessAliveAfterCleanup', 'measurementValid', 'targetObservationValid'):
        r[key] = True
    return r


def framed(r, payload=None):
    cls, method = audit.SELECTOR.split('#')
    fields = f'INSTRUMENTATION_STATUS: class={cls}\nINSTRUMENTATION_STATUS: test={method}\nINSTRUMENTATION_STATUS: numtests=1\n'
    diagnostic = 'INSTRUMENTATION_STATUS: ' + audit.KEY + '=' + (payload if payload is not None else json.dumps(r)) + '\n'
    return (fields + 'INSTRUMENTATION_STATUS_CODE: 1\n' + diagnostic + 'INSTRUMENTATION_STATUS_CODE: 2\n' + fields +
            'INSTRUMENTATION_STATUS_CODE: ' + ('0' if r['status'] == 'passed' else '-2') + '\nINSTRUMENTATION_CODE: -1\n')


class QueryHistoryAudit(unittest.TestCase):
    def accepted(self, r):
        result = audit.audit(framed(r), r['arm'])
        self.assertTrue(result['valid'], result['errors'])
        self.assertTrue(result['contrastEligible'])
        self.assertEqual(r['targetStatus'] == 'passed', result['targetPassed'])

    def reject(self, change, arm='traverse'):
        r = record(arm)
        change(r)
        result = audit.audit(framed(r), arm)
        self.assertFalse(result['valid'], result)
        self.assertFalse(result['contrastEligible'])

    def test_both_arms_pass_and_original_readiness_failure_remains_failed(self):
        for arm in ('traverse', 'no_query'):
            self.accepted(record(arm))
            r = record(arm, False)
            self.accepted(r)
            self.assertEqual('failed', audit.audit(framed(r), arm)['observed'][audit.SELECTOR])

    def test_refused_action_and_dom_focus_failure_remain_failures(self):
        for phase in ('target_action_click', 'target_dom_focus'):
            r = record(passed=False)
            r.update(actionAttempts=1, actionAccepted=phase == 'target_dom_focus')
            c = r['cycles'][-1]
            c.update(actionAttempts=1, actionAccepted=r['actionAccepted'], failurePhase=phase,
                     beforeAction=sample(240500, 2, 31, True))
            if phase == 'target_dom_focus':
                c['afterAction'] = sample(248500, 3, 31, True)
            self.accepted(r)

    def test_receipt_missing_duplicate_or_outside_method(self):
        raw = framed(record()); line = next(x for x in raw.splitlines(True) if audit.KEY + '=' in x)
        for bad in (raw.replace(line, ''), raw.replace(line, line + line), line + raw,
                    raw + line + 'INSTRUMENTATION_STATUS_CODE: 2\n', raw.replace(line, '') + line):
            with self.subTest(): self.assertFalse(audit.audit(bad, 'traverse')['valid'])

    def test_exact_method_status2_and_terminal_required(self):
        raw = framed(record())
        cases = (raw.replace('BotWebAxQueryHistoryDeviceTest', 'BotWebProcessLifetimeDeviceTest'),
                 raw.replace('INSTRUMENTATION_STATUS_CODE: 2', 'INSTRUMENTATION_STATUS_CODE: 0', 1),
                 raw.replace('INSTRUMENTATION_CODE: -1\n', ''),
                 raw.replace('INSTRUMENTATION_STATUS_CODE: 2\n', '', 1),
                 raw.replace('INSTRUMENTATION_STATUS_CODE: 0', 'INSTRUMENTATION_STATUS_CODE: -3'))
        for bad in cases:
            with self.subTest(): self.assertFalse(audit.audit(bad, 'traverse')['valid'])

    def test_duplicate_malformed_nonfinite_or_oversized_json(self):
        for payload in ('{"schema":1,"schema":1}', '{', '{"n":NaN}', ' ' * (audit.CAP + 1)):
            self.assertFalse(audit.audit(framed(record(), payload), 'traverse')['valid'])

    def test_cleanup_and_observation_unknown_cannot_be_eligible(self):
        for key in ('measurementValid', 'targetObservationValid', 'replyCountsVerified', 'methodCleanup'):
            self.reject(lambda r, k=key: r.__setitem__(k, False))
        self.reject(lambda r: r['cycles'][4]['cleanup'].__setitem__('webDestroyed', False))
        self.reject(lambda r: r['cycles'][4]['cleanup'].__setitem__('ackCount', 2))
        self.reject(lambda r: r['cycles'][0].pop('cleanup'))

    def test_identity_settings_fixture_provider_and_saved_state(self):
        self.reject(lambda r: r['readerAfter'].__setitem__('generation', 2))
        self.reject(lambda r: r['cycles'][1]['identity'].__setitem__('pid', 31))
        self.reject(lambda r: r['cycles'][1]['identity'].__setitem__('savedStateNull', False))
        self.reject(lambda r: r['cycles'][1]['identity'].__setitem__('instance', r['cycles'][0]['identity']['instance']))
        self.reject(lambda r: r['cycles'][0]['ready'].__setitem__('fixtureSha256', 'c'*64))
        self.reject(lambda r: r['cycles'][0]['ready'].__setitem__('providerVersion', '161.0.8199.0'))
        self.reject(lambda r: r.__setitem__('settingsUnchanged', False))

    def test_no_query_arm_cannot_claim_or_perform_predecessor_query(self):
        self.reject(lambda r: r.__setitem__('explicitPredecessorTraversals', 1), 'no_query')
        self.reject(lambda r: r['cycles'][0]['sampling']['slots'][0]['sample'].__setitem__('axQueried', True), 'no_query')
        self.reject(lambda r: r['cycles'][0]['sampling']['slots'][0]['sample'].__setitem__('ax', {}), 'no_query')
        self.reject(lambda r: r['cycles'][0]['ready'].__setitem__('axQueried', True))

    def test_traverse_missing_truncated_or_wrong_window_tree(self):
        self.reject(lambda r: r['cycles'][0]['sampling']['slots'].pop())
        for key, value in (('complete', False), ('truncated', True), ('windowId', 999), ('nodes', 257), ('webChildren', [])):
            self.reject(lambda r, k=key, v=value: r['cycles'][0]['sampling']['slots'][0]['sample']['ax'].__setitem__(k, v))

    def test_fixed_schedule_not_catchup_or_unbounded(self):
        for key, value in (('offsetMs', 100), ('actualStartMs', 501), ('actualEndMs', 2600), ('index', 1)):
            self.reject(lambda r, k=key, v=value: r['cycles'][0]['sampling']['slots'][0].__setitem__(k, v))
        self.reject(lambda r: r['cycles'][0]['sampling'].__setitem__('elapsedMs', 9501))
        self.reject(lambda r: r['cycles'][0]['sampling']['slots'].reverse())
        self.reject(lambda r: r['boundary'].__setitem__('actualDelayMs', 2501))
        self.reject(lambda r: r['boundary'].__setitem__('startElapsedRealtimeMs', 100))

    def test_snapshot_freshness_sequence_and_clock_binding(self):
        for key, value in (('requestNumber', 1), ('sampleNumber', 0), ('ageAtReceiveMs', 751),
                           ('replyAtMs', 22200), ('receivedAtMs', 999999), ('requestAtMs', 1)):
            self.reject(lambda r, k=key, v=value: r['cycles'][0]['sampling']['slots'][0]['sample']['snapshot'].__setitem__(k, v))
        self.reject(lambda r: r['cycles'][0]['ready']['snapshot'].__setitem__('status', 'loading'))

    def test_boolean_counter_confusion_is_rejected(self):
        for path, value in ((('actionAttempts',), True), (('manualConnections',), False), (('contrastEligible',), 1)):
            self.reject(lambda r, p=path, v=value: r.__setitem__(p[0], v))
        self.reject(lambda r: r['cycles'][0]['ready']['dom'].__setitem__('events', False))
        self.reject(lambda r: r['cycles'][0]['ready']['native'].__setitem__('imeVisible', 0))

    def test_target_pass_requires_unique_original_click_and_focus(self):
        self.reject(lambda r: r.__setitem__('actionAttempts', 2))
        self.reject(lambda r: r.__setitem__('actionAccepted', False))
        self.reject(lambda r: r['cycles'][-1]['beforeAction']['ax'].__setitem__('textareaMatches', 2))
        self.reject(lambda r: r['cycles'][-1]['afterAction']['dom'].__setitem__('composerFocusin', 0))
        self.reject(lambda r: r['cycles'][-1]['afterAction']['dom'].__setitem__('submitCount', 1))
        self.reject(lambda r: r.__setitem__('originalFailureRetained', True))

    def test_unknown_target_cannot_be_a_valid_missing_subtree(self):
        r = record(passed=False)
        r['cycles'][-1]['beforeAction']['ax']['complete'] = False
        self.assertFalse(audit.audit(framed(r), 'traverse')['valid'])

    def test_host_protocol_scope_and_no_visible_dynamic_clock(self):
        root = HERE.parents[1]
        src = root / 'app/src/androidTest/java/com/wangzan101/mika/woowbot'
        host = (src / 'ReaderLikeWebViewControlActivity.java').read_text()
        method = host[host.index('private void replySnapshot('):host.index('private Bundle processIdentity(')]
        for guard in ('instance.equals', 'lastSnapshotRequest + 1', 'deadline <= now', 'deadline - now > 1500', 'request > 1024'):
            self.assertIn(guard, method)
        self.assertNotIn('evaluateJavascript', method)
        self.assertNotIn('AccessibilityNodeInfo', method)
        self.assertNotIn('setText', method)
        self.assertIn('getSentFromUid()', host[:host.index('replySnapshot(intent);')])
        visible = host[host.index('JSONObject observation ='):host.index('String text = PROBE + observation;')]
        self.assertNotIn('sampleNumber', visible)
        self.assertNotIn('observationAt', visible)
        test = (src / 'BotWebAxQueryHistoryDeviceTest.kt').read_text()
        self.assertEqual(1, test.count('automation.rootInActiveWindow'))
        self.assertLess(test.index('if (!queryAx)'), test.index('automation.rootInActiveWindow'))
        self.assertEqual(1, test.count('.performAction('))
        self.assertNotIn('forceStop', test)
        self.assertNotIn('"reset"', test)

    def runner_fixture(self, arm='traverse', provider='124.0.6367.219', passed=True, fault=None):
        spec = importlib.util.spec_from_file_location('query_runner', HERE / 'web-ax-query-history.py')
        runner = importlib.util.module_from_spec(spec); spec.loader.exec_module(runner)
        calls = []
        settings = {'enabled_accessibility_services': 'synthetic.reader/.Reader:synthetic.other/.Reader',
                    'accessibility_enabled': 'null'}
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp); apks = base / 'apks'; apks.mkdir()
            (apks / 'app-debug.apk').write_bytes(b'fake app, never installed')
            (apks / 'app-debug-androidTest.apk').write_bytes(b'fake test, never installed')
            aapt = base / 'android/build-tools/36/aapt'; aapt.parent.mkdir(parents=True); aapt.touch()
            def output(cmd, **kwargs):
                if cmd[:2] == ['git', 'rev-parse']: return 'c'*40 + '\n'
                if cmd[1:3] == ['dump', 'badging']:
                    package = runner.PACKAGE + ('.test' if cmd[-1].endswith('-androidTest.apk') else '')
                    return f"package: name='{package}'\n"
                raise AssertionError(cmd)
            def run(cmd, **kwargs):
                calls.append(cmd)
                self.assertEqual(cmd[:3], ['adb', '-s', 'emulator-5554'])
                tail = cmd[3:]
                if tail == ['shell', 'getprop', 'ro.kernel.qemu']: text = '1\n'
                elif tail == ['shell', 'getprop', 'ro.build.version.sdk']: text = '35\n'
                elif tail == ['shell', 'getprop', 'ro.build.fingerprint']: text = 'synthetic-fingerprint'
                elif tail == ['shell', 'dumpsys', 'webviewupdate']:
                    text = f'Current WebView package (name, version): (com.android.webview, {provider})'
                elif tail == ['shell', 'pm', 'list', 'instrumentation']:
                    text = f'instrumentation:{runner.PACKAGE}.test/androidx.test.runner.AndroidJUnitRunner (target={runner.PACKAGE})'
                elif tail[:3] == ['shell', 'am', 'instrument']:
                    settings.update(enabled_accessibility_services='synthetic.test/.Reader', accessibility_enabled='1')
                    if fault == 'timeout':
                        raise subprocess.TimeoutExpired(cmd, 900, output=b'partial method raw\n', stderr=b'bounded timeout\n')
                    text = framed(record(arm, passed))
                elif tail[:4] == ['shell', 'settings', 'get', 'secure']: text = settings[tail[4]] + '\n'
                elif len(tail) == 2 and tail[0] == 'shell' and tail[1].startswith('settings '):
                    parts = shlex.split(tail[1]); key = parts[3]
                    if fault == 'restore' and key == 'enabled_accessibility_services':
                        raise subprocess.CalledProcessError(1, cmd)
                    settings[key] = 'null' if parts[1] == 'delete' else parts[4]
                    text = ''
                elif tail[:3] == ['shell', 'am', 'force-stop']: text = ''
                elif tail == ['shell', 'ps', '-A', '-o', 'NAME']:
                    text = 'NAME\ninit\n'
                    if fault == 'unknown_ps': text = ''
                    if fault == 'header_only_ps': text = 'NAME\n'
                    if fault == 'process_present': text += runner.PACKAGE + '.test:reader_like\n'
                    if fault == 'failed_ps':
                        kwargs['stdout'].write(text.encode())
                        kwargs['stderr'].write(b'synthetic ps failure')
                        raise subprocess.CalledProcessError(1, cmd)
                elif tail[:4] == ['shell', 'dumpsys', 'activity', 'processes']:
                    self.assertIn(tail[4], (runner.PACKAGE, runner.PACKAGE + '.test'))
                    text = runner.PROCESS_HEADER + '\n'
                    if fault in ('active', 'total_cap') or (fault == 'active_test' and tail[4].endswith('.test')):
                        text += '  Active instrumentation:\n    Instrumentation #0: synthetic\n'
                    if fault == 'total_cap': text += ' ' * 60000 + '\n'
                    text += '  mForceBackgroundCheck=false\n'
                    if fault == 'unknown_dump': text = 'Unknown command: instrumentation\n'
                    if fault == 'wrong_dump': text = 'ACTIVITY MANAGER INSTRUMENTATION\n'
                    if fault == 'partial_dump': text = runner.PROCESS_HEADER + '\n'
                    if fault == 'truncated_dump': text += 'x' * runner.STOP_STDOUT_LIMIT
                    if fault == 'failed_dump':
                        kwargs['stdout'].write(text.encode())
                        kwargs['stderr'].write(b'synthetic dump failure')
                        raise subprocess.CalledProcessError(2, cmd)
                    if fault == 'timeout_dump':
                        kwargs['stdout'].write(runner.PROCESS_HEADER.encode())
                        raise subprocess.TimeoutExpired(cmd, kwargs['timeout'])
                    if fault == 'stderr_dump': kwargs['stderr'].write(b'Permission Denial: synthetic')
                    if fault == 'bad_encoding': kwargs['stdout'].write(b'\xff')
                    if fault == 'large_stderr': kwargs['stderr'].write(b'x' * (runner.STOP_STDERR_LIMIT + 1))
                elif tail[:1] == ['install']: text = 'Success'
                else: raise AssertionError(cmd)
                if 'stdout' in kwargs:
                    kwargs['stdout'].write(text.encode())
                return SimpleNamespace(returncode=0, stdout=text, stderr='')
            cwd = os.getcwd()
            try:
                os.chdir(base)
                with mock.patch.dict(os.environ, {'GITHUB_ACTIONS': 'true', 'GITHUB_SHA': 'c'*40, 'ANDROID_HOME': str(base/'android')}), \
                     mock.patch.object(runner.sys, 'argv', ['runner', str(apks), arm]), \
                     mock.patch.object(runner.subprocess, 'check_output', output), \
                     mock.patch.object(runner.subprocess, 'run', run), \
                     mock.patch.object(runner.time, 'sleep'), mock.patch('builtins.print'), \
                     mock.patch.object(runner.auditor, 'audit', side_effect=RuntimeError('synthetic audit error') if fault == 'audit' else None,
                                       wraps=None if fault == 'audit' else runner.auditor.audit):
                    if provider != '124.0.6367.219' or not passed or fault:
                        with self.assertRaises(ValueError): runner.main()
                    else: runner.main()
                path = base / (runner.PREFIX + 'receipt.json')
                receipt = json.loads(path.read_text()) if path.exists() else None
                if receipt:
                    raw = (base / (runner.PREFIX + 'instrument.txt')).read_text()
                    self.assertEqual(runner.hashlib.sha256(raw.encode()).hexdigest(), receipt['rawSHA256'])
                    if fault == 'timeout': self.assertEqual('partial method raw\nbounded timeout\n', raw)
            finally:
                os.chdir(cwd)
        return calls, receipt

    def test_runner_exact_selector_each_arm_one_call_and_original_failure(self):
        for arm in ('traverse', 'no_query'):
            calls, receipt = self.runner_fixture(arm)
            instrument = [c for c in calls if c[3:6] == ['shell', 'am', 'instrument']]
            self.assertEqual(1, len(instrument))
            command = instrument[0]
            self.assertIn(audit.SELECTOR, command)
            self.assertIn('enableWebViewAxQueryHistory', command)
            self.assertEqual(arm, command[command.index('axQueryHistoryArm') + 1])
            self.assertNotIn('enableWebViewProcessLifetime', command)
            self.assertTrue(receipt['targetPassed'])
            self.assertTrue(receipt['cleanup']['verified'])
            self.assertTrue(receipt['priorSettingsCaptured'])
        calls, receipt = self.runner_fixture(passed=False)
        self.assertTrue(receipt['valid'] and receipt['contrastEligible'])
        self.assertFalse(receipt['targetPassed'])
        self.assertEqual('failed', receipt['observed'][audit.SELECTOR])
        self.assertEqual(1, sum(c[3:6] == ['shell', 'am', 'instrument'] for c in calls))

    def test_runner_timeout_and_auditor_error_still_stop_restore_and_retain_raw(self):
        for fault in ('timeout', 'audit'):
            calls, receipt = self.runner_fixture(fault=fault)
            self.assertFalse(receipt['valid'])
            self.assertFalse(receipt['contrastEligible'])
            self.assertTrue(receipt['cleanup']['verified'])
            self.assertEqual(['io.woowtech.agent.pocomediaqa', 'io.woowtech.agent.pocomediaqa.test'],
                             [c[-1] for c in calls if c[3:6] == ['shell', 'am', 'force-stop']])
            self.assertEqual(1, sum(c[3:6] == ['shell', 'am', 'instrument'] for c in calls))

    def test_runner_restores_exact_prior_value_and_null_independently(self):
        calls, receipt = self.runner_fixture()
        restores = [shlex.split(c[4]) for c in calls if len(c) == 5 and c[3] == 'shell' and c[4].startswith('settings ')]
        self.assertEqual([['settings', 'put', 'secure', 'enabled_accessibility_services',
                           'synthetic.reader/.Reader:synthetic.other/.Reader'],
                          ['settings', 'delete', 'secure', 'accessibility_enabled']], restores)
        calls, receipt = self.runner_fixture(fault='restore')
        self.assertFalse(receipt['valid'])
        self.assertFalse(receipt['cleanup']['verified'])
        self.assertFalse(receipt['cleanup']['settingsRestored']['enabled_accessibility_services']['verified'])
        self.assertTrue(receipt['cleanup']['settingsRestored']['accessibility_enabled']['verified'])
        self.assertEqual(2, sum(c[3:] == ['shell', 'settings', 'get', 'secure', 'enabled_accessibility_services'] for c in calls))

    def test_runner_unknown_or_active_process_evidence_cannot_claim_cleanup(self):
        for fault in ('unknown_ps', 'header_only_ps', 'active', 'active_test', 'process_present',
                      'unknown_dump', 'wrong_dump', 'partial_dump', 'failed_ps', 'failed_dump',
                      'timeout_dump', 'stderr_dump', 'bad_encoding', 'large_stderr', 'truncated_dump', 'total_cap'):
            calls, receipt = self.runner_fixture(fault=fault)
            self.assertFalse(receipt['valid'])
            self.assertFalse(receipt['contrastEligible'])
            self.assertFalse(receipt['cleanup']['processesStopped'])
            self.assertFalse(receipt['cleanup']['verified'])
            self.assertTrue(all(not x['attempted'] for x in receipt['cleanup']['settingsRestored'].values()))
            self.assertLessEqual(sum(c[3:] == ['shell', 'ps', '-A', '-o', 'NAME'] for c in calls), 5)

    def test_supported_process_dump_format_and_exact_process_boundaries(self):
        spec = importlib.util.spec_from_file_location('stop_format_runner', HERE / 'web-ax-query-history.py')
        runner = importlib.util.module_from_spec(spec); spec.loader.exec_module(runner)
        complete = runner.PROCESS_HEADER + '\n  mForceBackgroundCheck=false\n'
        dumps = {p: complete for p in (runner.PACKAGE, runner.PACKAGE + '.test')}
        self.assertTrue(runner.stopped('NAME\ninit\n', dumps))
        # Similar package prefixes are not the exact QA or its colon-suffixed process.
        for name in (runner.PACKAGE + 'other', runner.PACKAGE + '.testing', runner.PACKAGE + '.testx:reader'):
            self.assertTrue(runner.stopped('NAME\ninit\n' + name, dumps))
        for name in (runner.PACKAGE, runner.PACKAGE + ':sandboxed_process0', runner.PACKAGE + '.test',
                     runner.PACKAGE + '.test:reader_like', runner.PACKAGE + '.test:web_host'):
            self.assertFalse(runner.stopped('NAME\ninit\n' + name, dumps))
        for ps in ('', 'Unknown command: ps', 'NAME', 'NAME\nError', 'PID NAME\n1 init',
                   'NAME\ninit\nError: command failed', 'NAME\ninit\nbad\x00name'):
            with self.subTest(ps=ps), self.assertRaises(ValueError): runner.stopped(ps, dumps)
        for bad in ('', 'ACTIVITY MANAGER INSTRUMENTATION\n', runner.PROCESS_HEADER,
                    complete + 'DUMP TIMEOUT', complete + 'Unknown command: processes',
                    runner.PROCESS_HEADER + '\nException occurred while dumping\n  mForceBackgroundCheck=false',
                    complete + complete, complete.replace('false', 'unknown')):
            with self.subTest(dump=bad), self.assertRaises(ValueError):
                runner.stopped('NAME\ninit', {**dumps, runner.PACKAGE: bad})
        for missing in (runner.PACKAGE, runner.PACKAGE + '.test'):
            with self.assertRaises(ValueError):
                runner.stopped('NAME\ninit', {k: v for k, v in dumps.items() if k != missing})
        self.assertFalse(runner.stopped('NAME\ninit', {**dumps, runner.PACKAGE + '.test':
            complete.replace('  mForce', '  Active instrumentation:\n    Instrumentation #0: synthetic\n  mForce')}))

    def test_stop_queries_are_package_filtered_and_raw_is_bounded(self):
        calls, receipt = self.runner_fixture()
        records = receipt['cleanup']['stopObservations']['records']
        self.assertEqual(5, len(records))  # two stop commands plus ps and both package dumps
        self.assertEqual([['shell', 'dumpsys', 'activity', 'processes', package]
                          for package in ('io.woowtech.agent.pocomediaqa', 'io.woowtech.agent.pocomediaqa.test')],
                         [c[3:] for c in calls if c[3:6] == ['shell', 'dumpsys', 'activity']])
        for r in records:
            self.assertEqual(0, r['exitCode'])
            self.assertFalse(r['timedOut'] or r['truncated'])
            self.assertIsNone(r['errorType'])
            self.assertGreaterEqual(r['durationMs'], 0)
            self.assertNotIn('settings', r['command'])
        self.assertEqual('NAME\ninit\n', records[2]['stdout'])
        self.assertTrue(records[3]['stdout'].endswith('mForceBackgroundCheck=false\n'))
        self.assertNotIn('synthetic.reader/.Reader', json.dumps(receipt['cleanup']))

    def test_failed_stop_commands_retain_exit_timeout_and_raw_without_restoration(self):
        for fault, exit_code, timed_out in (('failed_ps', 1, False), ('failed_dump', 2, False),
                                           ('timeout_dump', None, True)):
            calls, receipt = self.runner_fixture(fault=fault)
            r = receipt['cleanup']['stopObservations']['records'][-1]
            self.assertEqual(exit_code, r['exitCode'])
            self.assertEqual(timed_out, r['timedOut'])
            self.assertTrue(r['stdout'])
            self.assertEqual('TimeoutExpired' if timed_out else 'CalledProcessError', r['errorType'])
            if not timed_out: self.assertIn('synthetic', r['stderr'])
            self.assertTrue(receipt['methodAuditValid'] and receipt['targetPassed'])
            self.assertFalse(receipt['valid'] or receipt['contrastEligible'])
            self.assertFalse(any(c[3] == 'shell' and c[4].startswith('settings ') for c in calls))

    def test_stop_raw_stream_and_total_caps_fail_closed(self):
        for fault in ('truncated_dump', 'total_cap'):
            _, receipt = self.runner_fixture(fault=fault)
            obs = receipt['cleanup']['stopObservations']
            self.assertLessEqual(obs['retainedBytes'], obs['totalLimitBytes'])
            self.assertTrue(any(r['truncated'] for r in obs['records']))
            self.assertLessEqual(len(obs['records']), 17)
            for r in obs['records']:
                self.assertLessEqual(len(r['stdout'].encode()), obs['stdoutLimitBytes'])
                self.assertLessEqual(len(r['stderr'].encode()), obs['stderrLimitBytes'])
            self.assertFalse(receipt['cleanup']['processesStopped'])
            self.assertFalse(receipt['cleanup']['verified'])
            self.assertTrue(all(not x['attempted'] for x in receipt['cleanup']['settingsRestored'].values()))

    def test_unknown_output_is_retained_instead_of_being_reported_as_absence(self):
        for fault, expected in (('unknown_dump', 'Unknown command: instrumentation\n'),
                                ('partial_dump', 'ACTIVITY MANAGER RUNNING PROCESSES (dumpsys activity processes)\n'),
                                ('unknown_ps', '')):
            _, receipt = self.runner_fixture(fault=fault)
            records = receipt['cleanup']['stopObservations']['records']
            observed = [r for r in records if r['step'] == ('process-list' if fault == 'unknown_ps' else 'process-dump')]
            self.assertTrue(observed)
            self.assertEqual(expected, observed[0]['stdout'])
            self.assertEqual(0, observed[0]['exitCode'])  # A successful exit alone proves no absence.
            self.assertEqual([{'step': 'verify-stop', 'errorType': 'ValueError'}], receipt['cleanup']['errors'])
            self.assertTrue(receipt['targetPassed'])
            self.assertFalse(receipt['valid'] or receipt['contrastEligible'])

    def test_cleanup_deadline_limits_commands_and_prevents_unconfirmed_restore(self):
        spec = importlib.util.spec_from_file_location('deadline_runner', HERE / 'web-ax-query-history.py')
        runner = importlib.util.module_from_spec(spec); spec.loader.exec_module(runner)
        clock = [0.0]
        calls = []
        def run(*args, **kwargs):
            calls.append((args, kwargs['timeout']))
            self.assertGreater(kwargs['timeout'], 0)
            self.assertLessEqual(kwargs['timeout'], min(8, 45 - clock[0]))
            clock[0] += kwargs['timeout']
            if args[1:3] == ('am', 'force-stop'):
                return SimpleNamespace(returncode=0)
            text = 'NAME\ninit\n' if args[1] == 'ps' else (runner.PROCESS_HEADER +
                '\n  Active instrumentation:\n  mForceBackgroundCheck=false\n')
            kwargs['stdout'].write(text.encode())
            return SimpleNamespace(returncode=0)
        with mock.patch.object(runner.time, 'monotonic', side_effect=lambda: clock[0]), \
             mock.patch.object(runner.time, 'sleep', side_effect=lambda value: clock.__setitem__(0, clock[0] + value)):
            result = runner.cleanup(run, {key: 'null' for key in runner.SETTINGS})
        self.assertLessEqual(clock[0], 45)
        self.assertLessEqual(len(calls), 17)
        self.assertFalse(result['processesStopped'] or result['verified'])
        self.assertTrue(all(not x['attempted'] for x in result['settingsRestored'].values()))
        self.assertTrue(result['errors'])
        self.assertFalse(any('settings' in args for args, _ in calls))

    def test_runner_wrong_provider_refused_before_install(self):
        calls, receipt = self.runner_fixture(provider='161.0.8199.0')
        self.assertIsNone(receipt)
        self.assertFalse(any(c[3] == 'install' or c[3:6] == ['shell', 'am', 'instrument'] for c in calls))

    def test_runner_invalid_arm_or_non_ci_never_reaches_subprocess(self):
        spec = importlib.util.spec_from_file_location('query_runner_guard', HERE / 'web-ax-query-history.py')
        runner = importlib.util.module_from_spec(spec); spec.loader.exec_module(runner)
        for ci, arm in (('false', 'traverse'), ('true', 'warm'), ('true', 'reset'), ('true', '')):
            with mock.patch.dict(os.environ, {'GITHUB_ACTIONS': ci}), \
                 mock.patch.object(runner.sys, 'argv', ['runner', 'unused', arm]), \
                 mock.patch.object(runner.subprocess, 'run', side_effect=AssertionError('no subprocess')), \
                 mock.patch.object(runner.subprocess, 'check_output', side_effect=AssertionError('no subprocess')):
                with self.assertRaises(ValueError): runner.main()


if __name__ == '__main__':
    unittest.main()

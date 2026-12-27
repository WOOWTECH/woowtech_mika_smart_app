#!/usr/bin/env python3
"""GitHub Linux/KVM only: boot an AOSP emulator, install the woowtech debug app and its device tests, run the woowtechbot
device tests and keep the evidence (owner 2026-11-28: test on an emulator or on GitHub).

Usage: woowtechbot-device-test.py --api 36 --apks <dir with the app and androidTest APKs> --out <evidence dir>
Exit 0 only when every listed test ran and none failed; tests skipped by an assumption are reported, not passed.
"""
import argparse
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import time

TESTS = [
    'com.wangzan101.mika.woowbot.push.BotPushNotificationsTest',
    'com.wangzan101.mika.woowbot.push.BotPushControllerIsolationTest',
    'com.wangzan101.mika.woowbot.push.BotPushTapStoreTest',
    'com.wangzan101.mika.woowbot.BotNativeTapRecreationTest',
    'com.wangzan101.mika.woowbot.push.BotPushConnectionsDeviceTest',
    'com.wangzan101.mika.woowbot.BotResumeDeviceTest',
    'com.wangzan101.mika.woowbot.BotProfileIsolationTest',
    'com.wangzan101.mika.woowbot.BotNativeWorkspaceCallbackDeviceTest',
    'com.wangzan101.mika.woowbot.BotNativeWorkspaceMessageInvokeDeviceTest',
    'com.wangzan101.mika.woowbot.BotNativeWorkspaceDocumentStartDeviceTest',
    'com.wangzan101.mika.woowbot.BotNativeWorkspaceJsonWebViewDeviceTest',
    'com.wangzan101.mika.woowbot.BotNativeWorkspaceIngressJsonWebViewDeviceTest',
    'com.wangzan101.mika.woowbot.BotNativeWorkspaceSseWebViewDeviceTest',
    'com.wangzan101.mika.woowbot.BotNativeWorkspaceTransferWebViewDeviceTest',
    # Pinned unsigned HA revision2 bootstrap with an isolated synthetic message peer.
    'com.wangzan101.mika.woowbot.BotHaRevision2BootstrapWebViewDeviceTest',
    'com.wangzan101.mika.woowbot.BotDownloadsDeviceTest',
    'com.wangzan101.mika.woowbot.BotDownloadsEndToEndTest',
    'com.wangzan101.mika.woowbot.BotChineseUiDeviceTest',
    'com.wangzan101.mika.woowbot.BotParityFollowupsDeviceTest',
    # Owner 2026-11-29: a phone in landscape docks the inbox like woowtechbot's site (its screenshots need --shots).
    'com.wangzan101.mika.woowbot.BotPhoneLandscapeDeviceTest',
    # Owner 2026-11-29: the bot panel from the chat header, full screen in portrait and floating in landscape (also on the tablet).
    'com.wangzan101.mika.woowbot.BotPanelDeviceTest',
    # Owner 2026-11-29: the chat and settings pages like woowtechbot's site, dark and light (screenshots need --shots).
    'com.wangzan101.mika.woowbot.BotChatSettingsDeviceTest',
    'com.wangzan101.mika.woowbot.BotNativeStoreDeviceTest',
    'com.wangzan101.mika.woowbot.NativeServiceCancelDeviceTest',
    'com.wangzan101.mika.woowbot.NativeServiceListDeviceTest',
    # Owner 2026-12-25: a service that cannot open gets the woowtechbot-style error page (real WebView, synthetic websites).
    'com.wangzan101.mika.woowbot.BotServiceErrorPageDeviceTest',
    # Owner 2026-12-25: share from another app into BotShareInActivity (target picker, file copies, refusals); synthetic only.
    'com.wangzan101.mika.woowbot.BotShareInDeviceTest',
    'com.wangzan101.mika.ui.BotUiConversationDeviceTest',
    'com.wangzan101.mika.ui.PhoneSetupSheetDeviceTest',
]
# The download test page runs on this host; the emulator reaches it as 10.0.2.2 (a LAN address for the app).
FIXTURE_PORT = 8766
SERIAL = 'emulator-5554'
# am instrument -r status codes per test.
STATUS = {'0': 'passed', '-1': 'error', '-2': 'failed', '-3': 'ignored', '-4': 'skipped (assumption)'}
RECOVERY_CLASS = 'com.wangzan101.mika.woowbot.BotNativeRecoveryDeviceTest'
RECOVERY_METHOD = RECOVERY_CLASS + '#screenLockCancellationRecreationAndAuthenticatedArchive'
RECOVERY_KEY = 'synthetic_recovery_input_snapshot'


def recovery_input_diagnostics(out):
    """Allowlisted synthetic aggregates only; never copy raw JSON/errors into summary.

    This is observational metadata, independent of parse_instrumentation's outcome.
    Bind status 2 to the exact active method, including when that method fails.
    """
    phases = ['before_input', 'after_enter', 'timeout']
    booleans = {'syntheticOnly', 'stageExists', 'stateKnown', 'activityResumed', 'activityStarted',
                'activityDestroyed', 'queryComplete', 'truncated', 'inFlight', 'uncertainWork', 'activeRootSystem'}
    counts = {'nodeVisits', 'editableNodes', 'visibleEditableNodes', 'enabledEditableNodes',
              'focusedEditableNodes', 'readyEditableNodes', 'editableWindowMismatchNodes'}
    arrays = {'windowIds', 'systemWindowIds', 'activeWindowIds', 'focusedWindowIds'}
    keys = booleans | counts | arrays | {'schema', 'phase', 'elapsedRealtimeMs', 'durationMs',
                                        'status', 'reason', 'activeRootWindowId'}
    errors, records, fields, coverage = [], [], {}, set()
    active, terminal, method_result, starts = None, False, 'unknown', 0

    def reject(code):
        if code not in errors and len(errors) < 16:
            errors.append(code)

    def integer(value, minimum=0, maximum=2 ** 53 - 1):
        return type(value) is int and minimum <= value <= maximum

    def pairs(items):
        obj = {}
        for key, value in items:
            if key in obj:
                raise ValueError('duplicate')
            obj[key] = value
        return obj

    def decode(payload):
        if len(payload.encode('utf-8')) > 6144:
            raise ValueError('cap')
        d = json.loads(payload, object_pairs_hook=pairs,
                       parse_constant=lambda _: (_ for _ in ()).throw(ValueError('constant')))
        if type(d) is not dict or set(d) != keys:
            raise ValueError('fields')
        if type(d['schema']) is not int or d['schema'] != 1 or d['phase'] not in phases:
            raise ValueError('schema')
        if any(type(d[k]) is not bool for k in booleans) or d['syntheticOnly'] is not True:
            raise ValueError('booleans')
        if any(not integer(d[k], maximum=96) for k in counts):
            raise ValueError('counts')
        if any(not integer(d[k]) for k in ['elapsedRealtimeMs', 'durationMs']):
            raise ValueError('time')
        if not integer(d['activeRootWindowId'], -1, 2 ** 31 - 1):
            raise ValueError('window')
        for k in arrays:
            a = d[k]
            if type(a) is not list or len(a) > (9 if k == 'systemWindowIds' else 8):
                raise ValueError('windows')
            if any(not integer(v, maximum=2 ** 31 - 1) for v in a) or len(a) != len(set(a)):
                raise ValueError('windows')
        if not set(d['activeWindowIds'] + d['focusedWindowIds']) <= set(d['windowIds']):
            raise ValueError('window identity')
        if d['queryComplete'] and not set(d['systemWindowIds']) <= set(d['windowIds'] + [d['activeRootWindowId']]):
            raise ValueError('system window identity')
        if not (d['readyEditableNodes'] <= min(d[k] for k in ['visibleEditableNodes', 'enabledEditableNodes', 'focusedEditableNodes'])
                and all(d[k] <= d['editableNodes'] for k in counts - {'nodeVisits', 'editableNodes'})
                and d['editableNodes'] <= d['nodeVisits']):
            raise ValueError('count identity')
        if (d['activityResumed'] and not d['activityStarted']) or (d['activityDestroyed'] and d['activityStarted']):
            raise ValueError('state')
        if not d['stateKnown'] and any(d[k] for k in ['activityResumed', 'activityStarted', 'activityDestroyed']):
            raise ValueError('unknown state')
        if d['status'] not in ('observed', 'unknown') or d['reason'] not in ('none', 'incomplete', 'deadline', 'query_exception', 'busy', 'not_eligible'):
            raise ValueError('status')
        if d['status'] == 'observed':
            if d['reason'] != 'none' or not d['queryComplete'] or any(d[k] for k in ['truncated', 'inFlight', 'uncertainWork']):
                raise ValueError('observed')
        elif d['queryComplete'] or d['reason'] == 'none':
            raise ValueError('unknown')
        return d

    for line in out.splitlines():
        m = re.fullmatch(r'INSTRUMENTATION_STATUS: (class|test|' + RECOVERY_KEY + r')=(.*)', line)
        if m:
            key, value = m.groups()
            if key in fields:
                reject('duplicate_field')
            if terminal and key == RECOVERY_KEY:
                reject('post_instrumentation')
            fields[key] = value
        m = re.fullmatch(r'INSTRUMENTATION_STATUS_CODE: (-?\d+)', line)
        if m:
            code = m[1]
            name = fields.get('class', '') + '#' + fields.get('test', '')
            payload = fields.get(RECOVERY_KEY)
            if payload is not None:
                if terminal or code != '2' or active != RECOVERY_METHOD or 'class' in fields or 'test' in fields:
                    reject('wrong_binding')
                else:
                    try:
                        d = decode(payload)
                        coverage.add(d['phase'])
                        if len(records) >= 3 or d['phase'] != phases[len(records)]:
                            raise ValueError('phase')
                        if records and d['elapsedRealtimeMs'] < records[-1]['elapsedRealtimeMs']:
                            raise ValueError('order')
                        records.append(d)
                    except (ValueError, TypeError, RecursionError):
                        reject('invalid_snapshot')
            if code == '1':
                if active is not None:
                    reject('overlapping_start')
                active = name
                if name == RECOVERY_METHOD:
                    starts += 1
                    if starts > 1:
                        reject('duplicate_start')
            elif code in STATUS:
                if active == RECOVERY_METHOD:
                    if name != active:
                        reject('wrong_terminal')
                    method_result = STATUS[code]
                active = None
            fields = {}
        if line.startswith('INSTRUMENTATION_CODE:'):
            if terminal or active is not None or fields:
                reject('unfinished_framing')
            terminal = True
    if fields or (records and (not terminal or active is not None or method_result == 'unknown')):
        reject('unfinished_framing')
    if method_result == 'passed' and any(d['phase'] == 'timeout' for d in records):
        reject('timeout_on_pass')
    # Timeout is emitted only on that failure path. Coverage does not prove an
    # absent timeout callback was never reached; do not invent a third sample.
    expected = phases if 'timeout' in coverage else phases[:2]
    missing = [phase for phase in expected if phase not in coverage]
    # Completeness means phase coverage only, not successful/non-truncated AX observations.
    complete = not errors and [d['phase'] for d in records] == expected
    status = ('invalid' if errors else 'unavailable' if not records else 'partial' if not complete
              else 'unknown' if any(d['status'] != 'observed' for d in records) else 'observed')
    # Invalid input never leaks any original payload or changes functional pass/fail.
    return {'schema': 1, 'status': status, 'complete': complete, 'completePhaseSet': complete,
            'phaseCoverage': [phase for phase in phases if phase in coverage],
            'expectedPhases': expected, 'missingPhases': missing,
            'methodResult': method_result, 'records': [] if errors else records, 'errors': errors}


def source_provenance(expected_source=None):
    """Bind evidence to checked-out source; a PR workflow SHA can be a merge ref."""
    checkout = subprocess.check_output(
        ['git', 'rev-parse', 'HEAD'], cwd=Path(__file__).resolve().parents[2], text=True).strip()
    if not re.fullmatch(r'[0-9a-f]{40}', checkout):
        raise ValueError('Invalid checked-out source SHA')
    if expected_source is not None and (
        not re.fullmatch(r'[0-9a-f]{40}', expected_source) or checkout != expected_source
    ):
        raise ValueError('Checked-out source differs from expected APK source')
    workflow = os.environ.get('GITHUB_SHA')
    if workflow is not None and not re.fullmatch(r'[0-9a-f]{40}', workflow):
        raise ValueError('Invalid workflow SHA')
    return dict(source_sha=checkout, workflow_sha=workflow, expected_source_sha=expected_source)


def parse_instrumentation(out, selectors):
    """Require each requested class/method and every reported test to finish successfully."""
    tests = {}
    started = set()
    current = {}
    expected_count = None
    for line in out.splitlines():
        m = re.match(r'INSTRUMENTATION_STATUS: (class|test|numtests)=(.*)', line)
        if m:
            if m.group(1) == 'numtests' and m.group(2).isdigit():
                expected_count = int(m.group(2))
            else:
                current[m.group(1)] = m.group(2)
        m = re.match(r'INSTRUMENTATION_STATUS_CODE: (-?\d+)', line)
        if m and 'class' in current and 'test' in current:
            name = current['class'] + '#' + current['test']
            if m.group(1) == '1':
                started.add(name)
            else:
                result = STATUS.get(m.group(1), 'unknown status ' + m.group(1))
                # Never allow a later status to conceal a failure or skip.
                if tests.get(name, 'passed') == 'passed':
                    tests[name] = result
            current = {}
    missing = [s for s in selectors if not any(
        name == s if '#' in s else name.startswith(s + '#') for name in tests
    )]
    problems = []
    if 'INSTRUMENTATION_CODE: -1' not in out or 'FAILURES!!!' in out:
        problems.append('instrumentation did not finish successfully')
    if missing:
        problems.append('missing requested tests: ' + ', '.join(missing))
    if started - tests.keys():
        problems.append('tests without a final result: ' + ', '.join(sorted(started - tests.keys())))
    if expected_count is not None and len(tests) != expected_count:
        problems.append(f'expected {expected_count} test results, got {len(tests)}')
    if not tests:
        problems.append('no test results')
    problems.extend(f'{name}: {result}' for name, result in tests.items() if result != 'passed')
    return tests, problems


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--api', type=int, required=True)
    parser.add_argument('--apks', type=Path, required=True)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--expected-source', help='Require checkout to match the source used to build the selected APK artifact')
    # A tablet run (owner 2026-11-28: tablets follow the iPad rules) uses a tablet profile and its own test class. --shots
    # keeps the screenshots the layout tests save into the app's files/tablet-shots (the phone run's landscape test too).
    parser.add_argument('--device', default='pixel_6')
    parser.add_argument('--tests', default=','.join(TESTS))
    parser.add_argument('--second-tests', help='run these selectors after force-stopping the target process')
    parser.add_argument('--shots', action='store_true')
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    signal.alarm(2100)
    sdk = Path(os.environ['ANDROID_HOME'])
    adb = str(sdk / 'platform-tools/adb')
    manager = str(sdk / 'cmdline-tools/latest/bin/sdkmanager')
    avdmanager = str(sdk / 'cmdline-tools/latest/bin/avdmanager')
    emulator = str(sdk / 'emulator/emulator')
    # Fail before any emulator/device operation on an inconsistent source binding.
    summary = dict(api=args.api, **source_provenance(args.expected_source), tests={})

    def save(name, data):
        (args.out / name).write_bytes(data if isinstance(data, bytes) else data.encode())

    def run(name, argv, timeout=120, input_data=None, check=True):
        result = subprocess.run(argv, input=input_data, capture_output=True, timeout=timeout)
        save(name, result.stdout + result.stderr)
        if check and result.returncode:
            raise RuntimeError(f'{name}: exit {result.returncode}')
        return result.stdout.decode(errors='replace')

    def device(*argv, timeout=60):
        return subprocess.run([adb, '-s', SERIAL, *argv], capture_output=True, timeout=timeout).stdout.decode(errors='replace').strip()

    apks = sorted(args.apks.rglob('*.apk'))
    tests_apk = [p for p in apks if p.name.endswith('-androidTest.apk')]
    app_apk = [p for p in apks if p.name.endswith('-debug.apk')]
    if len(tests_apk) != 1 or len(app_apk) != 1:
        raise SystemExit(f'expected one app and one test APK, found {[p.name for p in apks]}')

    image = f'system-images;android-{args.api};default;x86_64'
    run('sdk-install.log', [manager, '--channel=0', 'platform-tools', 'emulator', image], timeout=600, input_data=b'y\n' * 100)
    avd_home = Path(os.environ['RUNNER_TEMP']) / 'woowtechbot-avd'
    avd_home.mkdir(parents=True, exist_ok=True)
    os.environ['ANDROID_AVD_HOME'] = str(avd_home)
    # Older command-line tools lack the Pixel Tablet profile; the Pixel C is the other tablet they all have.
    for device_profile in [args.device] + (['pixel_c'] if args.device == 'pixel_tablet' else []):
        created = run('avd-create.log', [avdmanager, 'create', 'avd', '--force', '--name', 'woowtechbot', '--path',
                                         str(avd_home / 'woowtechbot.avd'), '--package', image, '--device', device_profile],
                      input_data=b'no\n', check=False)
        if (avd_home / 'woowtechbot.avd' / 'config.ini').exists():
            summary['device_profile'] = device_profile
            break
    else:
        raise RuntimeError('avd-create.log: no device profile worked')
    emulator_log = (args.out / 'emulator.log').open('wb')
    proc = subprocess.Popen([emulator, '-avd', 'woowtechbot', '-port', '5554', '-no-window', '-no-audio', '-no-boot-anim',
                             '-no-snapshot', '-wipe-data', '-accel', 'on', '-gpu', 'swiftshader', '-memory', '2560', '-cores', '2',
                             '-camera-back', 'none', '-camera-front', 'none'],
                            stdout=emulator_log, stderr=subprocess.STDOUT, start_new_session=True)
    try:
        deadline = time.monotonic() + 420
        while time.monotonic() < deadline:
            if proc.poll() is not None:
                raise RuntimeError('emulator exited before boot')
            try:
                if device('shell', 'getprop', 'sys.boot_completed', timeout=10) == '1':
                    break
            except subprocess.TimeoutExpired:
                pass
            time.sleep(3)
        else:
            raise RuntimeError('boot timeout (420 s)')
        device('shell', 'input', 'keyevent', 'KEYCODE_WAKEUP')
        device('shell', 'wm', 'dismiss-keyguard')
        for setting in ('window_animation_scale', 'transition_animation_scale', 'animator_duration_scale'):
            device('shell', 'settings', 'put', 'global', setting, '0')
        summary['device'] = {k: device('shell', 'getprop', p) for k, p in (
            ('api', 'ro.build.version.sdk'), ('abi', 'ro.product.cpu.abi'), ('fingerprint', 'ro.build.fingerprint'))}
        save('webview.txt', device('shell', 'dumpsys', 'webviewupdate'))
        summary['webview'] = re.findall(r'Current WebView package \(name, version\): \(([^)]*)\)', (args.out / 'webview.txt').read_text())

        run('install-app.log', [adb, '-s', SERIAL, 'install', '-r', '-t', str(app_apk[0])], timeout=180)
        run('install-tests.log', [adb, '-s', SERIAL, 'install', '-r', '-t', str(tests_apk[0])], timeout=180)
        instrumentations = device('shell', 'pm', 'list', 'instrumentation')
        save('instrumentations.txt', instrumentations)
        match = re.search(r'instrumentation:(\S+)/(\S+) \(target=(\S+)\)', instrumentations)
        if not match:
            raise RuntimeError('test instrumentation not installed')
        test_package, runner, target = match.groups()
        summary['packages'] = dict(app=target, tests=test_package)
        device('shell', 'pm', 'grant', target, 'android.permission.POST_NOTIFICATIONS')

        fixture_log = (args.out / 'downloads-fixture.log').open('wb')
        fixture = subprocess.Popen([sys.executable, 'tools/woowtechbot-ui/downloads-fixture.py', '--host', '127.0.0.1', '--port', str(FIXTURE_PORT)],
                                   stdout=fixture_log, stderr=subprocess.STDOUT)
        for _ in range(60):
            try:
                import urllib.request
                urllib.request.urlopen(f'http://127.0.0.1:{FIXTURE_PORT}/', timeout=2).read(); break
            except Exception:
                time.sleep(1)
        try:
            out = run('instrument.txt', [adb, '-s', SERIAL, 'shell', 'am', 'instrument', '-w', '-r', '-e', 'class', args.tests,
                                         '-e', 'downloadsFixture', f'http://10.0.2.2:{FIXTURE_PORT}', f'{test_package}/{runner}'],
                      timeout=1500, check=False)
        finally:
            fixture.terminate()
        summary['tests'], summary['problems'] = parse_instrumentation(out, [s.strip() for s in args.tests.split(',') if s.strip()])
        if any(s.strip() in (RECOVERY_CLASS, RECOVERY_METHOD) for s in args.tests.split(',')):
            summary['recovery_input_diagnostics'] = recovery_input_diagnostics(out)
        if args.second_tests and not summary['problems']:
            run('force-stop.txt', [adb, '-s', SERIAL, 'shell', 'am', 'force-stop', target])
            second = run('instrument-second.txt', [adb, '-s', SERIAL, 'shell', 'am', 'instrument', '-w', '-r', '-e', 'class', args.second_tests,
                                                   f'{test_package}/{runner}'], timeout=1500, check=False)
            second_results, second_problems = parse_instrumentation(second, [s.strip() for s in args.second_tests.split(',') if s.strip()])
            summary['tests'].update(second_results)
            summary['problems'].extend(second_problems)
        summary['instrumentation_ok'] = not summary['problems']
        if args.shots:
            (args.out / 'shots').mkdir(exist_ok=True)
            run('shots-pull.txt', [adb, '-s', SERIAL, 'pull', f'/sdcard/Android/data/{target}/files/tablet-shots/.', str(args.out / 'shots')],
                timeout=120, check=False)
        save('screen-end.png', subprocess.run([adb, '-s', SERIAL, 'exec-out', 'screencap', '-p'], capture_output=True, timeout=30).stdout)
    finally:
        try:
            save('logcat.txt', subprocess.run([adb, '-s', SERIAL, 'logcat', '-d', '-b', 'all'], capture_output=True, timeout=60).stdout)
            subprocess.run([adb, '-s', SERIAL, 'emu', 'kill'], capture_output=True, timeout=30)
        except Exception:
            pass
        try:
            os.killpg(proc.pid, signal.SIGTERM)
            proc.wait(timeout=20)
        except Exception:
            pass
        save('summary.json', json.dumps(summary, indent=2))

    lines = [f'### woowtechbot device tests, API {args.api}', f'WebView: {", ".join(summary["webview"]) or "unknown"}', '',
             '| Test | Result |', '| --- | --- |'] + [f'| {n} | {r} |' for n, r in summary['tests'].items()]
    if summary['problems']:
        lines += ['', 'Problems:'] + [f'- {problem}' for problem in summary['problems']]
    if os.environ.get('GITHUB_STEP_SUMMARY'):
        with open(os.environ['GITHUB_STEP_SUMMARY'], 'a') as step:
            step.write('\n'.join(lines) + '\n')
    print('\n'.join(lines))
    if summary['problems']:
        raise SystemExit('device tests failed: ' + '; '.join(summary['problems']))


if __name__ == '__main__':
    main()

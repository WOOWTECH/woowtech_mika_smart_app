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
import xml.etree.ElementTree as ET

TESTS = [
    'com.wangzan101.mika.ui.SiteChatLookDeviceTest',
    'com.wangzan101.mika.ui.SiteChatMarkdownTest',
    'com.wangzan101.mika.ui.PlaySettingsSheetDeviceTest',
    'com.wangzan101.mika.woowbot.BotNativeStoreDeviceTest',
    'com.wangzan101.mika.woowbot.BotNativeWorkspaceCallbackDeviceTest',
    'com.wangzan101.mika.woowbot.BotNativeWorkspaceMessageInvokeDeviceTest',
    'com.wangzan101.mika.woowbot.BotNativeWorkspaceDocumentStartDeviceTest',
    'com.wangzan101.mika.woowbot.BotNativeWorkspaceJsonWebViewDeviceTest',
    'com.wangzan101.mika.woowbot.BotNativeWorkspaceIngressJsonWebViewDeviceTest',
    'com.wangzan101.mika.woowbot.BotNativeWorkspaceSseWebViewDeviceTest',
    'com.wangzan101.mika.woowbot.BotNativeWorkspaceTransferWebViewDeviceTest',
    'com.wangzan101.mika.woowbot.BotNativeBoundTransferWebViewDeviceTest',
    'com.wangzan101.mika.woowbot.BotNativeDocumentRetirementWebViewDeviceTest',
    'com.wangzan101.mika.woowbot.PlayNativePairingDeviceTest',
    'com.wangzan101.mika.woowbot.PlayServiceListDeviceTest',
    'com.wangzan101.mika.woowbot.BotNativeTapRecreationTest',
    'com.wangzan101.mika.woowbot.push.BotPushControllerIsolationTest',
    'com.wangzan101.mika.woowbot.push.BotPushTapStoreTest',
]

# Play port 2026-12-27 of the direct line's share-in and service error page device tests. Not in TESTS: the error page test
# serves HTTPS with the disposable fixture identity (generate-play-web-fixture-tls.sh), which only a build with
# -PsyntheticWebLoginTests trusts, and the default job builds without it. play-service-error-share-device.yml builds that way
# and runs this list with --suite share-error. BotShareInDeviceTest is in androidTestWoowtech (only the woowtech Play edition
# has the share entry; apporoplay has none).
SUITES = {
    'share-error': [
        'com.wangzan101.mika.woowbot.BotServiceErrorPageDeviceTest',
        'com.wangzan101.mika.woowbot.BotShareInDeviceTest',
    ],
}

# The download test page runs on this host; the emulator reaches it as 10.0.2.2 (a LAN address for the app).
FIXTURE_PORT = 8766
SERIAL = 'emulator-5554'
# am instrument -r status codes per test.
STATUS = {'0': 'passed', '-1': 'error', '-2': 'failed', '-3': 'ignored', '-4': 'skipped (assumption)'}


def display_focus(dump):
    """Read actual per-display focus; a visible launcher or IME target alone is insufficient."""
    return next((line.strip() for line in dump.splitlines() if 'mCurrentFocus=' in line), '')


def systemui_wait_button(xml):
    """Locate only the system ANR dialog's Wait button, never an arbitrary app control."""
    try:
        nodes = ET.fromstring(xml).iter('node')
        for node in nodes:
            if node.get('resource-id') != 'android:id/aerr_wait':
                continue
            m = re.fullmatch(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', node.get('bounds', ''))
            if m:
                left, top, right, bottom = map(int, m.groups())
                if right > left and bottom > top:
                    return ((left + right) // 2, (top + bottom) // 2)
    except ET.ParseError:
        pass
    return None


def selected_tests(tests, suite):
    """The comma-separated -e class value: --tests as given, else the named suite, else the default TESTS."""
    if tests:
        return tests
    return ','.join(SUITES[suite] if suite else TESTS)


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
            elif m.group(1) == '2':
                # Instrumentation progress, not a terminal test result.
                pass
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
    # A tablet run (owner 2026-11-28: tablets follow the iPad rules) uses a tablet profile and its own test class. --shots
    # keeps the screenshots the layout tests save into the app's files/tablet-shots (the phone run's landscape test too).
    parser.add_argument('--device', default='pixel_6')
    parser.add_argument('--tests', default=None)
    # A named list from SUITES instead of the default TESTS; --tests, when given, still wins.
    parser.add_argument('--suite', choices=sorted(SUITES), default=None)
    parser.add_argument('--shots', action='store_true')
    args = parser.parse_args()
    args.tests = selected_tests(args.tests, args.suite)
    args.out.mkdir(parents=True, exist_ok=True)
    signal.alarm(2100)
    sdk = Path(os.environ['ANDROID_HOME'])
    adb = str(sdk / 'platform-tools/adb')
    manager = str(sdk / 'cmdline-tools/latest/bin/sdkmanager')
    avdmanager = str(sdk / 'cmdline-tools/latest/bin/avdmanager')
    emulator = str(sdk / 'emulator/emulator')
    summary = dict(api=args.api, source_sha=os.environ.get('GITHUB_SHA'), tests={})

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

        # sys.boot_completed can precede SystemUI/launcher readiness. In particular an emulator SystemUI ANR
        # can retain focus over every test window and deny clipboard access. Preserve the evidence and allow the
        # system one explicit "Wait" recovery, then require the launcher to own focus before starting tests.
        device('shell', 'am', 'start', '-a', 'android.intent.action.MAIN', '-c', 'android.intent.category.HOME')
        ready_deadline = time.monotonic() + 90
        stable_focus = 0
        recovered_systemui = False
        recovery_pending = False
        while time.monotonic() < ready_deadline:
            # Focus is reported per display on API 35/36; `dumpsys window windows` omits mCurrentFocus.
            windows = device('shell', 'dumpsys', 'window', 'displays', timeout=20)
            focus = display_focus(windows)
            if 'Application Not Responding: com.android.systemui' in focus:
                if recovered_systemui:
                    if not recovery_pending:
                        raise RuntimeError('SystemUI ANR recurred before instrumentation')
                    time.sleep(2)
                    continue
                device('shell', 'uiautomator', 'dump', '/sdcard/woowtech-preflight-window.xml', timeout=30)
                xml = device('shell', 'cat', '/sdcard/woowtech-preflight-window.xml', timeout=10)
                save('systemui-anr-window.xml', xml)
                save('systemui-anr-focus.txt', focus)
                point = systemui_wait_button(xml)
                if point is None:
                    raise RuntimeError('SystemUI ANR dialog: Wait button not found; see preflight evidence')
                device('shell', 'input', 'tap', str(point[0]), str(point[1]))
                recovered_systemui = True
                recovery_pending = True
                summary['systemui_anr_recovery'] = 'Wait pressed once before tests'
                stable_focus = 0
            elif 'com.android.launcher3/' in focus:
                recovery_pending = False
                stable_focus += 1
                if stable_focus >= 3:
                    break
            else:
                recovery_pending = False
                stable_focus = 0
            time.sleep(2)
        else:
            save('preflight-window.txt', windows)
            raise RuntimeError('emulator launcher did not gain stable focus before instrumentation')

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

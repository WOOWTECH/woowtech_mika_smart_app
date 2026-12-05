#!/usr/bin/env python3
"""Selected Direct location paths on disposable GitHub emulators, with synthetic fixes only."""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import threading
import time

TARGET = 'io.woowtech.agent.pocomediaqa'
PREFIX = 'com.wangzan101.mika.woowbot.'
CASES = [PREFIX + 'BotWebGeolocationSyntheticDeviceTest#' + name for name in (
    'siteDenialAndNavigationCancelConsent',
    'systemDenialThenAllowAndBackgroundStopsWatch',
    'leavingDuringSystemPromptRejectsLateSystemGrant',
    'serviceSwitchStopsWatchAndRequiresNewSiteConsent',
    'grantedLocationSharePreservesDraftBeforeExplicitReload',
    'pendingLocationAndPickerCallbacksRejectEachOther',
)] + [
    PREFIX + 'BotWebMediaSyntheticDeviceTest#a_siteDenyAndUnrelatedOriginAreRejected',
    PREFIX + 'BotWebFilesSyntheticDeviceTest#cancellingTheSystemPickerWithoutMediaPreservesThePageAndDraft',
]


def main():
    if os.environ.get('GITHUB_ACTIONS') != 'true' or os.environ.get('CI') != 'true':
        raise SystemExit('Disposable GitHub Actions emulator required')
    if len(sys.argv) != 2 or not re.fullmatch('[a-f0-9]{40}', os.environ.get('GITHUB_SHA', '')):
        raise SystemExit('APK directory and exact source required')
    adb = ['adb', '-s', 'emulator-5554']

    def run(*args, timeout=180):
        return subprocess.run([*adb, *args], check=True, text=True, capture_output=True, timeout=timeout).stdout.strip()

    def absent(target):
        result = subprocess.run([*adb, 'shell', 'pidof', target], text=True, capture_output=True, timeout=10)
        if result.returncode not in (0, 1):
            raise RuntimeError('Cannot verify synthetic process state')
        return result.returncode == 1 and not result.stdout.strip()

    def wait_stopped(targets):
        # Package clear/force-stop may return before the old process has exited.
        # A new independent case starts only after two absent observations. This
        # never retries a failed instrumentation call or resets within a case.
        deadline = time.monotonic() + 10
        consecutive = 0
        while time.monotonic() < deadline:
            consecutive = consecutive + 1 if all(absent(target) for target in targets) else 0
            if consecutive == 2:
                return True
            time.sleep(.2)
        raise RuntimeError('Synthetic process teardown did not complete')

    if run('shell', 'getprop', 'ro.kernel.qemu') != '1':
        raise SystemExit('Non-emulator refused')
    apks = list(Path(sys.argv[1]).rglob('*.apk'))
    apps = [p for p in apks if p.name.endswith('-debug.apk')]
    tests = [p for p in apks if p.name.endswith('-androidTest.apk')]
    if len(apps) != 1 or len(tests) != 1 or len(apks) != 2:
        raise SystemExit('Exactly one app and one test APK required')
    for apk in (apps[0], tests[0]):
        run('install', '-r', '-t', str(apk))
    matches = re.findall(r'instrumentation:(\S+)/(\S+) \(target=' + re.escape(TARGET) + r'\)',
                         run('shell', 'pm', 'list', 'instrumentation'))
    if len(matches) != 1:
        raise SystemExit('Isolated Direct instrumentation missing or ambiguous')
    package, runner = matches[0]
    spec = importlib.util.spec_from_file_location('receipt_parser', '.github/scripts/web-share-results.py')
    parser = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(parser)
    receipt = {
        'source': os.environ['GITHUB_SHA'], 'target': TARGET,
        'scope': 'Direct product WebView, disposable trusted HTTPS, OS permission UI, synthetic emulator location; no physical GPS',
        'apkSHA256': {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in apks},
        'sdk': run('shell', 'getprop', 'ro.build.version.sdk'),
        'fingerprint': run('shell', 'getprop', 'ro.build.fingerprint'),
        'webview': run('shell', 'dumpsys', 'webviewupdate'),
        'methods': {}, 'caseProcessBarriers': [], 'feedStopped': False, 'qaStopped': False,
    }
    if receipt['sdk'] not in ('35', '36'):
        raise SystemExit('Unsupported emulator API')
    stop = threading.Event()
    feed_errors = []
    feed_count = 0

    def feed():
        nonlocal feed_count
        for i in range(900):
            if stop.is_set():
                break
            try:
                answer = run('emu', 'geo', 'fix', str(20.0 + (i % 30) * .001), '10.0', timeout=10)
                if not answer.endswith('OK'):
                    raise ValueError('Emulator rejected synthetic fix')
                feed_count += 1
            except (subprocess.SubprocessError, ValueError) as error:
                feed_errors.append(type(error).__name__)
                break
            if stop.wait(2):
                break

    feeder = threading.Thread(target=feed, daemon=True)
    failures = []
    feeder.start()
    try:
        for index, case in enumerate(CASES):
            # Every permission scenario starts from fresh synthetic app state. This is a
            # fixture boundary, never a recovery/reset inside the scenario under test.
            run('shell', 'am', 'force-stop', TARGET)
            run('shell', 'am', 'force-stop', package)
            if run('shell', 'pm', 'clear', TARGET) != 'Success':
                raise RuntimeError('Synthetic app reset failed')
            wait_stopped((TARGET, package))
            receipt['caseProcessBarriers'].append(case)
            output, code = '', None
            try:
                result = subprocess.run([*adb, 'shell', 'am', 'instrument', '-w', '-r', '-e', 'class', case,
                                         f'{package}/{runner}'], text=True, capture_output=True, timeout=240)
                output, code = result.stdout + result.stderr, result.returncode
            except subprocess.TimeoutExpired as error:
                partial = error.stdout or b''
                output = partial.decode(errors='replace') if isinstance(partial, bytes) else partial
            raw = Path(f'direct-web-permission-handoff-{index}.txt')
            raw.write_text(output)
            observed, problems = parser.parse_results(output, {case})
            if code != 0:
                problems.append(f'Instrumentation exit={code}')
            receipt['methods'][case] = {'observed': observed, 'problems': problems, 'exit': code,
                                       'raw': raw.name, 'rawSHA256': hashlib.sha256(raw.read_bytes()).hexdigest()}
            failures.extend(problems)
            print(json.dumps({'method': case, 'observed': observed, 'problemCount': len(problems)}))
            Path('direct-web-permission-handoff-receipt.json').write_text(json.dumps(receipt, indent=2))
            # An infrastructure timeout may still have device-side instrumentation.
            # Stop it and end this run; never overlap the next scenario.
            if code is None:
                break
    finally:
        stop.set()
        feeder.join(15)
        receipt['feedStopped'] = not feeder.is_alive()
        receipt['syntheticFixesSent'] = feed_count
        receipt['feedErrors'] = feed_errors
        try:
            run('shell', 'am', 'force-stop', TARGET)
            run('shell', 'am', 'force-stop', package)
            receipt['qaStopped'] = wait_stopped((TARGET, package))
        finally:
            Path('direct-web-permission-handoff-receipt.json').write_text(json.dumps(receipt, indent=2))
    if set(receipt['methods']) != set(CASES) or feed_count == 0 or feed_errors or not receipt['feedStopped'] or not receipt['qaStopped']:
        failures.append('Incomplete scenario or fixture cleanup')
    if failures:
        raise SystemExit('Direct location verification failed: ' + '; '.join(failures))


if __name__ == '__main__':
    main()

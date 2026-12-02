#!/usr/bin/env python3
"""Product-host share/focus regressions; disposable GitHub emulator only."""
import importlib.util
import json
import os
from pathlib import Path
import re
import subprocess
import sys


def main():
    if os.environ.get('GITHUB_ACTIONS') != 'true':
        raise SystemExit('Disposable GitHub Actions emulator required')
    if len(sys.argv) != 2:
        raise SystemExit('Expected APK directory')
    adb = ['adb', '-s', 'emulator-5554']

    def run(*args, **kwargs):
        return subprocess.run([*adb, *args], check=True, text=True, timeout=180, **kwargs)

    if run('shell', 'getprop', 'ro.kernel.qemu', capture_output=True).stdout.strip() != '1':
        raise SystemExit('Refusing a non-emulator device')
    apks = list(Path(sys.argv[1]).rglob('*.apk'))
    apps = [p for p in apks if p.name.endswith('-debug.apk')]
    tests = [p for p in apks if p.name.endswith('-androidTest.apk')]
    if len(apps) != 1 or len(tests) != 1:
        raise SystemExit('Expected one app APK and one instrumentation APK')
    for apk in (apps[0], tests[0]):
        run('install', '-r', '-t', str(apk))
    listed = run('shell', 'pm', 'list', 'instrumentation', capture_output=True).stdout
    matches = re.findall(r'instrumentation:(\S+)/(\S+) \(target=io\.woowtech\.agent\.pocomediaqa\)', listed)
    if len(matches) != 1:
        raise SystemExit('Expected isolated instrumentation target')
    package, runner = matches[0]
    metadata = {}
    for name, command in {
        'fingerprint': ['getprop', 'ro.build.fingerprint'],
        'webview': ['dumpsys', 'webviewupdate'],
        'sdk': ['getprop', 'ro.build.version.sdk'],
    }.items():
        metadata[name] = run('shell', *command, capture_output=True).stdout.strip()
    Path('web-share-focus-environment.txt').write_text(json.dumps(metadata, indent=2))
    spec = importlib.util.spec_from_file_location('device_parser', 'woowtech/tools/woowtechbot-device-test.py')
    parser = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(parser)
    suites = json.loads(Path('.github/scripts/web-share-focus-cases.json').read_text())
    receipt = {'head': os.environ.get('GITHUB_SHA'), 'environment': metadata, 'suites': {}}
    failures = []
    for short_name, methods in suites.items():
        selector = 'com.wangzan101.mika.woowbot.' + short_name
        expected = {selector + '#' + method for method in methods}
        if not expected or len(expected) != len(methods):
            raise SystemExit('Empty/duplicate expected methods for ' + short_name)
        output = ''
        code = None
        try:
            result = subprocess.run([*adb, 'shell', 'am', 'instrument', '-w', '-r', '-e', 'class', selector,
                                     '-e', 'enableReaderLikeService', 'true', '-e', 'expectedProductWebView', 'platform',
                                     f'{package}/{runner}'], text=True, capture_output=True, timeout=900)
            output = result.stdout + result.stderr
            code = result.returncode
        except subprocess.TimeoutExpired as error:
            output = (error.stdout or b'').decode(errors='replace') if isinstance(error.stdout, bytes) else (error.stdout or '')
            failures.append(short_name + ': instrumentation timed out')
        Path(f'web-share-focus-{short_name}.txt').write_text(output)
        print(output)
        observed, problems = parser.parse_instrumentation(output, [selector])
        if set(observed) != expected:
            problems.append(f'Method mismatch: expected={sorted(expected)}, observed={sorted(observed)}')
        if code != 0:
            problems.append(f'Instrumentation exit={code}')
        receipt['suites'][short_name] = {'expected': sorted(expected), 'observed': observed, 'problems': problems}
        failures.extend(short_name + ': ' + problem for problem in problems)
        Path('web-share-focus-receipt.json').write_text(json.dumps(receipt, ensure_ascii=False, indent=2))
    if failures:
        raise SystemExit('\n'.join(failures))
    print('All selected product-host sharing and focus regression methods passed')


if __name__ == '__main__':
    main()

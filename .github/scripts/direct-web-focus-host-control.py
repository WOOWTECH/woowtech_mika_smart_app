#!/usr/bin/env python3
"""Compare product and vanilla hosts only on the disposable GitHub Actions emulator."""
import importlib.util
import os
from pathlib import Path
import re
import subprocess
import sys

if os.environ.get('GITHUB_ACTIONS') != 'true':
    raise SystemExit('This runner is restricted to GitHub Actions')
if len(sys.argv) != 2:
    raise SystemExit('usage: direct-web-focus-host-control.py APK_DIRECTORY')
serial = 'emulator-5554'
adb = ['adb', '-s', serial]
def run(*args, **kwargs):
    return subprocess.run([*adb, *args], check=True, text=True, timeout=180, **kwargs)
if run('shell', 'getprop', 'ro.kernel.qemu', capture_output=True).stdout.strip() != '1':
    raise SystemExit('Expected an Android emulator at emulator-5554')
apks = list(Path(sys.argv[1]).rglob('*.apk'))
apps = [p for p in apks if p.name.endswith('-debug.apk')]
tests = [p for p in apks if p.name.endswith('-androidTest.apk')]
if len(apps) != 1 or len(tests) != 1:
    raise SystemExit(f'Expected one app and one test APK, found {apks}')
metadata = []
for command in (['shell', 'getprop', 'ro.build.fingerprint'], ['shell', 'dumpsys', 'webviewupdate']):
    result = run(*command, capture_output=True)
    metadata.append('$ adb ' + ' '.join(command) + '\n' + result.stdout)
Path('web-focus-host-environment.txt').write_text('\n'.join(metadata))
for apk in (apps[0], tests[0]):
    run('install', '-r', '-t', str(apk))
listed = run('shell', 'pm', 'list', 'instrumentation', capture_output=True).stdout
matches = re.findall(r'instrumentation:(\S+)/(\S+) \(target=io\.woowtech\.agent\.pocomediaqa\)', listed)
if len(matches) != 1:
    raise SystemExit(f'Expected isolated test instrumentation: {listed}')
package, runner = matches[0]
selector = 'com.wangzan101.mika.woowbot.BotWebFocusHostControlDeviceTest'
try:
    result = subprocess.run([*adb, 'shell', 'am', 'instrument', '-w', '-r', '-e', 'class', selector,
                             f'{package}/{runner}'], text=True, capture_output=True, timeout=600)
finally:
    try:
        log = subprocess.run([*adb, 'logcat', '-d', '-v', 'threadtime', '-s',
                              'VanillaFocusControl:I', 'AndroidRuntime:E', 'ActivityTaskManager:I', '*:S'],
                             text=True, capture_output=True, timeout=30)
        Path('web-focus-host-logcat.txt').write_text(log.stdout + log.stderr)
    except (OSError, subprocess.TimeoutExpired) as error:
        Path('web-focus-host-logcat.txt').write_text(f'Unable to collect logcat: {error}\n')
output = result.stdout + result.stderr
Path('web-focus-host-instrument.txt').write_text(output)
print(output)
spec = importlib.util.spec_from_file_location('device_parser', 'woowtech/tools/woowtechbot-device-test.py')
parser = importlib.util.module_from_spec(spec)
spec.loader.exec_module(parser)
observed, problems = parser.parse_instrumentation(output, [selector])
expected = {
    'productTextareaActionClick',
    'productEditorActionClick',
    'vanillaTextareaActionClick',
    'vanillaEditorActionClick',
}
actual = set(observed)
expected_full = {selector + '#' + name for name in expected}
if actual != expected_full:
    problems.append(f'Expected {sorted(expected_full)}; got {sorted(actual)}')
if result.returncode:
    problems.append(f'adb instrumentation exit {result.returncode}')
if problems:
    raise SystemExit('; '.join(problems))
print('All four independent host ACTION_CLICK tests passed')

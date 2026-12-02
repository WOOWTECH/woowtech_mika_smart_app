#!/usr/bin/env python3
"""Run only the isolated fullscreen controller tests on a GitHub-hosted emulator."""
import importlib.util
import os
from pathlib import Path
import re
import subprocess
import sys

if os.environ.get('GITHUB_ACTIONS') != 'true':
    raise SystemExit('This test runner is restricted to GitHub Actions')
root = Path(sys.argv[1])
apks = list(root.rglob('*.apk'))
apps = [p for p in apks if p.name.endswith('-debug.apk')]
tests = [p for p in apks if p.name.endswith('-androidTest.apk')]
if len(apps) != 1 or len(tests) != 1:
    raise SystemExit(f'Expected one app and test APK, found {apks}')
for apk in (apps[0], tests[0]):
    subprocess.run(['adb', 'install', '-r', '-t', str(apk)], check=True, timeout=180)
listed = subprocess.check_output(['adb', 'shell', 'pm', 'list', 'instrumentation'], text=True, timeout=30)
matches = re.findall(r'instrumentation:(\S+)/(\S+) \(target=(\S+)\)', listed)
if len(matches) != 1:
    raise SystemExit(f'Expected one installed instrumentation: {listed}')
test_package, runner, _ = matches[0]
selector = 'com.wangzan101.mika.woowbot.BotWebFullscreenDeviceTest'
result = subprocess.run(['adb', 'shell', 'am', 'instrument', '-w', '-r', '-e', 'class', selector,
                         f'{test_package}/{runner}'], text=True, capture_output=True, timeout=600)
output = result.stdout + result.stderr
Path('fullscreen-instrument.txt').write_text(output)
print(output)
spec = importlib.util.spec_from_file_location('device_parser', 'woowtech/tools/woowtechbot-device-test.py')
parser = importlib.util.module_from_spec(spec)
spec.loader.exec_module(parser)
observed, problems = parser.parse_instrumentation(output, [selector])
expected = {
    'showBackHideAndReentryAreOneShot',
    'rejectsIneligibleBusyAndAlreadyParentedViewsWithoutDisturbingActive',
    'eligibilityFailureIsRejectedWithoutLeavingAnOverlay',
    'selectionNavigationPauseAndRecreationHaveExplicitCleanup',
    'failedAttachmentCompletesAndDetaches',
}
actual = {name.split('#', 1)[1] for name in observed}
if actual != expected:
    problems.append(f'Expected {sorted(expected)}; got {sorted(actual)}')
if result.returncode:
    problems.append(f'adb instrumentation exit {result.returncode}')
if problems:
    raise SystemExit('; '.join(problems))
print('All five fullscreen controller tests passed')

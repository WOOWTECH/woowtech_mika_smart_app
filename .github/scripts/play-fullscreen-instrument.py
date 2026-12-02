#!/usr/bin/env python3
"""Run selected Play tests on GitHub-hosted emulators, failing on omissions and skips."""
import importlib.util
import os
from pathlib import Path
import re
import subprocess
import sys

if os.environ.get('GITHUB_ACTIONS') != 'true':
    raise SystemExit('GitHub Actions only')
root = Path(sys.argv[1])
suite = sys.argv[2]
prefix = 'com.wangzan101.mika.woowbot.'
if suite == 'fullscreen':
    cls = prefix + 'BotWebFullscreenIntegrationDeviceTest'
    expected = {cls + '#' + method for method in (
        'realWebViewVideoEntersFullscreenAndBackReturnsToThePage',
        'oldOwnerHideCannotCloseTheNewServiceAndBackIsConsumed',
        'navigationAndActivityRecreationCleanUpFullscreen',
        'backgroundPauseCompletesFullscreenAndDoesNotKeepTheOverlay',
    )}
elif suite == 'regression':
    expected = {prefix + selector for selector in (
        'BotWebLoginSyntheticDeviceTest#websitePairAndEmailSessionsStayInTheirOwnProfile',
        'BotWebEntryUiSyntheticDeviceTest#manualCodeInProgressIsNotReplayedOnRecreation',
        'BotWebFilesSyntheticDeviceTest#cancellingTheSystemPickerWithoutMediaPreservesThePageAndDraft',
        'BotWebMediaSyntheticDeviceTest#b_navigationCancelsPendingConsent',
    )}
else:
    raise SystemExit('Unknown suite')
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
selectors = sorted(expected)
result = subprocess.run(['adb', 'shell', 'am', 'instrument', '-w', '-r', '-e', 'class', ','.join(selectors),
                         f'{test_package}/{runner}'], text=True, capture_output=True, timeout=900)
output = result.stdout + result.stderr
Path('play-fullscreen-instrument.txt').write_text(output)
print(output)
spec = importlib.util.spec_from_file_location('device_parser', '.github/scripts/play-native-pairing-device.py')
parser = importlib.util.module_from_spec(spec)
spec.loader.exec_module(parser)
observed, problems = parser.parse_instrumentation(output, selectors)
if set(observed) != expected:
    problems.append(f'Expected {sorted(expected)}; got {sorted(observed)}')
if result.returncode:
    problems.append(f'adb instrumentation exit {result.returncode}')
if problems:
    raise SystemExit('; '.join(problems))
print(f'All {len(expected)} {suite} tests passed')

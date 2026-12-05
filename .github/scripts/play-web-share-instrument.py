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
    matches = re.findall(r'instrumentation:(\S+)/(\S+) \(target=io\.woowtech\.assistant\.dev\)', listed)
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
    Path('play-web-share-environment.txt').write_text(json.dumps(metadata, indent=2))
    spec = importlib.util.spec_from_file_location('device_parser', '.github/scripts/web-share-results.py')
    parser = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(parser)
    suites = json.loads(Path('.github/scripts/play-web-share-cases.json').read_text())
    diagnostics = json.loads(Path('.github/scripts/play-web-share-diagnostics.json').read_text())
    # Fail before instrumentation if a cross-variant selector was copied without its source.
    source_root = Path('app/src/androidTest/java/com/wangzan101/mika/woowbot')
    for short_name in {**suites, **diagnostics}:
        if not any((source_root / (short_name + extension)).is_file() for extension in ('.kt', '.java')):
            raise SystemExit('Selected test source is absent from this variant: ' + short_name)
    if set(suites) & set(diagnostics):
        raise SystemExit('Acceptance and platform diagnostic selectors overlap')
    receipt = {'head': os.environ.get('GITHUB_SHA'), 'environment': metadata, 'suites': {}, 'diagnostics': {}}
    failures = []
    for short_name, methods in {**suites, **diagnostics}.items():
        selector = 'com.wangzan101.mika.woowbot.' + short_name
        expected = {selector + '#' + method for method in methods}
        if not expected or len(expected) != len(methods):
            raise SystemExit('Empty/duplicate expected methods for ' + short_name)
        output = ''
        code = None
        try:
            failure_probe = (['-e', 'enableFailedEditableDomChildProbe', 'true']
                             if short_name == 'BotWebNavigationComparisonDeviceTest' else [])
            result = subprocess.run([*adb, 'shell', 'am', 'instrument', '-w', '-r', '-e', 'class', selector,
                                     '-e', 'enableReaderLikeService', 'true', '-e', 'expectedProductWebView', 'preserving',
                                     *failure_probe, f'{package}/{runner}'], text=True, capture_output=True, timeout=1800 if short_name == "BotWebNavigationComparisonDeviceTest" else 900)
            output = result.stdout + result.stderr
            code = result.returncode
        except subprocess.TimeoutExpired as error:
            output = (error.stdout or b'').decode(errors='replace') if isinstance(error.stdout, bytes) else (error.stdout or '')
            failures.append(short_name + ': instrumentation timed out')
        Path(f'play-web-share-{short_name}.txt').write_text(output)
        print(output)
        observed, problems = parser.parse_results(output, expected)
        if set(observed) != expected:
            problems.append(f'Method mismatch: expected={sorted(expected)}, observed={sorted(observed)}')
        if code != 0:
            problems.append(f'Instrumentation exit={code}')
        if short_name == 'BotWebNavigationComparisonDeviceTest':
            # Fixed trials, never retry-until-green. Missing/truncated trials are infrastructure
            # failures even when JUnit already reports an assertion failure for the method.
            trial_lines = re.findall(r'^INSTRUMENTATION_STATUS: navigation_trial=(.+)$', output, re.MULTILINE)
            try:
                trials = [json.loads(line) for line in trial_lines]
                keys = [(t['action'], t['pair'], t['arm']) for t in trials]
                expected_trials = {(action, pair, arm)
                                   for action in ('editor_click', 'textarea_click', 'textarea_focus')
                                   for pair in range(4) for arm in ('immediate', 'attached_layout')}
                valid = len(keys) == 24 and set(keys) == expected_trials and all(
                    type(t.get('passed')) is bool and t.get('cleanupPassed') is True and
                    t.get('position') == (int(t['arm'] == 'attached_layout') ^ (t['pair'] % 2))
                    for t in trials)
                if not valid:
                    problems.append('Missing/invalid fixed navigation trial records')
                for action, method in [('editor_click', 'editorFirstClick'),
                                       ('textarea_click', 'textareaFirstClick'),
                                       ('textarea_focus', 'textareaFirstFocus')]:
                    failed_trial = any(not t['passed'] for t in trials if t['action'] == action)
                    if failed_trial and observed.get(selector + '#' + method) != 'failed':
                        problems.append('Failed navigation trial was not retained by JUnit: ' + method)
                receipt['navigationTrials'] = trials
                receipt['navigationFailureDiagnostic'] = {
                    'optIn': 'failure-only-dom-child',
                    'originalFailuresRetained': True,
                    'scope': 'post-timeout structural probe; mutations can affect later trials; not a baseline A/B causal comparison',
                    'probes': [json.loads(line) for line in re.findall(
                        r'^INSTRUMENTATION_STATUS: failed_editable_dom_child_probe=(.+)$', output, re.MULTILINE)],
                }
            except (ValueError, KeyError, TypeError):
                problems.append('Malformed navigation trial records')
        cohort = 'diagnostics' if short_name in diagnostics else 'suites'
        receipt[cohort][short_name] = {'expected': sorted(expected), 'observed': observed, 'problems': problems}
        if cohort == 'diagnostics':
            # Independent platform and initialization-timing comparisons retain their strict
            # assertions. A product subclass cannot repair another Activity's raw WebView.
            # Preserve assertion failures as failures; missing/duplicate/skipped/error runs
            # still block completion. Existing six vanilla acceptance controls stay required.
            normal_exit = re.findall(r'^INSTRUMENTATION_CODE: (-?\d+)$', output, re.MULTILINE) == ['-1']
            complete = code == 0 and normal_exit and set(observed) == expected and all(
                state in ('passed', 'failed') for state in observed.values())
            expected_failures = {method + ': failed' for method, state in observed.items() if state == 'failed'}
            if expected_failures:
                expected_failures.add('JUnit reported assertion failures')
            if not complete or any(problem not in expected_failures for problem in problems):
                failures.append(short_name + ': incomplete platform diagnostic run: ' + repr(problems))
        else:
            failures.extend(short_name + ': ' + problem for problem in problems)
        Path('play-web-share-receipt.json').write_text(json.dumps(receipt, ensure_ascii=False, indent=2))
    if failures:
        raise SystemExit('\n'.join(failures))
    print('All required sharing/focus methods passed; raw-platform repeat comparisons are recorded separately, including failures')


if __name__ == '__main__':
    main()

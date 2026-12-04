#!/usr/bin/env python3
"""Real installed TalkBack on a disposable Play emulator. Never connects to POCO.

No Google account, downloaded APK, or synthetic reader substitution. An absent
service is an explicit setup failure, not a skipped/passed TalkBack test. This uses
UiAutomation actions while TalkBack runs; it does not verify speech or gestures.
"""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time

PRODUCT_BASELINE = '1ed8f5fbbe88d599ae1f48366da7d2325b05ada3'
PACKAGE = 'com.google.android.marvin.talkback'
COMPONENT = PACKAGE + '/' + PACKAGE + '.TalkBackService'
ADB = ['adb', '-s', 'emulator-5554']
QA = 'io.woowtech.agent.pocomediaqa'
SETTINGS = ('enabled_accessibility_services', 'accessibility_enabled', 'touch_exploration_enabled')
CLASS = 'com.wangzan101.mika.woowbot.BotWebExistingTalkBackDeviceTest'
METHODS = ('textareaActionClickFocuses', 'editorActionClickFocuses',
           'textareaChineseCompositionAndReplacement', 'editorChineseComposition',
           'buttonActivationSubmitsOnce', 'repeatedTextareaClickPreservesComposition',
           'repeatedEditorClickPreservesComposition', 'textareaDraftSurvivesKeyboardReopen',
           'editorDraftSurvivesKeyboardReopen',
           'textareaCompositionWithoutAnotherAction', 'editorCompositionWithoutAnotherAction',
           'startedImeTextareaCompositionWithoutAnotherAction', 'startedImeEditorCompositionWithoutAnotherAction',
           'startedImeTextareaRepeatPreservesComposition', 'startedImeEditorRepeatPreservesComposition')


def adb(*args, timeout=90):
    result = subprocess.run([*ADB, *args], capture_output=True, text=True, timeout=timeout)
    if result.returncode:
        raise RuntimeError('emulator command failed: ' + repr(args) + ': ' + result.stderr)
    return result.stdout.strip()


def restore(before):
    errors = []
    for key in SETTINGS:
        try:
            if before[key] == 'null':
                adb('shell', 'settings', 'delete', 'secure', key)
            else:
                adb('shell', 'settings', 'put', 'secure', key, before[key])
        except Exception as error:
            errors.append(type(error).__name__ + ': ' + key)
    for key in SETTINGS:
        try:
            if adb('shell', 'settings', 'get', 'secure', key) != before[key]:
                errors.append('setting did not restore: ' + key)
        except Exception as error:
            errors.append(type(error).__name__ + ': verify ' + key)
    return errors



def parse_output(output):
    spec = importlib.util.spec_from_file_location('results', '.github/scripts/web-share-results.py')
    parser = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(parser)
    expected = {CLASS + '#' + method for method in METHODS}
    observed, problems = parser.parse_results(output, expected)
    return {'expected': sorted(expected), 'observed': observed,
            'missingMethods': sorted(expected - set(observed)), 'problems': problems}


def stop_qa():
    # Only the disposable QA package. Stopping host adb alone leaves am instrument alive.
    errors = []
    try:
        adb('shell', 'am', 'force-stop', QA)
    except Exception as error:
        errors.append(type(error).__name__ + ': stop QA')
    for _ in range(5):
        try:
            processes = adb('shell', 'ps', '-A', '-o', 'NAME').splitlines()
            if not processes or processes[0].strip() != 'NAME':
                raise RuntimeError('Invalid process list')
            process_gone = not any(p == QA or p.startswith(QA + ':') for p in processes)
            state = adb('shell', 'dumpsys', 'activity', 'processes', QA)
            if not state.startswith('ACTIVITY MANAGER RUNNING PROCESSES (dumpsys activity processes)'):
                raise RuntimeError('Unknown or incomplete activity dump')
            # API35 processes <package> includes dumpActiveInstruments filtered by
            # target or instrumentation package. No section means none, only after
            # validating the real dump header (unknown commands may exit zero).
            instrument_gone = '  Active instrumentation:' not in state
            if process_gone and instrument_gone:
                return {'stopped': True, 'errors': errors}
        except Exception as error:
            errors.append(type(error).__name__ + ': verify QA stop')
        time.sleep(1)
    return {'stopped': False, 'errors': errors}


def main(apk_dir):
    if os.environ.get('GITHUB_ACTIONS') != 'true':
        raise RuntimeError('GitHub disposable emulator required; refusing local/physical execution')
    receipt = {'workflowHead': os.environ['GITHUB_SHA'], 'apkSourceHead': os.environ['GITHUB_SHA'],
               'productSourceBaseline': PRODUCT_BASELINE,
               'scope': 'real TalkBack present during UiAutomation actions on synthetic HTML; not gestures/speech/POCO',
               'setupComplete': False, 'testsStarted': False, 'settingsWritten': False}
    before = None
    phase = 'emulator_admission'
    exit_code = 1
    try:
        if adb('shell', 'getprop', 'ro.kernel.qemu') != '1' or adb('shell', 'getprop', 'ro.build.version.sdk') != '35':
            raise RuntimeError('Only the fresh API 35 emulator is allowed')
        receipt['fingerprint'] = adb('shell', 'getprop', 'ro.build.fingerprint')
        receipt['webview'] = adb('shell', 'dumpsys', 'webviewupdate')
        receipt['talkBackInstalled'] = ('package:' + PACKAGE) in adb('shell', 'pm', 'list', 'packages', PACKAGE).splitlines()
        if not receipt['talkBackInstalled']:
            raise RuntimeError('Official Play emulator has no preinstalled TalkBack; no tests executed')
        phase = 'service_identity'
        info = adb('shell', 'dumpsys', 'package', PACKAGE)
        receipt['talkBackVersion'] = re.findall(r'^\s*versionName=(.+)$', info, re.M)
        declared = adb('shell', 'cmd', 'package', 'query-services', '--brief', '--components',
                       '-a', 'android.accessibilityservice.AccessibilityService', '-p', PACKAGE).splitlines()
        # PackageManager flattens a same-package service as package/.Class.
        # Normalize only that documented component form, then require exact identity.
        components = [package + '/' + (package + service if service.startswith('.') else service)
                      for line in declared if '/' in line for package, service in [line.split('/', 1)]]
        receipt['declaredServices'] = components
        if components.count(COMPONENT) != 1:
            raise RuntimeError('Expected exactly one official TalkBack service component')
        apks = list(Path(apk_dir).rglob('*.apk'))
        apps = [p for p in apks if p.name.endswith('-debug.apk')]
        tests = [p for p in apks if p.name.endswith('-androidTest.apk')]
        if len(apps) != 1 or len(tests) != 1:
            raise RuntimeError('Expected exactly one fixed app and test APK')
        receipt['apkHashes'] = {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in apks}
        phase = 'qa_install'
        for apk in (apps[0], tests[0]):
            if 'Success' not in adb('install', '-r', '-t', str(apk), timeout=180):
                raise RuntimeError('QA APK installation failed')
        matches = re.findall(r'instrumentation:(\S+)/(\S+) \(target=io\.woowtech\.agent\.pocomediaqa\)',
                             adb('shell', 'pm', 'list', 'instrumentation'))
        if len(matches) != 1:
            raise RuntimeError('Expected only the isolated QA instrumentation target')
        before = {key: adb('shell', 'settings', 'get', 'secure', key) for key in SETTINGS}
        if before['enabled_accessibility_services'] not in ('null', '') or before['accessibility_enabled'] not in ('null', '0'):
            raise RuntimeError('Fresh emulator unexpectedly has an enabled service; refusing to replace it')
        phase = 'service_enable'
        receipt['settingsWritten'] = True
        adb('shell', 'settings', 'put', 'secure', 'enabled_accessibility_services', COMPONENT)
        adb('shell', 'settings', 'put', 'secure', 'accessibility_enabled', '1')
        deadline = time.monotonic() + 45
        while time.monotonic() < deadline:
            state = adb('shell', 'dumpsys', 'accessibility')
            if PACKAGE in state and 'touchExplorationEnabled=true' in state:
                break
            time.sleep(1)
        else:
            Path('talkback-service-setup.txt').write_text(state)
            raise RuntimeError('TalkBack did not become ready within the fixed setup deadline')
        # Instrumentation independently verifies bound service identity, spoken-feedback
        # capability, touch exploration, and unchanged settings before/after each method.
        receipt['setupComplete'] = True
        phase = 'instrumentation'
        receipt['testsStarted'] = True
        run = subprocess.run([*ADB, 'shell', 'am', 'instrument', '-w', '-r', '-e', 'class', CLASS,
                              '-e', 'observeExistingTalkBack', 'true', '-e', 'expectedProductWebView', 'preserving',
                              '/'.join(matches[0])], capture_output=True, text=True, timeout=900)
        output = run.stdout + run.stderr
        Path('talkback-instrumentation.txt').write_text(output)
        phase = 'result_validation'
        receipt.update(parse_output(output))
        if run.returncode != 0:
            receipt['problems'].append('Instrumentation process exit=' + str(run.returncode))
        exit_code = int(bool(receipt['problems']))
    except subprocess.TimeoutExpired as error:
        def text(data): return data.decode(errors='replace') if isinstance(data, bytes) else (data or '')
        partial = text(error.stdout) + text(error.stderr)
        Path('talkback-timeout-' + phase + '.txt').write_text(partial)
        receipt['timeoutPhase'] = phase
        if phase == 'instrumentation':
            receipt.update(parse_output(partial))
        receipt['error'] = 'Bounded emulator command or instrumentation timeout; no retry'
    except Exception as error:
        receipt['error'] = str(error)
    finally:
        if receipt['testsStarted']:
            receipt['qaCleanup'] = stop_qa()
            if not receipt['qaCleanup']['stopped'] or receipt['qaCleanup']['errors']:
                exit_code = 1
        if before is not None and receipt['settingsWritten']:
            receipt['restorationErrors'] = restore(before)
            receipt['settingsRestored'] = not receipt['restorationErrors']
            if receipt['restorationErrors']:
                exit_code = 1
        receipt['exitCode'] = exit_code
        Path('talkback-receipt.json').write_text(json.dumps(receipt, ensure_ascii=False, indent=2) + '\n')
        print(json.dumps({k: receipt.get(k) for k in ('talkBackInstalled', 'setupComplete', 'testsStarted', 'settingsRestored', 'error', 'exitCode')}))
    return exit_code


if __name__ == '__main__':
    raise SystemExit(main(sys.argv[1]))

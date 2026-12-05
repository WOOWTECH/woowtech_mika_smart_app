#!/usr/bin/env python3
"""Play-edition QA with real installed TalkBack on a disposable Play-image emulator.

No Google account, downloaded APK, or synthetic reader substitution. An absent
service is an explicit setup failure, not a skipped/passed TalkBack test. This uses
UiAutomation actions while TalkBack runs; it does not verify speech or gestures.
"""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import time

PRODUCT_BASELINE = '9f7b1e4de3d1d328d0ca9861e87b2d559e00a448'
TEST_SOURCE = '37b314681cfe8eb1a3e36d06b065fbcbc52a0c00'
PACKAGE = 'com.google.android.marvin.talkback'
COMPONENT = PACKAGE + '/' + PACKAGE + '.TalkBackService'
ADB = ['adb', '-s', 'emulator-5554']
QA = 'io.woowtech.assistant.dev'
SETTINGS = ('enabled_accessibility_services', 'accessibility_enabled', 'touch_exploration_enabled',
            'default_input_method', 'enabled_input_methods', 'selected_input_method_subtype')
CLASS = 'com.wangzan101.mika.woowbot.BotWebExistingTalkBackDeviceTest'
# Exactly one candidate. No implicit editor/default-cohort selection.
METHOD = 'actualGboardTextareaClipboardDraftViaOnboardingButton'
SCENARIOS = ('clipboard-onboarding',)

def selected_method(field, scenario):
    if field != 'textarea' or scenario != 'clipboard-onboarding':
        raise ValueError('Only textarea clipboard-onboarding is allowed')
    return METHOD


def instrumentation_targets(output):
    return re.findall(r'instrumentation:(\S+)/(\S+) \(target=' + re.escape(QA) + r'\)', output)

GBOARD_INVENTORY_VERSION = '14.2.09.629370537-preload-x86_64'
GBOARD_KEY_DESCRIPTION = 'N'
GBOARD_EXPECTED_CHARACTER = 'N'
USE_TEST_IME = False
TEST_IME_CLASS = 'com.wangzan101.mika.woowbot.TestCompositionInputMethodService'
GBOARD_IME = 'com.google.android.inputmethod.latin/com.android.inputmethod.latin.LatinIME'


def adb(*args, timeout=90):
    # adb shell joins argument strings; quote once for the DEVICE shell, including
    # empty settings and enabled_input_methods values containing subtype semicolons.
    if args and args[0] == 'shell':
        args = ('shell', shlex.join(args[1:]))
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



def validate_build_source(data, checkout, apk_hashes, run_id, run_attempt):
    if (not isinstance(data, dict) or data.get('sourceHead') != checkout or
            data.get('productSourceBaseline') != PRODUCT_BASELINE or
            data.get('testSource') != TEST_SOURCE or data.get('apkHashes') != apk_hashes or
            data.get('runId') != run_id or data.get('runAttempt') != run_attempt):
        raise ValueError('Build source/attempt/product/test source/APK hashes differ')


def service_phases(raw):
    """Status2, within the sole JUnit method; setup/cleanup are part of that method."""
    expected = CLASS + '#' + METHOD
    block, phases, errors = {}, [], []
    active = terminal = False
    for line in raw.splitlines():
        match = re.fullmatch(r'INSTRUMENTATION_STATUS: ([^=]+)=(.*)', line)
        if match:
            if terminal or match[1] in block:
                errors.append('Duplicate or post-terminal status field')
            block[match[1]] = match[2]
        elif line.startswith('INSTRUMENTATION_STATUS_CODE:'):
            code = line.removeprefix('INSTRUMENTATION_STATUS_CODE: ')
            identity = block.get('class', '') + '#' + block.get('test', '')
            if code == '1':
                if active or terminal or identity != expected:
                    errors.append('Unexpected service phase method start')
                active = identity == expected
            if 'existing_talkback_phase' in block:
                if (not active or terminal or code != '2' or
                        (('class' in block or 'test' in block) and identity != expected)):
                    errors.append('Service phase outside exact active method/status2')
                phases.append({k: block.get(k) for k in ('existing_talkback_phase',
                    'talkback_ready', 'talkback_visible_to_app', 'touch_exploration_enabled', 'automation_flags')})
            if code not in ('1', '2'):
                active = False
            block = {}
        elif line.startswith('INSTRUMENTATION_CODE:'):
            if block or active or terminal:
                errors.append('Incomplete/duplicate service phase terminal')
            terminal = True
    if block or active or not terminal:
        errors.append('Incomplete service phase stream')
    if [p['existing_talkback_phase'] for p in phases] != [
            'before-WebView', 'product-ready', 'after-assertions', 'after-WebView-cleanup']:
        errors.append('Missing, duplicate or reordered TalkBack phases')
    if any(p['automation_flags'] != '1' or any(p[k] != 'true' for k in (
            'talkback_ready', 'talkback_visible_to_app', 'touch_exploration_enabled')) for p in phases):
        errors.append('TalkBack not ready/visible/touch-exploring with DONT_SUPPRESS')
    return phases, errors


def parse_output(output, chinese_field='textarea', scenario='clipboard-onboarding'):
    if scenario not in SCENARIOS:
        raise ValueError('Unknown keyboard scenario')
    spec = importlib.util.spec_from_file_location('results', '.github/scripts/web-share-results.py')
    parser = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(parser)
    expected = {CLASS + '#' + selected_method(chinese_field, scenario)}
    observed, problems = parser.parse_results(output, expected)
    result = {'expected': sorted(expected), 'observed': observed,
              'missingMethods': sorted(expected - set(observed)), 'problems': problems}
    spec = importlib.util.spec_from_file_location('panel_results', Path(__file__).with_name('gboard-panel-results.py'))
    audit = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(audit)
    result['panelAudit'] = audit.audit(output, chinese_field, scenario)
    problems.extend(result['panelAudit']['errors'])
    result['servicePhases'], phase_errors = service_phases(output)
    problems.extend(phase_errors)
    return result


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


def main(apk_dir, chinese_field='textarea', scenario='clipboard-onboarding', *, receipt_scope=None, receipt_identity=None):
    if scenario not in SCENARIOS:
        raise ValueError('Unknown keyboard scenario')
    method = selected_method(chinese_field, scenario)
    if os.environ.get('GITHUB_ACTIONS') != 'true':
        raise RuntimeError('GitHub disposable emulator required; refusing local/physical execution')
    receipt = {'workflowHead': os.environ['GITHUB_SHA'], 'apkSourceHead': os.environ['GITHUB_SHA'],
               'productSourceBaseline': PRODUCT_BASELINE, 'distribution': 'play', 'qaPackage': QA,
               'testSource': TEST_SOURCE,
               'scope': 'Play 9f actual Gboard body-onboarding textarea tile paste and draft reopening; '
                        'primary clip cleanup only, no history-management/toolbar repair/gestures/speech/POCO claim',
               'gboardPrivatePreferencesRestored': False, 'disposableAvdRequired': True,
               'chineseField': chinese_field, 'scenario': scenario, 'selectedMethod': CLASS + '#' + method,
               'setupComplete': False, 'testsStarted': False, 'settingsWritten': False}
    if receipt_scope is not None:
        receipt['scope'] = receipt_scope
    if receipt_identity is not None:
        if set(receipt_identity) & set(receipt):
            raise ValueError('Diagnostic identity cannot replace source/selection gates')
        receipt.update(receipt_identity)
    before = None
    test_ime = None
    test_package = None
    phase = 'emulator_admission'
    exit_code = 1
    try:
        checkout = subprocess.check_output(['git', 'rev-parse', 'HEAD'], text=True).strip()
        if checkout != os.environ['GITHUB_SHA']:
            raise ValueError('Checkout differs from workflow source')
        receipt['checkoutHead'] = checkout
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
        build_source = json.loads((Path(apk_dir) / 'build-source.json').read_text())
        validate_build_source(build_source, checkout, receipt['apkHashes'], os.environ['GITHUB_RUN_ID'], os.environ['GITHUB_RUN_ATTEMPT'])
        receipt['buildSource'] = build_source
        phase = 'qa_install'
        for apk in (apps[0], tests[0]):
            if 'Success' not in adb('install', '-r', '-t', str(apk), timeout=180):
                raise RuntimeError('QA APK installation failed')
        matches = instrumentation_targets(adb('shell', 'pm', 'list', 'instrumentation'))
        if len(matches) != 1:
            raise RuntimeError('Expected only the isolated QA instrumentation target')
        before = {key: adb('shell', 'settings', 'get', 'secure', key) for key in SETTINGS}
        receipt['settingsBefore'] = dict(before)
        if before['enabled_accessibility_services'] not in ('null', '') or before['accessibility_enabled'] not in ('null', '0'):
            raise RuntimeError('Fresh emulator unexpectedly has an enabled service; refusing to replace it')
        if before['default_input_method'] in ('null', ''):
            raise RuntimeError('Original selected keyboard missing; cannot guarantee restoration')
        test_package = matches[0][0]
        if test_package != QA + '.test':
            raise RuntimeError('Unexpected test APK package')
        test_ime = test_package + '/' + TEST_IME_CLASS
        receipt['originalIme'] = before['default_input_method']
        receipt['testImeTouched'] = False
        receipt['testImeSelected'] = False
        phase = 'stock_gboard_admission'
        if before['default_input_method'] != GBOARD_IME:
            raise RuntimeError('Fresh stock Gboard is not selected; no automatic keyboard change')
        if test_ime in adb('shell', 'ime', 'list', '-s').splitlines():
            raise RuntimeError('Synthetic test IME must remain disabled for Gboard observation')
        receipt['syntheticImeDisabledVerified'] = True
        receipt['stockGboardSelected'] = True
        info = adb('shell', 'dumpsys', 'package', 'com.google.android.inputmethod.latin')
        receipt['gboardVersion'] = re.findall(r'^\s*versionName=(.+)$', info, re.M)
        if len(receipt['gboardVersion']) != 1:
            raise RuntimeError('Cannot identify the single installed stock Gboard version')
        if receipt['gboardVersion'] != [GBOARD_INVENTORY_VERSION]:
            raise RuntimeError('Stock Gboard version differs from the fixed selector inventory')
        receipt['keyboardSelector'] = {'description': GBOARD_KEY_DESCRIPTION,
            'expectedCharacter': GBOARD_EXPECTED_CHARACTER, 'inventoryRun': 47257664800,
            'inventorySource': '906a5855927a4d857a17a4f8c7865815e3ffb548'}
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
        selectors = CLASS + '#' + method
        ime_args = ['-e', 'observeGboardKeyboard', 'true', '-e', 'gboardProbeFreshEmulator', 'true',
                    '-e', 'gboardProbeSyntheticImeDisabled', 'true',
                    '-e', 'expectedGboardKeyDescription', GBOARD_KEY_DESCRIPTION,
                    '-e', 'expectedGboardCharacter', GBOARD_EXPECTED_CHARACTER,
                    '-e', 'gboardPanelsDisposable', 'true', '-e', 'gboardClipboardOnboardingButton', 'true']
        run = subprocess.run([*ADB, 'shell', 'am', 'instrument', '-w', '-r', '-e', 'class', selectors,
                              '-e', 'observeExistingTalkBack', 'true', '-e', 'expectedProductWebView', 'preserving',
                              *ime_args,
                              '/'.join(matches[0])], capture_output=True, text=True, timeout=900)
        output = run.stdout + run.stderr
        receipt['instrumentationProcess'] = {'returnCode': run.returncode,
            'stdoutBytes': len(run.stdout.encode()), 'stderrBytes': len(run.stderr.encode())}
        Path('talkback-instrumentation.txt').write_text(output)
        phase = 'result_validation'
        receipt.update(parse_output(output, chinese_field, scenario))
        if run.returncode != 0:
            receipt['problems'].append('Instrumentation process exit=' + str(run.returncode))
            # Fresh synthetic AVD only. Read bounded crash diagnostics before cleanup;
            # do not restart, retry, or reinterpret an incomplete method as passed.
            try:
                crash = subprocess.run([*ADB, 'logcat', '-d', '-b', 'crash', '-t', '200'],
                                       capture_output=True, text=True, timeout=15)
                data = crash.stdout.encode()
                receipt['crashDiagnostic'] = {'returnCode': crash.returncode,
                    'bytes': len(data), 'truncated': len(data) > 256 * 1024}
                Path('talkback-crash.txt').write_bytes(data[:256 * 1024])
            except Exception as error:
                receipt['crashDiagnostic'] = {'errorType': type(error).__name__}
        exit_code = int(bool(receipt['problems']))
    except subprocess.TimeoutExpired as error:
        def text(data): return data.decode(errors='replace') if isinstance(data, bytes) else (data or '')
        partial = text(error.stdout) + text(error.stderr)
        Path('talkback-timeout-' + phase + '.txt').write_text(partial)
        receipt['timeoutPhase'] = phase
        if phase == 'instrumentation':
            receipt.update(parse_output(partial, chinese_field, scenario))
        receipt['error'] = 'Bounded emulator command or instrumentation timeout; no retry'
    except Exception as error:
        receipt['error'] = str(error)
    finally:
        if receipt['testsStarted'] or receipt['settingsWritten']:
            receipt['qaCleanup'] = stop_qa()
            if not receipt['qaCleanup']['stopped'] or receipt['qaCleanup']['errors']:
                exit_code = 1
        if before is not None and receipt['settingsWritten']:
            if receipt.get('qaCleanup', {}).get('stopped') is True:
                receipt['restorationErrors'] = restore(before)
                receipt['settingsRestored'] = not receipt['restorationErrors']
                if receipt['restorationErrors']:
                    exit_code = 1
            else:
                receipt['settingsRestored'] = False
                receipt['restorationErrors'] = ['QA stop not confirmed; settings restore withheld']
                exit_code = 1
        receipt['exitCode'] = exit_code
        Path('talkback-receipt.json').write_text(json.dumps(receipt, ensure_ascii=False, indent=2) + '\n')
        print(json.dumps({k: receipt.get(k) for k in ('talkBackInstalled', 'setupComplete', 'testsStarted', 'settingsRestored', 'error', 'exitCode')}))
    return exit_code


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('apk_dir')
    parser.add_argument('--chinese-field', choices=('textarea',), default='textarea')
    parser.add_argument('--scenario', choices=SCENARIOS, default='clipboard-onboarding')
    args = parser.parse_args()
    raise SystemExit(main(args.apk_dir, args.chinese_field, args.scenario))

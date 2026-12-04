#!/usr/bin/env python3
"""One original-JUnit order arm per fresh GitHub default API35 AVD.

Usage: python3 .github/scripts/webview-order-context-emulator.py APK_DIR isolated|prefix
Both arms must download the SAME build artifact into separate fresh AVDs. Compare
their APK hashes before interpreting results; this runner cannot verify its peer.
No sorter, retries, structural probe, or assertion replacement is installed.
Original legacy failure diagnostics (cache/Assist/reader observations) still run.
"""
import argparse
import collections
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import subprocess


SCRIPTS = Path(__file__).resolve().parent
CLASS = 'com.wangzan101.mika.woowbot.BotWebRealServiceProductDeviceTest'
QA = 'io.woowtech.agent.pocomediaqa'
# Exact identical Direct 1ed8f5fb / Play f76f3e72 starts, also saved by the owner in
# evidence/poco-share-input-20261203/original-product-method-order.json. These are
# class filters, NOT an order override: actual AndroidJUnitRunner starts must agree.
PREFIX = (
    'focusedTextareaActionClickReopensIme',
    'nonEditableButtonActionClickActivatesExactlyOnce',
    'committedEditorDraftSurvivesImeReopen',
    'contrastTextareaTouch',
    'contrastEditorActionClick',
    'contrastEditorActionFocus',
    'nonEditableButtonTouchActivatesExactlyOnce',
    'accessibleControlsExposeStateAndCanSubmitChineseText',
    'repeatedEditorActionClickPreservesComposition',
    'chineseCompositionReachesContentEditable',
    'contrastEditorTouch',
    'contrastTextareaActionClick',
    'contrastTextareaActionFocus',
    'chineseCompositionAndReplacementReachTextarea',
)
TARGET = PREFIX[-1]
PROVIDER = ('com.android.webview', '124.0.6367.219')


def module(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    value = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(value)
    return value


def expected_order(arm):
    if arm not in ('isolated', 'prefix'):
        raise ValueError('Unknown arm')
    return [CLASS + '#' + name for name in (PREFIX if arm == 'prefix' else (TARGET,))]


def parse_order_results(output, arm):
    """Offline parser. A genuine target assertion failure may be valid contrast data,
    but remains failed in observed/parserProblems and in the runner exit status.
    """
    expected = expected_order(arm)
    parser = module('order_context_results', SCRIPTS / 'web-share-results.py')
    observed, problems = parser.parse_results(output, set(expected))
    starts, current = [], {}
    for line in output.splitlines():
        field = re.fullmatch(r'INSTRUMENTATION_STATUS: (class|test)=(.*)', line)
        if field:
            current[field[1]] = field[2]
        code = re.fullmatch(r'INSTRUMENTATION_STATUS_CODE: (-?\d+)', line)
        if code:
            if code[1] == '1' and 'class' in current and 'test' in current:
                starts.append(current['class'] + '#' + current['test'])
            current = {}
    # Exclude only explicit assertion-failure reports from structural errors. Errors,
    # skips, class setup/teardown failures, missing/duplicate starts and terminals fail.
    assertion_reports = {name + ': failed' for name, result in observed.items() if result == 'failed'}
    if assertion_reports:
        assertion_reports.add('JUnit reported assertion failures')
    structural = [problem for problem in problems if problem not in assertion_reports]
    order_matches = starts == expected
    if not order_matches:
        structural.append('Actual JUnit start order differs from the fixed arm')
    prefix_passed = all(observed.get(name) == 'passed' for name in expected[:-1])
    target_status = observed.get(CLASS + '#' + TARGET)
    return {
        'expectedStartOrder': expected, 'actualStartOrder': starts,
        'startOrderMatches': order_matches, 'observed': observed,
        'parserProblems': problems, 'structuralErrors': structural,
        'terminalCodes': re.findall(r'^INSTRUMENTATION_CODE: (-?\d+)$', output, re.M),
        'missingMethods': [name for name in expected if name not in observed],
        'methodCounts': dict(collections.Counter(observed.values())),
        'prefixRequiredCount': len(expected) - 1,
        'prefixAllPassed': prefix_passed if arm == 'prefix' else None,
        'targetStatus': target_status,
        'methodContrastEligible': not structural and prefix_passed and target_status in ('passed', 'failed'),
        'assertionFailuresReclassifiedAsPass': False,
    }


def text(value):
    return value.decode(errors='replace') if isinstance(value, bytes) else (value or '')


def main(apk_dir, arm):
    expected = expected_order(arm)
    log_path = Path(f'order-context-{arm}-instrumentation.txt')
    receipt_path = Path(f'order-context-{arm}-receipt.json')
    receipt = {
        'schema': 1, 'arm': arm, 'sourceHead': os.environ.get('GITHUB_SHA'),
        'selector': ','.join(expected), 'expectedStartOrder': expected,
        'scope': 'original JUnit order-context contrast; not a repair or native cache proof',
        'freshAvdPerArmRequired': True, 'sameApkAcrossArmsVerified': False,
        'crossArmComparisonRequiresIdenticalApkHashes': True,
        'originalOrderHeads': ['1ed8f5fbbe88d599ae1f48366da7d2325b05ada3',
                               'f76f3e722bad1f9ce66b74bcde251ae89d825e85'],
        'structuralProbeEnabled': False,
        'legacyFailureDiagnostics': 'unchanged; cache/Assist/reader observations after original timeout',
        'testsStarted': False, 'contrastEligible': False,
    }
    before, common = None, None
    qa_touched = False
    output = ''
    phase = 'emulator_admission'
    exit_code = 1
    try:
        if os.environ.get('GITHUB_ACTIONS') != 'true':
            raise RuntimeError('Only the disposable GitHub emulator is permitted')
        if not re.fullmatch(r'[0-9a-f]{40}', receipt['sourceHead'] or ''):
            raise RuntimeError('Exact workflow head required')
        common = module('order_context_common', SCRIPTS / 'webview-talkback-emulator.py')
        if common.QA != QA or common.ADB != ['adb', '-s', 'emulator-5554']:
            raise RuntimeError('Unexpected shared emulator/QA scope')
        adb = common.adb
        receipt['productSourceBaseline'] = common.PRODUCT_BASELINE
        if adb('shell', 'getprop', 'ro.kernel.qemu') != '1' or adb('shell', 'getprop', 'ro.build.version.sdk') != '35':
            raise RuntimeError('Fresh API35 emulator required')
        receipt['fingerprint'] = adb('shell', 'getprop', 'ro.build.fingerprint')
        receipt['webview'] = adb('shell', 'dumpsys', 'webviewupdate')
        providers = re.findall(r'Current WebView package \(name, version\): \(([^,]+), ([^)]+)\)', receipt['webview'])
        if providers != [PROVIDER]:
            raise RuntimeError('Original default-image WebView provider required')
        receipt['provider'] = {'package': PROVIDER[0], 'version': PROVIDER[1]}
        installed = set(adb('shell', 'pm', 'list', 'packages').splitlines())
        if any('package:' + p in installed for p in (QA, QA + '.test', 'com.google.android.gms', 'com.android.vending')):
            raise RuntimeError('Fresh default AVD without prior QA/Google Play packages required')
        before = {k: adb('shell', 'settings', 'get', 'secure', k) for k in common.SETTINGS}
        receipt['settingsBefore'] = before
        if before['enabled_accessibility_services'] not in ('null', '') or before['accessibility_enabled'] not in ('null', '0'):
            raise RuntimeError('Refusing existing enabled accessibility services')
        phase = 'apk_admission'
        apks = sorted(Path(apk_dir).rglob('*.apk'))
        apps = [p for p in apks if p.name.endswith('-debug.apk')]
        tests = [p for p in apks if p.name.endswith('-androidTest.apk')]
        if len(apks) != 2 or len(apps) != 1 or len(tests) != 1:
            raise RuntimeError('Exactly one same-artifact app and test APK required')
        receipt['apkHashes'] = {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in apks}
        phase = 'qa_install'
        qa_touched = True
        for apk in (apps[0], tests[0]):
            if 'Success' not in adb('install', '-r', '-t', str(apk), timeout=180):
                raise RuntimeError('QA installation failed')
        matches = re.findall(r'instrumentation:(\S+)/(\S+) \(target=io\.woowtech\.agent\.pocomediaqa\)',
                             adb('shell', 'pm', 'list', 'instrumentation'))
        if len(matches) != 1 or matches[0] != (QA + '.test', 'androidx.test.runner.AndroidJUnitRunner'):
            raise RuntimeError('Exact isolated AndroidJUnitRunner required')
        phase = 'instrumentation'
        receipt['testsStarted'] = True
        receipt['instrumentationArgs'] = {'class': receipt['selector'], 'enableReaderLikeService': 'true',
                                          'expectedProductWebView': 'preserving'}
        try:
            run = subprocess.run([*common.ADB, 'shell', 'am', 'instrument', '-w', '-r',
                '-e', 'class', receipt['selector'], '-e', 'enableReaderLikeService', 'true',
                '-e', 'expectedProductWebView', 'preserving', '/'.join(matches[0])],
                capture_output=True, text=True, timeout=900)
            output = run.stdout + run.stderr
            receipt['processExitCode'] = run.returncode
        except subprocess.TimeoutExpired as error:
            output = text(error.stdout) + text(error.stderr)
            receipt['timeout'] = True
        finally:
            log_path.write_text(output)
        phase = 'receipt_parse'
        receipt.update(parse_order_results(output, arm))
        exit_code = int(bool(receipt['parserProblems']) or bool(receipt['structuralErrors']) or
                        receipt.get('processExitCode') != 0 or bool(receipt.get('timeout')))
    except Exception as error:
        receipt['runnerError'] = str(error)
        receipt['runnerErrorType'] = type(error).__name__
        receipt['failurePhase'] = phase
        exit_code = 1
    finally:
        # Cleanup and each settings restoration must still be attempted independently.
        if qa_touched:
            try:
                receipt['qaCleanup'] = common.stop_qa()
            except Exception as error:
                receipt['qaCleanup'] = {'stopped': False, 'errors': [type(error).__name__]}
            if receipt['qaCleanup'] != {'stopped': True, 'errors': []}:
                exit_code = 1
        if before is not None:
            try:
                receipt['restorationErrors'] = common.restore(before)
            except Exception as error:
                receipt['restorationErrors'] = [type(error).__name__]
            receipt['settingsRestored'] = not receipt['restorationErrors']
            if receipt['restorationErrors']:
                exit_code = 1
        # Never associate an old arm log with a setup failure in this invocation.
        log_path.write_text(output)
        receipt['rawInstrumentationLog'] = log_path.name
        receipt['rawLogSha256'] = hashlib.sha256(log_path.read_bytes()).hexdigest()
        receipt['contrastEligible'] = bool(receipt.get('methodContrastEligible')) and (
            receipt.get('processExitCode') == 0 and not receipt.get('timeout') and
            'runnerError' not in receipt and receipt.get('settingsRestored') is True and
            receipt.get('qaCleanup') == {'stopped': True, 'errors': []})
        receipt['exitCode'] = exit_code
        receipt_path.write_text(json.dumps(receipt, ensure_ascii=False, indent=2) + '\n')
        print(json.dumps({k: receipt.get(k) for k in
              ('arm', 'testsStarted', 'methodCounts', 'targetStatus', 'contrastEligible', 'runnerError', 'exitCode')}))
    return exit_code


if __name__ == '__main__':
    args = argparse.ArgumentParser(description=__doc__)
    args.add_argument('apk_dir')
    args.add_argument('arm', choices=('isolated', 'prefix'))
    options = args.parse_args()
    raise SystemExit(main(options.apk_dir, options.arm))

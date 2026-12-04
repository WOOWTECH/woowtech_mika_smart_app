#!/usr/bin/env python3
"""One bounded host-lifecycle arm per fresh GitHub default API35 AVD.

Usage: python3 .github/scripts/webview-host-lifecycle-emulator.py APK_DIR cold|idle12
Download the SAME app/test artifact for both fresh AVDs. Compare hashes, source,
provider and fingerprint externally; this runner cannot attest its peer. No retry,
input injection or assertion replacement. Idle cycles still read DOM/native state.
"""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import subprocess

SCRIPTS = Path(__file__).resolve().parent
CLASS = 'com.wangzan101.mika.woowbot.BotWebHostLifecycleDeviceTest'
QA = 'io.woowtech.agent.pocomediaqa'
METHODS = {'cold': 'coldTextareaActionFocus', 'idle12': 'textareaActionFocusAfterTwelveIdleHosts'}
PROVIDER = ('com.android.webview', '124.0.6367.219')


def module(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    value = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(value)
    return value


def selector(arm):
    return CLASS + '#' + METHODS[arm]


def parse_lifecycle_results(output, arm):
    """Pure/offline parsing. Valid failed target data stays failed, with nonzero exit.
    Missing/duplicate/class failures or an unclean predecessor cannot be eligible.
    """
    expected = selector(arm)
    idle_count = 12 if arm == 'idle12' else 0
    parser = module('host_lifecycle_results', SCRIPTS / 'web-share-results.py')
    observed, problems = parser.parse_results(output, {expected})
    assertion_reports = {expected + ': failed', 'JUnit reported assertion failures'} if observed.get(expected) == 'failed' else set()
    structural = [p for p in problems if p not in assertion_reports]
    records = {key: [] for key in ('host_lifecycle_cycle', 'host_lifecycle_summary', 'host_lifecycle_class_cleanup')}
    record_order = []
    active = False
    method_completed = False
    current = {}
    pending = []
    terminal = False
    for line in output.splitlines():
        field = re.fullmatch(r'INSTRUMENTATION_STATUS: (class|test)=(.*)', line)
        if field:
            current[field[1]] = field[2]
        for key in records:
            prefix = 'INSTRUMENTATION_STATUS: ' + key + '='
            if line.startswith(prefix):
                try:
                    value = json.loads(line[len(prefix):])
                    if not isinstance(value, dict) or value.get('schema') != 1:
                        raise ValueError('Unexpected schema')
                    pending.append((key, value))
                    if terminal:
                        structural.append('Lifecycle receipt after terminal result')
                except (ValueError, TypeError):
                    structural.append('Malformed ' + key)
        code = re.fullmatch(r'INSTRUMENTATION_STATUS_CODE: (-?\d+)', line)
        if code:
            if pending:
                if code[1] != '2' or len(pending) != 1:
                    structural.append('Lifecycle receipt lacks one diagnostic status')
                for key, value in pending:
                    if key != 'host_lifecycle_class_cleanup' and not active:
                        structural.append('Cycle/summary outside selected method')
                    if key == 'host_lifecycle_class_cleanup' and (active or not method_completed or terminal):
                        structural.append('Class cleanup must follow method completion and precede terminal result')
                    records[key].append(value)
                    record_order.append(key)
                pending = []
            if code[1] == '1' and current.get('class', '') + '#' + current.get('test', '') == expected:
                active = True
            elif code[1] not in ('1', '2') and 'test' in current:
                active = False
                if current.get('class', '') + '#' + current['test'] == expected:
                    method_completed = True
            current = {}
        if line.startswith('INSTRUMENTATION_CODE:'):
            terminal = True
    if pending:
        structural.append('Unterminated lifecycle receipt')
    cycles = records['host_lifecycle_cycle']
    summaries = records['host_lifecycle_summary']
    cleanup = records['host_lifecycle_class_cleanup']
    if record_order != ['host_lifecycle_cycle'] * (idle_count + 1) + ['host_lifecycle_summary', 'host_lifecycle_class_cleanup']:
        structural.append('Lifecycle receipt order differs from fixed arm')
    if len(summaries) != 1 or len(cleanup) != 1:
        structural.append('Exactly one summary and class cleanup required')
    summary = summaries[0] if len(summaries) == 1 else {}
    if len(cycles) != idle_count + 1:
        structural.append('Fixed lifecycle cycle count incomplete or duplicated')
    if summary.get('arm') != arm or summary.get('plannedIdleHosts') != idle_count or summary.get('attemptedCycles') != len(cycles):
        structural.append('Summary arm/count mismatch')
    if summary.get('originalTarget') != 'contrastTextareaActionFocus' or summary.get('failureRecovery') is not False:
        structural.append('Original target/recovery contract mismatch')
    for flag in ('profileDeletionVerified', 'internalImeCallbacksObserved', 'originalJUnitTimingReproduced'):
        if summary.get(flag) is not False:
            structural.append('Unsupported claim: ' + flag)

    def idle_boundary(value):
        if not isinstance(value, dict):
            return False
        dom = value.get('dom', {})
        return (all(value.get(k) is True for k in ('attached', 'shown', 'windowFocus', 'selectedImeMatchesStock')) and
                value.get('imeVisible') is False and value.get('imeWindows') == 0 and
                isinstance(dom, dict) and all(dom.get(k) is True for k in ('synthetic', 'bodyActive', 'emptyFields')) and
                all(dom.get(k) == 0 for k in ('events', 'focusEvents', 'submits', 'buttons')))

    predecessors_passed = len(cycles) == idle_count + 1
    all_cleanup = True
    for index, cycle in enumerate(cycles):
        is_target = index == idle_count
        lifecycle = cycle.get('lifecycle', {})
        if cycle.get('index') != index or cycle.get('arm') != arm or cycle.get('kind') != ('target' if is_target else 'idle_host'):
            structural.append('Cycle identity/order mismatch')
        clean = (all(cycle.get(k) is True for k in ('cleanupPassed', 'registryRestored', 'callbacksRemoved')) and
                 isinstance(lifecycle, dict) and lifecycle.get('attachedAtCapture') is True and
                 all(lifecycle.get(k) == 1 for k in ('created', 'destroyed', 'detached')) and
                 all(lifecycle.get(k) == 0 for k in ('reattached', 'unexpectedActivities')))
        all_cleanup = all_cleanup and clean
        admission = (cycle.get('setupPassed') is True and cycle.get('freshProfile') is True and
                     cycle.get('manualConnections') == 0 and cycle.get('inputInjection') is False and
                     idle_boundary(cycle.get('before')))
        if not admission or not clean:
            structural.append('Cycle admission/lifecycle/cleanup failed at ' + str(index))
        if not is_target:
            good = (cycle.get('passed') is True and cycle.get('targetInvoked') is False and
                    cycle.get('targetStatus') == 'not_run' and cycle.get('phase') == 'idle_before_close' and
                    idle_boundary(cycle.get('beforeClose')) and admission and clean)
            predecessors_passed = predecessors_passed and good
            if not good:
                structural.append('Idle predecessor failed at ' + str(index))
        elif (cycle.get('targetInvoked') is not True or cycle.get('phase') != 'original_target' or
              cycle.get('targetStatus') != summary.get('targetStatus')):
            structural.append('Target was not invoked exactly once after admission')
    target_status = summary.get('targetStatus')
    if (summary.get('idleHostsPassed') != idle_count or summary.get('allPredecessorsPassed') is not True or
            summary.get('targetInvoked') is not True):
        structural.append('Predecessors incomplete or target not invoked')
    if target_status not in ('passed', 'failed') or observed.get(expected) != target_status:
        structural.append('JUnit and target status mismatch')
    if summary.get('passed') is not (target_status == 'passed'):
        structural.append('Summary pass status mismatch')
    if cycles and cycles[-1].get('passed') is not (target_status == 'passed'):
        structural.append('Target cycle pass status mismatch')
    if len(cleanup) != 1 or cleanup[0].get('passed') is not True:
        structural.append('Reader class restoration failed or missing')
    return {
        'observed': observed, 'parserProblems': problems, 'structuralErrors': structural,
        'cycles': cycles, 'summary': summary, 'classCleanup': cleanup,
        'idleHostsRequired': idle_count, 'predecessorsAllPassed': predecessors_passed,
        'targetStatus': target_status, 'allCycleCleanupPassed': all_cleanup,
        'methodContrastEligible': not structural and predecessors_passed and target_status in ('passed', 'failed'),
        'assertionFailuresReclassifiedAsPass': False,
    }


def text(value):
    return value.decode(errors='replace') if isinstance(value, bytes) else (value or '')


def main(apk_dir, arm):
    log_path = Path(f'host-lifecycle-{arm}-instrumentation.txt')
    receipt_path = Path(f'host-lifecycle-{arm}-receipt.json')
    receipt = {
        'schema': 1, 'arm': arm, 'sourceHead': os.environ.get('GITHUB_SHA'), 'selector': selector(arm),
        'scope': 'fixed host/profile lifecycle diagnostic; not original JUnit timing or product repair',
        'freshAvdPerArmRequired': True, 'sameApkAcrossArmsVerified': False,
        'crossArmComparisonRequiresIdenticalApkHashes': True,
        'structuralProbeEnabled': False,
        'legacyFailureDiagnostics': 'unchanged cache/Assist/reader observations after original target timeout',
        'testsStarted': False, 'contrastEligible': False,
    }
    before, common = None, None
    qa_touched, output, phase, exit_code = False, '', 'emulator_admission', 1
    try:
        if os.environ.get('GITHUB_ACTIONS') != 'true' or not re.fullmatch(r'[0-9a-f]{40}', receipt['sourceHead'] or ''):
            raise RuntimeError('Only disposable GitHub emulator with exact workflow head is permitted')
        common = module('host_lifecycle_common', SCRIPTS / 'webview-talkback-emulator.py')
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
        if before['default_input_method'] != 'com.android.inputmethod.latin/.LatinIME':
            raise RuntimeError('Stock default LatinIME required')
        receipt['showImeWithHardKeyboard'] = adb('shell', 'settings', 'get', 'secure', 'show_ime_with_hard_keyboard')
        if receipt['showImeWithHardKeyboard'] != '1':
            raise RuntimeError('Existing experiment keyboard environment required; no settings override')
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
        if matches != [(QA + '.test', 'androidx.test.runner.AndroidJUnitRunner')]:
            raise RuntimeError('Exact isolated AndroidJUnitRunner required')
        phase = 'instrumentation'
        receipt['testsStarted'] = True
        args = {'class': receipt['selector'], 'enableReaderLikeService': 'true',
                'expectedProductWebView': 'preserving', 'enableHostLifecycleDiagnostic': 'true'}
        receipt['instrumentationArgs'] = args
        command = [*common.ADB, 'shell', 'am', 'instrument', '-w', '-r']
        for key, value in args.items():
            command += ['-e', key, value] # All values above are fixed tokens; no user/device text.
        try:
            run = subprocess.run([*command, '/'.join(matches[0])], capture_output=True, text=True, timeout=900)
            output = run.stdout + run.stderr
            receipt['processExitCode'] = run.returncode
        except subprocess.TimeoutExpired as error:
            output = text(error.stdout) + text(error.stderr)
            receipt['timeout'] = True
        finally:
            log_path.write_text(output)
        phase = 'receipt_parse'
        receipt.update(parse_lifecycle_results(output, arm))
        exit_code = int(bool(receipt['parserProblems']) or bool(receipt['structuralErrors']) or
                        receipt.get('processExitCode') != 0 or bool(receipt.get('timeout')))
    except Exception as error:
        receipt.update(runnerError=str(error), runnerErrorType=type(error).__name__, failurePhase=phase)
        exit_code = 1
    finally:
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
        log_path.write_text(output) # Never leave an older log associated with this invocation.
        receipt['rawInstrumentationLog'] = log_path.name
        receipt['rawLogSha256'] = hashlib.sha256(log_path.read_bytes()).hexdigest()
        receipt['contrastEligible'] = bool(receipt.get('methodContrastEligible')) and (
            receipt.get('processExitCode') == 0 and not receipt.get('timeout') and
            'runnerError' not in receipt and receipt.get('settingsRestored') is True and
            receipt.get('qaCleanup') == {'stopped': True, 'errors': []})
        receipt['exitCode'] = exit_code
        receipt_path.write_text(json.dumps(receipt, ensure_ascii=False, indent=2) + '\n')
        print(json.dumps({k: receipt.get(k) for k in
              ('arm', 'testsStarted', 'targetStatus', 'contrastEligible', 'runnerError', 'exitCode')}))
    return exit_code


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('apk_dir')
    parser.add_argument('arm', choices=tuple(METHODS))
    args = parser.parse_args()
    raise SystemExit(main(args.apk_dir, args.arm))

#!/usr/bin/env python3
"""One bounded host-lifecycle arm per fresh GitHub default API35 AVD.

Usage: python3 .github/scripts/webview-host-lifecycle-emulator.py APK_DIR cold|idle12|reuse12|native12
idle12 retains its original 13-fresh-profile semantics; reuse12 uses one profile.
native12 keeps one service disabled for 12 native-only hosts, then enables once for the target.
Download the SAME app/test artifact for each fresh AVD. Compare hashes, source,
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
METHODS = {'cold': 'coldTextareaActionFocus', 'idle12': 'textareaActionFocusAfterTwelveIdleHosts',
           'reuse12': 'textareaActionFocusAfterTwelveSameProfileHosts',
           'native12': 'textareaActionFocusAfterTwelveNativeHosts',
           'focus-sham': 'textareaAfterTwelveHostsWithNativeFocusSham',
           'focus-request': 'textareaAfterTwelveHostsWithNativeFocusRequest',
           'title-sham': 'textareaAfterTwelveHostsWithTitleSham',
           'title-update': 'textareaAfterTwelveHostsWithTitleUpdate'}
PROVIDER = ('com.android.webview', '124.0.6367.219')


def module(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    value = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(value)
    return value


def selector(arm):
    return CLASS + '#' + METHODS[arm]


def parse_lifecycle_results(output, arm, required_schema=None):
    """Pure/offline parsing. Valid failed target data stays failed, with nonzero exit.
    Missing/duplicate/class failures or an unclean predecessor cannot be eligible.
    """
    expected = selector(arm)
    idle_count = 0 if arm == 'cold' else 12
    native_arm = arm == 'native12'
    focus_arm = arm in ('focus-sham', 'focus-request')
    title_arm = arm in ('title-sham', 'title-update')
    reuse = arm in ('reuse12', 'native12') or focus_arm or title_arm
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
                    allowed_schemas = (1,) if key == 'host_lifecycle_class_cleanup' else (1, 2, 3)
                    if not isinstance(value, dict) or type(value.get('schema')) is not int or value['schema'] not in allowed_schemas:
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
    schema = summary.get('schema')
    # Preserve offline interpretation of original cold/idle12 schema1 evidence.
    # Native-only receipts additionally require schema3; never reinterpret a WebView
    # predecessor as a native-only one using historical schema1/2 receipts.
    if ((required_schema is not None and schema != required_schema) or
            ((arm == 'reuse12' or focus_arm or title_arm) and schema != 2) or
            (native_arm and schema != 3) or (not native_arm and schema == 3) or
            any(c.get('schema') != schema for c in cycles)):
        structural.append('Lifecycle schema contract mismatch')
    if len(cycles) != idle_count + 1:
        structural.append('Fixed lifecycle cycle count incomplete or duplicated')
    if summary.get('arm') != arm or summary.get('plannedIdleHosts') != idle_count or summary.get('attemptedCycles') != len(cycles):
        structural.append('Summary arm/count mismatch')
    if summary.get('originalTarget') != 'contrastTextareaActionFocus' or summary.get('failureRecovery') is not False:
        structural.append('Original target/recovery contract mismatch')
    for flag in ('profileDeletionVerified', 'internalImeCallbacksObserved', 'originalJUnitTimingReproduced'):
        if summary.get(flag) is not False:
            structural.append('Unsupported claim: ' + flag)
    if schema in (2, 3):
        unique_count = 1 if reuse else idle_count + 1
        if (summary.get('profileMode') != ('reuse' if reuse else 'fresh') or
                any(type(summary.get(k)) is not int or summary[k] != unique_count
                    for k in ('uniqueProfiles', 'uniqueServices')) or
                summary.get('borrowedServiceRemoved') is not reuse or
                summary.get('outerRegistryRestored') is not True or summary.get('outerCleanupPassed') is not True):
            structural.append('Outer profile ownership/count/cleanup contract failed')
    if native_arm:
        if (any(type(summary.get(k)) is not int or summary[k] != expected_count
                for k, expected_count in (('nativeOnlyPredecessors', 12), ('disableAttempts', 1), ('enableAttempts', 1))) or
                summary.get('providerUninitializedProven') is not False):
            structural.append('Native-only predecessor/enable-once contract failed')

    def idle_boundary(value):
        if not isinstance(value, dict):
            return False
        dom = value.get('dom', {})
        return (all(value.get(k) is True for k in ('attached', 'shown', 'windowFocus', 'selectedImeMatchesStock')) and
                value.get('imeVisible') is False and value.get('imeWindows') == 0 and
                isinstance(dom, dict) and all(dom.get(k) is True for k in ('synthetic', 'bodyActive', 'emptyFields')) and
                all(dom.get(k) == 0 for k in ('events', 'focusEvents', 'submits', 'buttons')))

    def native_boundary(value):
        return (isinstance(value, dict) and value.get('scope') == 'native_decor' and
                value.get('domObserved') is False and 'dom' not in value and
                all(value.get(k) is True for k in ('attached', 'shown', 'windowFocus', 'selectedImeMatchesStock')) and
                value.get('imeVisible') is False and value.get('imeWindows') == 0 and
                type(value.get('webViewCount')) is int and value['webViewCount'] == 0 and
                type(value.get('nativeNodes')) is int and 1 < value['nativeNodes'] <= 256 and
                type(value.get('composeViews')) is int and value['composeViews'] == 1)

    predecessors_passed = len(cycles) == idle_count + 1
    all_cleanup = True
    for index, cycle in enumerate(cycles):
        is_target = index == idle_count
        native_predecessor = native_arm and not is_target
        boundary_check = native_boundary if native_predecessor else idle_boundary
        lifecycle = cycle.get('lifecycle', {})
        if cycle.get('index') != index or cycle.get('arm') != arm or cycle.get('kind') != ('target' if is_target else 'idle_host'):
            structural.append('Cycle identity/order mismatch')
        clean = (all(cycle.get(k) is True for k in ('cleanupPassed', 'registryRestored', 'callbacksRemoved')) and
                 isinstance(lifecycle, dict) and lifecycle.get('attachedAtCapture') is True and
                 all(lifecycle.get(k) == 1 for k in ('created', 'destroyed', 'detached')) and
                 all(lifecycle.get(k) == 0 for k in ('reattached', 'unexpectedActivities')))
        all_cleanup = all_cleanup and clean
        profile_valid = cycle.get('freshProfile') is (not reuse or index == 0)
        if schema in (2, 3):
            profile_valid = (profile_valid and cycle.get('profileMode') == ('reuse' if reuse else 'fresh') and
                             cycle.get('borrowedService') is reuse and
                             cycle.get('cycleBaselineIncludesBorrowed') is reuse and
                             cycle.get('profileIdentityVerified') is True and
                             type(cycle.get('profileOrdinal')) is int and cycle['profileOrdinal'] == (0 if reuse else index) and
                             all(type(cycle.get(k)) is int and cycle[k] == (1 if reuse else index + 1)
                                 for k in ('uniqueProfiles', 'uniqueServices')))
            clean = clean and isinstance(lifecycle, dict) and lifecycle.get('savedInstanceStateNull') is True
            all_cleanup = all_cleanup and clean
        if native_arm:
            profile_valid = (profile_valid and cycle.get('serviceEnabled') is is_target and
                             cycle.get('hostKind') == ('native_only' if native_predecessor else 'webview') and
                             cycle.get('nativeScenarioResumed') is native_predecessor)
            if native_predecessor:
                clean = (clean and isinstance(lifecycle, dict) and lifecycle.get('observedViewKind') == 'decor' and
                         type(lifecycle.get('nativeAfterCloseWebViews')) is int and lifecycle['nativeAfterCloseWebViews'] == 0 and
                         lifecycle.get('nativeDetachedVerified') is True)
            elif isinstance(lifecycle, dict) and 'observedViewKind' in lifecycle:
                clean = False  # Target must retain the original WebView detach observation.
            all_cleanup = all_cleanup and clean
        admission = (cycle.get('setupPassed') is True and profile_valid and
                     cycle.get('manualConnections') == 0 and cycle.get('inputInjection') is False and
                     boundary_check(cycle.get('before')))
        if not admission or not clean:
            structural.append('Cycle admission/lifecycle/cleanup failed at ' + str(index))
        if not is_target:
            good = (cycle.get('passed') is True and cycle.get('targetInvoked') is False and
                    cycle.get('targetStatus') == 'not_run' and cycle.get('phase') == 'idle_before_close' and
                    boundary_check(cycle.get('beforeClose')) and admission and clean)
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
    result = {
        'observed': observed, 'parserProblems': problems, 'structuralErrors': structural,
        'cycles': cycles, 'summary': summary, 'classCleanup': cleanup,
        'idleHostsRequired': idle_count, 'predecessorsAllPassed': predecessors_passed,
        'targetStatus': target_status, 'allCycleCleanupPassed': all_cleanup,
        'methodContrastEligible': not structural and predecessors_passed and target_status in ('passed', 'failed'),
        'assertionFailuresReclassifiedAsPass': False,
    }
    if focus_arm:
        probe = module('native_focus_probe_results', SCRIPTS / 'native-focus-probe-results.py')
        result['nativeFocusProbeAudit'] = probe.audit(output, expected,
            'sham' if arm == 'focus-sham' else 'request_focus', result)
        structural.extend(result['nativeFocusProbeAudit']['errors'])
        result['methodContrastEligible'] = result['methodContrastEligible'] and not structural
    if title_arm:
        probe = module('title_probe_results', SCRIPTS / 'title-probe-results.py')
        result['titleProbeAudit'] = probe.audit(output, expected,
            'sham' if arm == 'title-sham' else 'title_only', result)
        structural.extend(result['titleProbeAudit']['errors'])
        result['methodContrastEligible'] = result['methodContrastEligible'] and not structural
    return result


def text(value):
    return value.decode(errors='replace') if isinstance(value, bytes) else (value or '')


def main(apk_dir, arm, replica=0):
    if replica not in (0, 1, 2) or (replica and arm not in ('title-sham', 'title-update')):
        raise ValueError('Only two predeclared title replications are supported')
    log_path = Path(f'host-lifecycle-{arm}-instrumentation.txt')
    receipt_path = Path(f'host-lifecycle-{arm}-receipt.json')
    receipt = {
        'schema': 1, 'arm': arm, 'replica': replica, 'sourceHead': os.environ.get('GITHUB_SHA'), 'selector': selector(arm),
        'scope': 'fixed host/profile lifecycle diagnostic; not original JUnit timing or product repair',
        'freshAvdPerArmRequired': True, 'sameApkAcrossArmsVerified': False,
        'crossArmComparisonRequiresIdenticalApkHashes': True,
        'structuralProbeEnabled': False,
        'legacyFailureDiagnostics': 'unchanged cache/Assist/reader observations after original target timeout',
        'testsStarted': False, 'contrastEligible': False,
    }
    if arm in ('focus-sham', 'focus-request'):
        receipt['legacyFailureDiagnostics'] = 'replaced by one bounded failure-only native focus/sham probe; original assertion retained'
    if arm in ('title-sham', 'title-update'):
        receipt['legacyFailureDiagnostics'] = 'replaced by one bounded failure-only title/sham probe; original assertion retained'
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
        if arm in ('focus-sham', 'focus-request'):
            args['enableFailedEditableNativeFocusProbe'] = 'true'
        if arm in ('title-sham', 'title-update'):
            args['enableFailedEditableTitleProbe'] = 'true'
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
        receipt.update(parse_lifecycle_results(output, arm, required_schema=3 if arm == 'native12' else 2))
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
        if arm in ('focus-sham', 'focus-request'):
            receipt['nativeFocusProbeContrastEligible'] = receipt['contrastEligible'] and bool(
                receipt.get('nativeFocusProbeAudit', {}).get('probeContrastEligible'))
        if arm in ('title-sham', 'title-update'):
            receipt['titleProbeContrastEligible'] = receipt['contrastEligible'] and bool(
                receipt.get('titleProbeAudit', {}).get('probeContrastEligible'))
        receipt['exitCode'] = exit_code
        receipt_path.write_text(json.dumps(receipt, ensure_ascii=False, indent=2) + '\n')
        print(json.dumps({k: receipt.get(k) for k in
              ('arm', 'testsStarted', 'targetStatus', 'contrastEligible', 'runnerError', 'exitCode')}))
    return exit_code


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('apk_dir')
    parser.add_argument('arm', choices=tuple(METHODS))
    parser.add_argument('--replica', type=int, choices=(0, 1, 2), default=0)
    args = parser.parse_args()
    raise SystemExit(main(args.apk_dir, args.arm, args.replica))

#!/usr/bin/env python3
"""One built product, two serial cold-first Files arms; no build or test retry."""
import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import signal
import subprocess
import sys

import ci_ipad_candidate as candidate
from ci_full_regression import bounded_process
import prepare_test_simulator as simulator

ROOT = Path(__file__).resolve().parents[1]
ARMS = (
    ('cold-files', 'WoowAssistantUITests/BotMobileCapabilityUITests/'
     'testWebsiteFilePickerCancellationPreservesDraftAndDocument'),
    ('live-microphone', 'WoowAssistantUITests/BotMobileCaptureLifecycleUITests/'
     'testLiveMicrophoneEndsAcrossActualFilesCancelAndPreservesWebsiteDraft'),
)
RUNTIME = 'iOS-26-2'
DEVICE = 'iPad (A16)'
TEST_SECONDS = 480
TRACE_PREFIX = 'BOT_MEDIA_DIAG_V1'


def now():
    return datetime.now(timezone.utc).isoformat()


def save(path, value, exclusive=False):
    with path.open('x' if exclusive else 'w') as stream:
        json.dump(value, stream, indent=2, sort_keys=True)
        stream.write('\n')


def read(path):
    return json.loads(path.read_text())


def digest(path):
    result = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            result.update(block)
    return result.hexdigest()


def git(*args):
    return subprocess.check_output(['git', *args], cwd=ROOT.parent, timeout=30).decode().strip()


def source_identity():
    sha = git('rev-parse', 'HEAD')
    if not re.fullmatch('[0-9a-f]{40}', sha) or os.environ.get('GITHUB_SHA') != sha:
        raise ValueError('GITHUB_SHA must equal the checkout HEAD')
    paths = ['ios', '.github/workflows/ios-mobile-capability-audit.yml']
    if git('status', '--porcelain', '--untracked-files=no', '--', *paths):
        raise ValueError('Tracked source differs from HEAD')
    files = git('ls-files', '-z', '--', *paths).split('\0')
    hashes = {name: digest(ROOT.parent / name) for name in files if name}
    if not hashes:
        raise ValueError('Missing source inventory')
    return {'source_sha': sha, 'source_files_sha256': hashlib.sha256(
        json.dumps(hashes, sort_keys=True).encode()).hexdigest()}


def toolchain_identity():
    version = subprocess.check_output(['xcodebuild', '-version'], timeout=30).decode().strip()
    if platform.machine() != 'arm64' or not version.startswith('Xcode 26.2\n'):
        raise ValueError('Requires arm64 and Xcode 26.2')
    return {'architecture': 'arm64', 'xcode': version}


def build_binding(output, derived):
    identity = dict(source_identity())
    if (read(output / 'expected.json') != [selector for _, selector in ARMS]
            or (output / 'source-sha.txt').read_text().strip() != identity['source_sha']):
        raise ValueError('Expected exactly the two fixed selectors and dispatched source')
    products = derived.resolve() / 'Build/Products'
    runs = sorted(products.glob('*.xctestrun'))
    app = products / 'Debug-iphonesimulator/WoowAssistant.app'
    tests = sorted(products.glob('Debug-iphonesimulator/*-Runner.app/PlugIns/WoowAssistantUITests.xctest'))
    direct = products / 'Debug-iphonesimulator/WoowAssistantUITests.xctest'
    if direct.is_dir():
        tests.append(direct)
    if not runs or not tests or not app.is_dir():
        raise ValueError('Missing existing build-for-testing products')
    binaries = {}
    for bundle in [app, *tests]:
        info = bundle / 'Info.plist'
        executable = plistlib.loads(info.read_bytes())['CFBundleExecutable']
        if not isinstance(executable, str) or Path(executable).name != executable:
            raise ValueError('Invalid bundle executable')
        # Debug builds can put implementation code in a sibling .debug.dylib.
        for path in [info, bundle / executable, *sorted(bundle.glob('*.dylib'))]:
            binaries[str(path.relative_to(products))] = digest(path)
    identity.update(derived_data=str(derived.resolve()),
                    source_sha_file_sha256=digest(output / 'source-sha.txt'),
                    expected_sha256=digest(output / 'expected.json'),
                    build_log_sha256=digest(output / 'build.log'),
                    xctestrun_sha256={p.name: digest(p) for p in runs},
                    binary_sha256=binaries)
    return identity


def check_binding(output, derived, expected):
    if build_binding(output, derived) != expected:
        raise ValueError('Source/build log/xctestrun/app/UI-test products changed')


def completion(selector, summary, tree, log, device):
    report = candidate.completion([selector], summary, log)
    starts = ['/'.join(item) for item in re.findall(
        r"Test Case '-\[(\w+)\.(\w+) (test\w+)\]' started\.", log)]
    cases = []

    def walk(nodes):
        for node in nodes:
            if node.get('nodeType') == 'Test Case':
                cases.append(('/'.join(node.get('nodeIdentifierURL', '').split('/')[-3:]),
                              node.get('result')))
            walk(node.get('children', []))

    walk(tree.get('testNodes', []))
    def device_ok(item):
        return (item.get('deviceId') == device and item.get('architecture') == 'arm64'
                and item.get('modelName') == DEVICE and item.get('osVersion') == '26.2'
                and item.get('platform') == 'iOS Simulator')
    devices = tree.get('devices', [])
    configurations = summary.get('devicesAndConfigurations', [])
    correct_device = (len(devices) == len(configurations) == 1 and device_ok(devices[0])
                      and device_ok(configurations[0].get('device', {})))
    once = starts == [selector] and [case[0] for case in cases] == [selector]
    report.update(started=starts, xcresult_cases=cases, actual_once=once,
                  device_verified=correct_device)
    report['verified'] = bool(report['verified'] and once and correct_device
                              and cases == [(selector, 'Passed')])
    return report


def export_results(folder):
    exports = {}
    result = folder / 'mobile.xcresult'
    for kind in ('summary', 'tests'):
        exports[kind] = False
        if result.is_dir():
            with (folder / (kind + '.json')).open('xb') as stream, \
                    (folder / (kind + '-export.log')).open('xb') as errors:
                try:
                    command = ['xcrun', 'xcresulttool', 'get', 'test-results', kind, '--path', str(result)]
                    exports[kind] = subprocess.run(command, stdout=stream, stderr=errors,
                                                   timeout=90, check=False).returncode == 0
                except (OSError, subprocess.TimeoutExpired) as error:
                    errors.write((type(error).__name__ + '\n').encode())
    return exports


def collect_trace(folder, device):
    command = ['xcrun', 'simctl', 'spawn', device, 'log', 'show', '--style', 'json',
               '--last', '15m', '--predicate', 'eventMessage BEGINSWITH "' + TRACE_PREFIX + '"']
    path = folder / 'native-media-trace.log'
    errors = folder / 'native-media-trace-stderr.log'
    code = None
    # log show can emit a uid lookup warning on stderr before its valid JSON.
    # Preserve both streams verbatim; stdout must still be one complete array.
    with path.open('xb') as output, errors.open('xb') as diagnostics:
        process = subprocess.Popen(command, stdout=output, stderr=diagnostics, start_new_session=True)
        try:
            code = process.wait(timeout=90)
        except subprocess.TimeoutExpired:
            # Match bounded_process's deadline and process-group cleanup. A
            # timeout stays a failure even if termination subsequently exits 0.
            try:
                os.killpg(process.pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
            try:
                process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                try:
                    os.killpg(process.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                process.wait()
    report = {'exit_code': code, 'complete': False, 'matching_events': 0,
              'stderr_file': errors.name}
    try:
        events = read(path)
        if isinstance(events, list):
            matching = [event for event in events if isinstance(event, dict)
                        and isinstance(event.get('eventMessage'), str)
                        and event['eventMessage'].startswith(TRACE_PREFIX)]
            report['matching_events'] = len(matching)
            report['complete'] = code == 0 and bool(matching) and len(matching) == len(events)
    except (ValueError, OSError) as error:
        report['error'] = type(error).__name__
    save(folder / 'native-media-trace-receipt.json', report, exclusive=True)
    return report


def cleanup_arm(folder):
    state = folder / 'simulator.json'
    receipt = folder / 'cleanupReceipt.json'
    if folder.is_symlink() or state.is_symlink() or receipt.is_symlink():
        raise ValueError('Linked simulator evidence is not owned')
    if receipt.is_file() and read(receipt).get('verified') is True:
        # Re-entry does not repeat native commands after confirmed deletion.
        if not state.exists() or read(state).get('cleanup') in ('deleted', 'owned_device_not_present'):
            return read(receipt)
    if not folder.exists():
        return {'verified': True, 'status': 'not_started'}
    # Preserve the first cleanup log even if the workflow's always step re-enters.
    index = len(list(folder.glob('cleanup-*.log'))) + 1
    command = [sys.executable, str(ROOT / 'scripts/prepare_test_simulator.py'),
               'cleanup', '--state', str(state)]
    code = bounded_process(command, folder / f'cleanup-{index}.log', 240)
    disposition = read(state).get('cleanup') if state.exists() else 'no_ownership_record'
    report = {'verified': code == 0 and disposition in ('deleted', 'owned_device_not_present',
                                                       'no_ownership_record'),
              'exit_code': code, 'status': disposition, 'completed_at': now()}
    save(receipt, report)
    return report


def test_command(folder, derived, device, selector):
    return ['xcodebuild', '-project', 'WoowAssistant.xcodeproj', '-scheme', 'WoowAssistant',
            '-destination', f'platform=iOS Simulator,id={device},arch=arm64',
            '-derivedDataPath', str(derived), '-resultBundlePath', str(folder / 'mobile.xcresult'),
            '-parallel-testing-enabled', 'NO',
            '-test-timeouts-enabled', 'YES', '-default-test-execution-time-allowance', '180',
            '-maximum-test-execution-time-allowance', '300', '-only-testing:' + selector,
            'test-without-building', 'CODE_SIGN_IDENTITY=-', 'CODE_SIGNING_ALLOWED=YES']


def run_arm(output, derived, name, selector, binding, prior_devices):
    folder = output / name
    folder.mkdir()  # Refuse any previous arm, state, log or result.
    report = {'schema_version': 1, 'arm': name, 'selector': selector,
              'source_sha': binding['source_sha'], 'device': None,
              'build_binding_sha256': digest(output / 'diagnostics-build-binding.json'),
              'runtime': RUNTIME, 'architecture': 'arm64', 'started_at': now(),
              'status': 'setup', 'verified': False, 'actual_once': False}
    save(folder / 'resultReceipt.json', report, exclusive=True)
    operational = False
    try:
        check_binding(output, derived, binding)
        state = folder / 'simulator.json'
        command = [sys.executable, str(ROOT / 'scripts/prepare_test_simulator.py'), 'prepare',
                   '--runtime', RUNTIME, '--device', DEVICE, '--fresh', '--state', str(state)]
        if bounded_process(command, folder / 'prepare.log', 300) != 0:
            raise ValueError('Fresh simulator preparation failed')
        ownership = read(state)
        device = simulator.identifier(ownership['simulator_id'])
        if not (ownership.get('owner') == simulator.OWNER and ownership.get('mode') == 'fresh'
                and ownership.get('creation_attempted') is True and ownership.get('phase') == 'ready_to_boot'
                and ownership.get('runtime_identifier') == 'com.apple.CoreSimulator.SimRuntime.' + RUNTIME
                and ownership.get('runtime_version') == '26.2' and ownership.get('device_name') == DEVICE
                and device != simulator.identifier(ownership['source_simulator_id'])
                and device not in prior_devices):
            raise ValueError('Invalid fresh simulator identity')
        report['device'] = device
        if bounded_process(['xcrun', 'simctl', 'bootstatus', device, '-b'], folder / 'boot.log', 180) != 0:
            raise ValueError('Simulator boot failed')
        check_binding(output, derived, binding)
        command = test_command(folder, derived, device, selector)
        save(folder / 'command.json', command, exclusive=True)
        report['status'] = 'testing'
        save(folder / 'resultReceipt.json', report)
        code = bounded_process(command, folder / 'tests.log', TEST_SECONDS)
        report.update(exit_code=code, status='completed', exports=export_results(folder))
        if all(report['exports'].values()):
            try:
                report.update(completion(selector, read(folder / 'summary.json'), read(folder / 'tests.json'),
                                         (folder / 'tests.log').read_text(errors='replace'), device))
            except (ValueError, TypeError, KeyError) as error:
                report.update(verified=False, result_error=type(error).__name__)
        report['verified'] = bool(report['verified'] and code == 0)
        report['tests_verified'] = report['verified']
        check_binding(output, derived, binding)
        report['build_binding_unchanged'] = True
        operational = True  # A test failure is evidence, not a setup failure/retry.
    except (ValueError, KeyError, TypeError, OSError, subprocess.SubprocessError) as error:
        report.update(verified=False, status='blocked', error=str(error))
    finally:
        if report.get('device') and (folder / 'command.json').exists():
            try:
                report['diagnostics'] = collect_trace(folder, report['device'])
            except (ValueError, KeyError, TypeError, OSError, subprocess.SubprocessError) as error:
                report['diagnostics'] = {'complete': False, 'error': str(error)}
        report['diagnostics_complete'] = report.get('diagnostics', {}).get('complete') is True
        try:
            report['cleanup'] = cleanup_arm(folder)
        except (ValueError, KeyError, TypeError, OSError, subprocess.SubprocessError) as error:
            report['cleanup'] = {'verified': False, 'error': str(error)}
        report['verified'] = bool(report['verified'] and report['cleanup']['verified'])
        report['finished_at'] = now()
        save(folder / 'resultReceipt.json', report)
    return report, operational and report['cleanup']['verified']


def run(output, derived):
    if (any((output / name).exists() or (output / name).is_symlink() for name, _ in ARMS)
            or any((output / name).exists() for name in ('receipt.json', 'diagnostics-build-binding.json'))):
        raise ValueError('Refusing to repeat or recollect diagnostics output')
    binding = build_binding(output, derived)
    toolchain = toolchain_identity()
    save(output / 'diagnostics-build-binding.json', binding, exclusive=True)
    aggregate = {'schema_version': 1, 'source_sha': binding['source_sha'],
                 'scope': 'microphone-files-diagnostics', 'verified': False,
                 'build_binding_sha256': digest(output / 'diagnostics-build-binding.json'),
                 'toolchain': toolchain, 'arms': {}, 'test_process_seconds': TEST_SECONDS}
    save(output / 'receipt.json', aggregate, exclusive=True)
    try:
        devices = []
        for name, selector in ARMS:
            report, proceed = run_arm(output, derived, name, selector, binding, devices)
            aggregate['arms'][name] = report
            save(output / 'receipt.json', aggregate)
            if report.get('device'):
                devices.append(report['device'])
            if not proceed:
                break
        check_binding(output, derived, binding)
        aggregate['build_binding_unchanged'] = True
        aggregate['tests_verified'] = (len(aggregate['arms']) == 2
                                       and all(r.get('tests_verified') is True for r in aggregate['arms'].values()))
        aggregate['diagnostics_complete'] = (len(aggregate['arms']) == 2
                                             and all(r['diagnostics_complete'] for r in aggregate['arms'].values()))
        aggregate['verified'] = (len(devices) == len(set(devices)) == 2
                                  and aggregate['diagnostics_complete'] and aggregate['tests_verified']
                                  and all(r['verified'] and r['actual_once'] for r in aggregate['arms'].values()))
    except (ValueError, KeyError, TypeError, OSError, subprocess.SubprocessError) as error:
        aggregate.update(verified=False, error=str(error))
    finally:
        aggregate['finished_at'] = now()
        save(output / 'receipt.json', aggregate)
    return aggregate


def cleanup(output):
    if not output.exists():
        return True
    reports = {}
    for name, _ in ARMS:
        try:
            reports[name] = cleanup_arm(output / name)
        except (ValueError, KeyError, TypeError, OSError, subprocess.SubprocessError) as error:
            reports[name] = {'verified': False, 'error': str(error)}
    save(output / 'diagnostics-cleanup.json', reports)
    verified = all(report['verified'] for report in reports.values())
    if not verified and (output / 'receipt.json').is_file():
        aggregate = read(output / 'receipt.json')
        aggregate.update(verified=False, cleanup_reentry_failed=True)
        save(output / 'receipt.json', aggregate)
    return verified


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('command', choices=('run', 'cleanup'))
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--derived-data', type=Path)
    args = parser.parse_args()
    try:
        if args.command == 'cleanup':
            return 0 if cleanup(args.output.resolve()) else 1
        if args.derived_data is None:
            parser.error('run requires --derived-data')
        output, derived = args.output.resolve(), args.derived_data.resolve()
        os.chdir(ROOT)  # The project/scheme command always runs in ios/.
        return 0 if run(output, derived)['verified'] else 1
    except (ValueError, KeyError, TypeError, OSError, subprocess.SubprocessError) as error:
        print('Microphone/Files diagnostics rejected: ' + str(error), file=sys.stderr)
        return 1


if __name__ == '__main__':
    sys.exit(main())

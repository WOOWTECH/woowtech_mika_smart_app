#!/usr/bin/env python3
"""One fixed-arm instrumentation call; no build, provider install, retry or device fallback.

The class restores reader settings via @AfterClass; bounded runner cleanup also
stops the isolated processes and independently restores the two saved settings.
"""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location('ax_query_history_auditor', HERE / 'web-ax-query-history-results.py')
auditor = importlib.util.module_from_spec(spec)
spec.loader.exec_module(auditor)
SELECTOR = auditor.SELECTOR
PACKAGE = 'io.woowtech.agent.pocomediaqa'
PREFIX = 'web-ax-query-history-'
SETTINGS = ('enabled_accessibility_services', 'accessibility_enabled')
PROCESS_HEADER = 'ACTIVITY MANAGER RUNNING PROCESSES (dumpsys activity processes)'
STOP_STDOUT_LIMIT = 64 * 1024
STOP_STDERR_LIMIT = 4 * 1024
STOP_TOTAL_LIMIT = 256 * 1024


def require(value, reason):
    if not value:
        raise ValueError(reason)


def stopped(ps, process_dumps):
    # Android 15 r1 ProcessList:4441/4487, AMS:11239-11262/11501.
    # Both package filters are required; AMS matches instrumentation OR target package.
    lines = [line.strip() for line in ps.splitlines() if line.strip()]
    require(lines and lines[0] == 'NAME' and 'init' in lines[1:] and
            all(re.fullmatch(r'[^\s\x00-\x1f\x7f]+', name) for name in lines[1:]),
            'Unrecognized process list')
    packages = (PACKAGE, PACKAGE + '.test')
    require(set(process_dumps) == set(packages), 'Both package process dumps required')
    active = False
    for dump in process_dumps.values():
        rows = [line.strip() for line in dump.splitlines() if line.strip()]
        require(rows and rows[0] == PROCESS_HEADER and rows.count(PROCESS_HEADER) == 1 and
                re.fullmatch(r'mForceBackgroundCheck=(true|false)', rows[-1]),
                'Unknown or incomplete process dump')
        error_prefixes = ('unknown command', 'bad activity command', 'permission denial',
                          'error:', 'exception occurred while dumping')
        require(not any(row.lower().startswith(error_prefixes) for row in rows) and
                'DUMP TIMEOUT' not in dump.upper(), 'Process dump reported an error')
        active |= bool(re.search(r'Active instrumentation', dump, re.IGNORECASE))
    absent = not any(name == p or name.startswith(p + ':') for name in lines[1:] for p in packages)
    return absent and not active


def cleanup(run, saved):
    """No action retry. Read-only stop polling is bounded; restore keys independently."""
    errors = []
    result = {'processesStopped': False, 'settingsRestored': {}, 'errors': errors, 'verified': False}
    deadline = time.monotonic() + 45
    observations = {'schema': 1, 'stdoutLimitBytes': STOP_STDOUT_LIMIT,
                    'stderrLimitBytes': STOP_STDERR_LIMIT, 'totalLimitBytes': STOP_TOTAL_LIMIT,
                    'retainedBytes': 0, 'records': []}
    result['stopObservations'] = observations
    def timeout():
        remaining = deadline - time.monotonic()
        require(remaining > 0, 'Cleanup deadline')
        return min(8, remaining)
    def call(*args):
        return run(*args, capture_output=True, timeout=timeout()).stdout
    def observe(step, poll, *args):
        # Capture only fixed stop/read commands, never secure-setting values. Files avoid
        # unbounded in-memory pipe capture; receipt bytes have per-stream and total caps.
        entry = {'step': step, 'poll': poll, 'command': list(args), 'exitCode': None,
                 'timedOut': False, 'truncated': False, 'errorType': None}
        observations['records'].append(entry)
        start = time.monotonic()
        with tempfile.TemporaryFile() as stdout, tempfile.TemporaryFile() as stderr:
            try:
                entry['exitCode'] = run(*args, stdout=stdout, stderr=stderr,
                                        timeout=timeout()).returncode
            except subprocess.CalledProcessError as error:
                entry.update(exitCode=error.returncode, errorType=type(error).__name__)
            except subprocess.TimeoutExpired as error:
                entry.update(timedOut=True, errorType=type(error).__name__)
            except Exception as error:
                entry['errorType'] = type(error).__name__
            finally:
                entry['durationMs'] = round((time.monotonic() - start) * 1000)
                for key, stream, cap in (('stdout', stdout, STOP_STDOUT_LIMIT),
                                         ('stderr', stderr, STOP_STDERR_LIMIT)):
                    size = stream.seek(0, 2)
                    stream.seek(0)
                    data = stream.read(min(cap, STOP_TOTAL_LIMIT - observations['retainedBytes']))
                    observations['retainedBytes'] += len(data)
                    entry[key + 'Bytes'] = size
                    entry['truncated'] |= size > len(data)
                    entry[key] = data.decode('utf-8', errors='replace')
                    if '\ufffd' in entry[key]:
                        entry['errorType'] = 'UnicodeDecodeError'
        require(entry['exitCode'] == 0 and not entry['errorType'] and
                not entry['timedOut'] and not entry['truncated'] and not entry['stderr'].strip(),
                'Stop observation failed or incomplete')
        return entry['stdout']
    for package in (PACKAGE, PACKAGE + '.test'):
        step = 'stop-' + ('test' if package.endswith('.test') else 'qa')
        try:
            observe(step, 0, 'shell', 'am', 'force-stop', package)
        except Exception as error:
            errors.append({'step': step, 'errorType': type(error).__name__})
    for index in range(5):
        result['stopPolls'] = index + 1
        try:
            ps = observe('process-list', index + 1, 'shell', 'ps', '-A', '-o', 'NAME')
            dumps = {package: observe('process-dump', index + 1, 'shell', 'dumpsys',
                                      'activity', 'processes', package)
                     for package in (PACKAGE, PACKAGE + '.test')}
            result['processesStopped'] = stopped(ps, dumps)
            if result['processesStopped']:
                break
        except Exception as error:
            errors.append({'step': 'verify-stop', 'errorType': type(error).__name__})
            break
        if index < 4:
            time.sleep(0.25)
    for key in SETTINGS:
        entry = {'attempted': False, 'verified': False}
        result['settingsRestored'][key] = entry
        if key not in saved or not result['processesStopped']:
            entry['reason'] = 'prior_value_missing' if key not in saved else 'stop_unconfirmed'
            continue
        entry['attempted'] = True
        old = saved[key]
        command = ['settings', 'delete', 'secure', key] if old == 'null' else ['settings', 'put', 'secure', key, old]
        try:
            call('shell', shlex.join(command))
        except Exception as error:
            errors.append({'step': 'restore-' + key, 'errorType': type(error).__name__})
        # A failed write must not suppress its readback or the other key's restore.
        try:
            entry['verified'] = call('shell', 'settings', 'get', 'secure', key).strip() == old
        except Exception as error:
            errors.append({'step': 'verify-' + key, 'errorType': type(error).__name__})
    result['verified'] = result['processesStopped'] and not errors and all(x['verified'] for x in result['settingsRestored'].values())
    return result


def main():
    require(os.environ.get('GITHUB_ACTIONS') == 'true', 'Disposable GitHub Actions emulator required')
    require(len(sys.argv) == 3 and sys.argv[2] in ('traverse', 'no_query'), 'APK directory and arm required')
    head = subprocess.check_output(['git', 'rev-parse', 'HEAD'], text=True).strip()
    require(re.fullmatch('[a-f0-9]{40}', head) and head == os.environ.get('GITHUB_SHA'), 'source mismatch')
    adb = ['adb', '-s', 'emulator-5554']
    def run(*args, **kwargs):
        return subprocess.run([*adb, *args], check=True, text=True, timeout=kwargs.pop('timeout', 180), **kwargs)
    require(run('shell', 'getprop', 'ro.kernel.qemu', capture_output=True).stdout.strip() == '1', 'Non-emulator refused')
    require(run('shell', 'getprop', 'ro.build.version.sdk', capture_output=True).stdout.strip() == '35', 'API35 required')
    apks = list(Path(sys.argv[1]).rglob('*.apk'))
    apps = [p for p in apks if p.name.endswith('-debug.apk')]
    tests = [p for p in apks if p.name.endswith('-androidTest.apk')]
    require(len(apps) == len(tests) == 1 and len(apks) == 2, 'Exact app/test APK pair required')
    aapts = sorted((Path(os.environ['ANDROID_HOME']) / 'build-tools').glob('*/aapt'))
    require(bool(aapts), 'aapt unavailable')
    packages = []
    for apk, expected in ((apps[0], PACKAGE), (tests[0], PACKAGE + '.test')):
        require(not apk.is_symlink(), 'APK symlink refused')
        badging = subprocess.check_output([str(aapts[-1]), 'dump', 'badging', str(apk)], text=True, timeout=30)
        require(re.findall(r"^package: name='([^']+)'", badging, re.MULTILINE) == [expected], 'Unexpected APK package')
        packages.append({'package': expected, 'bytes': apk.stat().st_size, 'sha256': hashlib.sha256(apk.read_bytes()).hexdigest()})
    metadata = {k: run('shell', *v, capture_output=True).stdout.strip() for k, v in {
        'fingerprint': ['getprop', 'ro.build.fingerprint'], 'webview': ['dumpsys', 'webviewupdate'],
        'sdk': ['getprop', 'ro.build.version.sdk']}.items()}
    require(re.findall(r'Current WebView package \(name, version\): \(([^,]+), ([^)]+)\)', metadata['webview']) ==
            [('com.android.webview', '124.0.6367.219')], 'Fixed stock124 provider required')
    arm = sys.argv[2]
    code, output = None, ''
    saved, runner_errors = {}, []
    phase = 'save-settings'
    try:
        for key in SETTINGS:
            saved[key] = run('shell', 'settings', 'get', 'secure', key, capture_output=True, timeout=10).stdout.strip()
        phase = 'install'
        # Verify both package identities before either install. Never select physical devices.
        for apk in (apps[0], tests[0]):
            run('install', '-r', '-t', str(apk))
        listed = run('shell', 'pm', 'list', 'instrumentation', capture_output=True).stdout
        matches = re.findall(r'instrumentation:(' + re.escape(PACKAGE + '.test') + r')/(\S+) \(target=' + re.escape(PACKAGE) + r'\)', listed)
        require(len(matches) == 1, 'Exact isolated instrumentation required')
        package, runner = matches[0]
        phase = 'instrumentation'
        p = subprocess.run([*adb, 'shell', 'am', 'instrument', '-w', '-r', '-e', 'class', SELECTOR,
            '-e', 'enableReaderLikeService', 'true', '-e', 'enableWebViewAxQueryHistory', 'true',
            '-e', 'axQueryHistoryArm', arm, f'{package}/{runner}'], text=True, capture_output=True, timeout=900)
        code, output = p.returncode, p.stdout + p.stderr
    except subprocess.TimeoutExpired as error:
        chunks = [error.stdout or '', error.stderr or '']
        output = ''.join(x.decode(errors='replace') if isinstance(x, bytes) else x for x in chunks)
        runner_errors.append({'phase': phase, 'errorType': type(error).__name__})
    except Exception as error:
        runner_errors.append({'phase': phase, 'errorType': type(error).__name__})
    finally:
        try:
            Path(PREFIX + 'instrument.txt').write_text(output)
        except Exception as error:
            runner_errors.append({'phase': 'save-raw', 'errorType': type(error).__name__})
        restored = cleanup(run, saved)
    try:
        verified = auditor.audit(output, arm)
    except Exception as error:
        verified = {'valid': False, 'contrastEligible': False, 'targetPassed': False, 'observed': {},
                    'errors': ['Auditor exception: ' + type(error).__name__]}
    receipt = {'source': head, 'arm': arm, 'environment': metadata, 'apks': packages,
        'exitCode': code, 'rawSHA256': hashlib.sha256(output.encode()).hexdigest(), **verified,
        'methodAuditValid': verified['valid'], 'cleanup': restored, 'runnerErrors': runner_errors,
        'priorSettingsCaptured': len(saved) == len(SETTINGS),
        'valid': verified['valid'] and restored['verified'] and not runner_errors,
        'contrastEligible': verified['contrastEligible'] and restored['verified'] and not runner_errors}
    Path(PREFIX + 'receipt.json').write_text(json.dumps(receipt, indent=2, ensure_ascii=False) + '\n')
    print(json.dumps({'arm': arm, 'contrastEligible': receipt['contrastEligible'],
                      'targetPassed': verified['targetPassed'], 'exitCode': code}))
    require(code == 0 and receipt['contrastEligible'] and verified['targetPassed'] and receipt['valid'],
            'Target failed or experiment incomplete; original result retained, no retry')


if __name__ == '__main__':
    main()

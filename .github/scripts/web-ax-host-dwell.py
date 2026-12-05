#!/usr/bin/env python3
"""One host-dwell arm; bounded626 cleanup, no build/provider install/action retry."""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import subprocess
import sys

HERE = Path(__file__).resolve().parent

def module(filename):
    spec = importlib.util.spec_from_file_location('host_dwell_' + filename, HERE / filename)
    result = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(result)
    return result

auditor = module('web-ax-host-dwell-results.py')
cleanup_source = module('web-ax-query-history.py')
cleanup = cleanup_source.cleanup
SETTINGS = cleanup_source.SETTINGS
SELECTOR = auditor.SELECTOR
PACKAGE = auditor.PACKAGE
PREFIX = 'web-ax-host-dwell-'
require = auditor.need


def verify_build(directory, head, run_id, attempt, apks):
    files = list(directory.rglob('host-dwell-build-source.json'))
    require(len(files) == 1 and not files[0].is_symlink() and files[0].stat().st_size <= 4096, 'build source manifest')
    manifest = json.loads(files[0].read_text(), object_pairs_hook=auditor.unique_object)
    require(manifest == {'schema': 1, 'source': head, 'runId': run_id, 'runAttempt': attempt, 'apks': apks},
            'APK build source/run/attempt/hash mismatch')
    require(type(manifest['schema']) is int, 'build schema type')
    return manifest


def main():
    require(os.environ.get('GITHUB_ACTIONS') == 'true', 'Disposable GitHub Actions emulator required')
    require(len(sys.argv) == 3 and sys.argv[2] in auditor.ARMS, 'APK directory and arm required')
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
    build = verify_build(Path(sys.argv[1]), head, os.environ['GITHUB_RUN_ID'], os.environ['GITHUB_RUN_ATTEMPT'], packages)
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
            '-e', 'enableReaderLikeService', 'true', '-e', 'enableWebViewHostDwell', 'true',
            '-e', 'hostDwellArm', arm, f'{package}/{runner}'], text=True, capture_output=True, timeout=900)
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
    receipt = {'source': head, 'build': build, 'arm': arm, 'environment': metadata, 'apks': packages,
        'exitCode': code, 'rawSHA256': hashlib.sha256(output.encode()).hexdigest(), **verified,
        'methodAuditValid': verified['valid'], 'cleanup': restored, 'runnerErrors': runner_errors,
        'priorSettingsCaptured': len(saved) == len(SETTINGS),
        'valid': verified['valid'] and restored['verified'] and not runner_errors and code == 0,
        'contrastEligible': verified['contrastEligible'] and restored['verified'] and not runner_errors and code == 0}
    Path(PREFIX + 'receipt.json').write_text(json.dumps(receipt, indent=2, ensure_ascii=False) + '\n')
    print(json.dumps({'arm': arm, 'contrastEligible': receipt['contrastEligible'],
                      'targetPassed': verified['targetPassed'], 'exitCode': code}))
    require(code == 0 and receipt['contrastEligible'] and verified['targetPassed'] and receipt['valid'],
            'Target failed or experiment incomplete; original result retained, no retry')


if __name__ == '__main__':
    main()

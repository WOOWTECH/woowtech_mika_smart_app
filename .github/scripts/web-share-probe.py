#!/usr/bin/env python3
"""Verify isolated APK identity and run only the share capability probe on CI emulators."""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import subprocess
import sys

APP = 'io.woowtech.agent.pocomediaqa'
TEST = APP + '.test'
RUNNER = 'androidx.test.runner.AndroidJUnitRunner'
CLASS = 'com.wangzan101.mika.woowbot.BotWebShareCapabilityDeviceTest'
METHODS = {'reportWebShareCapabilitiesWithoutOpeningSharesheet', 'onlyShareInActivityIsAndroidShareTarget'}
ROOT = Path(__file__).resolve().parents[2]


def command(args, timeout=60):
    return subprocess.run(args, check=True, capture_output=True, text=True, timeout=timeout).stdout


def check_badging(text, expected):
    packages = re.findall(r"^package: name='([^']+)'(?:\s|$)", text, re.M)
    if packages != [expected]:
        raise ValueError(f'APK package must be {expected}; got {packages}')


def check_instrumentation_manifest(xml):
    blocks = re.findall(r'^\s*E: instrumentation \(line=\d+\)\s*\n((?:\s+A:.*\n)*)', xml, re.M)
    if len(blocks) != 1:
        raise ValueError('Expected exactly one instrumentation declaration')
    for attribute, expected in [('name', RUNNER), ('targetPackage', APP)]:
        values = re.findall(r'^\s*A: android:' + attribute + r'\([^)]*\)="([^"]*)"', blocks[0], re.M)
        if values != [expected]:
            raise ValueError(f'Unexpected instrumentation {attribute}: {values}')


def verify_apks(directory):
    apks = list(Path(directory).rglob('*.apk'))
    apps = [p for p in apks if p.name.endswith('-debug.apk')]
    tests = [p for p in apks if p.name.endswith('-androidTest.apk')]
    if len(apks) != 2 or len(apps) != 1 or len(tests) != 1:
        raise ValueError(f'Expected exactly one app and test APK: {apks}')
    aapt = str(Path(os.environ['ANDROID_HOME']) / 'build-tools/35.0.0/aapt')
    check_badging(command([aapt, 'dump', 'badging', str(apps[0])]), APP)
    check_badging(command([aapt, 'dump', 'badging', str(tests[0])]), TEST)
    check_instrumentation_manifest(command([aapt, 'dump', 'xmltree', str(tests[0]), 'AndroidManifest.xml']))
    for apk in (apps[0], tests[0]):
        print(f'{apk.name}: sha256={hashlib.sha256(apk.read_bytes()).hexdigest()}')
    print(f'APK identities verified: {APP}, {TEST}, target={APP}, runner={RUNNER}')
    return apps[0], tests[0]


def check_installed(text):
    matches = re.findall(r'^instrumentation:(\S+) \(target=(\S+)\)\s*$', text, re.M)
    relevant = [(component, target) for component, target in matches
                if component.split('/', 1)[0] == TEST or target == APP]
    if relevant != [(TEST + '/' + RUNNER, APP)]:
        raise ValueError(f'Unexpected installed instrumentation: {relevant}')


def check_results(output, api):
    spec = importlib.util.spec_from_file_location('device_parser', ROOT / 'woowtech/tools/woowtechbot-device-test.py')
    parser = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(parser)
    observed, problems = parser.parse_instrumentation(output, [CLASS])
    expected = {CLASS + '#' + method for method in METHODS}
    if set(observed) != expected:
        problems.append(f'Expected tests {sorted(expected)}, got {sorted(observed)}')
    starts = re.findall(r'INSTRUMENTATION_STATUS: class=' + re.escape(CLASS) +
                        r'\s*\n(?:(?!INSTRUMENTATION_STATUS_CODE:).)*?INSTRUMENTATION_STATUS: test=([^\r\n]+)'
                        r'(?:(?!INSTRUMENTATION_STATUS_CODE:).)*?INSTRUMENTATION_STATUS_CODE: 1', output, re.S)
    if len(starts) != len(METHODS) or set(starts) != METHODS:
        problems.append(f'Unexpected test starts: {starts}')
    if 'INSTRUMENTATION_FAILED:' in output or 'INSTRUMENTATION_ABORTED:' in output:
        problems.append('instrumentation failed or aborted')
    counts = re.findall(r'^INSTRUMENTATION_STATUS: numtests=(\d+)\s*$', output, re.M)
    if not counts or set(counts) != {'2'}:
        problems.append(f'Unexpected test count: {counts}')
    fields = {}
    for key in ('webShareCapability', 'webViewProvider', 'androidApi'):
        values = re.findall(r'^INSTRUMENTATION_STATUS: ' + key + r'=(.*)$', output, re.M)
        if len(values) != 1:
            problems.append(f'Expected one {key} status field, got {len(values)}')
        else:
            fields[key] = values[0].strip()
    if fields.get('androidApi') != str(api):
        problems.append('Reported API does not match emulator matrix')
    if not fields.get('webViewProvider') or fields.get('webViewProvider') == 'unknown':
        problems.append('WebView provider missing')
    try:
        capability = json.loads(fields.get('webShareCapability', ''))
        if (capability.get('secure') is not True or set(capability.get('probes', {})) != {'text', 'url', 'image', 'file'}
                or capability.get('share') not in {'function', 'undefined', 'object', 'string', 'number', 'boolean', 'symbol', 'bigint'}
                or capability.get('canShare') not in {'function', 'undefined', 'object', 'string', 'number', 'boolean', 'symbol', 'bigint'}):
            problems.append('Malformed capability report')
        elif any(not isinstance(value, bool) and not (isinstance(value, str) and
                 (value == 'unavailable' or value.startswith('throws:')))
                 for value in capability['probes'].values()):
            problems.append('Malformed canShare probe value')
    except (ValueError, TypeError, AttributeError):
        problems.append('Missing or invalid capability JSON')
    if problems:
        raise ValueError('; '.join(problems))


def run(directory, api):
    if os.environ.get('GITHUB_ACTIONS') != 'true' or api not in (35, 36):
        raise ValueError('Probe runs only in GitHub Actions on API 35 or 36')
    app, test = verify_apks(directory)
    serial = command(['adb', 'get-serialno']).strip()
    if not re.fullmatch(r'emulator-\d+', serial):
        raise ValueError(f'Expected an emulator, got {serial}')
    adb = ['adb', '-s', serial]
    if command(adb + ['shell', 'getprop', 'ro.kernel.qemu']).strip() != '1':
        raise ValueError('Target is not an emulator')
    if command(adb + ['shell', 'getprop', 'ro.build.version.sdk']).strip() != str(api):
        raise ValueError('Target API does not match matrix')
    for apk in (app, test):
        command(adb + ['install', '-t', str(apk)], timeout=180)
    installed = command(adb + ['shell', 'pm', 'list', 'instrumentation'])
    Path('web-share-installed.txt').write_text(installed)
    check_installed(installed)
    result = subprocess.run(adb + ['shell', 'am', 'instrument', '-w', '-r', '-e', 'class', CLASS,
                                   TEST + '/' + RUNNER], capture_output=True, text=True, timeout=600)
    output = result.stdout + result.stderr
    Path('web-share-instrument.txt').write_text(output)
    print(output)
    if result.returncode:
        raise ValueError(f'adb instrumentation exited {result.returncode}')
    check_results(output, api)
    print('Capability probe completed; no share was performed')


if __name__ == '__main__':
    try:
        if len(sys.argv) == 3 and sys.argv[1] == 'verify':
            verify_apks(sys.argv[2])
        elif len(sys.argv) == 4 and sys.argv[1] == 'run':
            run(sys.argv[2], int(sys.argv[3]))
        else:
            raise ValueError('Usage: web-share-probe.py verify APK_DIR | run APK_DIR API')
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        print(f'Probe failed: {error}', file=sys.stderr)
        sys.exit(1)

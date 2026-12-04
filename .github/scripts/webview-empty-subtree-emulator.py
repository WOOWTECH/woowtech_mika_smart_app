#!/usr/bin/env python3
"""Fixed-count sham/title diagnostic. Fresh GitHub emulator only, never a repair."""
import collections
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import subprocess
import sys


def module(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    value = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(value)
    return value


def main(apk_dir):
    if os.environ.get('GITHUB_ACTIONS') != 'true':
        raise RuntimeError('Only the disposable GitHub emulator is permitted')
    common = module('emulator_common', '.github/scripts/webview-talkback-emulator.py')
    adb = common.adb
    selector = 'com.wangzan101.mika.woowbot.BotWebEmptySubtreeUpdateDeviceTest#textareaFirstClick'
    receipt = {'sourceHead': os.environ['GITHUB_SHA'], 'selector': selector,
               'scope': 'fixed-count first-click failures retained; sham vs title-only diagnostic, not recovery',
               'testsStarted': False, 'productSourceBaseline': common.PRODUCT_BASELINE}
    before = None
    exit_code = 1
    try:
        if adb('shell', 'getprop', 'ro.kernel.qemu') != '1' or adb('shell', 'getprop', 'ro.build.version.sdk') != '35':
            raise RuntimeError('Fresh API35 emulator required')
        receipt['fingerprint'] = adb('shell', 'getprop', 'ro.build.fingerprint')
        receipt['webview'] = adb('shell', 'dumpsys', 'webviewupdate')
        before = {k: adb('shell', 'settings', 'get', 'secure', k) for k in common.SETTINGS}
        if before['enabled_accessibility_services'] not in ('null', '') or before['accessibility_enabled'] not in ('null', '0'):
            raise RuntimeError('Refusing an emulator with existing enabled accessibility services')
        apks = list(Path(apk_dir).rglob('*.apk'))
        apps = [p for p in apks if p.name.endswith('-debug.apk')]
        tests = [p for p in apks if p.name.endswith('-androidTest.apk')]
        if len(apps) != 1 or len(tests) != 1:
            raise RuntimeError('Exactly one app and test APK required')
        receipt['apkHashes'] = {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in apks}
        for apk in (apps[0], tests[0]):
            if 'Success' not in adb('install', '-r', '-t', str(apk), timeout=180):
                raise RuntimeError('QA installation failed')
        matches = re.findall(r'instrumentation:(\S+)/(\S+) \(target=io\.woowtech\.agent\.pocomediaqa\)',
                             adb('shell', 'pm', 'list', 'instrumentation'))
        if len(matches) != 1 or matches[0][0] != common.QA + '.test':
            raise RuntimeError('Exact isolated instrumentation required')
        receipt['testsStarted'] = True
        output = ''
        try:
            run = subprocess.run([*common.ADB, 'shell', 'am', 'instrument', '-w', '-r', '-e', 'class', selector,
                '-e', 'enableReaderLikeService', 'true', '-e', 'enableFailedEditableTitleProbe', 'true',
                '-e', 'expectedProductWebView', 'preserving', '/'.join(matches[0])],
                capture_output=True, text=True, timeout=900)
            output = run.stdout + run.stderr
            receipt['processExitCode'] = run.returncode
        except subprocess.TimeoutExpired as error:
            def text(value): return value.decode(errors='replace') if isinstance(value, bytes) else (value or '')
            output = text(error.stdout) + text(error.stderr)
            receipt['timeout'] = True
        finally:
            Path('empty-subtree-instrumentation.txt').write_text(output)
        parser = module('results', '.github/scripts/web-share-results.py')
        observed, problems = parser.parse_results(output, {selector})
        receipt.update(observed=observed, parserProblems=problems,
                       methodCounts=dict(collections.Counter(observed.values())))
        exit_code = int(bool(problems) or receipt.get('processExitCode') != 0 or bool(receipt.get('timeout')))
    except Exception as error:
        receipt['runnerError'] = str(error)
    finally:
        if receipt['testsStarted']:
            receipt['qaCleanup'] = common.stop_qa()
            if receipt['qaCleanup'] != {'stopped': True, 'errors': []}:
                exit_code = 1
        if before is not None and receipt['testsStarted']:
            receipt['restorationErrors'] = common.restore(before)
            receipt['settingsRestored'] = not receipt['restorationErrors']
            if receipt['restorationErrors']:
                exit_code = 1
        receipt['exitCode'] = exit_code
        Path('empty-subtree-receipt.json').write_text(json.dumps(receipt, ensure_ascii=False, indent=2) + '\n')
        print(json.dumps({k: receipt.get(k) for k in ('testsStarted', 'methodCounts', 'runnerError', 'settingsRestored', 'exitCode')}))
    return exit_code


if __name__ == '__main__':
    raise SystemExit(main(sys.argv[1]))

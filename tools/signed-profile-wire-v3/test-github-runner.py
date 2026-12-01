#!/usr/bin/env python3
"""Exercise the CI runner with fake SDK/adb; never starts an Android device or network."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

SOURCE = Path(__file__).resolve().parents[2]
FILES = [
    'tools/signed-profile-wire-v3/run-github-emulator.sh',
    'tools/signed-profile-wire-v3/validate-android-results.py',
    'tools/signed-profile-wire-v3/test-android-result-validator.py',
    'app/src/profileWireTest/assets/woowbot/signed-profile-v3/profile-wire-v3-vectors.json',
]


def executable(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    path.chmod(0o755)


class GithubRunnerTest(unittest.TestCase):
    def run_fake(self, mode):
        with tempfile.TemporaryDirectory(prefix='profile-wire-fake-ci-') as directory:
            root = Path(directory) / 'repo'
            for name in FILES:
                target = root / name
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(SOURCE / name, target)
            fakebin = Path(directory) / 'bin'
            sdk = Path(directory) / 'sdk'
            executable(fakebin / 'uname', '#!/bin/sh\nprintf "Linux\\n"\n')
            executable(fakebin / 'timeout', '#!/bin/sh\nshift\nexec "$@"\n')
            executable(sdk / 'cmdline-tools/latest/bin/sdkmanager', '#!/bin/sh\ncat >/dev/null\n')
            executable(sdk / 'cmdline-tools/latest/bin/avdmanager', '#!/bin/sh\ncat >/dev/null\n')
            executable(sdk / 'emulator/emulator', '#!/bin/sh\nexec /bin/sleep 60\n')
            executable(sdk / 'platform-tools/adb', '''#!/usr/bin/env python3
import importlib.util, os, pathlib, sys
args = sys.argv[1:]
if args[:2] == ['-s', 'emulator-5554']: args = args[2:]
state = pathlib.Path(os.environ['RUNNER_TEMP']) / 'fake-run-id'
if args[:3] == ['shell', 'getprop', 'sys.boot_completed']: print('1')
elif args[:3] == ['shell', 'getprop', 'ro.build.version.sdk']: print('35')
elif args[:3] == ['shell', 'pm', 'list']:
    package = 'io.woowtech.agent' if os.environ['FAKE_MODE'] == 'direct_component' else 'io.woowtech.assistant'
    print(f'instrumentation:{package}.test/androidx.test.runner.AndroidJUnitRunner (target={package})')
elif args[:2] == ['shell', 'am'] or args[:2] == ['logcat', '-d']:
    path = pathlib.Path.cwd() / 'tools/signed-profile-wire-v3/test-android-result-validator.py'
    spec = importlib.util.spec_from_file_location('synthetic', path)
    synthetic = importlib.util.module_from_spec(spec); spec.loader.exec_module(synthetic)
    instrumentation, logcat = synthetic.receipts()
    if args[:2] == ['shell', 'am']:
        if args[-1] != 'io.woowtech.assistant.test/androidx.test.runner.AndroidJUnitRunner': sys.exit(9)
        run_id = args[args.index('profileWireRunId') + 1]; state.write_text(run_id)
        print(instrumentation.replace(synthetic.RUN, run_id))
        if os.environ['FAKE_MODE'] == 'instrument_exit': sys.exit(1)
    else:
        run_id = state.read_text(); logcat = logcat.replace(synthetic.RUN, run_id)
        if os.environ['FAKE_MODE'] == 'missing':
            logcat = '\\n'.join(line for line in logcat.splitlines() if 'test=vector-76 event=vector' not in line)
        if os.environ['FAKE_MODE'] == 'provider':
            logcat = logcat.replace('usable=true', 'usable=false', 1)
        print(logcat)
''')
            apkdir = root / 'device-apks'
            apkdir.mkdir()
            (apkdir / 'app-woowtech-debug.apk').touch()
            (apkdir / 'app-woowtech-debug-androidTest.apk').touch()
            if mode != 'missing_report':
                digest = 'bad' if mode == 'bad_report' else '86ff5d879d4ac5e827ae3974c90fce1a25e7c2698538af833ed824efbfe4c06e'
                (apkdir / 'profile-wire-dependencies.txt').write_text(f'test-only tink-android:1.24.0 sha256={digest} transitive=false\napp debug/release runtime: no com.google.crypto.tink artifacts\n')
            env = dict(os.environ, GITHUB_ACTIONS='true', RUNNER_OS='Linux', ANDROID_HOME=str(sdk),
                       RUNNER_TEMP=directory, GITHUB_SHA='a' * 40, PROFILE_API='35', FAKE_MODE=mode,
                       PYTHONDONTWRITEBYTECODE='1', PATH=str(fakebin) + os.pathsep + os.environ['PATH'])
            result = subprocess.run([str(root / FILES[0])], cwd=root, env=env, capture_output=True, text=True, timeout=30)
            evidence = root / 'profile-wire-evidence'
            if not (evidence / 'exit-codes.txt').exists():
                if mode in ('direct_component', 'missing_report', 'bad_report'):
                    return result, '', ''
                self.fail('fake runner stopped before receipts: ' + result.stdout + result.stderr +
                          (evidence / 'progress.txt').read_text())
            return result, (evidence / 'exit-codes.txt').read_text(), (evidence / 'validation.txt').read_text()

    def test_complete_synthetic_receipt(self):
        result, codes, validation = self.run_fake('ok')
        self.assertEqual(0, result.returncode, result.stdout + result.stderr)
        self.assertIn('instrument=0 logcat=0 validator=0', codes)
        self.assertIn('76 distinct original vector results', validation)

    def test_missing_vector_fails_job(self):
        result, codes, validation = self.run_fake('missing')
        self.assertNotEqual(0, result.returncode)
        self.assertIn('validator=1', codes)
        self.assertIn('missing/extra vector identities', validation)

    def test_missing_dependency_report_fails_before_emulator(self):
        for mode in ('missing_report', 'bad_report'):
            result, _, _ = self.run_fake(mode)
            self.assertNotEqual(0, result.returncode)
            self.assertIn('missing or mismatched test-only dependency report', result.stderr)

    def test_provider_failure_fails_job(self):
        result, codes, validation = self.run_fake('provider')
        self.assertNotEqual(0, result.returncode)
        self.assertIn('validator=1', codes)
        self.assertIn('invalid, duplicated or late provider', validation)

    def test_adb_exit_failure_cannot_be_hidden_by_valid_receipt(self):
        result, codes, validation = self.run_fake('instrument_exit')
        self.assertNotEqual(0, result.returncode)
        self.assertIn('instrument=1 logcat=0 validator=0', codes)
        self.assertIn('76 distinct original vector results', validation)

    def test_direct_edition_component_is_refused(self):
        result, codes, validation = self.run_fake('direct_component')
        self.assertNotEqual(0, result.returncode)
        self.assertIn('expected instrumentation component not installed', result.stderr)
        self.assertEqual('', codes)
        self.assertEqual('', validation)


if __name__ == '__main__':
    unittest.main(verbosity=2)

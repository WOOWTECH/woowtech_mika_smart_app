#!/usr/bin/env python3
"""Synthetic receipts only; these do not claim Android execution."""
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location('result_validator', HERE / 'validate-android-results.py')
validator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(validator)
fixture_bytes = (HERE.parent.parent / 'app/src/androidTest/assets/woowbot/signed-profile-v3/profile-wire-v3-vectors.json').read_bytes()
cases = json.loads(fixture_bytes)['cases']
provider = 'I/ProfileWireV3: PROVIDER usable=true API=35 candidateValid=true candidateTampered=false Conscrypt:SPKI=ok valid=true tampered=false'


def receipts():
    names = [validator.PROVIDER] + [validator.WIRE + f'originalBytesAndExpected[{i}: {case["name"]}]' for i, case in enumerate(cases)]
    lines = []
    for name in names:
        cls, test = name.split('#', 1)
        for code in (1, 0):
            lines.extend([f'INSTRUMENTATION_STATUS: class={cls}', f'INSTRUMENTATION_STATUS: test={test}',
                          'INSTRUMENTATION_STATUS: numtests=77', f'INSTRUMENTATION_STATUS_CODE: {code}'])
    lines.append('INSTRUMENTATION_CODE: -1')
    logs = [provider]
    for i, case in enumerate(cases, 1):
        logs.extend([provider, f'I/ProfileWireV3: API=35 vector={i} name={case["name"]} expected={case["expected"]} actual={case["expected"]}'])
    return '\n'.join(lines), '\n'.join(logs)


class ValidationTest(unittest.TestCase):
    def setUp(self):
        self.instrumentation, self.logcat = receipts()

    def errors(self, instrumentation=None, logcat=None, api=35, fixture=fixture_bytes):
        return validator.validate(fixture, self.instrumentation if instrumentation is None else instrumentation,
                                  self.logcat if logcat is None else logcat, api)[0]

    def test_complete(self):
        errors, results = validator.validate(fixture_bytes, self.instrumentation, self.logcat, 35)
        self.assertEqual([], errors)
        self.assertEqual(76, len(results))

    def test_original_fixture_required(self):
        self.assertTrue(self.errors(fixture=fixture_bytes + b' '))

    def test_one_vector_cannot_stand_for_class(self):
        lines = self.logcat.splitlines()
        self.assertTrue(self.errors(logcat='\n'.join(line for line in lines if ' vector=76 ' not in line)))
        # Still contains both class names, but not the last actual test result.
        cls = validator.PACKAGE + 'BotSignedProfileWireDeviceTest'
        name = f'originalBytesAndExpected[75: {cases[75]["name"]}]'
        block = f'INSTRUMENTATION_STATUS: class={cls}\nINSTRUMENTATION_STATUS: test={name}\nINSTRUMENTATION_STATUS: numtests=77\nINSTRUMENTATION_STATUS_CODE: 0\n'
        self.assertTrue(self.errors(instrumentation=self.instrumentation.replace(block, '')))

    def test_duplicate_vector(self):
        line = next(line for line in self.logcat.splitlines() if ' vector=1 ' in line)
        self.assertTrue(self.errors(logcat=self.logcat + '\n' + line))

    def test_wrong_expected_or_actual_or_name(self):
        result = next(line for line in self.logcat.splitlines() if ' vector=1 ' in line)
        for changed in (result.replace('expected=verified-no-capabilities', 'expected=PROFILE_UNVERIFIED'),
                        result.replace('actual=verified-no-capabilities', 'actual=PROFILE_UNVERIFIED'),
                        result.replace(cases[0]['name'], 'wrong name')):
            self.assertTrue(self.errors(logcat=self.logcat.replace(result, changed)))

    def test_no_compatible_provider_or_not_run(self):
        self.assertTrue(self.errors(logcat=self.logcat.replace('PROVIDER usable=true', 'PROVIDER usable=false', 1)))
        self.assertTrue(self.errors(logcat=self.logcat + '\nE/ProfileWireV3: NO_COMPATIBLE_ED25519_SPKI_PROVIDER actual=NOT_RUN'))
        self.assertTrue(self.errors(logcat=self.logcat.replace('SPKI=ok valid=true tampered=false', 'SPKI=failed', 1)))

    def test_missing_provider_observation(self):
        self.assertTrue(self.errors(logcat=self.logcat.replace(provider + '\n', '', 1)))

    def test_wrong_api(self):
        self.assertTrue(self.errors(api=30))

    def test_failure_skip_and_wrong_count(self):
        for code in ('-2', '-3', '-4'):
            self.assertTrue(self.errors(instrumentation=self.instrumentation.replace('INSTRUMENTATION_STATUS_CODE: 0', f'INSTRUMENTATION_STATUS_CODE: {code}', 1)))
        self.assertTrue(self.errors(instrumentation=self.instrumentation.replace('numtests=77', 'numtests=2', 1)))

    def test_missing_or_duplicate_test_events(self):
        self.assertTrue(self.errors(instrumentation=self.instrumentation.replace('INSTRUMENTATION_CODE: -1', '')))
        lines = self.instrumentation.splitlines()
        duplicate = '\n'.join(lines[:4]) + '\n'
        self.assertTrue(self.errors(instrumentation=duplicate + self.instrumentation))

    def test_command_line_exit_codes(self):
        with tempfile.TemporaryDirectory() as directory:
            raw = Path(directory) / 'instrumentation.txt'
            logs = Path(directory) / 'logcat.txt'
            raw.write_text(self.instrumentation); logs.write_text(self.logcat)
            cmd = [sys.executable, str(HERE / 'validate-android-results.py'), '--instrumentation', str(raw),
                   '--logcat', str(logs), '--api', '35']
            self.assertEqual(0, subprocess.run(cmd, capture_output=True).returncode)
            logs.write_text('\n'.join(line for line in self.logcat.splitlines() if ' vector=76 ' not in line))
            self.assertNotEqual(0, subprocess.run(cmd, capture_output=True).returncode)


if __name__ == '__main__':
    unittest.main(verbosity=2)

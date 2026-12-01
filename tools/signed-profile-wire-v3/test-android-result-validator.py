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
fixture_bytes = (HERE.parent.parent / 'app/src/profileWireTest/assets/woowbot/signed-profile-v3/profile-wire-v3-vectors.json').read_bytes()
cases = json.loads(fixture_bytes)['cases']
RUN = 'run_20261201_123456_api35'
OTHER = 'run_20261201_987654_api35'


def status(fields, code):
    return '\n'.join([*(f'INSTRUMENTATION_STATUS: {key}={value}' for key, value in fields.items()),
                      f'INSTRUMENTATION_STATUS_CODE: {code}'])


def receipts():
    pairs = [(validator.PROVIDER, 'provider')] + [
        (validator.WIRE + f'originalBytesAndExpected[{i}: {case["name"]}]', f'vector-{i + 1:02d}')
        for i, case in enumerate(cases)]
    blocks, logs = [], []
    for name, test_id in pairs:
        cls, test = name.split('#', 1)
        ordinary = {'class': cls, 'test': test, 'numtests': '77'}
        blocks.extend([status(ordinary, 1), status({'profileWireRun': RUN, 'profileWireTest': test_id, 'profileWirePid': '4242'}, 2), status(ordinary, 0)])
        logs.append(f'I/ProfileWireV3( 4242): PW3 run={RUN} test={test_id} event=provider api=35 backend=tink-android-1.24.0-no-prefix usable=true candidateValid=true candidateTampered=false candidateBadSignature=false candidateBadSpki=false candidateWrongKey=false candidateShortSignature=false platformSpki=false')
        if test_id != 'provider':
            number = int(test_id.split('-')[1]); expected = cases[number - 1]['expected']
            logs.append(f'I/ProfileWireV3( 4242): PW3 run={RUN} test={test_id} event=vector api=35 index={number} expected={expected} actual={expected}')
    blocks.append('INSTRUMENTATION_CODE: -1')
    return '\n'.join(blocks), '\n'.join(logs)


class ValidationTest(unittest.TestCase):
    def setUp(self):
        self.instrumentation, self.logcat = receipts()

    def errors(self, instrumentation=None, logcat=None, api=35, fixture=fixture_bytes, run=RUN):
        return validator.validate(fixture, self.instrumentation if instrumentation is None else instrumentation,
                                  self.logcat if logcat is None else logcat, api, run)[0]

    def test_complete(self):
        errors, results = validator.validate(fixture_bytes, self.instrumentation, self.logcat, 35, RUN)
        self.assertEqual([], errors)
        self.assertEqual(76, len(results))

    def test_fixture_and_run_id_required(self):
        self.assertTrue(self.errors(fixture=fixture_bytes + b' '))
        self.assertTrue(self.errors(run='short'))

    def test_one_vector_cannot_stand_for_class(self):
        self.assertTrue(self.errors(logcat='\n'.join(line for line in self.logcat.splitlines() if 'test=vector-76 event=vector' not in line)))
        cls = validator.PACKAGE + 'BotSignedProfileWireDeviceTest'
        name = f'originalBytesAndExpected[75: {cases[75]["name"]}]'
        block = status({'class': cls, 'test': name, 'numtests': '77'}, 0)
        self.assertTrue(self.errors(instrumentation=self.instrumentation.replace(block, '')))

    def test_ordered_single_terminal(self):
        for suffix in ('\nINSTRUMENTATION_FAILED: crashed', '\nINSTRUMENTATION_CODE: 0', '\nINSTRUMENTATION_CODE: -1'):
            self.assertTrue(self.errors(instrumentation=self.instrumentation + suffix))
        self.assertTrue(self.errors(instrumentation='INSTRUMENTATION_CODE: -1\n' + self.instrumentation))
        self.assertTrue(self.errors(instrumentation=self.instrumentation.replace('INSTRUMENTATION_CODE: -1', 'INSTRUMENTATION_FAILED: crash\nINSTRUMENTATION_CODE: -1')))
        self.assertTrue(self.errors(instrumentation=self.instrumentation.replace('INSTRUMENTATION_CODE: -1', 'INSTRUMENTATION_CODE: 0')))
        self.assertTrue(self.errors(instrumentation=self.instrumentation.replace('INSTRUMENTATION_CODE: -1', '')))

    def test_misordered_or_duplicate_test_events(self):
        first = status({'class': validator.PACKAGE + 'BotSignedProfileProviderDeviceTest',
                        'test': 'providerAndSpkiKnownAnswer', 'numtests': '77'}, 1)
        self.assertTrue(self.errors(instrumentation=first + '\n' + self.instrumentation))
        marker = status({'profileWireRun': RUN, 'profileWireTest': 'provider', 'profileWirePid': '4242'}, 2)
        self.assertTrue(self.errors(instrumentation=self.instrumentation.replace(marker, '', 1)))
        self.assertTrue(self.errors(instrumentation=marker + '\n' + self.instrumentation))
        self.assertTrue(self.errors(instrumentation=self.instrumentation.replace(marker, marker + '\n' + marker, 1)))

    def test_failed_skipped_and_wrong_count(self):
        for code in ('-1', '-2', '-3', '-4'):
            self.assertTrue(self.errors(instrumentation=self.instrumentation.replace('INSTRUMENTATION_STATUS_CODE: 0', f'INSTRUMENTATION_STATUS_CODE: {code}', 1)))
        self.assertTrue(self.errors(instrumentation=self.instrumentation.replace('numtests=77', 'numtests=2', 1)))

    def test_android_failure_continues_without_claiming_a_pass(self):
        # API 36's real receipt uses -2 for every failed test and continues to
        # the next identity. Reproduce that shape without embedding a run ID.
        failed = self.instrumentation.replace('INSTRUMENTATION_STATUS_CODE: 0',
                                              'INSTRUMENTATION_STATUS_CODE: -2')
        errors = self.errors(instrumentation=failed)
        self.assertEqual(77, sum(error.startswith('test failed:') for error in errors))
        self.assertFalse(any('invalid or duplicate test start' in error for error in errors))
        self.assertTrue(any('passes=0' in error for error in errors))
        self.assertTrue(any('premature or incomplete' in error for error in errors))
        self.assertTrue(self.errors(instrumentation=failed.replace('profileWireTest=vector-01',
                                                                   'profileWireTest=vector-02', 1)))

    def test_run_test_and_process_must_match(self):
        self.assertTrue(self.errors(instrumentation=self.instrumentation.replace(f'profileWireRun={RUN}', f'profileWireRun={OTHER}', 1)))
        self.assertTrue(self.errors(instrumentation=self.instrumentation.replace('profileWireTest=vector-01', 'profileWireTest=vector-02', 1)))
        self.assertTrue(self.errors(instrumentation=self.instrumentation.replace('profileWirePid=4242', 'profileWirePid=4243', 1)))
        self.assertTrue(self.errors(logcat=self.logcat.replace(f'run={RUN}', f'run={OTHER}', 1)))
        self.assertTrue(self.errors(logcat=self.logcat.replace('( 4242)', '( 4243)', 1)))
        self.assertTrue(self.errors(logcat=self.logcat.replace('test=vector-01 event=provider', 'test=vector-02 event=provider', 1)))

    def test_tag_must_be_real_tag_not_substring(self):
        spoofed = self.logcat.replace('I/ProfileWireV3(', 'I/OtherTag(').replace('PW3 run=', 'ProfileWireV3 PW3 run=')
        self.assertTrue(self.errors(logcat=spoofed))
        self.assertTrue(self.errors(logcat=self.logcat.replace('I/ProfileWireV3(', 'I/FakeProfileWireV3(', 1)))

    def test_duplicate_missing_and_misordered_provider(self):
        line = next(line for line in self.logcat.splitlines() if 'test=vector-01 event=provider' in line)
        self.assertTrue(self.errors(logcat=self.logcat + '\n' + line))
        self.assertTrue(self.errors(logcat=self.logcat.replace(line + '\n', '', 1)))
        vector = next(line for line in self.logcat.splitlines() if 'test=vector-01 event=vector' in line)
        self.assertTrue(self.errors(logcat=self.logcat.replace(line + '\n' + vector, vector + '\n' + line)))

    def test_wrong_expected_actual_not_run_and_api(self):
        line = next(line for line in self.logcat.splitlines() if 'test=vector-01 event=vector' in line)
        for changed in (line.replace('expected=verified-no-capabilities', 'expected=PROFILE_UNVERIFIED'),
                        line.replace('actual=verified-no-capabilities', 'actual=PROFILE_UNVERIFIED'),
                        line.replace('actual=verified-no-capabilities', 'actual=NOT_RUN'),
                        line.replace('index=1 ', 'index=2 ')):
            self.assertTrue(self.errors(logcat=self.logcat.replace(line, changed)))
        self.assertTrue(self.errors(api=30))
        self.assertTrue(self.errors(logcat=self.logcat.replace('usable=true', 'usable=false', 1)))
        for field in ('candidateTampered', 'candidateBadSignature', 'candidateBadSpki', 'candidateWrongKey', 'candidateShortSignature'):
            self.assertTrue(self.errors(logcat=self.logcat.replace(field + '=false', field + '=true', 1)))
        self.assertTrue(self.errors(logcat=self.logcat.replace('backend=tink-android-1.24.0-no-prefix', 'backend=other', 1)))
        self.assertTrue(self.errors(logcat=self.logcat.replace('platformSpki=false', 'platformSpki=unknown', 1)))
        self.assertFalse(self.errors(logcat=self.logcat.replace('platformSpki=false', 'platformSpki=true', 1)))

    def test_duplicate_or_missing_vector(self):
        line = next(line for line in self.logcat.splitlines() if 'test=vector-01 event=vector' in line)
        self.assertTrue(self.errors(logcat=self.logcat + '\n' + line))
        self.assertTrue(self.errors(logcat=self.logcat.replace(line + '\n', '', 1)))

    def test_command_line_exit_codes(self):
        with tempfile.TemporaryDirectory() as directory:
            raw = Path(directory) / 'instrumentation.txt'; logs = Path(directory) / 'logcat.txt'
            raw.write_text(self.instrumentation); logs.write_text(self.logcat)
            cmd = [sys.executable, str(HERE / 'validate-android-results.py'), '--instrumentation', str(raw),
                   '--logcat', str(logs), '--api', '35', '--run-id', RUN]
            self.assertEqual(0, subprocess.run(cmd, capture_output=True).returncode)
            raw.write_text(self.instrumentation + '\nINSTRUMENTATION_FAILED: crash')
            self.assertNotEqual(0, subprocess.run(cmd, capture_output=True).returncode)


if __name__ == '__main__':
    unittest.main(verbosity=2)

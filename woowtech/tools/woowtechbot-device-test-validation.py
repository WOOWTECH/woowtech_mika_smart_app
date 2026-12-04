#!/usr/bin/env python3
"""Regression checks for interpreting Android instrumentation results."""
import importlib.util
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location('device_test', Path(__file__).with_name('woowtechbot-device-test.py'))
device_test = importlib.util.module_from_spec(spec)
spec.loader.exec_module(device_test)


def result(cls, name, status, count=1):
    return (f'INSTRUMENTATION_STATUS: class={cls}\n'
            f'INSTRUMENTATION_STATUS: numtests={count}\n'
            f'INSTRUMENTATION_STATUS: test={name}\n'
            f'INSTRUMENTATION_STATUS_CODE: {status}\n')


class ResultValidationTest(unittest.TestCase):
    def test_checkout_identity_is_not_replaced_by_workflow_merge_sha(self):
        with tempfile.TemporaryDirectory() as directory:
            subprocess.run(['git', 'init', '-q', directory], check=True)
            subprocess.run(['git', '-C', directory, '-c', 'user.name=Synthetic fixture',
                            '-c', 'user.email=fixture@example.invalid', 'commit', '-q', '--allow-empty', '-m', 'fixture'], check=True)
            actual = subprocess.check_output(['git', '-C', directory, 'rev-parse', 'HEAD'], text=True).strip()
            with patch.dict(os.environ, {'GITHUB_SHA': '0' * 40}):
                self.assertEqual({'source_sha': actual, 'workflow_sha': '0' * 40}, device_test.source_identity(directory))

    def parse(self, body, selectors, finish=True):
        return device_test.parse_instrumentation(body + ('INSTRUMENTATION_CODE: -1\n' if finish else ''), selectors)

    def test_success_and_method_selector(self):
        body = result('one.Example', 'works', 1) + result('one.Example', 'works', 0)
        tests, problems = self.parse(body, ['one.Example#works'])
        self.assertEqual({'one.Example#works': 'passed'}, tests)
        self.assertEqual([], problems)

    def test_missing_class_and_unfinished_test_fail(self):
        body = result('one.Example', 'works', 1) + result('one.Example', 'works', 0)
        body += result('two.Example', 'unfinished', 1, 2)
        _, problems = self.parse(body, ['one.Example', 'two.Example'])
        self.assertTrue(any('missing requested' in p for p in problems))
        self.assertTrue(any('without a final result' in p for p in problems))
        self.assertTrue(any('expected 2' in p for p in problems))

    def test_skips_failures_and_unknown_status_are_not_passes(self):
        for code in (-1, -2, -3, -4, -9):
            with self.subTest(code=code):
                body = result('one.Example', 'works', code) + result('one.Example', 'works', 0)
                tests, problems = self.parse(body, ['one.Example'])
                self.assertNotEqual('passed', tests['one.Example#works'])
                self.assertTrue(problems)

    def test_duplicate_short_class_names_are_distinct(self):
        body = result('one.Example', 'works', 0, 2) + result('two.Example', 'works', 0, 2)
        tests, problems = self.parse(body, ['one.Example', 'two.Example'])
        self.assertEqual(2, len(tests))
        self.assertEqual([], problems)

    def test_missing_finish_or_no_results_fails(self):
        _, problems = self.parse(result('one.Example', 'works', 0), ['one.Example'], finish=False)
        self.assertTrue(problems)
        _, problems = self.parse('', ['one.Example'])
        self.assertTrue(problems)


if __name__ == '__main__':
    unittest.main()

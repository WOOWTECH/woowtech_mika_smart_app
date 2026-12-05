"""Runner protocol regressions; subprocesses are replaced, not Android evidence."""
import contextlib
import importlib.util
import io
import itertools
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location('location_runner', HERE / 'direct-web-permission-handoff-instrument.py')
runner = importlib.util.module_from_spec(spec)
spec.loader.exec_module(runner)


class OneTickThread:
    def __init__(self, target, **kwargs): self.target = target
    def start(self): self.target()
    def join(self, timeout): pass
    def is_alive(self): return False


class Event:
    def is_set(self): return False
    def wait(self, timeout): return True
    def set(self): pass


class RunnerTest(unittest.TestCase):
    def execute(self, mode='pass'):
        calls = []

        def fake(args, **kwargs):
            calls.append(args)
            output, code = '', 0
            if args[-1] == 'ro.kernel.qemu': output = '1'
            elif args[-1] == 'ro.build.version.sdk': output = '35'
            elif args[-3:] == ['pm', 'list', 'instrumentation']:
                output = f'instrumentation:{runner.TARGET}.test/runner (target={runner.TARGET})'
            elif args[-3:] == ['pm', 'clear', runner.TARGET]: output = 'Success'
            elif 'geo' in args: output = 'FAIL' if mode == 'feed' else 'OK'
            elif args[-2] == 'pidof':
                output, code = ('321', 0) if mode == 'still-running' else ('', 1)
            elif 'instrument' in args:
                if mode == 'timeout': raise subprocess.TimeoutExpired(args, 240, output=b'partial')
                case = args[args.index('class') + 1]
                cls, name = case.split('#')
                status = '-2' if mode == 'failed' else '0'
                output = ''.join(f'INSTRUMENTATION_STATUS: class={cls}\nINSTRUMENTATION_STATUS: test={name}\n'
                                 f'INSTRUMENTATION_STATUS: numtests=1\nINSTRUMENTATION_STATUS_CODE: {s}\n'
                                 for s in ('1', status))
                if mode == 'duplicate': output += output
                output += 'INSTRUMENTATION_CODE: -1\n'
            return subprocess.CompletedProcess(args, code, output, '')

        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            (base / 'apks').mkdir()
            (base / 'apks/app-debug.apk').write_bytes(b'synthetic')
            (base / 'apks/app-debug-androidTest.apk').write_bytes(b'test')
            (base / '.github/scripts').mkdir(parents=True)
            (base / '.github/scripts/web-share-results.py').write_bytes((HERE / 'web-share-results.py').read_bytes())
            old = Path.cwd()
            ticks = itertools.count(step=.2)
            try:
                os.chdir(base)
                with patch.dict(os.environ, {'CI': 'true', 'GITHUB_ACTIONS': 'true', 'GITHUB_SHA': 'a'*40}), \
                     patch.object(sys, 'argv', ['runner', 'apks']), patch.object(runner.subprocess, 'run', fake), \
                     patch.object(runner.threading, 'Thread', OneTickThread), patch.object(runner.threading, 'Event', Event), \
                     patch.object(runner.time, 'sleep'), patch.object(runner.time, 'monotonic', lambda: next(ticks)), \
                     contextlib.redirect_stdout(io.StringIO()):
                    error = None
                    try: runner.main()
                    except (SystemExit, RuntimeError) as caught: error = str(caught)
                return json.loads((base / 'direct-web-permission-handoff-receipt.json').read_text()), calls, error
            finally:
                os.chdir(old)

    def test_all_exact_methods_cleanup_and_distinct_case_resets(self):
        receipt, calls, error = self.execute()
        self.assertIsNone(error)
        self.assertEqual(set(runner.CASES), set(receipt['methods']))
        self.assertTrue(receipt['qaStopped'] and receipt['feedStopped'])
        self.assertEqual(len(runner.CASES), sum('instrument' in call for call in calls))
        self.assertEqual(len(runner.CASES), sum(call[-3:] == ['pm', 'clear', runner.TARGET] for call in calls))
        self.assertEqual(runner.CASES, receipt['caseProcessBarriers'])

    def test_lingering_process_stops_before_instrumentation(self):
        receipt, calls, error = self.execute('still-running')
        self.assertIsNotNone(error)
        self.assertEqual({}, receipt['methods'])
        self.assertFalse(receipt['qaStopped'])
        self.assertFalse(any('instrument' in call for call in calls))

    def test_assertion_failure_retained_no_retry(self):
        receipt, calls, error = self.execute('failed')
        self.assertIsNotNone(error)
        self.assertTrue(all(item['problems'] for item in receipt['methods'].values()))
        self.assertEqual(len(runner.CASES), sum('instrument' in call for call in calls))

    def test_duplicate_terminal_method_is_rejected(self):
        receipt, _, error = self.execute('duplicate')
        self.assertIsNotNone(error)
        self.assertTrue(all(item['problems'] for item in receipt['methods'].values()))

    def test_timeout_stops_before_next_case_and_cleans_up(self):
        receipt, calls, error = self.execute('timeout')
        self.assertIsNotNone(error)
        self.assertEqual(1, len(receipt['methods']))
        self.assertEqual(1, sum('instrument' in call for call in calls))
        self.assertTrue(receipt['qaStopped'] and receipt['feedStopped'])

    def test_failed_location_feed_cannot_pass(self):
        receipt, _, error = self.execute('feed')
        self.assertIsNotNone(error)
        self.assertEqual(0, receipt['syntheticFixesSent'])
        self.assertEqual(['ValueError'], receipt['feedErrors'])


if __name__ == '__main__': unittest.main()

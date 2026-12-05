import importlib.util
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location("results", Path(__file__).with_name("web-share-results.py"))
results = importlib.util.module_from_spec(spec)
spec.loader.exec_module(results)


def event(code, method="test", count=1):
    return (f"INSTRUMENTATION_STATUS: class=Suite\nINSTRUMENTATION_STATUS: test={method}\n"
            f"INSTRUMENTATION_STATUS: numtests={count}\nINSTRUMENTATION_STATUS_CODE: {code}\n")


class ReceiptTests(unittest.TestCase):
    def parse(self, text):
        return results.parse_results(text, {"Suite#test"})

    def test_complete(self):
        observed, problems = self.parse(event(1) + event(0) + "INSTRUMENTATION_CODE: -1\n")
        self.assertEqual(observed, {"Suite#test": "passed"})
        self.assertEqual(problems, [])

    def test_failure_skip_or_unknown_is_never_pass(self):
        for code in (-1, -2, -3, -4, 99):
            with self.subTest(code=code):
                self.assertTrue(self.parse(event(1) + event(code) + "INSTRUMENTATION_CODE: -1\n")[1])

    def test_duplicate_start_or_completion(self):
        for extra in (event(1), event(0)):
            self.assertTrue(self.parse(event(1) + extra + event(0) + "INSTRUMENTATION_CODE: -1\n")[1])

    def test_success_after_failure_does_not_erase_failure(self):
        observed, problems = self.parse(event(1) + event(-2) + event(0) + "INSTRUMENTATION_CODE: -1\n")
        self.assertEqual(observed["Suite#test"], "failed")
        self.assertTrue(problems)

    def test_missing_start_or_completion(self):
        for only in (event(1), event(0), ""):
            self.assertTrue(self.parse(only + "INSTRUMENTATION_CODE: -1\n")[1])

    def test_unexpected_method_or_count(self):
        for text in (event(1, "other") + event(0, "other"), event(1, count=2) + event(0, count=2)):
            self.assertTrue(self.parse(text + "INSTRUMENTATION_CODE: -1\n")[1])

    def test_diagnostic_status_is_not_completion(self):
        text = event(1) + "INSTRUMENTATION_STATUS: observation={}\nINSTRUMENTATION_STATUS_CODE: 2\n"
        self.assertEqual(self.parse(text + event(0) + "INSTRUMENTATION_CODE: -1\n")[1], [])

    def test_terminal_result_required_once(self):
        for tail in ("", "INSTRUMENTATION_CODE: 0\n", "INSTRUMENTATION_CODE: -1\n" * 2,
                     "FAILURES!!!\nINSTRUMENTATION_CODE: -1\n"):
            self.assertTrue(self.parse(event(1) + event(0) + tail)[1])

    def test_orphan_error_or_partial_record(self):
        valid = event(1) + event(0)
        for extra in ('INSTRUMENTATION_STATUS_CODE: -1\n', 'INSTRUMENTATION_STATUS: class=Suite\n'):
            self.assertTrue(self.parse(valid + extra + 'INSTRUMENTATION_CODE: -1\n')[1])
            self.assertTrue(self.parse(valid + 'INSTRUMENTATION_CODE: -1\n' + extra)[1])

    def test_reversed_order_and_duplicate_fields(self):
        self.assertTrue(self.parse(event(0) + event(1) + 'INSTRUMENTATION_CODE: -1\n')[1])
        self.assertTrue(self.parse('INSTRUMENTATION_STATUS: class=Suite\n' + event(1) + event(0) +
                                   'INSTRUMENTATION_CODE: -1\n')[1])

    def test_infrastructure_failure_is_distinct_from_assertion_summary(self):
        text = event(1) + event(-2) + 'FAILURES!!!\nINSTRUMENTATION_FAILED: runner failed\nINSTRUMENTATION_CODE: -1\n'
        problems = self.parse(text)[1]
        self.assertIn('JUnit reported assertion failures', problems)
        self.assertIn('Instrumentation infrastructure failure', problems)

    def test_class_teardown_failure_after_passed_methods_blocks_receipt(self):
        valid = event(1) + event(0)
        for cleanup in (
            'INSTRUMENTATION_STATUS: class=Suite\nINSTRUMENTATION_STATUS_CODE: -2\n',
            event(1, 'null') + event(-2, 'null'),
            'INSTRUMENTATION_RESULT: stream=\nFAILURES!!!\nTests run: 1, Failures: 1\n',
        ):
            with self.subTest(cleanup=cleanup):
                observed, problems = self.parse(valid + cleanup + 'INSTRUMENTATION_CODE: -1\n')
                self.assertEqual(observed['Suite#test'], 'passed')
                self.assertTrue(problems)

    def test_class_setup_failure_cannot_substitute_for_selected_methods(self):
        text = event(1, 'initializationError') + event(-2, 'initializationError')
        observed, problems = self.parse(text + 'INSTRUMENTATION_CODE: -1\n')
        self.assertNotIn('Suite#test', observed)
        self.assertTrue(problems)


if __name__ == "__main__":
    unittest.main()

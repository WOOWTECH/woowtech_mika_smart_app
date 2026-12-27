#!/usr/bin/env python3
"""Exercise the APK identity and instrumentation evidence guards without a device."""
import importlib.util
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location('probe', Path(__file__).with_name('web-share-probe.py'))
probe = importlib.util.module_from_spec(spec)
spec.loader.exec_module(probe)


def status(method, code):
    return (f'INSTRUMENTATION_STATUS: class={probe.CLASS}\n'
            f'INSTRUMENTATION_STATUS: numtests=2\n'
            f'INSTRUMENTATION_STATUS: test={method}\n'
            f'INSTRUMENTATION_STATUS_CODE: {code}\n')


def receipt():
    first = 'reportWebShareCapabilitiesWithoutOpeningSharesheet'
    second = 'onlyShareInActivityIsAndroidShareTarget'
    return (status(first, 1)
            + 'INSTRUMENTATION_STATUS: androidApi=35\n'
            + 'INSTRUMENTATION_STATUS: webViewProvider=example.webview 1\n'
            + 'INSTRUMENTATION_STATUS: webShareCapability={"secure":true,"share":"undefined","canShare":"undefined","probes":{"text":"unavailable","url":"unavailable","image":"unavailable","file":"unavailable"}}\n'
            + 'INSTRUMENTATION_STATUS_CODE: 2\n'
            + status(first, 0) + status(second, 1) + status(second, 0)
            + 'INSTRUMENTATION_CODE: -1\n')


class ProbeValidationTest(unittest.TestCase):
    def test_apk_identity_and_instrumentation(self):
        probe.check_badging(f"package: name='{probe.APP}' versionCode='1'\n", probe.APP)
        xml = (f'    E: instrumentation (line=23)\n'
               f'      A: android:name(0x01010003)="{probe.RUNNER}" (Raw: "{probe.RUNNER}")\n'
               f'      A: android:targetPackage(0x01010021)="{probe.APP}" (Raw: "{probe.APP}")\n'
               '    E: application (line=30)\n')
        probe.check_instrumentation_manifest(xml)
        with self.assertRaises(ValueError):
            probe.check_badging(f"package: name='{probe.APP}.other' versionCode='1'\n", probe.APP)
        with self.assertRaises(ValueError):
            probe.check_instrumentation_manifest(xml.replace(probe.APP, 'io.woowtech.agent'))
        with self.assertRaises(ValueError):
            probe.check_instrumentation_manifest(xml + xml)

    def test_installed_instrumentation_target_must_match(self):
        line = f'instrumentation:{probe.TEST}/{probe.RUNNER} (target={probe.APP})\n'
        probe.check_installed(line)
        for invalid in (line.replace(probe.APP + ')', 'io.woowtech.agent)'), line + line, ''):
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                probe.check_installed(invalid)

    def test_receipt_rejects_missing_failed_skipped_and_wrong_api(self):
        good = receipt()
        probe.check_results(good, 35)
        bad = [good.replace('INSTRUMENTATION_CODE: -1\n', ''),
               good.replace('INSTRUMENTATION_STATUS_CODE: 0', 'INSTRUMENTATION_STATUS_CODE: -2', 1),
               good.replace('INSTRUMENTATION_STATUS_CODE: 0', 'INSTRUMENTATION_STATUS_CODE: -4', 1),
               good.replace('androidApi=35', 'androidApi=36'),
               good.replace('webViewProvider=example.webview 1', 'webViewProvider=unknown'),
               good.replace('"file":"unavailable"', '"wrong":"unavailable"'),
               good.replace('"file":"unavailable"', '"file":123'),
               good.replace('INSTRUMENTATION_STATUS_CODE: 1', 'INSTRUMENTATION_STATUS_CODE: 0', 1),
               good.replace('numtests=2', 'numtests=1', 1),
               good + 'INSTRUMENTATION_FAILED: crashed\n']
        for invalid in bad:
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                probe.check_results(invalid, 35)


if __name__ == '__main__':
    unittest.main(verbosity=2)

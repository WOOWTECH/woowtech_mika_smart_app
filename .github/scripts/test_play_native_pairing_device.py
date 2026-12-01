import importlib.util
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location('play_device', Path(__file__).with_name('play-native-pairing-device.py'))
play_device = importlib.util.module_from_spec(spec)
spec.loader.exec_module(play_device)


class SystemUiWaitButtonTest(unittest.TestCase):
    def test_focus_requires_the_current_window_not_just_a_visible_launcher(self):
        launcher = 'mCurrentFocus=Window{abc u0 com.android.launcher3/com.android.launcher3.uioverrides.QuickstepLauncher}'
        anr = 'mCurrentFocus=Window{def u0 Application Not Responding: com.android.systemui}'
        self.assertEqual(launcher, play_device.display_focus('Display 0\n  ' + launcher))
        self.assertEqual(anr, play_device.display_focus('  ' + anr + '\nimeInputTarget com.android.launcher3/Launcher'))
        self.assertEqual('', play_device.display_focus('Window #0 com.android.launcher3/Launcher'))

    def test_finds_only_the_system_wait_control(self):
        xml = '<hierarchy><node resource-id="android:id/aerr_wait" bounds="[10,20][110,60]" /></hierarchy>'
        self.assertEqual((60, 40), play_device.systemui_wait_button(xml))
        self.assertIsNone(play_device.systemui_wait_button('<hierarchy><node text="Wait" bounds="[10,20][110,60]" /></hierarchy>'))
        self.assertIsNone(play_device.systemui_wait_button('<hierarchy><node resource-id="android:id/aerr_wait" bounds="[10,20][10,60]" /></hierarchy>'))
        self.assertIsNone(play_device.systemui_wait_button('not xml'))


class SignedRevision2SelectorTest(unittest.TestCase):
    def test_requires_exact_signed_case_and_rejects_failure(self):
        selector = ('com.wangzan101.mika.woowbot.BotHaRevision2BootstrapWebViewDeviceTest#'
                    'signedRevision2SnapshotStartsInWebViewThroughNativeIngress')
        cls, method = selector.split('#')
        fields = f'INSTRUMENTATION_STATUS: class={cls}\nINSTRUMENTATION_STATUS: test={method}\n'
        receipt = (fields + 'INSTRUMENTATION_STATUS: numtests=1\nINSTRUMENTATION_STATUS_CODE: 1\n' +
                   fields + 'INSTRUMENTATION_STATUS_CODE: 0\nINSTRUMENTATION_CODE: -1\n')
        self.assertEqual([], play_device.parse_instrumentation(receipt, [selector])[1])
        self.assertTrue(play_device.parse_instrumentation('INSTRUMENTATION_CODE: -1\n', [selector])[1])
        self.assertTrue(play_device.parse_instrumentation(receipt.replace('CODE: 0', 'CODE: -2'), [selector])[1])
        self.assertTrue(play_device.parse_instrumentation(receipt.replace('CODE: 0', 'CODE: -4'), [selector])[1])

    def test_progress_does_not_hide_missing_or_failed_results(self):
        selector = 'com.example.RecoveryTest#recovery'
        fields = 'INSTRUMENTATION_STATUS: class=com.example.RecoveryTest\nINSTRUMENTATION_STATUS: test=recovery\n'
        progress = fields + 'INSTRUMENTATION_STATUS: synthetic-recovery-phase=preflight\nINSTRUMENTATION_STATUS_CODE: 2\n'
        start = fields + 'INSTRUMENTATION_STATUS_CODE: 1\n'
        end = 'INSTRUMENTATION_CODE: -1\n'
        finish = fields + 'INSTRUMENTATION_STATUS_CODE: 0\n'
        self.assertEqual([], play_device.parse_instrumentation(start + progress + finish + end, [selector])[1])
        self.assertTrue(play_device.parse_instrumentation(start + progress + end, [selector])[1])
        failed = fields + 'INSTRUMENTATION_STATUS_CODE: -2\n'
        self.assertTrue(play_device.parse_instrumentation(start + failed + progress + finish + end, [selector])[1])


if __name__ == '__main__':
    unittest.main()

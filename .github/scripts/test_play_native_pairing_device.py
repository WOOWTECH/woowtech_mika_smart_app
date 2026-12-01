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


class Revision2SelectorTest(unittest.TestCase):
    def test_each_revision2_case_is_required(self):
        selectors = [s for s in play_device.TESTS if 'BotHaRevision2BootstrapWebViewDeviceTest#' in s]
        self.assertEqual(4, len(set(selectors)))

        def result(selector):
            cls, method = selector.split('#')
            return (f'INSTRUMENTATION_STATUS: class={cls}\nINSTRUMENTATION_STATUS: test={method}\n'
                    'INSTRUMENTATION_STATUS_CODE: 1\n'
                    f'INSTRUMENTATION_STATUS: class={cls}\nINSTRUMENTATION_STATUS: test={method}\n'
                    'INSTRUMENTATION_STATUS_CODE: 0\n')

        output = ''.join(map(result, selectors)) + 'INSTRUMENTATION_CODE: -1\n'
        self.assertEqual([], play_device.parse_instrumentation(output, selectors)[1])
        incomplete = ''.join(map(result, selectors[:-1])) + 'INSTRUMENTATION_CODE: -1\n'
        self.assertTrue(any(selectors[-1] in p for p in play_device.parse_instrumentation(incomplete, selectors)[1]))


if __name__ == '__main__':
    unittest.main()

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



class ShareErrorSuiteTest(unittest.TestCase):
    """Play port 2026-12-27: the direct line's service error page and share-in device tests, wired into a Play flow."""
    root = Path(__file__).resolve().parents[2]
    error_page = 'com.wangzan101.mika.woowbot.BotServiceErrorPageDeviceTest'
    share_in = 'com.wangzan101.mika.woowbot.BotShareInDeviceTest'

    def sources(self, selector):
        rel = selector.split('#', 1)[0].replace('.', '/')
        return [p for p in self.root.glob('app/src/androidTest*/java/' + rel + '.*') if p.suffix in ('.kt', '.java')]

    def source(self, selector):
        found = self.sources(selector)
        self.assertEqual(1, len(found), selector)
        return found[0]

    def test_selection_prefers_tests_then_suite_then_default(self):
        self.assertEqual(','.join(play_device.TESTS), play_device.selected_tests(None, None))
        self.assertEqual(self.error_page + ',' + self.share_in, play_device.selected_tests(None, 'share-error'))
        self.assertEqual('com.example.OneTest', play_device.selected_tests('com.example.OneTest', 'share-error'))

    def test_lists_are_unique_and_every_class_has_one_source(self):
        for name, tests in [('TESTS', play_device.TESTS)] + sorted(play_device.SUITES.items()):
            with self.subTest(list=name):
                self.assertEqual(len(tests), len(set(tests)))
                for selector in tests:
                    self.assertEqual(1, len(self.sources(selector)), selector)

    def test_both_tests_are_woowtech_play_only_and_out_of_the_default_list(self):
        # The share entry is in the woowtech Play manifest only (apporoplay has none); the synthetic CA overlay is
        # woowtechDebug only. The default job builds without that CA, so the HTTPS error page test cannot be in TESTS.
        self.assertEqual([self.error_page, self.share_in], play_device.SUITES['share-error'])
        for selector in (self.error_page, self.share_in):
            self.assertNotIn(selector, play_device.TESTS)
            self.assertEqual('androidTestWoowtech', self.source(selector).relative_to(self.root / 'app/src').parts[0])
            text = self.source(selector).read_text()
            self.assertIn('Build.HARDWARE.contains("ranchu") || Build.HARDWARE.contains("goldfish")', text)
            self.assertIn('BuildConfig.PLAY_EDITION', text)
            self.assertNotIn('@Ignore', text)

    def test_error_page_test_is_https_only_and_keeps_the_direct_cases(self):
        text = self.source(self.error_page).read_text()
        for name in ['unreachableServiceShowsTheErrorPageWithTheHostOnlyAndThreeWaysOn', 'serviceUnavailableCoversThePage',
                     'cloudflareChallengeIsNotCovered', 'notFoundIsNotCovered',
                     'retryAfterTheServiceIsBackRemovesTheErrorPage',
                     'websiteReloadOfTheSameAddressThatFailsKeepsTheErrorPage', 'httpLanAddressIsRefusedInThePlayEdition']:
            self.assertIn('@Test fun ' + name + '()', text)
        self.assertIn('server.useHttps(fixtureTls().socketFactory, false)', text)
        self.assertIn('woowbot/web-login-tls/server.p12', text)
        self.assertIn('private val siteOrigin get() = "https://$HOST:${server.port}"', text)
        self.assertIn('open("https://$HOST:$closedPort", "Synthetic unreachable")', text)
        self.assertNotIn('allowHttpLan = true)', text.replace('allowHttpLan = allowHttpLan)', ''))
        # Only the refusal test names an http:// address.
        self.assertEqual(1, text.count('"http://$HOST'))
        self.assertIn('R.string.bot_service_error_unreachable', text)
        # Every Retry tap waits for the opening overlay first and then for the request (direct line e8ad363a6).
        taps = 0
        for test in text.split('@Test fun ')[1:]:
            lines = test.splitlines()
            for index, line in enumerate(lines):
                if line.strip() != 'tapRetry()':
                    continue
                taps += 1
                self.assertIn('awaitOverlayGone(', '\n'.join(lines[:index]), test.split('(')[0])
                self.assertTrue(any('awaitRootRequestAfter(' in after for after in lines[index + 1:index + 4]), test.split('(')[0])
        self.assertEqual(2, taps)

    def test_share_in_test_is_the_play_package_and_checks_audio(self):
        text = self.source(self.share_in).read_text()
        self.assertIn('setOf("io.woowtech.assistant", "io.woowtech.assistant.dev")', text)
        self.assertNotIn('"io.woowtech.agent"', text)
        self.assertIn('@Test fun audioIsNotOfferedAndAudioThatArrivesIsRefused()', text)
        self.assertIn('offersShareEntry(Intent.ACTION_SEND, "audio/mpeg")', text)
        self.assertIn('"audio/mpeg"', text)
        # The single-share audio launch is refused without a session; the mixed one keeps only the text file.
        audio = text.split('@Test fun audioIsNotOfferedAndAudioThatArrivesIsRefused()')[1].split('@Test fun ')[0]
        self.assertIn('expectNothingUsable(refused = 1)', audio)
        self.assertIn('R.plurals.bot_share_in_refused, 1, 1', audio)

    def test_workflow_builds_the_synthetic_ca_and_runs_the_suite(self):
        flow = (self.root / '.github/workflows/play-service-error-share-device.yml').read_text()
        self.assertIn('  pull_request:\n', flow)
        self.assertIn('  workflow_dispatch:\n', flow)
        tls = flow.index('bash .github/scripts/generate-play-web-fixture-tls.sh')
        build = flow.index(':app:assembleWoowtechDebugAndroidTest')
        self.assertLess(tls, build, 'the fixture identity must exist before the test APK is built')
        build_line = flow[build:].splitlines()[0]
        for flag in ('-PdocumentAcceptanceTests', '-PsyntheticWebLoginTests'):
            self.assertIn(flag, build_line)
        self.assertIn('play-native-pairing-device.py --api ${{ matrix.api }} --apks device-apks --out device-evidence --suite share-error', flow)
        self.assertIn('python3 .github/scripts/test_play_native_pairing_device.py -v', flow)
        self.assertIn('api: [35, 36]', flow)
        # The default job stays as it was: no synthetic CA, default list.
        default = (self.root / '.github/workflows/play-native-pairing-device.yml').read_text()
        self.assertNotIn('-PsyntheticWebLoginTests', default)
        self.assertNotIn('--suite', default)


if __name__ == '__main__':
    unittest.main()

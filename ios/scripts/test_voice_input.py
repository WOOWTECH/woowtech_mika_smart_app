import plistlib
import re
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class VoiceInputStandaloneTests(unittest.TestCase):
    def test_audio_mix_handoff_full_checks(self):
        result = subprocess.run(["bash", str(ROOT / "scripts/check_audio_mix_handoff.sh")],
                                cwd=ROOT, text=True, capture_output=True, timeout=600)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("ChatAudioMix flow checks passed", result.stdout)
        self.assertIn("PASS audio mix handoff full standalone checks", result.stdout)

    def test_voice_ui_fixture_and_release_exclusion(self):
        result = subprocess.run(["python3", str(ROOT / "scripts/check_voice_ui_fixture.py")],
                                cwd=ROOT, text=True, capture_output=True, timeout=90)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("PASS voice UI fixture excluded from Release object", result.stdout)

    def test_chat_composer_with_fake_driver(self):
        result = subprocess.run(["bash", str(ROOT / "scripts/check_chat_voice.sh")],
                                cwd=ROOT, text=True, capture_output=True, timeout=90)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("PASS ChatVoice composer semantics", result.stdout)

    def test_localized_permission_prompts_exist(self):
        resources = ROOT / "Sources/App/Resources"
        for language in ("en", "zh-Hant"):
            source = (resources / (language + ".lproj") / "InfoPlist.strings").read_text()
            with self.subTest(language=language):
                self.assertIn('"NSMicrophoneUsageDescription"', source)
                self.assertIn('"NSSpeechRecognitionUsageDescription"', source)
                self.assertIn('"NSLocationWhenInUseUsageDescription"', source)
        # No Simplified Chinese interface (2026-11-13): iOS still picks zh-Hans.lproj
        # for a Simplified Chinese system, and it must hold the Traditional prompts and
        # nothing else. Without it iOS would show English prompts and run the app, and
        # Locale.current with it, in English.
        simplified = resources / "zh-Hans.lproj"
        self.assertEqual([p.name for p in simplified.iterdir() if not p.name.startswith(".")], ["InfoPlist.strings"])
        header, end, body = (simplified / "InfoPlist.strings").read_text().partition("*/\n")
        self.assertTrue(header.startswith("/*") and end, "zh-Hans.lproj/InfoPlist.strings explains itself")
        self.assertEqual(body, (resources / "zh-Hant.lproj/InfoPlist.strings").read_text())

    def test_location_prompt_names_only_the_woowtechbot_site_and_approximate_location(self):
        # G5／F5: only the selected woowtechbot service's website gets a location, an approximate one, after the
        # in-app prompt (Play bot_web_location.xml); the plists and the localized prompts must say the same.
        def prompt(path):
            if path.suffix == ".plist":
                return plistlib.loads(path.read_bytes())["NSLocationWhenInUseUsageDescription"]
            found = re.findall(r'^"NSLocationWhenInUseUsageDescription" = "([^"\\]*)";$', path.read_text(), re.M)
            self.assertEqual(len(found), 1, path.name)
            return found[0]
        resources = ROOT / "Sources/App/Resources"
        traditional = prompt(resources / "zh-Hant.lproj/InfoPlist.strings")
        for name in ("Info-Release.plist", "Info-Debug.plist", "Info-WoowtechBot.plist"):
            with self.subTest(plist=name):
                self.assertEqual(prompt(ROOT / "Configuration" / name), traditional)
                # The prompt offers approximate location by default (BotWebGeolocationTests checks the bundle).
                self.assertIs(plistlib.loads((ROOT / "Configuration" / name).read_bytes()).get("NSLocationDefaultAccuracyReduced"), True)
        for text, site, approximate in ((traditional, "woowtechbot 服務的網站", "大略位置"),
                                        (prompt(resources / "en.lproj/InfoPlist.strings"),
                                         "woowtechbot service's website", "approximate location")):
            with self.subTest(text=text):
                self.assertIn(site, text)
                self.assertIn(approximate, text)
                self.assertNotIn("目前網站", text)
                self.assertNotIn("current website", text)

    def test_pure_state_machine_with_fake_driver(self):
        result = subprocess.run(["bash", str(ROOT / "scripts/check_voice_input.sh")],
                                cwd=ROOT, text=True, capture_output=True, timeout=90)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("PASS VoiceInput:", result.stdout)

    def test_isolated_coordinator_with_fake_fence_and_session(self):
        result = subprocess.run(["bash", str(ROOT / "scripts/check_voice_audio_coordinator.sh")],
                                cwd=ROOT, text=True, capture_output=True, timeout=90)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("PASS SharedVoiceAudioCoordinator:", result.stdout)

    def test_mixed_voice_lifecycle_with_fake_session(self):
        result = subprocess.run(["bash", str(ROOT / "scripts/check_mixed_voice_audio.sh")],
                                cwd=ROOT, text=True, capture_output=True, timeout=90)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("PASS MixedVoiceAudioCoordinator:", result.stdout)

    def test_mixed_apple_adapter_static_policy(self):
        source = (ROOT / "Sources/App/AppleMixedVoiceAudioSession.swift").read_text()
        self.assertIn(".playAndRecord", source)
        self.assertIn(".mixWithOthers", source)
        self.assertIn(".allowBluetoothA2DP", source)
        self.assertNotIn(".defaultToSpeaker", source)
        self.assertNotRegex(source, r"setActive\s*\(\s*false")
        self.assertIn("AppleVoiceInputDriver(audioCoordinator: coordinator)", source)
        driver = (ROOT / "Sources/App/AppleVoiceInputDriver.swift").read_text()
        for notification in ("interruptionNotification", "routeChangeNotification", "mediaServicesWereResetNotification"):
            self.assertIn(notification, driver)

    def test_direct_webview_construction_inventory_requires_audio_review(self):
        # This is a source inventory guard, not proof of WebKit quiescence.
        constructors = set()
        for path in (ROOT / "Sources").rglob("*.swift"):
            if re.search(r"\bWKWebView\s*\(", path.read_text()):
                constructors.add(path.relative_to(ROOT).as_posix())
        self.assertEqual(constructors, {
            # Selected service pages require explicit site consent and system
            # permission, with origin/frame/document/visibility rechecked.
            # Leaving stops capture without navigating; actual system capture
            # and native/audio coexistence still need device acceptance.
            # Playback requires a gesture. This inventory is not media evidence.
            "Sources/App/BotWebSession.swift",
            "Sources/App/BrowserSession.swift",
            "Sources/App/ChatWebTaskTab.swift",
            # Generated documents are inert: all content is escaped by
            # DocumentReport.html, CSP forbids media/resources, JavaScript is
            # disabled, and navigation is limited to the initial about:blank.
            # This is not a browser/audio participant. Native HTML preview is
            # checked separately; this inventory does not claim quiescence.
            "Sources/App/DocumentExportView.swift",
            # Inactive native-workspace candidate, exercised only by synthetic
            # WK fixtures. Construction forces user-initiated media playback.
            # It has no production caller, capture permission delegate or audio
            # lease; this review does not certify capture or mixed-audio safety.
            "Sources/App/NativeWorkspaceWebKitAdapter.swift",
        }, "Review the audio admission inventory when a new direct constructor appears")

    def test_revocation_type_rejects_synchronous_nonisolated_call(self):
        with tempfile.TemporaryDirectory() as directory:
            invalid = Path(directory) / "Nonisolated.swift"
            invalid.write_text("func invalid(_ revoke: @escaping VoiceAudioRevocation) { revoke() }\n")
            result = subprocess.run(
                ["swiftc", "-typecheck", "-strict-concurrency=complete", "-warnings-as-errors",
                 str(ROOT / "Sources/App/VoiceAudioLease.swift"), str(invalid)],
                cwd=ROOT, text=True, capture_output=True, timeout=30)
            self.assertNotEqual(result.returncode, 0, "nonisolated callback unexpectedly compiled")
            self.assertIn("main actor-isolated", result.stderr)

    def test_apple_adapter_statically_requires_lease_and_does_not_mutate_global_audio(self):
        source = (ROOT / "Sources/App/AppleVoiceInputDriver.swift").read_text()
        self.assertIn("UnavailableVoiceAudioCoordinator()", source)
        self.assertLess(source.index("audioLease.acquire("), source.index("SFSpeechRecognizer.requestAuthorization"))
        self.assertLess(source.index("audioLease.activateForRecording()"), source.index("AVAudioEngine()"))
        speech_auth = source[source.index("private func speechAuthorization"):source.index("private func microphoneAuthorization")]
        microphone_auth = source[source.index("private func microphoneAuthorization"):source.index("private func permittedToStart")]
        self.assertIn("guard permittedToStart(id: id)", speech_auth)
        self.assertLess(microphone_auth.index("guard permittedToStart(id: id)"), microphone_auth.index("audioLease.activateForRecording()"))
        self.assertLess(microphone_auth.index("newEngine.prepare()"), microphone_auth.rindex("guard permittedToStart(id: id)"))
        self.assertLess(microphone_auth.rindex("guard permittedToStart(id: id)"), microphone_auth.index("try newEngine.start()"))
        self.assertIn("UIApplication.shared.applicationState == .active", source)
        self.assertNotRegex(source, r"\.\s*setCategory\s*\(")
        self.assertNotRegex(source, r"\.\s*setActive\s*\(")
        cleanup = source[source.index("private func cleanup()"):]
        self.assertLess(cleanup.index("engine.stop()"), cleanup.index("audioLease.release()"))
        finish = source[source.index("    func finish(id:"):source.index("    func cancel(id:")]
        self.assertLess(finish.index("engine.stop()"), finish.index("audioLease.release()"))

    def test_source_plists_explain_microphone_and_speech_in_both_configurations(self):
        for config in ("Debug", "Release"):
            with self.subTest(config=config):
                info = plistlib.loads((ROOT / "Configuration" / f"Info-{config}.plist").read_bytes())
                mic = info["NSMicrophoneUsageDescription"]
                speech = info["NSSpeechRecognitionUsageDescription"]
                self.assertIn("用說的輸入訊息", mic)
                self.assertIn("網站", mic)
                self.assertIn("聊天", speech)
                self.assertIn("裝置上", speech)


if __name__ == "__main__":
    unittest.main()

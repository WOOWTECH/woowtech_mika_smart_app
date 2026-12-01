import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from firebase_xcode16_candidate import FIREBASE_LOCATION, FIREBASE_REVISION, LOCK, SPEC, inspect_candidate
import release_ios


class CandidatePreflightTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        (self.root / "Configuration").mkdir()
        (self.root / SPEC).write_text("fixture only")
        self.pin = {"identity": "firebase-ios-sdk", "kind": "remoteSourceControl",
                    "location": FIREBASE_LOCATION,
                    "state": {"version": "12.11.0", "revision": FIREBASE_REVISION}}
        self.write_graph([self.pin])

    def write_graph(self, pins, version=3):
        (self.root / "Configuration" / LOCK).write_text(json.dumps({"version": version, "pins": pins}))

    def inspect(self, version="Xcode 16.4\nBuild version 16F6\n", sdk="iphonesimulator"):
        return inspect_candidate(self.root, version, sdk)

    def test_explicit_legacy_simulator_input_returns_unverified_result(self):
        result = self.inspect()
        self.assertEqual(result["status"], "unverified-candidate")
        self.assertEqual(result["firebase"], "12.11.0")
        self.assertEqual(len(result["sha256"]), 64)
        self.assertEqual(result["spec"], str(self.root / SPEC))

    def test_rejects_other_toolchains_and_non_simulator_destinations(self):
        for version in ("Xcode 16.3", "Xcode 17.0", "Xcode 26.2", "Xcode 27.0", "Xcode 16.4 extra", ""):
            with self.subTest(version=version), self.assertRaises(ValueError):
                self.inspect(version=version)
        for sdk in ("iphoneos", "", "macosx", "iphonesimulator "):
            with self.subTest(sdk=sdk), self.assertRaises(ValueError):
                self.inspect(sdk=sdk)

    def test_absent_corrupt_duplicate_and_unsupported_locks_fail_closed(self):
        lock = self.root / "Configuration" / LOCK
        lock.unlink()
        with self.assertRaises(ValueError):
            self.inspect()
        lock.write_text("{bad")
        with self.assertRaises(ValueError):
            self.inspect()
        self.write_graph([self.pin, self.pin])
        with self.assertRaises(ValueError):
            self.inspect()
        self.write_graph([self.pin], version=99)
        with self.assertRaises(ValueError):
            self.inspect()

    def test_firebase_version_revision_source_and_identity_are_checked(self):
        for change in ({"state": {"version": "13.2.0", "revision": FIREBASE_REVISION}},
                       {"state": {"version": "12.11.0", "revision": "a" * 40}},
                       {"location": "https://example.org/firebase.git"},
                       {"identity": "not-firebase"}):
            with self.subTest(change=change):
                self.write_graph([{**self.pin, **change}])
                with self.assertRaises(ValueError):
                    self.inspect()

    def test_transitive_pins_must_be_fixed_unique_and_https(self):
        other = {"identity": "other", "kind": "remoteSourceControl", "location": "https://example.org/other.git",
                 "state": {"revision": "a" * 40, "version": "1.0.0"}}
        self.write_graph([self.pin, other])
        self.assertEqual(self.inspect()["status"], "unverified-candidate")
        for change in ({"location": "http://example.org/other.git"},
                       {"location": "https://user:password@example.org/other.git"},
                       {"location": "https://example.org/other.git?token=x"},
                       {"kind": "localSourceControl"}, {"state": {"revision": "main"}},
                       {"identity": "firebase-ios-sdk"}):
            with self.subTest(change=change):
                self.write_graph([self.pin, {**other, **change}])
                with self.assertRaises(ValueError):
                    self.inspect()

    def test_missing_candidate_spec_is_rejected(self):
        (self.root / SPEC).unlink()
        with self.assertRaises(ValueError):
            self.inspect()


class SpecIsolationTests(unittest.TestCase):
    def test_release_does_not_select_candidate(self):
        root = Path(__file__).resolve().parents[1]
        release = (root / "scripts/release_ios.py").read_text()
        hosted = (root / "scripts/release_ios17.py").read_text()
        self.assertIn('root / "Configuration/BotFirebase-Package.resolved"', release)
        for content in (release, hosted):
            self.assertNotIn(SPEC, content)
            self.assertNotIn(LOCK, content)
            self.assertNotIn("firebase_xcode16_candidate", content)
        lock = json.loads((root / "Configuration/BotFirebase-Package.resolved").read_text())
        firebase = [p for p in lock["pins"] if p["identity"] == "firebase-ios-sdk"]
        self.assertEqual(len(firebase), 1)
        self.assertEqual(firebase[0]["state"]["version"], "13.2.0")

    def test_store_release_generates_with_production_spec_and_lock_and_bot_is_rejected(self):
        root = Path(__file__).resolve().parents[1]
        production_lock = (root / "Configuration/BotFirebase-Package.resolved").read_bytes()
        with tempfile.TemporaryDirectory() as temp:
            output = Path(temp)
            with patch.object(release_ios, "run") as run:
                project = release_ios.generate_project(root, output, "store")
            run.assert_called_once_with(
                ["xcodegen", "generate", "--spec", str(root / "project.yml"), "--project", str(output)],
                "產生獨立建置專案",
            )
            lock = project / "project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
            self.assertEqual(lock.read_bytes(), production_lock)
        with tempfile.TemporaryDirectory() as temp, patch.object(release_ios, "run") as run:
            output = Path(temp) / "new"
            with self.assertRaises(release_ios.ReleaseError): release_ios.generate_project(root, output, "bot")
            run.assert_not_called()
            self.assertFalse(output.exists())

    def test_xcodegen_merge_changes_version_and_simulator_setting_only(self):
        xcodegen = os.environ.get("XCODEGEN")
        if not xcodegen:
            self.skipTest("XCODEGEN executable not supplied")
        root = Path(__file__).resolve().parents[1]
        def dump(spec):
            output = subprocess.check_output([xcodegen, "dump", "--no-env", "--spec", str(root / spec), "--type", "json"], text=True)
            return json.loads(output)
        production, candidate = dump("project.yml"), dump(SPEC)
        self.assertEqual(production["packages"]["Firebase"]["exactVersion"], "13.2.0")
        self.assertEqual(candidate["packages"]["Firebase"]["exactVersion"], "12.11.0")
        self.assertEqual(candidate.pop("include"), ["project.yml"])
        self.assertEqual(candidate["settings"]["base"].pop("SUPPORTED_PLATFORMS"), "iphonesimulator")
        candidate["packages"]["Firebase"]["exactVersion"] = "13.2.0"
        self.assertEqual(candidate, production)
        products = {d.get("product") for d in production["targets"]["WoowAssistant"]["dependencies"] if isinstance(d, dict)}
        self.assertTrue({"FirebaseCore", "FirebaseMessaging"} <= products)


if __name__ == "__main__":
    unittest.main()

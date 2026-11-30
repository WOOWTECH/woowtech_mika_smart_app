import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

import firebase_xcode16_runner as runner
from firebase_xcode16_candidate import FIREBASE_LOCATION, FIREBASE_REVISION


class RunnerTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        base = Path(self.tmp.name).resolve()
        self.workspace, self.temp = base / "checkout", base / "temp"
        self.workspace.mkdir()
        self.temp.mkdir()
        self.env = {"GITHUB_ACTIONS": "true", "GITHUB_RUN_ID": "123", "GITHUB_RUN_ATTEMPT": "1", "GITHUB_SHA": "a" * 40,
                    "GITHUB_WORKSPACE": str(self.workspace), "RUNNER_TEMP": str(self.temp)}
        ios = self.workspace / "ios"
        (ios / "project-xcode16-validation.yml").parent.mkdir(parents=True)
        (ios / "project-xcode16-validation.yml").write_text("fixture")
        (ios / "project.yml").write_text("production fixture")
        for name in ("Info-Debug.plist", "Info-Release.plist", "WoowAssistant.entitlements",
                     "BotNotificationService.entitlements", "BotNotificationService/Info.plist"):
            path = ios / "Configuration" / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("fixture")
        self.graph = {"version": 3, "pins": [{"identity": "firebase-ios-sdk", "kind": "remoteSourceControl",
                      "location": FIREBASE_LOCATION, "state": {"version": "12.11.0", "revision": FIREBASE_REVISION}}]}
        self.calls = []
        self.summary = {"result": "Passed", "totalTestCount": 1, "passedTests": 1,
                        "failedTests": 0, "skippedTests": 0, "expectedFailures": 0}
        self.test_log = "Test Case '-[AssistantPersistenceTests.BotPushTests testAndroidCapabilityDoesNotAuthorizeIOSRegistration]' passed (0.001 seconds)."

    def fake_run(self, argv, cwd, log, timeout):
        args = [str(a) for a in argv]
        self.calls.append((args, cwd, timeout))
        name = log.stem
        output = ""
        if name == "source-commit":
            output = "a" * 40 + "\n"
        elif name == "xcode-version":
            output = "Xcode 16.4\nBuild version 16F6\n"
        elif name == "simulator-inventory":
            output = json.dumps({"devices": {runner.RUNTIME: [{"name": runner.DEVICE, "isAvailable": True,
                                                               "udid": "11111111-2222-3333-4444-555555555555"}]}})
        elif name == "download-xcodegen":
            Path(args[args.index("--output") + 1]).write_bytes(b"fixture")
        elif name == "resolve-candidate":
            project = Path(args[args.index("-project") + 1])
            lock = project / "project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
            lock.parent.mkdir(parents=True)
            lock.write_text(json.dumps(self.graph))
        elif name == "test":
            output = self.test_log
        elif name == "test-summary":
            output = json.dumps(self.summary)
        log.write_text(output)
        return output

    def run_fake(self):
        import hashlib
        with patch.object(runner, "run", side_effect=self.fake_run), \
             patch.object(runner, "XCODEGEN_SHA256", hashlib.sha256(b"fixture").hexdigest()):
            return runner.run_experiment(self.env)

    def status(self):
        return json.loads((self.temp / "firebase-xcode16-123-1/evidence/status.json").read_text())

    def test_success_uses_isolated_locked_graph_and_one_unsigned_simulator_test(self):
        self.assertEqual(self.run_fake(), 0)
        status = self.status()
        self.assertEqual(status["status"], "passed")
        self.assertEqual(status["graph"]["status"], "unverified-candidate")
        xcodes = [args for args, _, _ in self.calls if args[0] == "xcodebuild"]
        self.assertEqual(len(xcodes), 5)  # version, initial resolution, locked resolution, app build, test
        initial, locked, build, test = xcodes[1:]
        for args in (initial, locked, build, test):
            self.assertIn("-disablePackageRepositoryCache", args)
            self.assertEqual(args[args.index("-configuration") + 1], "Debug")
            self.assertEqual(args[args.index("-packageAuthorizationProvider") + 1], "netrc")
            for flag in ("-project", "-clonedSourcePackagesDirPath", "-packageCachePath", "-derivedDataPath"):
                self.assertTrue(Path(args[args.index(flag) + 1]).is_relative_to(self.temp))
        self.assertNotIn("-onlyUsePackageVersionsFromResolvedFile", initial)
        self.assertIn("-onlyUsePackageVersionsFromResolvedFile", locked)
        self.assertIn("-onlyUsePackageVersionsFromResolvedFile", build)
        self.assertIn("-onlyUsePackageVersionsFromResolvedFile", test)
        self.assertIn("CODE_SIGNING_ALLOWED=NO", build)
        self.assertIn("CODE_SIGNING_ALLOWED=NO", test)
        self.assertIn("-only-testing:" + runner.SELECTOR, test)
        self.assertEqual(test[test.index("-sdk") + 1], "iphonesimulator")
        self.assertFalse((self.workspace / "ios/Configuration/Xcode16Firebase-Package.resolved").exists())

    def test_timeout_stops_before_build_and_preserves_status(self):
        original = self.fake_run
        def fail(argv, cwd, log, timeout):
            if log.stem == "resolve-candidate":
                raise runner.ExperimentError("timeout", "fixture timeout")
            return original(argv, cwd, log, timeout)
        import hashlib
        with patch.object(runner, "run", side_effect=fail), \
             patch.object(runner, "XCODEGEN_SHA256", hashlib.sha256(b"fixture").hexdigest()):
            self.assertEqual(runner.run_experiment(self.env), 1)
        self.assertEqual(self.status()["failure"], "timeout")
        self.assertEqual(self.status()["stage"], "resolve-candidate")
        self.assertFalse(any("test" in args for args, _, _ in self.calls))

    def test_resolution_command_failure_is_reported_without_guessing_network_cause(self):
        original = self.fake_run
        def fail(argv, cwd, log, timeout):
            if log.stem == "resolve-candidate":
                raise runner.ExperimentError("command_failed", "fixture failure")
            return original(argv, cwd, log, timeout)
        import hashlib
        with patch.object(runner, "run", side_effect=fail), \
             patch.object(runner, "XCODEGEN_SHA256", hashlib.sha256(b"fixture").hexdigest()):
            self.assertEqual(runner.run_experiment(self.env), 1)
        self.assertEqual(self.status()["failure"], "command_failed")
        self.assertEqual(self.status()["stage"], "resolve-candidate")
        self.assertFalse(any("build" in args or "test" in args for args, _, _ in self.calls))

    def test_locked_resolution_mutation_stops_before_build(self):
        original = self.fake_run
        def mutate(argv, cwd, log, timeout):
            output = original(argv, cwd, log, timeout)
            if log.stem == "resolve-locked":
                project = Path(str(argv[list(argv).index("-project") + 1]))
                (project / "project.xcworkspace/xcshareddata/swiftpm/Package.resolved").write_text("changed")
            return output
        import hashlib
        with patch.object(runner, "run", side_effect=mutate), \
             patch.object(runner, "XCODEGEN_SHA256", hashlib.sha256(b"fixture").hexdigest()):
            self.assertEqual(runner.run_experiment(self.env), 1)
        self.assertEqual(self.status()["failure"], "lock_changed")
        self.assertFalse(any("build" in args or "test" in args for args, _, _ in self.calls))

    def test_invalid_graph_stops_before_locked_resolution(self):
        self.graph["pins"][0]["state"]["version"] = "13.2.0"
        self.assertEqual(self.run_fake(), 1)
        self.assertEqual(self.status()["failure"], "invalid_graph")
        self.assertEqual(self.status()["stage"], "validate-graph")
        self.assertFalse(any("-onlyUsePackageVersionsFromResolvedFile" in args for args, _, _ in self.calls))

    def test_timeout_and_command_failure_are_distinct(self):
        log = self.temp / "command.log"
        with self.assertRaises(runner.ExperimentError) as timeout:
            runner.run([sys.executable, "-c", "import time; time.sleep(2)"], self.workspace, log, 0.05)
        self.assertEqual(timeout.exception.kind, "timeout")
        with self.assertRaises(runner.ExperimentError) as failure:
            runner.run([sys.executable, "-c", "raise SystemExit(2)"], self.workspace, log, 2)
        self.assertEqual(failure.exception.kind, "command_failed")

    def test_simulator_and_test_completion_fail_closed(self):
        with self.assertRaises(runner.ExperimentError):
            runner.choose_simulator({"devices": {}})
        duplicate = {"name": runner.DEVICE, "isAvailable": True, "udid": "11111111-2222-3333-4444-555555555555"}
        with self.assertRaises(runner.ExperimentError):
            runner.choose_simulator({"devices": {runner.RUNTIME: [duplicate, duplicate]}})
        runner.check_summary(self.summary, self.test_log)
        for summary, log in (({**self.summary, "skippedTests": 1}, self.test_log),
                             ({**self.summary, "passedTests": 0}, self.test_log),
                             (self.summary, "started only"), (self.summary, self.test_log * 2)):
            with self.subTest(summary=summary, log=log), self.assertRaises(runner.ExperimentError):
                runner.check_summary(summary, log)

    def test_source_mismatch_stops_before_download(self):
        self.env["GITHUB_SHA"] = "b" * 40
        self.assertEqual(self.run_fake(), 1)
        self.assertEqual(self.status()["failure"], "source_mismatch")
        self.assertFalse(any(args[0] == "curl" for args, _, _ in self.calls))

    def test_requires_unique_temp_outside_checkout(self):
        with self.assertRaises(runner.ExperimentError):
            runner.isolated_paths({**self.env, "GITHUB_ACTIONS": "false"})
        with self.assertRaises(runner.ExperimentError):
            runner.isolated_paths({**self.env, "GITHUB_RUN_ID": "../outside"})
        nested = self.workspace / "temp"
        nested.mkdir()
        with self.assertRaises(runner.ExperimentError):
            runner.isolated_paths({**self.env, "RUNNER_TEMP": str(nested)})
        (self.temp / "firebase-xcode16-123-1").mkdir()
        with self.assertRaises(runner.ExperimentError):
            runner.isolated_paths(self.env)

    def test_workflow_is_manual_and_does_not_use_secrets_or_cache_actions(self):
        root = Path(__file__).resolve().parents[2]
        workflow = (root / ".github/workflows/ios-firebase-xcode16-candidate.yml").read_text()
        self.assertIn("  workflow_dispatch:", workflow)
        self.assertNotIn("pull_request:", workflow)
        self.assertNotIn("  push:", workflow)
        self.assertIn("  contents: read", workflow)
        self.assertIn("persist-credentials: false", workflow)
        for forbidden in ("secrets.", "actions/cache", "setup-xcode", "upload-release", "workflow_call:", "id-token:"):
            self.assertNotIn(forbidden, workflow)
        self.assertIn("if: ${{ always() }}", workflow)
        self.assertIn("/evidence", workflow)


if __name__ == "__main__":
    unittest.main()

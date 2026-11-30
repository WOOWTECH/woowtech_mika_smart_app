import json
import os
from pathlib import Path
import subprocess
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
                    "GITHUB_EVENT_NAME": "workflow_dispatch", "GITHUB_REPOSITORY": runner.REPOSITORY,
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
        elif name == "source-parents":
            output = "c" * 40 + " " + "b" * 40 + "\n"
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

    def pr_event(self):
        event = {"action": "synchronize", "repository": {"full_name": runner.REPOSITORY},
                 "pull_request": {"number": 89, "state": "open",
                    "head": {"ref": runner.PR_HEAD, "sha": "b" * 40, "repo": {"full_name": runner.REPOSITORY}},
                    "base": {"ref": runner.PR_BASE, "sha": "c" * 40, "repo": {"full_name": runner.REPOSITORY}}}}
        event_path = self.temp / "event.json"
        event_path.write_text(json.dumps(event))
        env = {**self.env, "GITHUB_EVENT_NAME": "pull_request", "GITHUB_REF": "refs/pull/89/merge",
               "GITHUB_HEAD_REF": runner.PR_HEAD, "GITHUB_BASE_REF": runner.PR_BASE,
               "GITHUB_EVENT_PATH": str(event_path)}
        return event, event_path, env

    def test_pr_merge_checkout_matches_event_sha_and_ordered_parents(self):
        _, _, self.env = self.pr_event()
        self.assertEqual(self.run_fake(), 0)
        self.assertEqual(self.status()["source_commit"], self.env["GITHUB_SHA"])
        self.assertEqual(self.status()["pull_request"]["head_sha"], "b" * 40)
        self.assertEqual(self.status()["pull_request"]["base_sha"], "c" * 40)

    def test_pr_parent_mismatch_fails_before_download(self):
        event, event_path, self.env = self.pr_event()
        event["pull_request"]["head"]["sha"] = "d" * 40
        event_path.write_text(json.dumps(event))
        self.assertEqual(self.run_fake(), 1)
        self.assertEqual(self.status()["failure"], "source_mismatch")
        self.assertFalse(any(args[0] == "curl" for args, _, _ in self.calls))

    def test_rejects_forks_other_prs_refs_and_events(self):
        event, event_path, env = self.pr_event()
        self.assertEqual(runner.validate_event(env)["number"], 89)
        for changed in ({"GITHUB_REF": "refs/pull/90/merge"}, {"GITHUB_HEAD_REF": "other"},
                        {"GITHUB_BASE_REF": "main"}, {"GITHUB_REPOSITORY": "other/repo"},
                        {"GITHUB_EVENT_NAME": "pull_request_target"}):
            with self.subTest(changed=changed), self.assertRaises(runner.ExperimentError):
                runner.validate_event({**env, **changed})
        for mutate in (lambda p: p["pull_request"]["head"]["repo"].update(full_name="fork/repo"),
                       lambda p: p["pull_request"]["head"].update(repo=None),
                       lambda p: p["repository"].update(full_name="other/repo"),
                       lambda p: p["pull_request"]["base"]["repo"].update(full_name="other/repo"),
                       lambda p: p["pull_request"]["head"].update(ref="other"),
                       lambda p: p["pull_request"]["base"].update(ref="main"),
                       lambda p: p["pull_request"].update(number=90),
                       lambda p: p.update(action="closed"),
                       lambda p: p["pull_request"]["head"].update(sha="bad")):
            copy = json.loads(json.dumps(event))
            mutate(copy)
            event_path.write_text(json.dumps(copy))
            with self.assertRaises(runner.ExperimentError):
                runner.validate_event(env)

    def test_shallow_or_wrong_parent_order_fails_closed(self):
        pr = {"base_sha": "c" * 40, "head_sha": "b" * 40}
        for parents in ("", "c" * 40, "b" * 40 + " " + "c" * 40,
                        "c" * 40 + " " + "b" * 40 + " " + "d" * 40):
            with self.subTest(parents=parents), self.assertRaises(runner.ExperimentError):
                runner.validate_merge_parents(parents, pr)

    def test_depth_two_checkout_retains_merge_parents(self):
        source, clone = self.temp / "source", self.temp / "clone"
        source.mkdir()
        git_env = {**os.environ, "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"}
        def git(cwd, *args):
            result = subprocess.run(["git", *args], cwd=cwd, env=git_env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
            self.assertEqual(result.returncode, 0, result.stdout)
            return result.stdout.strip()
        git(source, "init", "-q")
        git(source, "config", "user.name", "Fixture")
        git(source, "config", "user.email", "fixture@example.invalid")
        (source / "root").write_text("root")
        git(source, "add", "root")
        git(source, "commit", "-q", "-m", "root")
        git(source, "branch", "-M", "base")
        git(source, "checkout", "-q", "-b", "feature-side")
        (source / "head").write_text("head")
        git(source, "add", "head")
        git(source, "commit", "-q", "-m", "head")
        head = git(source, "rev-parse", "HEAD")
        git(source, "checkout", "-q", "base")
        (source / "base").write_text("base")
        git(source, "add", "base")
        git(source, "commit", "-q", "-m", "base")
        base = git(source, "rev-parse", "HEAD")
        git(source, "merge", "-q", "--no-ff", "feature-side", "-m", "merge")
        git(self.temp, "clone", "-q", "--depth", "2", source.as_uri(), str(clone))
        parents = git(clone, "show", "-s", "--format=%P", "HEAD", "--")
        self.assertEqual(parents.split(), [base, head])
        runner.validate_merge_parents(parents, {"base_sha": base, "head_sha": head})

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

    def test_workflow_is_restricted_and_does_not_use_secrets_or_cache_actions(self):
        root = Path(__file__).resolve().parents[2]
        workflow = (root / ".github/workflows/ios-firebase-xcode16-candidate.yml").read_text()
        self.assertIn("  workflow_dispatch:", workflow)
        self.assertIn("  pull_request:", workflow)
        self.assertIn("github.event.pull_request.number == 89", workflow)
        self.assertIn("github.event.pull_request.head.repo.full_name == github.repository", workflow)
        self.assertIn("github.event.pull_request.head.ref == 'ios/team-1129/voice-keep-active'", workflow)
        self.assertIn("branches: [ios/team-1129/codex-integrate]", workflow)
        self.assertIn("      - ios/project-xcode16-validation.yml", workflow)
        self.assertIn("fetch-depth: 2", workflow)
        self.assertNotIn("          ref:", workflow)  # checkout defaults to the event merge ref/SHA
        self.assertNotIn("  push:", workflow)
        self.assertIn("  contents: read", workflow)
        self.assertIn("persist-credentials: false", workflow)
        for forbidden in ("secrets.", "actions/cache", "setup-xcode", "upload-release", "workflow_call:", "pull_request_target:", "id-token:"):
            self.assertNotIn(forbidden, workflow)
        self.assertIn("if: ${{ always() }}", workflow)
        self.assertIn("/evidence", workflow)


if __name__ == "__main__":
    unittest.main()

"""Source-only handoff tests: fake filesystem/subprocess; never launch native UI."""
import copy
import hashlib
import io
import json
from pathlib import Path
import plistlib
import subprocess
import traceback
import unittest
from unittest.mock import Mock, patch

import prepare_simulator_ui as ui


class MemoryFiles:
    def __init__(self):
        self.files = {}
        self.directories = {Path("/ci")}
        self.links = set()
        self.executables = set()
        self.reports = {}

    def read_regular(self, path, limit):
        if path in self.links or path not in self.files or len(self.files[path]) > limit:
            raise ValueError("Missing or invalid fixture file")
        return self.files[path]

    def resolve(self, path):
        if path not in self.files and path not in self.directories:
            raise FileNotFoundError("Missing fixture path")
        return path

    def is_dir(self, path):
        return path in self.directories

    def exists(self, path):
        return path in self.files or path in self.directories or path in self.links

    def executable(self, path):
        return path in self.files and path in self.executables and path not in self.links

    def mkdir_new(self, path):
        if self.exists(path):
            raise FileExistsError("Existing fixture output")
        if path.parent not in self.directories:
            raise FileNotFoundError("Missing fixture parent")
        self.directories.add(path)

    def write_report(self, path, report):
        if self.exists(path):
            raise FileExistsError("Existing fixture report")
        self.reports[path] = copy.deepcopy(report)
        self.files[path] = json.dumps(report).encode()


class PrepareSimulatorUITests(unittest.TestCase):
    SOURCE = "11111111-2222-3333-4444-555555555555"
    OWN = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
    OTHER = "12345678-1234-5678-1234-123456789ABC"
    RUNTIME = "com.apple.CoreSimulator.SimRuntime.iOS-26-2"
    TYPE = "com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5-16GB"
    NAME = "Woow-CI-" + "a" * 32
    PRIVATE_OUTPUT = b"synthetic-private-native-output"
    PRIVATE_ARGUMENT = "synthetic-private-argument"
    PRIVATE_ENVIRONMENT = "synthetic-private-environment"
    # Synthetic PNG header only: native PNG/image validity is not tested here.
    PNG = b"\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR" + b"\x00\x00\x00\x01" * 2 + b"\x00" * 9

    def setUp(self):
        self.fs = MemoryFiles()
        self.state_path = Path("/ci/test-simulator.json")
        self.output = Path("/ci/frontend")
        self.developer = Path("/Applications/Xcode_26.2.app/Contents/Developer")
        self.app = self.developer / "Applications/Simulator.app"
        self.plist_path = self.app / "Contents/Info.plist"
        self.executable = self.app / "Contents/MacOS/Simulator"
        self.environment = {"GITHUB_ACTIONS": "true", "DEVELOPER_DIR": str(self.developer),
                            "PRIVATE_FIXTURE_ENV": self.PRIVATE_ENVIRONMENT}
        self.state = {
            "owner": ui.OWNER, "mode": "fresh", "creation_attempted": True,
            "phase": "ready_to_boot", "source_simulator_id": self.SOURCE,
            "simulator_id": self.OWN, "created_name": self.NAME,
            "runtime_identifier": self.RUNTIME, "device_type_identifier": self.TYPE,
        }
        self.write_state()
        self.inventory = {"devices": {self.RUNTIME: [
            {"udid": self.SOURCE, "name": "Source iPad", "deviceTypeIdentifier": self.TYPE,
             "state": "Shutdown", "isAvailable": True},
            {"udid": self.OWN, "name": self.NAME, "deviceTypeIdentifier": self.TYPE,
             "state": "Booted", "isAvailable": True}]}}
        self.fs.directories.update({self.developer, self.app})
        self.info = {"CFBundleIdentifier": "com.apple.iphonesimulator",
                     "CFBundlePackageType": "APPL", "CFBundleExecutable": "Simulator"}
        self.write_info()
        self.fs.files[self.executable] = b"not executable test bytes"
        self.fs.executables.add(self.executable)
        self.failure = None
        self.screenshot = self.PNG
        self.run = Mock(side_effect=self.native)
        self.clock = Mock(side_effect=[10.0, 10.125, 20.0, 20.25, 30.0, 30.375])

    def write_state(self):
        self.fs.files[self.state_path] = json.dumps(self.state).encode()

    def write_info(self):
        self.fs.files[self.plist_path] = plistlib.dumps(self.info)

    def native(self, argv, **kwargs):
        self.assertEqual(kwargs["env"], self.environment)
        self.assertIs(kwargs["check"], True)
        self.assertIs(kwargs["capture_output"], True)
        self.assertEqual(kwargs["stdin"], subprocess.DEVNULL)
        if argv == ["/usr/bin/xcrun", "simctl", "list", "devices", "--json"]:
            kind, seconds, data = "list", 60, json.dumps(self.inventory).encode()
        elif argv == ["/usr/bin/open", "-n", "-a", str(self.app), "--args", "-CurrentDeviceUDID", self.OWN]:
            kind, seconds, data = "open", 45, self.PRIVATE_OUTPUT
        elif argv == ["/usr/bin/xcrun", "simctl", "io", self.OWN, "screenshot", "--type=png", str(self.output / "framebuffer.png")]:
            kind, seconds, data = "capture", 60, self.PRIVATE_OUTPUT
        else:
            self.fail("Unexpected native command; no fallback/mutation is permitted")
        self.assertEqual(kwargs["timeout"], seconds)
        if self.failure == kind:
            raise subprocess.CalledProcessError(23, argv + [self.PRIVATE_ARGUMENT],
                                                output=self.PRIVATE_OUTPUT, stderr=self.PRIVATE_OUTPUT)
        if self.failure == kind + "-timeout":
            raise subprocess.TimeoutExpired(argv + [self.PRIVATE_ARGUMENT], seconds,
                                            output=self.PRIVATE_OUTPUT, stderr=self.PRIVATE_OUTPUT)
        if self.failure == kind + "-oserror":
            raise OSError(2, self.PRIVATE_OUTPUT.decode(), self.PRIVATE_ARGUMENT)
        if self.failure == kind + "-returned-nonzero":
            return subprocess.CompletedProcess(argv, 23, stdout=self.PRIVATE_OUTPUT,
                                               stderr=self.PRIVATE_OUTPUT)
        if kind == "capture" and self.screenshot is not None:
            self.fs.files[self.output / "framebuffer.png"] = self.screenshot
        return subprocess.CompletedProcess(argv, 0, stdout=data, stderr=self.PRIVATE_OUTPUT)

    def prepare(self):
        with patch.object(ui.time, "monotonic", self.clock):
            return ui.prepare(self.state_path, self.output, environment=self.environment, run=self.run, fs=self.fs)

    def report(self):
        return self.fs.reports[self.output / "prepare-simulator-ui.json"]

    def assert_rejected_without_open(self):
        with self.assertRaises((ValueError, OSError)):
            self.prepare()
        for call in self.run.call_args_list:
            self.assertEqual(call.args[0], ["/usr/bin/xcrun", "simctl", "list", "devices", "--json"])

    def test_owned_booted_positive_control_single_capture_without_ax_claim(self):
        original = self.fs.files[self.state_path]
        report = self.prepare()
        self.assertEqual(self.run.call_count, 3)
        self.assertEqual(sum(call.kwargs["timeout"] for call in self.run.call_args_list), 165)
        self.assertTrue(report["frontend_requested"])
        self.assertTrue(report["framebuffer_captured"])
        self.assertEqual(report["capture_attempts"], 1)
        self.assertEqual(report["capture_limit"], 1)
        self.assertEqual(report["ax_readiness"], "not_checked")
        self.assertNotIn("ax_ready", report)
        self.assertEqual(report["framebuffer_sha256"], hashlib.sha256(self.PNG).hexdigest())
        self.assertEqual(report["framebuffer_bytes"], len(self.PNG))
        self.assertEqual(report, self.report())
        self.assertEqual(self.fs.files[self.state_path], original)
        self.assertEqual(report["commands"], [
            {"label": label, "elapsed_seconds": elapsed, "exit_code": 0,
             "timed_out": False, "failure_kind": None}
            for label, elapsed in (("inventory", 0.125), ("frontend_request", 0.25), ("framebuffer", 0.375))])
        self.assertEqual(self.clock.call_count, 6)
        encoded = json.dumps(report)
        for forbidden in (self.PRIVATE_OUTPUT.decode(), self.PRIVATE_ARGUMENT,
                          self.PRIVATE_ENVIRONMENT, str(self.app), "/usr/bin/open"):
            self.assertNotIn(forbidden, encoded)

    def test_missing_state_cannot_open_or_capture(self):
        del self.fs.files[self.state_path]
        self.assert_rejected_without_open()
        self.run.assert_not_called()

    def test_unowned_incomplete_cleaned_or_source_state_cannot_open(self):
        for change in ({"owner": "other"}, {"mode": "existing"}, {"creation_attempted": False},
                       {"creation_attempted": 1}, {"phase": "creating"}, {"phase": "created"},
                       {"simulator_id": self.SOURCE}, {"simulator_id": "booted"},
                       {"created_name": "Source iPad"}, {"runtime_identifier": "other"},
                       {"device_type_identifier": "other"}, {"cleanup": "deleted"},
                       {"delete_attempted": False}):
            with self.subTest(change=change):
                self.setUp()
                self.state.update(change)
                self.write_state()
                self.assert_rejected_without_open()
                self.run.assert_not_called()

    def test_linked_oversized_duplicate_key_or_nonobject_state_cannot_open(self):
        for kind in ("link", "oversized", "duplicate", "array", "bad-json"):
            with self.subTest(kind=kind):
                self.setUp()
                if kind == "link": self.fs.links.add(self.state_path)
                elif kind == "oversized": self.fs.files[self.state_path] = b" " * (ui.MAX_STATE_BYTES + 1)
                elif kind == "duplicate":
                    self.fs.files[self.state_path] = b'{"owner":"forged",' + self.fs.files[self.state_path][1:]
                elif kind == "array": self.fs.files[self.state_path] = b"[]"
                else: self.fs.files[self.state_path] = b"{"
                self.assert_rejected_without_open()
                self.run.assert_not_called()

    def test_live_identity_state_and_availability_must_match(self):
        for key, value in (("state", "Shutdown"), ("state", "Booting"), ("isAvailable", False),
                           ("isAvailable", 1), ("name", "changed"),
                           ("deviceTypeIdentifier", self.TYPE + "-other"), ("udid", self.OTHER)):
            with self.subTest(key=key, value=value):
                self.setUp()
                self.inventory["devices"][self.RUNTIME][1][key] = value
                self.assert_rejected_without_open()
                self.assertEqual(self.run.call_count, 1)

    def test_missing_duplicate_uuid_duplicate_name_or_wrong_runtime_cannot_open(self):
        for kind in ("missing", "uuid", "name", "runtime"):
            with self.subTest(kind=kind):
                self.setUp()
                entries = self.inventory["devices"][self.RUNTIME]
                if kind == "missing": entries.pop()
                elif kind in ("uuid", "name"):
                    other = copy.deepcopy(entries[1])
                    if kind == "uuid": other["name"] = "another name"
                    else: other["udid"] = self.OTHER
                    self.inventory["devices"][self.RUNTIME + "-1"] = [other]
                else:
                    self.inventory["devices"][self.RUNTIME + "-1"] = entries[1:]
                    entries.pop()
                self.assert_rejected_without_open()
                self.assertEqual(self.run.call_count, 1)

    def test_missing_app_bad_bundle_identity_or_nonexecutable_cannot_open(self):
        for kind in ("missing-app", "id", "type", "executable-name", "executable-file", "plist"):
            with self.subTest(kind=kind):
                self.setUp()
                if kind == "missing-app": self.fs.directories.remove(self.app)
                elif kind == "id": self.info["CFBundleIdentifier"] = "com.apple.DeviceHub"
                elif kind == "type": self.info["CFBundlePackageType"] = "BNDL"
                elif kind == "executable-name": self.info["CFBundleExecutable"] = "../Other"
                elif kind == "executable-file": self.fs.executables.clear()
                self.write_info()
                if kind == "plist": self.fs.files[self.plist_path] = b"not a plist"
                with self.assertRaises((ValueError, OSError, plistlib.InvalidFileException)):
                    self.prepare()
                self.run.assert_not_called()

    def test_missing_relative_developer_dir_and_non_ci_are_rejected_without_fallback(self):
        for env in ({"GITHUB_ACTIONS": "true"}, {"GITHUB_ACTIONS": "true", "DEVELOPER_DIR": "relative"},
                    {"DEVELOPER_DIR": str(self.developer)}):
            with self.subTest(environment=env):
                self.setUp()
                self.environment = env
                self.assert_rejected_without_open()
                self.run.assert_not_called()

    def test_existing_output_directory_file_and_dangling_link_cannot_be_reused(self):
        for kind in ("directory", "file", "link"):
            with self.subTest(kind=kind):
                self.setUp()
                if kind == "directory": self.fs.directories.add(self.output)
                elif kind == "file": self.fs.files[self.output] = b"preserve"
                else: self.fs.links.add(self.output)
                self.assert_rejected_without_open()
                self.run.assert_not_called()
                self.assertEqual(self.fs.reports, {})

    def test_inventory_failure_or_timeout_never_opens(self):
        for failure in ("list", "list-timeout"):
            with self.subTest(failure=failure):
                self.setUp()
                self.failure = failure
                self.assert_rejected_without_open()
                self.assertEqual(self.run.call_count, 1)
                self.assertEqual(self.report()["phase"], "inventory")

    def test_open_failure_or_timeout_never_captures_or_retries(self):
        for failure in ("open", "open-timeout"):
            with self.subTest(failure=failure):
                self.setUp()
                self.failure = failure
                with self.assertRaisesRegex(ValueError, "Native command failed") as raised:
                    self.prepare()
                self.assertNotIn(self.PRIVATE_OUTPUT.decode(), str(raised.exception))
                self.assertEqual(self.run.call_count, 2)
                self.assertFalse(self.report()["frontend_requested"])
                self.assertFalse(self.report()["framebuffer_captured"])
                self.assertEqual(self.report()["capture_attempts"], 0)
                self.assertEqual(self.report()["phase"], "frontend_request")

    def test_capture_failure_or_timeout_preserves_failure_without_retry(self):
        for failure in ("capture", "capture-timeout"):
            with self.subTest(failure=failure):
                self.setUp()
                self.failure = failure
                with self.assertRaises(ValueError): self.prepare()
                self.assertEqual(self.run.call_count, 3)
                self.assertTrue(self.report()["frontend_requested"])
                self.assertFalse(self.report()["framebuffer_captured"])
                self.assertEqual(self.report()["capture_attempts"], 1)
                self.assertEqual(self.report()["status"], "failed")

    def test_each_native_failure_records_phase_kind_and_elapsed_without_raw_data(self):
        labels = ("inventory", "frontend_request", "framebuffer")
        elapsed = (0.125, 0.25, 0.375)
        for index, kind in enumerate(("list", "open", "capture")):
            for suffix, failure_kind, exit_code, timed_out in (
                    ("", "nonzero_exit", 23, False),
                    ("-timeout", "timeout", None, True),
                    ("-oserror", "os_error", None, False),
                    ("-returned-nonzero", "nonzero_exit", 23, False)):
                with self.subTest(command=kind, failure_kind=failure_kind, suffix=suffix):
                    self.setUp()
                    self.failure = kind + suffix
                    with self.assertRaises(ValueError) as raised:
                        self.prepare()
                    report = self.report()
                    self.assertEqual(report["status"], "failed")
                    self.assertEqual(report["phase"], labels[index])
                    expected = [
                        {"label": labels[i], "elapsed_seconds": elapsed[i], "exit_code": 0,
                         "timed_out": False, "failure_kind": None}
                        for i in range(index)]
                    expected.append({"label": labels[index], "elapsed_seconds": elapsed[index],
                                     "exit_code": exit_code, "timed_out": timed_out,
                                     "failure_kind": failure_kind})
                    self.assertEqual(report["commands"], expected)
                    self.assertEqual(self.run.call_count, index + 1)
                    self.assertEqual(self.clock.call_count, 2 * (index + 1))
                    self.assertEqual(report["frontend_requested"], index == 2)
                    self.assertFalse(report["framebuffer_captured"])
                    self.assertEqual(report["capture_attempts"], int(index == 2))
                    self.assertEqual(report["ax_readiness"], "not_checked")
                    # Exercise normal traceback rendering too: native exceptions
                    # are suppressed, not serialized as report/error details.
                    rendered = json.dumps(report) + "".join(traceback.format_exception(
                        type(raised.exception), raised.exception, raised.exception.__traceback__))
                    for forbidden in (self.PRIVATE_OUTPUT.decode(), self.PRIVATE_ARGUMENT,
                                      self.PRIVATE_ENVIRONMENT, str(self.app), "/usr/bin/open",
                                      "stdout", "stderr", "argv", "env", "errno"):
                        self.assertNotIn(forbidden, rendered)

    def test_main_failure_prints_only_fixed_message(self):
        self.failure = "capture-timeout"
        real_prepare = ui.prepare
        stdout, stderr = io.StringIO(), io.StringIO()
        with patch.object(ui.time, "monotonic", self.clock), \
                patch.object(ui, "prepare", side_effect=lambda *args: real_prepare(
                    *args, environment=self.environment, run=self.run, fs=self.fs)), \
                patch.object(ui.sys, "argv", ["prepare_simulator_ui.py", "--state", str(self.state_path),
                                              "--output", str(self.output)]), \
                patch.object(ui.sys, "stdout", stdout), patch.object(ui.sys, "stderr", stderr):
            self.assertEqual(ui.main(), 1)
        self.assertEqual(stdout.getvalue(), "")
        self.assertEqual(stderr.getvalue(),
                         "Simulator frontend/framebuffer preflight failed; AX readiness was not checked\n")
        self.assertEqual(self.report()["commands"][-1]["failure_kind"], "timeout")
        self.assertEqual(self.run.call_count, 3)

    def test_native_success_is_distinct_from_inventory_validation_failure(self):
        self.inventory["devices"][self.RUNTIME][1]["state"] = "Shutdown"
        with self.assertRaises(ValueError): self.prepare()
        report = self.report()
        self.assertEqual(report["status"], "failed")
        self.assertEqual(report["phase"], "inventory")
        self.assertEqual(report["commands"], [{"label": "inventory", "elapsed_seconds": 0.125,
                                              "exit_code": 0, "timed_out": False, "failure_kind": None}])
        self.assertFalse(report["frontend_requested"])
        self.assertEqual(self.run.call_count, 1)

    def test_missing_empty_non_png_or_zero_dimension_framebuffer_is_not_success(self):
        for image in (None, b"", b"not a png", self.PNG[:16] + b"\x00" * 4 + self.PNG[20:]):
            with self.subTest(image=image):
                self.setUp()
                self.screenshot = image
                with self.assertRaises(ValueError): self.prepare()
                self.assertEqual(self.run.call_count, 3)
                self.assertFalse(self.report()["framebuffer_captured"])
                self.assertEqual(self.report()["ax_readiness"], "not_checked")
                self.assertEqual(self.report()["phase"], "framebuffer")
                self.assertEqual(self.report()["status"], "failed")
                self.assertEqual(len(self.report()["commands"]), 3)
                self.assertTrue(all(item["exit_code"] == 0 and item["failure_kind"] is None
                                    and item["timed_out"] is False for item in self.report()["commands"]))

    def test_success_output_is_not_reused_for_second_capture(self):
        self.prepare()
        files = copy.deepcopy(self.fs.files)
        with self.assertRaises(ValueError): self.prepare()
        self.assertEqual(self.run.call_count, 3)
        self.assertEqual(self.fs.files, files)


if __name__ == "__main__":
    unittest.main()

"""Source-only handoff tests: fake filesystem/subprocess; never launch native UI."""
import copy
import hashlib
import json
from pathlib import Path
import plistlib
import subprocess
import unittest
from unittest.mock import Mock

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
        self.environment = {"GITHUB_ACTIONS": "true", "DEVELOPER_DIR": str(self.developer)}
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
        elif argv == ["/usr/bin/open", "-a", str(self.app), "--args", "-CurrentDeviceUDID", self.OWN]:
            kind, seconds, data = "open", 45, b""
        elif argv == ["/usr/bin/xcrun", "simctl", "io", self.OWN, "screenshot", "--type=png", str(self.output / "framebuffer.png")]:
            kind, seconds, data = "capture", 60, b""
        else:
            self.fail("Unexpected native command; no fallback/mutation is permitted")
        self.assertEqual(kwargs["timeout"], seconds)
        if self.failure == kind:
            raise subprocess.CalledProcessError(1, argv, stderr=b"private native output")
        if self.failure == kind + "-timeout":
            raise subprocess.TimeoutExpired(argv, seconds, stderr=b"private native output")
        if kind == "capture" and self.screenshot is not None:
            self.fs.files[self.output / "framebuffer.png"] = self.screenshot
        return subprocess.CompletedProcess(argv, 0, stdout=data)

    def prepare(self):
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
                self.assertNotIn("private native output", str(raised.exception))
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

    def test_missing_empty_non_png_or_zero_dimension_framebuffer_is_not_success(self):
        for image in (None, b"", b"not a png", self.PNG[:16] + b"\x00" * 4 + self.PNG[20:]):
            with self.subTest(image=image):
                self.setUp()
                self.screenshot = image
                with self.assertRaises(ValueError): self.prepare()
                self.assertEqual(self.run.call_count, 3)
                self.assertFalse(self.report()["framebuffer_captured"])
                self.assertEqual(self.report()["ax_readiness"], "not_checked")

    def test_success_output_is_not_reused_for_second_capture(self):
        self.prepare()
        files = copy.deepcopy(self.fs.files)
        with self.assertRaises(ValueError): self.prepare()
        self.assertEqual(self.run.call_count, 3)
        self.assertEqual(self.fs.files, files)


if __name__ == "__main__":
    unittest.main()

#!/usr/bin/env python3
"""Request the Simulator frontend and capture one owned fresh-CI framebuffer.

Run after bootstatus, BEFORE installing or launching any test/product app. The
trusted prepare_test_simulator.py state is an ownership checkpoint, not a signed
attestation of device contents. This script does not prove SpringBoard contents,
AX readiness, or a fix for XCTest initialization. It never boots, retries, resets,
changes preferences/permissions, or operates on the source device.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import time

from prepare_test_simulator import MAX_STATE_BYTES, OWNER, identifier


LIST_SECONDS = 60
OPEN_SECONDS = 45
SCREENSHOT_SECONDS = 60
MAX_INVENTORY_BYTES = 4 * 1024 * 1024
MAX_FRAMEBUFFER_BYTES = 32 * 1024 * 1024


class FileSystem:
    """Small injectable boundary; tests need neither native tools nor real files."""

    def read_regular(self, path, limit):
        if path.is_symlink() or not path.is_file() or path.stat().st_size > limit:
            raise ValueError("Invalid evidence/input file")
        with path.open("rb") as source:
            data = source.read(limit + 1)
        if len(data) > limit:
            raise ValueError("Input exceeds bound")
        return data

    def resolve(self, path):
        return path.resolve(strict=True)

    def is_dir(self, path):
        return path.is_dir()

    def exists(self, path):
        return path.exists() or path.is_symlink()

    def executable(self, path):
        return not path.is_symlink() and path.is_file() and os.access(path, os.X_OK)

    def mkdir_new(self, path):
        path.mkdir(mode=0o700)  # No parents/exist_ok: output is never reused.

    def write_report(self, path, report):
        with path.open("x", encoding="utf-8") as target:
            json.dump(report, target, indent=2, sort_keys=True)
            target.write("\n")


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("Duplicate JSON key")
        result[key] = value
    return result


def load_json(data, limit):
    if not isinstance(data, bytes) or len(data) > limit:
        raise ValueError("Invalid JSON size/type")
    return json.loads(data.decode("utf-8"), object_pairs_hook=unique_object)


def owned_state(data):
    state = load_json(data, MAX_STATE_BYTES)
    if (not isinstance(state, dict) or state.get("owner") != OWNER
            or state.get("mode") != "fresh" or state.get("creation_attempted") is not True
            or state.get("phase") != "ready_to_boot"
            or "cleanup" in state or "delete_attempted" in state):
        raise ValueError("Not a ready fresh ownership record")
    created = identifier(state.get("simulator_id"))
    source = identifier(state.get("source_simulator_id"))
    if created == source:
        raise ValueError("Source device is not owned")
    for key, pattern in (
            ("created_name", r"Woow-CI-[0-9a-f]{32}"),
            ("runtime_identifier", r"com\.apple\.CoreSimulator\.SimRuntime\.iOS-\d+-\d+(?:-\d+)?"),
            ("device_type_identifier", r"com\.apple\.CoreSimulator\.SimDeviceType\.[A-Za-z0-9-]+")):
        value = state.get(key)
        if not isinstance(value, str) or not re.fullmatch(pattern, value):
            raise ValueError("Invalid fresh identity metadata")
    return {"owner": OWNER, "mode": "fresh", "simulator_id": created,
            "source_simulator_id": source,
            **{key: state[key] for key in ("created_name", "runtime_identifier", "device_type_identifier")}}


def verify_booted(data, owned):
    inventory = load_json(data, MAX_INVENTORY_BYTES)
    if not isinstance(inventory, dict) or not isinstance(inventory.get("devices"), dict):
        raise ValueError("Invalid simulator inventory")
    matches = []
    for runtime, entries in inventory["devices"].items():
        if not isinstance(entries, list):
            raise ValueError("Invalid device records")
        for entry in entries:
            if not isinstance(entry, dict):
                raise ValueError("Invalid device record")
            observed = identifier(entry.get("udid"))
            if observed == owned["simulator_id"] or entry.get("name") == owned["created_name"]:
                matches.append((runtime, observed, entry))
    if len(matches) != 1:
        raise ValueError("Missing or ambiguous owned device")
    runtime, observed, entry = matches[0]
    if (observed != owned["simulator_id"] or runtime != owned["runtime_identifier"]
            or entry.get("name") != owned["created_name"]
            or entry.get("deviceTypeIdentifier") != owned["device_type_identifier"]
            or entry.get("isAvailable") is not True or entry.get("state") != "Booted"):
        raise ValueError("Owned device is not the expected Booted identity")


def simulator_app(environment, fs):
    raw = environment.get("DEVELOPER_DIR", "")
    if not raw or not Path(raw).is_absolute():
        raise ValueError("An explicit absolute DEVELOPER_DIR is required")
    developer = fs.resolve(Path(raw))
    if not fs.is_dir(developer) or developer.name != "Developer" or developer.parent.name != "Contents":
        raise ValueError("Expected an Xcode Developer directory")
    app = developer / "Applications/Simulator.app"
    if not fs.is_dir(app) or fs.resolve(app) != app:
        raise ValueError("Simulator app is missing")
    info = plistlib.loads(fs.read_regular(app / "Contents/Info.plist", 1024 * 1024))
    if (not isinstance(info, dict) or info.get("CFBundleIdentifier") != "com.apple.iphonesimulator"
            or info.get("CFBundlePackageType") != "APPL" or info.get("CFBundleExecutable") != "Simulator"
            or not fs.executable(app / "Contents/MacOS/Simulator")):
        raise ValueError("Unexpected Simulator bundle identity")
    return developer, app


def bounded(run, argv, seconds, environment, *, label, commands):
    # Labels are fixed at the three call sites, never derived from native data.
    # Keep only scalar diagnostics, including on failure; no exception text,
    # stdout/stderr, argv or environment may enter the report.
    diagnostic = {"label": label, "elapsed_seconds": None, "exit_code": None,
                  "timed_out": False, "failure_kind": None}
    started = time.monotonic()
    try:
        result = run(argv, check=True, capture_output=True, timeout=seconds,
                     env=environment, stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        diagnostic.update(timed_out=True, failure_kind="timeout")
        raise ValueError("Native command failed or exceeded its bound") from None
    except subprocess.CalledProcessError as error:
        diagnostic.update(exit_code=error.returncode if type(error.returncode) is int else None,
                          failure_kind="nonzero_exit")
        raise ValueError("Native command failed or exceeded its bound") from None
    except OSError:
        diagnostic["failure_kind"] = "os_error"
        raise ValueError("Native command failed or exceeded its bound") from None
    else:
        diagnostic["exit_code"] = result.returncode if type(result.returncode) is int else None
        if result.returncode != 0:
            diagnostic["failure_kind"] = "nonzero_exit"
            raise ValueError("Native command failed")
        return result.stdout
    finally:
        diagnostic["elapsed_seconds"] = round(max(0.0, time.monotonic() - started), 3)
        commands.append(diagnostic)


def prepare(state, output, *, environment=None, run=None, fs=None):
    environment = dict(os.environ if environment is None else environment)
    run = subprocess.run if run is None else run
    fs = FileSystem() if fs is None else fs
    if environment.get("GITHUB_ACTIONS") != "true":
        raise ValueError("This pre-install preflight is restricted to fresh GitHub CI")
    state, output = Path(state), Path(output)
    # Reject existing files, directories and dangling links before any command.
    if fs.exists(output):
        raise ValueError("Refusing to reuse output")
    output = fs.resolve(output.parent) / output.name
    if fs.exists(output):
        raise ValueError("Refusing to reuse resolved output")
    owned = owned_state(fs.read_regular(state, MAX_STATE_BYTES))
    developer, app = simulator_app(environment, fs)
    environment["DEVELOPER_DIR"] = str(developer)
    fs.mkdir_new(output)
    report = {**owned, "status": "failed", "phase": "inventory",
              "commands": [],
              "frontend_requested": False, "framebuffer_captured": False,
              "capture_attempts": 0, "capture_limit": 1,
              "ax_readiness": "not_checked",
              "scope": "fresh-ci-preinstall; framebuffer is not AX readiness"}
    try:
        verify_booted(bounded(run, ["/usr/bin/xcrun", "simctl", "list", "devices", "--json"],
                              LIST_SECONDS, environment, label="inventory", commands=report["commands"]), owned)
        report["phase"] = "frontend_request"
        # Request a new frontend instance so --args is supplied at launch,
        # rather than relying on an already-running Simulator's arguments.
        # This does not establish which window is visible or that AX is ready.
        bounded(run, ["/usr/bin/open", "-n", "-a", str(app), "--args", "-CurrentDeviceUDID", owned["simulator_id"]],
                OPEN_SECONDS, environment, label="frontend_request", commands=report["commands"])
        report["frontend_requested"] = True
        report["phase"] = "framebuffer"
        image = output / "framebuffer.png"
        if fs.exists(image):
            raise ValueError("Refusing to replace framebuffer")
        report["capture_attempts"] = 1
        bounded(run, ["/usr/bin/xcrun", "simctl", "io", owned["simulator_id"], "screenshot", "--type=png", str(image)],
                SCREENSHOT_SECONDS, environment, label="framebuffer", commands=report["commands"])
        data = fs.read_regular(image, MAX_FRAMEBUFFER_BYTES)
        if (len(data) < 33 or data[:8] != b"\x89PNG\r\n\x1a\n" or data[12:16] != b"IHDR"
                or int.from_bytes(data[16:20], "big") == 0 or int.from_bytes(data[20:24], "big") == 0):
            raise ValueError("No PNG framebuffer evidence")
        report.update(status="framebuffer_captured", phase="complete", framebuffer_captured=True,
                      framebuffer_file=image.name, framebuffer_bytes=len(data),
                      framebuffer_sha256=hashlib.sha256(data).hexdigest())
    finally:
        # Written once in our new directory, including a bounded failure phase.
        # The input ownership state and existing artifacts are never modified.
        fs.write_report(output / "prepare-simulator-ui.json", report)
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--state", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    try:
        prepare(args.state, args.output)
    except (ValueError, KeyError, TypeError, OSError, plistlib.InvalidFileException):
        print("Simulator frontend/framebuffer preflight failed; AX readiness was not checked", file=sys.stderr)
        return 1
    print("Simulator frontend requested; framebuffer captured; AX readiness not checked")
    return 0


if __name__ == "__main__":
    sys.exit(main())

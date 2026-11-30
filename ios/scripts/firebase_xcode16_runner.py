#!/usr/bin/env python3
"""Manual hosted-runner experiment. No release, signing, secrets or shared package cache."""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys

from firebase_xcode16_candidate import inspect_candidate

XCODEGEN_URL = "https://github.com/yonaskolb/XcodeGen/releases/download/2.44.1/xcodegen.artifactbundle.zip"
XCODEGEN_SHA256 = "cfa4e1ee82fc4c95bf7bd8f7db1fda6bd073605c76a8d5cbce50c54a81867eb2"
SELECTOR = "AssistantPersistenceTests/BotPushTests/testAndroidCapabilityDoesNotAuthorizeIOSRegistration"
RUNTIME = "com.apple.CoreSimulator.SimRuntime.iOS-18-5"
DEVICE = "iPhone 16"


class ExperimentError(Exception):
    def __init__(self, kind, message):
        super().__init__(message)
        self.kind = kind


def choose_simulator(payload):
    matches = [item for item in payload.get("devices", {}).get(RUNTIME, [])
               if item.get("isAvailable") is True and item.get("name") == DEVICE]
    if len(matches) != 1 or not re.fullmatch(r"[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}", matches[0].get("udid", "")):
        raise ExperimentError("simulator_unavailable", "exactly one available iPhone 16 on iOS 18.5 is required")
    return matches[0]["udid"]


def check_summary(summary, test_log):
    keys = ("totalTestCount", "passedTests", "failedTests", "skippedTests", "expectedFailures")
    if (not isinstance(summary, dict) or any(type(summary.get(k)) is not int for k in keys)
            or summary.get("result") != "Passed" or summary["totalTestCount"] != 1
            or summary["passedTests"] != 1 or any(summary[k] != 0 for k in keys[2:])
            or len(re.findall(r"Test Case '-\[AssistantPersistenceTests\.BotPushTests testAndroidCapabilityDoesNotAuthorizeIOSRegistration\]' passed \(", test_log)) != 1):
        raise ExperimentError("test_not_verified", "expected test did not complete exactly once without skips")


def isolated_paths(env):
    if env.get("GITHUB_ACTIONS") != "true" or not re.fullmatch(r"[0-9]+", env.get("GITHUB_RUN_ID", "")) or not re.fullmatch(r"[0-9]+", env.get("GITHUB_RUN_ATTEMPT", "")):
        raise ExperimentError("invalid_environment", "requires an identified GitHub Actions run")
    workspace = Path(env["GITHUB_WORKSPACE"]).resolve(strict=True)
    temp = Path(env["RUNNER_TEMP"]).resolve(strict=True)
    if temp == workspace or workspace in temp.parents:
        raise ExperimentError("invalid_environment", "runner temp must be outside the checkout")
    work = temp / ("firebase-xcode16-" + env["GITHUB_RUN_ID"] + "-" + env["GITHUB_RUN_ATTEMPT"])
    if work.exists() or work.is_symlink():
        raise ExperimentError("invalid_environment", "candidate workspace already exists")
    return workspace, work


def run(argv, cwd, log, timeout):
    with log.open("wb") as output:
        proc = subprocess.Popen([str(arg) for arg in argv], cwd=cwd, stdout=output,
                                stderr=subprocess.STDOUT, start_new_session=True)
        try:
            code = proc.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            os.killpg(proc.pid, signal.SIGKILL)
            proc.wait()
            raise ExperimentError("timeout", f"command exceeded {timeout} seconds") from None
    if code:
        raise ExperimentError("command_failed", f"command exited {code}; inspect phase log")
    return log.read_text(errors="replace")


def run_experiment(env):
    workspace, work = isolated_paths(env)
    work.mkdir(mode=0o700)
    evidence = work / "evidence"
    evidence.mkdir()
    status = {"status": "running", "stage": "initializing", "selector": SELECTOR,
              "firebase": "12.11.0", "sdk": "iphonesimulator", "production_graph": False}

    def stage(name, argv, timeout=120):
        status["stage"] = name
        (evidence / "status.json").write_text(json.dumps(status, indent=2) + "\n")
        return run(argv, workspace, evidence / (name + ".log"), timeout)

    try:
        ios = workspace / "ios"
        before = stage("checkout-status-before", ["git", "status", "--porcelain", "--untracked-files=all"])
        if before.strip():
            raise ExperimentError("dirty_checkout", "tracked checkout must be clean")
        status["source_commit"] = stage("source-commit", ["git", "rev-parse", "HEAD"]).strip()
        if not re.fullmatch(r"[0-9a-f]{40}", status["source_commit"]) or status["source_commit"] != env.get("GITHUB_SHA"):
            raise ExperimentError("source_mismatch", "checkout does not match the dispatched source commit")
        status["spec_sha256"] = hashlib.sha256((ios / "project-xcode16-validation.yml").read_bytes()).hexdigest()
        status["production_spec_sha256"] = hashlib.sha256((ios / "project.yml").read_bytes()).hexdigest()
        xcode = stage("xcode-version", ["xcodebuild", "-version"])
        if not re.fullmatch(r"Xcode 16\.4(?:\.0)?\nBuild version [A-Za-z0-9]+\s*", xcode):
            raise ExperimentError("wrong_toolchain", "requires Xcode 16.4")
        status["xcode"] = xcode.strip()
        simulators = json.loads(stage("simulator-inventory", ["xcrun", "simctl", "list", "devices", "available", "-j"], 240))
        simulator = choose_simulator(simulators)
        status["simulator"] = {"runtime": RUNTIME, "device": DEVICE}

        tool = work / "tool"
        tool.mkdir()
        archive = tool / "xcodegen.zip"
        stage("download-xcodegen", ["curl", "--fail", "--location", "--retry", "2", "--connect-timeout", "20", "--max-time", "120", XCODEGEN_URL, "--output", archive], 420)
        if hashlib.sha256(archive.read_bytes()).hexdigest() != XCODEGEN_SHA256:
            raise ExperimentError("checksum_mismatch", "XcodeGen archive checksum mismatch")
        stage("unpack-xcodegen", ["unzip", "-q", archive, "-d", tool])
        generator = tool / "xcodegen.artifactbundle/xcodegen-2.44.1-macosx/bin/xcodegen"
        project_dir = work / "Project"
        project_dir.mkdir()
        stage("generate", [generator, "generate", "--spec", ios / "project-xcode16-validation.yml", "--project", project_dir])
        for name in ("Info-Debug.plist", "Info-Release.plist", "WoowAssistant.entitlements", "BotNotificationService.entitlements", "BotNotificationService/Info.plist"):
            target = project_dir / "Configuration" / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ios / "Configuration" / name, target)
        project = project_dir / "WoowAssistant.xcodeproj"
        lock = project / "project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
        if lock.exists():
            raise ExperimentError("unexpected_lock", "generated project unexpectedly contains a lock")
        common = ["xcodebuild", "-project", project, "-scheme", "WoowAssistant", "-configuration", "Debug",
                  "-clonedSourcePackagesDirPath", work / "SourcePackages",
                  "-packageCachePath", work / "PackageCache", "-disablePackageRepositoryCache",
                  "-packageAuthorizationProvider", "netrc", "-derivedDataPath", work / "DerivedData"]
        # This first resolution is intentionally unlocked: its output is a candidate, never a production lock.
        stage("resolve-candidate", common + ["-resolvePackageDependencies"], 1200)
        if not lock.is_file():
            raise ExperimentError("missing_lock", "resolution did not produce Package.resolved")
        candidate = evidence / "Xcode16Firebase-Package.resolved"
        shutil.copyfile(lock, candidate)
        validation = work / "validation"
        (validation / "Configuration").mkdir(parents=True)
        shutil.copyfile(ios / "project-xcode16-validation.yml", validation / "project-xcode16-validation.yml")
        shutil.copyfile(candidate, validation / "Configuration/Xcode16Firebase-Package.resolved")
        status["stage"] = "validate-graph"
        try:
            status["graph"] = inspect_candidate(validation, xcode, "iphonesimulator")
        except ValueError as error:
            raise ExperimentError("invalid_graph", str(error)) from None
        locked = common + ["-onlyUsePackageVersionsFromResolvedFile"]
        stage("resolve-locked", locked + ["-resolvePackageDependencies"], 600)
        if lock.read_bytes() != candidate.read_bytes():
            raise ExperimentError("lock_changed", "locked re-resolution changed the graph")
        stage("build-app", locked + ["-sdk", "iphonesimulator", "-destination", "generic/platform=iOS Simulator",
                                    "build", "CODE_SIGNING_ALLOWED=NO"], 1800)
        if lock.read_bytes() != candidate.read_bytes():
            raise ExperimentError("lock_changed", "app build changed the graph")
        result = evidence / "CandidateTests.xcresult"
        test_log = stage("test", locked + ["-sdk", "iphonesimulator", "-destination", "platform=iOS Simulator,id=" + simulator,
            "-resultBundlePath", result, "-parallel-testing-enabled", "NO", "-only-testing:" + SELECTOR,
            "test", "CODE_SIGNING_ALLOWED=NO"], 1800)
        if lock.read_bytes() != candidate.read_bytes():
            raise ExperimentError("lock_changed", "test changed the graph")
        summary = json.loads(stage("test-summary", ["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", result]))
        check_summary(summary, test_log)
        status.update(status="passed", stage="complete")
    except ExperimentError as error:
        status.update(status="failed", failure=error.kind, detail=str(error))
    except (OSError, ValueError, KeyError, json.JSONDecodeError) as error:
        status.update(status="failed", failure="unexpected", detail=type(error).__name__)
    finally:
        try:
            after = run(["git", "status", "--porcelain", "--untracked-files=all"], workspace,
                        evidence / "checkout-status-after.log", 120)
            if after.strip():
                status.update(status="failed", failure="checkout_changed", detail="tracked checkout changed during candidate run")
        except (OSError, ExperimentError):
            status.update(status="failed", failure="checkout_unverified", detail="could not verify checkout after candidate run")
        (evidence / "status.json").write_text(json.dumps(status, indent=2, sort_keys=True) + "\n")
    print(json.dumps(status, sort_keys=True))
    return 0 if status["status"] == "passed" else 1


if __name__ == "__main__":
    try:
        sys.exit(run_experiment(os.environ))
    except (OSError, KeyError, ExperimentError) as error:
        print(f"candidate initialization failed: {error}", file=sys.stderr)
        sys.exit(1)

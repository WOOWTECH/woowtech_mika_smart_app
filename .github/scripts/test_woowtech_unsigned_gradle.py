"""Run the workflow's four commands against a fake Gradle, with synthetic env only.

Regression: PR116 APK job144696093713 reached brand.gradle.kts:150 file("")
because empty signing-path environment values are non-null to System.getenv.
No real Gradle, signing files, credentials or network are used here.
"""
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile
import unittest


WORKFLOW = Path(__file__).resolve().parents[1] / "workflows/woowtech.yml"
SIGNING = ("WOOWTECH_SIGNING_PROPERTIES", "APPORO_PLAY_SIGNING_PROPERTIES")
PREFIX = ["env", "-u", SIGNING[0], "-u", SIGNING[1], "./gradlew"]
INIT = ["--init-script", ".github/scripts/verified-compiler.init.gradle"]
EXPECTED_ARGS = [
    INIT + [":core:test", "--tests", "com.wangzan101.mika.core.brand.*", "--stacktrace"],
    INIT + [":app:assembleWoowtechRelease", ":app:assembleWoowtechDebug", "-Pkotlin.daemon.jvmargs=-Xmx3g", "--stacktrace"],
    INIT + [":app:bundleWoowtechRelease", "-Pkotlin.daemon.jvmargs=-Xmx3g", "--stacktrace"],
    INIT + [":app:assembleApporoplayRelease", ":app:bundleApporoplayRelease", "-Pkotlin.daemon.jvmargs=-Xmx3g", "--stacktrace"],
]
GRADLE_CALL = re.compile(r"(?<![\w/.-])(?:\./)?gradlew?(?=\s|$)")
# Public-looking synthetic values, not a copy of the invoking process's environment.
PRESERVED = {
    "WOOWTECHBOT_FIREBASE_PROPERTIES": "/synthetic/woowtech firebase.properties",
    "APPORO_PLAY_FIREBASE_PROPERTIES": "/synthetic/apporo firebase.properties",
    "CI_VERIFIED_COMPILER_REPO": "/synthetic/compiler repository",
    "COMPILER_DOWNLOAD_TOKEN": "synthetic-only-no-token",
    "GITHUB_EVENT_NAME": "pull_request",
    "UNRELATED_SENTINEL": "synthetic value with spaces",
}


def gradle_commands(source):
    """Fail closed if a new invocation bypasses these auditable one-line commands."""
    commands = []
    for line in source.splitlines():
        if line.lstrip().startswith("#"):
            continue
        if any(re.match(r"\s*" + name + r"\s*:", line) for name in SIGNING):
            raise ValueError("Do not set signing paths to empty or populated workflow env values")
        if not GRADLE_CALL.search(line):
            continue
        match = re.fullmatch(r"\s+run:\s+(.+)", line)
        if not match:
            raise ValueError("Uncovered Gradle invocation; review command extraction")
        command = match.group(1)
        tokens = shlex.split(command)
        if tokens[:len(PREFIX)] != PREFIX:
            raise ValueError("Both signing variables must be unset for every invocation")
        commands.append(command)
    if [shlex.split(c)[len(PREFIX):] for c in commands] != EXPECTED_ARGS:
        raise ValueError("Gradle invocation count, tasks or compiler arguments changed")
    return commands


class UnsignedGradleTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.source = WORKFLOW.read_text()
        cls.commands = gradle_commands(cls.source)

    def fake_gradle(self, command, signing, exit_code=0):
        with tempfile.TemporaryDirectory(prefix="unsigned-gradle-") as directory:
            fake = Path(directory) / "gradlew"
            fake.write_text(
                "#!" + sys.executable + "\n"
                "import json, os, sys\n"
                "names = " + repr(SIGNING) + "\n"
                "preserved = " + repr(tuple(PRESERVED)) + "\n"
                "present = {name: name in os.environ for name in names}\n"
                "print(json.dumps({'signingPresent': present, 'args': sys.argv[1:], "
                "'preserved': {name: os.environ.get(name) for name in preserved}}))\n"
                "sys.exit(86 if any(present.values()) else int(os.environ['FAKE_GRADLE_EXIT']))\n"
            )
            fake.chmod(0o700)
            env = {"PATH": os.defpath, **PRESERVED, **signing, "FAKE_GRADLE_EXIT": str(exit_code)}
            result = subprocess.run(
                ["/bin/bash", "--noprofile", "--norc", "-c", command],
                cwd=directory, env=env, capture_output=True, text=True, timeout=5,
            )
            self.assertEqual("", result.stderr)
            return result.returncode, json.loads(result.stdout)

    def test_all_four_workflow_commands_unset_ambient_values_and_preserve_other_env(self):
        values = [{}, dict.fromkeys(SIGNING, ""), dict.fromkeys(SIGNING, "/synthetic/signing.properties"),
                  {SIGNING[0]: "", SIGNING[1]: "/synthetic/apporo.properties"},
                  {SIGNING[0]: "/synthetic/woowtech.properties", SIGNING[1]: ""}]
        for command, args in zip(self.commands, EXPECTED_ARGS):
            for signing in values:
                with self.subTest(task=args[2:], signing=signing):
                    code, seen = self.fake_gradle(command, signing)
                    self.assertEqual(0, code)
                    self.assertEqual(dict.fromkeys(SIGNING, False), seen["signingPresent"])
                    self.assertEqual(PRESERVED, seen["preserved"])
                    self.assertEqual(args, seen["args"])

    def test_child_failure_exit_code_is_not_swallowed(self):
        for command in self.commands:
            with self.subTest(command=command):
                code, _ = self.fake_gradle(command, dict.fromkeys(SIGNING, ""), exit_code=37)
                self.assertEqual(37, code)

    def test_omitting_either_unset_is_detected_by_real_child_environment(self):
        for command in self.commands:
            for name in SIGNING:
                mutated = command.replace("-u " + name + " ", "", 1)
                for value in ("", "/synthetic/signing.properties"):
                    with self.subTest(command=command, missing=name, value=value):
                        code, seen = self.fake_gradle(mutated, dict.fromkeys(SIGNING, value))
                        self.assertEqual(86, code)
                        self.assertTrue(seen["signingPresent"][name])

    def test_all_four_missing_guard_mutations_rejected_before_execution(self):
        for command in self.commands:
            for name in SIGNING:
                with self.subTest(command=command, missing=name):
                    mutated = self.source.replace(command, command.replace("-u " + name + " ", "", 1), 1)
                    with self.assertRaises(ValueError):
                        gradle_commands(mutated)

    def test_old_empty_job_env_is_rejected(self):
        for name in SIGNING:
            with self.subTest(name=name), self.assertRaises(ValueError):
                gradle_commands(self.source + "\n    env:\n      " + name + ": ''\n")

    def test_uncovered_additional_inline_and_multiline_commands_are_rejected(self):
        for extra in ("        run: ./gradlew :core:test\n", "        run: gradle :core:test\n",
                      "        run: |\n          ./gradlew :core:test\n",
                      "        run: " + self.commands[0] + "\n"):
            with self.subTest(extra=extra), self.assertRaises(ValueError):
                gradle_commands(self.source + "\n" + extra)

    def test_removed_invocation_and_shell_chaining_are_rejected(self):
        for command in self.commands:
            for replacement in ("true", command + "; ./gradlew :core:test"):
                with self.subTest(command=command, replacement=replacement), self.assertRaises(ValueError):
                    gradle_commands(self.source.replace(command, replacement, 1))


if __name__ == "__main__":
    unittest.main()

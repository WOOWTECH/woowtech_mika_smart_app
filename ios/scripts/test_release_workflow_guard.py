"""Check dispatch gates before any release secret can reach a runner."""

import ast
import os
from pathlib import Path
import re
import subprocess
import tempfile
import textwrap
import unittest

import sync_monorepo_workflows as sync


IOS = Path(__file__).resolve().parents[1]
TEMPLATE = IOS / ".github/workflows/release-ios.yml"
GENERATED = IOS.parent / ".github/workflows/ios-release.yml"
SIGNED = {"signing-preflight", "signed-export", "signed-device-artifact", "signed-testflight"}
SIGNED_SECRET_STEP_COUNTS = {"signing-preflight": 1, "signed-export": 1,
                             "signed-device-artifact": 2, "signed-testflight": 3}
OTHER = {"transporter-check", "ios17-hosted", "ios17-self-hosted"}
MODES = SIGNED | OTHER | {"unsigned-device", "unexpected-mode"}
REFS = {"refs/heads/main", "refs/heads/feature", "refs/tags/v1"}


def jobs(source):
    body = source.split("\njobs:\n", 1)[1]
    headers = list(re.finditer(r"(?m)^  ([a-z][a-z0-9-]*):\s*$", body))
    return {match.group(1): body[match.end():headers[index + 1].start() if index + 1 < len(headers) else len(body)]
            for index, match in enumerate(headers)}


def steps(job):
    headers = list(re.finditer(r"(?m)^      - (?:name|uses): ", job))
    return [job[match.start():headers[index + 1].start() if index + 1 < len(headers) else len(job)]
            for index, match in enumerate(headers)]


def condition(block, indent):
    match = re.search(rf"(?m)^{re.escape(' ' * indent)}if: (.+)$", block)
    if match is None:
        return None
    value = match.group(1).strip()
    if value != ">-":
        return value
    parts = []
    for line in block[match.end():].splitlines():
        if line.strip() and len(line) - len(line.lstrip()) <= indent:
            break
        if line.strip():
            parts.append(line.strip())
    return " ".join(parts)


def enabled(expression, mode, ref):
    """Evaluate only the operators used by these release guards."""
    assert expression is not None
    tree = ast.parse(expression.replace("||", " or ").replace("&&", " and "), mode="eval")

    def evaluate(node):
        if isinstance(node, ast.Expression):
            return evaluate(node.body)
        if isinstance(node, ast.BoolOp):
            values = [evaluate(value) for value in node.values]
            if isinstance(node.op, ast.And):
                return all(values)
            if isinstance(node.op, ast.Or):
                return any(values)
        if isinstance(node, ast.Compare) and len(node.ops) == len(node.comparators) == 1:
            left, right = evaluate(node.left), evaluate(node.comparators[0])
            if isinstance(node.ops[0], ast.Eq):
                return left == right
            if isinstance(node.ops[0], ast.NotEq):
                return left != right
        if isinstance(node, ast.Attribute) and isinstance(node.value, ast.Name):
            values = {("inputs", "mode"): mode, ("github", "ref"): ref}
            return values[(node.value.id, node.attr)]
        if isinstance(node, ast.Constant) and isinstance(node.value, str):
            return node.value
        raise AssertionError(f"Unsupported release condition node: {type(node).__name__}")

    return evaluate(tree)


class ReleaseWorkflowGuardTests(unittest.TestCase):
    def test_build_number_gate_is_early_and_signed_modes_never_fall_back(self):
        checked_modes = {"unsigned-device", "signed-export", "signed-device-artifact", "signed-testflight"}
        invalid = ("", "0", "00", "01", "-1", "1.2", "1\nOTHER=YES", "$(true)", "9" * 19)
        for path in self.workflow_paths():
            block = jobs(path.read_text(encoding="utf-8"))["device-build"]
            parsed = steps(block)
            gate = next(step for step in parsed if "- name: 驗證本次建置編號" in step)
            self.assertLess(parsed.index(gate), next(i for i, step in enumerate(parsed) if "${{ secrets." in step))
            self.assertEqual({mode for mode in MODES if enabled(condition(gate, 8), mode, "refs/heads/main")}, checked_modes)
            self.assertIn("REQUESTED_BUILD_NUMBER: ${{ inputs.build_number }}", gate)
            self.assertIn("WORKFLOW_RUN_NUMBER: ${{ github.run_number }}", gate)
            script = textwrap.dedent(gate.split("        run: |\n", 1)[1])
            def run(mode, number, fallback="23"):
                with tempfile.TemporaryDirectory() as folder:
                    output = Path(folder) / "github-env"
                    env = dict(os.environ, REQUESTED_BUILD_NUMBER=number, WORKFLOW_RUN_NUMBER=fallback,
                               RELEASE_MODE=mode, GITHUB_ENV=str(output))
                    result = subprocess.run(["/bin/bash", "-e", "-c", script], env=env, capture_output=True)
                    return result.returncode, output.read_text() if output.exists() else ""
            for mode in checked_modes:
                for value in ("1", "123456789012345678"):
                    with self.subTest(path=path.name, mode=mode, value=value):
                        self.assertEqual(run(mode, value), (0, "BUILD_NUMBER=" + value + "\n"))
                for value in invalid:
                    if mode == "unsigned-device" and value == "": continue
                    with self.subTest(path=path.name, mode=mode, value=value):
                        result, written = run(mode, value)
                        self.assertNotEqual(result, 0); self.assertEqual(written, "")
            self.assertEqual(run("unsigned-device", ""), (0, "BUILD_NUMBER=23\n"))
            self.assertNotEqual(run("unsigned-device", "", "0")[0], 0)
            self.assertNotIn("BUILD_NUMBER: ${{ github.run_number }}", block)

    def test_artifacts_and_dispatch_use_only_canonical_store(self):
        for path in self.workflow_paths():
            source = path.read_text(encoding="utf-8")
            self.assertIn("group: release-ios-${{ github.ref }}-store-${{ inputs.mode }}", source)
            self.assertIn("name: encrypted-device-ipa-store-${{ github.run_id }}", source)
            self.assertIn("name: release-check-store-${{ inputs.mode }}-${{ github.run_id }}", source)
            self.assertNotIn("inputs.variant", source)
            self.assertNotRegex(source, r"(?m)^      variant:\s*$")
            self.assertNotIn("IOS_BOT_PROVISION_PROFILE_BASE64", source)
            self.assertNotIn("IOS_BOT_EXTENSION_PROVISION_PROFILE_BASE64", source)
            self.assertIn("secrets.IOS_PROVISION_PROFILE_BASE64", source)
            self.assertIn("secrets.IOS_EXTENSION_PROVISION_PROFILE_BASE64", source)
            ios17 = jobs(source)["ios17-validation"]
            self.assertIn("name: ios17-store-${{ inputs.ios17_version }}-${{ github.run_id }}", ios17)

    def test_modes_and_branch_truth_table(self):
        for path in self.workflow_paths():
            source = path.read_text(encoding="utf-8")
            options = re.search(r"(?m)^        options: \[([^]]+)\]$", source)
            self.assertIsNotNone(options, path)
            self.assertEqual(set(options.group(1).split(", ")), MODES - {"unexpected-mode"})
            blocks = jobs(source)
            self.assertEqual(set(blocks), {"device-build", "transporter-validation", "ios17-validation"})
            guard = condition(blocks["device-build"], 4)
            for mode in MODES:
                for ref in REFS:
                    with self.subTest(path=path.name, mode=mode, ref=ref):
                        self.assertEqual(enabled(guard, mode, ref),
                                         mode == "unsigned-device" or (mode in SIGNED and ref == "refs/heads/main"))

    def test_every_secret_step_is_signed_main_only(self):
        for path in self.workflow_paths():
            blocks = jobs(path.read_text(encoding="utf-8"))
            secret_steps = []
            for name, block in blocks.items():
                parsed = steps(block)
                secret_refs = lambda text: len(re.findall(r"\$\{\{\s*secrets(?:\.|\[)", text))
                self.assertEqual(secret_refs(block), sum(secret_refs(step) for step in parsed), path)
                for step in parsed:
                    if secret_refs(step):
                        self.assertEqual(name, "device-build")
                        self.assertIsNotNone(condition(step, 8))
                        secret_steps.append(step)
            self.assertEqual(len(secret_steps), 5, path)
            job_guard = condition(blocks["device-build"], 4)
            for mode in MODES:
                for ref in REFS:
                    executed = [step for step in secret_steps
                                if enabled(job_guard, mode, ref) and enabled(condition(step, 8), mode, ref)]
                    with self.subTest(path=path.name, mode=mode, ref=ref):
                        expected = SIGNED_SECRET_STEP_COUNTS.get(mode, 0) if ref == "refs/heads/main" else 0
                        self.assertEqual(len(executed), expected)
                        if mode == "signed-testflight" and ref == "refs/heads/main":
                            self.assertTrue(any("secrets.ASC_" in step for step in executed))
                        else:
                            self.assertFalse(any("secrets.ASC_" in step for step in executed))
            self.assertTrue(any("secrets.ASC_" in step for step in secret_steps))
            self.assertTrue(any("secrets.IOS_SIGNING_" in step for step in secret_steps))

    def test_monorepo_root_is_generator_output(self):
        if (IOS.parent / "gradlew").is_file():
            self.assertTrue(GENERATED.is_file())
            self.assertEqual(GENERATED.read_text(encoding="utf-8"), sync.render("release-ios.yml"))

    @staticmethod
    def workflow_paths():
        return [TEMPLATE] + ([GENERATED] if GENERATED.is_file() else [])


if __name__ == "__main__":
    unittest.main()

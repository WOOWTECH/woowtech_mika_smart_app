"""Offline regression for GPL job145061652774: its cp retained the old main path.

Parse source only; never import/run runtime-sources.py, download, build or package.
Run: python3 -B .github/scripts/test_gpl_runtime_manifest_path.py -v
"""
import ast
import json
from pathlib import Path, PurePosixPath
import shlex
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
COLLECTOR = "tools/sandbox/runtime-sources.py"


def check_manifest_path(workflow, collector, root):
    declarations = [node.value for node in ast.parse(collector).body
                    if isinstance(node, ast.Assign)
                    and any(isinstance(t, ast.Name) and t.id == "MANIFEST" for t in node.targets)]
    if len(declarations) != 1:
        raise ValueError("Exactly one collector MANIFEST declaration required")
    value = declarations[0]
    if (not isinstance(value, ast.Call) or ast.unparse(value.func) != "os.path.join"
            or value.keywords or len(value.args) < 2
            or not isinstance(value.args[0], ast.Name) or value.args[0].id != "ROOT"):
        raise ValueError("Unsupported collector MANIFEST expression")
    parts = [ast.literal_eval(part) for part in value.args[1:]]
    if any(not isinstance(p, str) or not p or p in (".", "..") or "/" in p or "\\" in p for p in parts):
        raise ValueError("Manifest must be a fixed repository-relative path")
    relative = PurePosixPath(*parts)
    commands = []
    for line in workflow.splitlines():
        if line.lstrip().startswith("cp "):
            tokens = shlex.split(line.strip())
            if COLLECTOR in tokens:
                commands.append(tokens)
    expected = ["cp", "tools/sandbox/build-runtime.py", COLLECTOR, str(relative), "$OUT/runtime/"]
    if commands != [expected]:
        raise ValueError("Exactly one GPL cp must use the collector's real manifest path")
    manifest = root.joinpath(*relative.parts)
    try:
        data = json.loads(manifest.read_text())
    except (OSError, ValueError) as failure:
        raise ValueError("Collector manifest missing or invalid JSON") from failure
    if (not isinstance(data, dict) or not isinstance(data.get("version"), str)
            or not isinstance(data.get("alpine"), str)
            or not isinstance(data.get("packages"), list) or not data["packages"]):
        raise ValueError("Runtime manifest must contain version, alpine and nonempty packages")
    return manifest


class GplRuntimeManifestPathTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.workflow = (ROOT / ".github/workflows/woowtech.yml").read_text()
        cls.collector = (ROOT / COLLECTOR).read_text()
        cls.copy_line = next(line for line in cls.workflow.splitlines()
                             if line.lstrip().startswith("cp tools/sandbox/build-runtime.py "))

    def test_real_manifest_matches_collector_and_workflow(self):
        actual = check_manifest_path(self.workflow, self.collector, ROOT)
        self.assertEqual(ROOT / "app/src/nonplay/assets/runtime/packages.json", actual)

    def test_old_main_path_rejected(self):
        broken = self.workflow.replace("app/src/nonplay/assets/runtime/packages.json",
                                       "app/src/main/assets/runtime/packages.json")
        with self.assertRaises(ValueError):
            check_manifest_path(broken, self.collector, ROOT)

    def test_collector_path_drift_rejected(self):
        with self.assertRaises(ValueError):
            check_manifest_path(self.workflow, self.collector.replace('"nonplay"', '"main"'), ROOT)

    def test_missing_or_duplicate_copy_rejected(self):
        for replacement in ("", self.copy_line + "\n" + self.copy_line):
            with self.subTest(replacement=replacement), self.assertRaises(ValueError):
                check_manifest_path(self.workflow.replace(self.copy_line, replacement), self.collector, ROOT)

    def test_existing_unrelated_file_is_not_a_manifest_substitute(self):
        broken = self.workflow.replace("app/src/nonplay/assets/runtime/packages.json", "app/build.gradle.kts")
        with self.assertRaises(ValueError):
            check_manifest_path(broken, self.collector, ROOT)

    def test_manifest_must_exist_and_contain_real_package_metadata(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            path = root / "app/src/nonplay/assets/runtime/packages.json"
            for contents in (None, "invalid JSON", "{}", '{"version":"test","alpine":"test","packages":[]}'):
                with self.subTest(contents=contents):
                    if contents is not None:
                        path.parent.mkdir(parents=True, exist_ok=True)
                        path.write_text(contents)
                    with self.assertRaises(ValueError):
                        check_manifest_path(self.workflow, self.collector, root)

    def test_collector_is_parsed_not_executed_and_ambiguous_declaration_rejected(self):
        check_manifest_path(self.workflow, self.collector + '\nraise AssertionError("must not execute")\n', ROOT)
        with self.assertRaises(ValueError):
            check_manifest_path(self.workflow, self.collector + '\nMANIFEST = "other"\n', ROOT)


if __name__ == "__main__":
    unittest.main()

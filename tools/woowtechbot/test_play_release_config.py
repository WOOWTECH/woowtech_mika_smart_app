"""Exercise the actual workflow's Firebase configuration step with synthetic inputs."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import textwrap
import unittest


class PlayReleaseConfigTest(unittest.TestCase):
    def run_step(self, *, only, woowtech, apporo, event="workflow_dispatch"):
        workflow = (Path(__file__).resolve().parents[2] / ".github/workflows/woowtech.yml").read_text()
        marker = "          python3 - <<'PYCODE'\n"
        source = textwrap.dedent(workflow.split(marker, 1)[1].split("          PYCODE\n", 1)[0])
        with tempfile.TemporaryDirectory() as directory:
            env_file = Path(directory) / "github-env"
            env = dict(os.environ, GITHUB_EVENT_NAME=event, GITHUB_ENV=str(env_file), RUNNER_TEMP=directory,
                       WOOWTECH_ONLY="true" if only else "false", WOOWTECH_FIREBASE=woowtech, APPORO_FIREBASE=apporo)
            result = subprocess.run([sys.executable, "-c", source], env=env, capture_output=True, text=True)
            names = {p.name for p in Path(directory).glob("*.properties")}
            return result.returncode, names

    def test_woowtech_only_requires_its_own_config(self):
        self.assertEqual((0, {"woowtech-play-firebase.properties"}), self.run_step(only=True, woowtech="fixture", apporo=""))
        self.assertNotEqual(0, self.run_step(only=True, woowtech="", apporo="fixture")[0])

    def test_default_still_requires_both_configs(self):
        self.assertNotEqual(0, self.run_step(only=False, woowtech="fixture", apporo="")[0])
        self.assertEqual((0, {"woowtech-play-firebase.properties", "apporo-play-firebase.properties"}),
                         self.run_step(only=False, woowtech="fixture", apporo="fixture"))

    def test_pull_request_still_allows_missing_configs(self):
        self.assertEqual((0, set()), self.run_step(only=False, woowtech="", apporo="", event="pull_request"))


if __name__ == "__main__":
    unittest.main()

"""Run the actual Gradle brand configuration with synthetic signing inputs.

Opt in with BRAND_SIGNING_GRADLE=/absolute/path/to/gradlew. No release key is
loaded, no APK is signed, and no credentials are written to the test output.
"""
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest


@unittest.skipUnless(os.environ.get("BRAND_SIGNING_GRADLE"), "requires a local Gradle toolchain")
class BrandSigningInputsTest(unittest.TestCase):
    def check_inputs(self, woowtech, apporo, expected):
        root = Path(__file__).resolve().parents[2]
        with tempfile.TemporaryDirectory(prefix="brand-signing-inputs-") as directory:
            private = Path(directory)
            private.chmod(0o700)
            properties = private / "fixture signing.properties"
            properties.write_text("storeFile=" + str(private / "unused.keystore") +
                                  "\nstorePassword=synthetic\nkeyAlias=synthetic\nkeyPassword=synthetic\n")
            properties.chmod(0o600)
            init = private / "inspect.gradle"
            init.write_text('''gradle.projectsEvaluated {
    def extra = gradle.rootProject.project(':app').extensions.extraProperties
    def loaded = { name ->
        def value = extra.get(name)
        value instanceof java.util.Properties &&
            value.getProperty('keyAlias') == 'synthetic' &&
            value.getProperty('storePassword') == 'synthetic'
    }
    println('SYNTHETIC_SIGNING_LOADED=' + loaded('woowtechSigning') + ',' + loaded('apporoplaySigning'))
}
''')
            env = dict(os.environ)
            for name, value in (("WOOWTECH_SIGNING_PROPERTIES", woowtech),
                                ("APPORO_PLAY_SIGNING_PROPERTIES", apporo)):
                env.pop(name, None)
                if value is not None:
                    env[name] = str(properties) if value == "fixture" else value
            result = subprocess.run(
                [os.environ["BRAND_SIGNING_GRADLE"], "-p", str(root), "--no-daemon", "--max-workers=2",
                 "--init-script", str(init), "help", "--console=plain"],
                env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=240)
            self.assertEqual(0, result.returncode, result.stdout[-6000:])
            markers = re.findall(r"^SYNTHETIC_SIGNING_LOADED=(true|false),(true|false)$", result.stdout, re.M)
            self.assertEqual([expected], markers)

    def test_unset(self):
        self.check_inputs(None, None, ("false", "false"))

    def test_empty(self):
        self.check_inputs("", "", ("false", "false"))

    def test_whitespace(self):
        self.check_inputs(" \t ", "\t", ("false", "false"))

    def test_valid_properties_path_with_spaces(self):
        self.check_inputs("fixture", "fixture", ("true", "true"))

    def test_independent_configs(self):
        self.check_inputs("fixture", "", ("true", "false"))


if __name__ == "__main__":
    unittest.main()

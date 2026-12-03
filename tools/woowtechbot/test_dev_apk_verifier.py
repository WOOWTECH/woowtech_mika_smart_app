"""Verify real APKs using a disposable synthetic key, never a release key.

DEV_APK_INPUT enables this integration suite; DEV_APK_WRONG_PACKAGE supplies a
second real APK for the application-ID negative control. Nothing is published.
"""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


@unittest.skipUnless(os.environ.get("DEV_APK_INPUT"), "requires a built test APK and Android build-tools")
class DevApkVerifierTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.root = Path(__file__).resolve().parents[2]
        cls.private = tempfile.TemporaryDirectory(prefix="dev-apk-verifier-")
        cls.addClassCleanup(cls.private.cleanup)
        cls.directory = Path(cls.private.name)
        cls.directory.chmod(0o700)
        cls.key = cls.directory / "woowtech-ci-debug.keystore"
        cls.build_tools = Path(os.environ["ANDROID_HOME"]) / "build-tools/35.0.0"
        cls.head = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=cls.root, text=True).strip()
        cls.make_key(cls.key)
        cls.apk = cls.directory / "synthetic-signed.apk"
        subprocess.run([str(cls.build_tools / "apksigner"), "sign", "--ks", str(cls.key),
                        "--ks-key-alias", "androiddebugkey", "--ks-pass", "pass:android",
                        "--key-pass", "pass:android", "--out", str(cls.apk),
                        os.environ["DEV_APK_INPUT"]], check=True, capture_output=True)

    @staticmethod
    def make_key(path):
        subprocess.run(["keytool", "-genkeypair", "-noprompt", "-storetype", "PKCS12", "-keystore", str(path),
                        "-storepass", "android", "-keypass", "android", "-alias", "androiddebugkey",
                        "-dname", "CN=Android Debug,O=Android,C=US", "-keyalg", "RSA", "-keysize", "2048",
                        "-validity", "2"], check=True, capture_output=True)
        path.chmod(0o600)

    def verify(self, *, apk=None, head=None, key=None):
        out = self.directory / self._testMethodName
        env = dict(os.environ, RUNNER_TEMP=str(self.directory), CI_DEBUG_KEYSTORE=str(key or self.key),
                   GITHUB_SERVER_URL="local-validation:", GITHUB_REPOSITORY="synthetic-not-ci",
                   GITHUB_RUN_ID="local", GITHUB_RUN_ATTEMPT="1")
        script = os.environ.get("DEV_APK_VERIFY_SCRIPT", str(self.root / ".github/scripts/verify-woowtech-dev-apk.sh"))
        result = subprocess.run(["bash", script, str(apk or self.apk), str(out), head or self.head],
                                cwd=self.root, env=env, text=True, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, timeout=120)
        return result, out

    def test_accepts_current_test_id_and_matching_synthetic_signer(self):
        result, out = self.verify()
        self.assertEqual(0, result.returncode, result.stdout)
        self.assertIn("Application ID: io.woowtech.agent.pocomediaqa", (out / "README.txt").read_text())
        self.assertTrue((out / "SHA256SUMS.txt").is_file())

    def test_rejects_wrong_package(self):
        if not os.environ.get("DEV_APK_WRONG_PACKAGE"):
            self.skipTest("second APK not supplied")
        result, _ = self.verify(apk=Path(os.environ["DEV_APK_WRONG_PACKAGE"]))
        self.assertNotEqual(0, result.returncode)
        self.assertIn("Verification failed at: application ID", result.stdout)

    def test_rejects_other_signing_key(self):
        other = self.directory / "other.keystore"
        self.make_key(other)
        # Keep the required key filename/path while changing its certificate.
        original = self.key.read_bytes()
        try:
            self.key.write_bytes(other.read_bytes())
            result, _ = self.verify()
        finally:
            self.key.write_bytes(original)
        self.assertNotEqual(0, result.returncode)
        self.assertIn("Verification failed at: certificate format and debug key match", result.stdout)

    def test_rejects_mismatched_source(self):
        wrong = "0" * 40 if self.head != "0" * 40 else "1" * 40
        result, _ = self.verify(head=wrong)
        self.assertNotEqual(0, result.returncode)
        self.assertIn("Verification failed at: source checkout matches CI head", result.stdout)

    def test_rejects_invalid_source(self):
        result, _ = self.verify(head="invalid")
        self.assertNotEqual(0, result.returncode)
        self.assertIn("Verification failed at: source commit format", result.stdout)


if __name__ == "__main__":
    unittest.main()

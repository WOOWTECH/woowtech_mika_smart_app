import importlib.util
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path


SCRIPT = Path(__file__).with_name("check-play-bundle.py")
spec = importlib.util.spec_from_file_location("check_play_bundle", SCRIPT)
checker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checker)


class BundleGuardTest(unittest.TestCase):
    def check_paths(self, paths):
        with tempfile.TemporaryDirectory() as directory:
            bundle = Path(directory) / "candidate.aab"
            with zipfile.ZipFile(bundle, "w") as archive:
                for path in paths:
                    archive.writestr(path, b"fixture")
            return subprocess.run([sys.executable, SCRIPT, bundle], capture_output=True, text=True)

    def test_qr_resources_are_allowed(self):
        result = self.check_paths([*checker.BARCODE_RESOURCES, "base/manifest/AndroidManifest.xml"])
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_other_mlkit_and_runtime_components_are_rejected(self):
        for path in ("base/assets/mlkit_text/model.tflite", "base/assets/runtime/rootfs.tar.xz",
                     "base/lib/arm64-v8a/libproot.so", "base/lib/arm64-v8a/libmikarun.so",
                     "base/assets/runtime/packages.json", "base/assets/mlkit_barcode_models/new.tflite"):
            with self.subTest(path=path):
                result = self.check_paths([*checker.BARCODE_RESOURCES, path])
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(path, result.stderr)

    def test_corrupt_bundle_is_rejected(self):
        with tempfile.NamedTemporaryFile() as bundle:
            result = subprocess.run([sys.executable, SCRIPT, bundle.name], capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)


if __name__ == "__main__":
    unittest.main()

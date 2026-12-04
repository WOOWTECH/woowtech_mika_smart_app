"""Compile the production loader and exercise a private synthetic App bundle."""
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class ThirdPartyNoticesTests(unittest.TestCase):
    def test_production_Swift_loader_accepts_exact_bundled_text_and_rejects_invalid_resources(self):
        with tempfile.TemporaryDirectory(prefix="woow-third-party-") as folder:
            root = Path(folder); bundle = root / "Synthetic.app"; bundle.mkdir()
            (bundle / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": "invalid.example.notices"}))
            shutil.copyfile(ROOT / "Sources/App/Resources/ThirdPartyNotices.json", bundle / "ThirdPartyNotices.json")
            binary = root / "CheckThirdPartyNotices"
            compiler = shutil.which("swiftc")
            self.assertIsNotNone(compiler)
            result = subprocess.run([compiler, "-swift-version", "5", "-warnings-as-errors",
                str(ROOT / "Sources/App/AppThirdPartyNotices.swift"), str(ROOT / "scripts/CheckThirdPartyNotices.swift"),
                "-o", str(binary)], capture_output=True, text=True, timeout=60)
            self.assertEqual(result.returncode, 0, result.stderr[-4000:])
            result = subprocess.run([str(binary), str(bundle)], capture_output=True, text=True, timeout=15)
            self.assertEqual(result.returncode, 0, result.stderr[-4000:])
            self.assertIn("tamper/size/missing rejection passed", result.stdout)

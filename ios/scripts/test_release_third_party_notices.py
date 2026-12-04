"""Packaged license failure gates; no Xcode, signing data or network access."""
import hashlib
import json
from pathlib import Path
import tempfile
import unittest

import release_ios as release


RESOURCE = Path(__file__).resolve().parents[1] / "Sources/App/Resources/ThirdPartyNotices.json"


class ThirdPartyNoticeReleaseTests(unittest.TestCase):
    def test_exact_resource_and_each_license_hash_match_the_Swift_loader(self):
        data = RESOURCE.read_bytes()
        self.assertEqual(hashlib.sha256(data).hexdigest(), release.THIRD_PARTY_NOTICES_SHA256)
        loader = (RESOURCE.parents[1] / "AppThirdPartyNotices.swift").read_text()
        self.assertIn('resourceSHA256 = "' + release.THIRD_PARTY_NOTICES_SHA256 + '"', loader)
        catalog = json.loads(data)
        self.assertEqual(catalog["schema"], 1)
        self.assertEqual(len(catalog["components"]), 5)
        for component in catalog["components"]:
            self.assertEqual(hashlib.sha256(component["text"].encode()).hexdigest(), component["sha256"])
            self.assertIn(component["revision"], component["source"])
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory)
            (app / "ThirdPartyNotices.json").write_bytes(data)
            release.verify_third_party_notices(app)

    def test_missing_mutated_oversized_and_directory_resources_are_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory); target = app / "ThirdPartyNotices.json"
            for contents in [None, b"synthetic-notice-must-not-be-echoed", RESOURCE.read_bytes() + b" ", b"x" * (128 * 1024 + 1)]:
                with self.subTest(length=len(contents) if contents else None):
                    if contents is not None:
                        target.write_bytes(contents)
                    with self.assertRaises(release.ReleaseError) as error:
                        release.verify_third_party_notices(app)
                    self.assertNotIn("synthetic-notice", str(error.exception))
                    target.unlink(missing_ok=True)
            target.mkdir()
            with self.assertRaises(release.ReleaseError):
                release.verify_third_party_notices(app)

    def test_symlink_to_a_valid_resource_is_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory)
            (app / "ThirdPartyNotices.json").symlink_to(RESOURCE)
            with self.assertRaises(release.ReleaseError):
                release.verify_third_party_notices(app)

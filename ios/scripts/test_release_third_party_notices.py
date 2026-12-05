"""Packaged license failure gates; no Xcode, signing data or network access."""
import hashlib
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import plistlib

import release_ios as release
from test_release_ios import MEDIA_PURPOSES, add_extension, copy_privacy_manifest


RESOURCE = Path(__file__).resolve().parents[1] / "Sources/App/Resources/ThirdPartyNotices.json"


class ThirdPartyNoticeReleaseTests(unittest.TestCase):
    def app_fixture(self, root, variant):
        bundle, extension_bundle, _ = release.VARIANTS[variant]
        info = dict(CFBundleIdentifier=bundle, CFBundleExecutable="App", MinimumOSVersion="17.0",
                    DTPlatformName="iphoneos", CFBundleVersion="308", CFBundleShortVersionString="0.3.0",
                    UIFileSharingEnabled=True, LSSupportsOpeningDocumentsInPlace=True, **MEDIA_PURPOSES)
        (root / "Info.plist").write_bytes(plistlib.dumps(info))
        copy_privacy_manifest(root)
        extension = add_extension(root, info)
        info = plistlib.loads((extension / "Info.plist").read_bytes())
        info["CFBundleIdentifier"] = extension_bundle
        (extension / "Info.plist").write_bytes(plistlib.dumps(info))

    def test_store_verify_app_rejects_missing_notices_before_binary_or_signing_tools(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder); self.app_fixture(root, "store")
            (root / "ThirdPartyNotices.json").unlink()
            with patch.object(release, "run") as run, self.assertRaises(release.ReleaseError):
                release.verify_app(root)
            run.assert_not_called()

    def test_report_requires_store_resource_and_legacy_unsigned_inspection_still_works_without_it(self):
        for variant in ("store", "bot"):
            with self.subTest(variant=variant), tempfile.TemporaryDirectory() as folder:
                root = Path(folder); self.app_fixture(root, variant)
                if variant == "bot":
                    (root / "ThirdPartyNotices.json").unlink()
                def tool(args, _label, **_kwargs):
                    if "-archs" in args:
                        return b"arm64"
                    return b"Load command 1\ncmd LC_BUILD_VERSION\nplatform IOS\nminos 17.0\nsdk 26.2\n"
                with patch.object(release, "run", side_effect=tool):
                    report = release.verify_app(root, variant=variant)
                self.assertIs(report["third_party_notices_verified"], variant == "store")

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

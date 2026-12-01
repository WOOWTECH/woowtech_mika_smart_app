"""Offline variant, profile and artifact identity checks; no Xcode or Apple services."""
import copy
import hashlib
import io
import json
from pathlib import Path
import plistlib
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from unittest.mock import patch

import release_ios as release
import release_testflight as upload
import release_device_artifact as device
from test_release_ios import TEAM, PROFILE_ID, EXTENSION_PROFILE_ID, MEDIA_PURPOSES, add_extension, copy_privacy_manifest, profile


class ReleaseVariantTests(unittest.TestCase):
    def test_profile_identity_and_app_push_are_fail_closed_for_both_editions(self):
        for variant, (bundle, extension, _) in release.VARIANTS.items():
            app = profile(bundle, PROFILE_ID)
            ext = profile(extension, EXTENSION_PROFILE_ID)
            ext["Entitlements"].pop("aps-environment")
            for method in ("app-store-connect", "release-testing"):
                a, e = copy.deepcopy(app), copy.deepcopy(ext)
                if method == "release-testing":
                    a["ProvisionedDevices"] = e["ProvisionedDevices"] = ["synthetic"]
                release.validate_profile(a, TEAM, method, bundle_id=bundle)
                release.validate_profile(e, TEAM, method, bundle_id=extension)
                for aps in (None, "development", "", True):
                    bad = copy.deepcopy(a)
                    if aps is None: bad["Entitlements"].pop("aps-environment")
                    else: bad["Entitlements"]["aps-environment"] = aps
                    with self.subTest(variant=variant, method=method, aps=aps), self.assertRaises(release.ReleaseError):
                        release.validate_profile(bad, TEAM, method, bundle_id=bundle)
                other = release.VARIANTS["bot" if variant == "store" else "store"][0]
                with self.assertRaises(release.ReleaseError):
                    release.validate_profile(a, TEAM, method, bundle_id=other)
                with self.assertRaises(release.ReleaseError):
                    release.validate_profile(e, TEAM, method, bundle_id=bundle)

    def test_release_project_only_uses_canonical_store_spec(self):
        root = Path(__file__).resolve().parents[1]
        with tempfile.TemporaryDirectory() as folder:
            with patch.object(release, "run") as run:
                release.generate_project(root, Path(folder), "store")
            self.assertEqual(run.call_args.args[0][3], str(root / "project.yml"))
        with tempfile.TemporaryDirectory() as folder, patch.object(release, "run") as run:
            output = Path(folder) / "not-created"
            with self.assertRaises(release.ReleaseError): release.generate_project(root, output, "bot")
            run.assert_not_called()
            self.assertFalse(output.exists())

    def test_settings_reject_mixed_or_opposite_variant(self):
        for variant, (bundle, extension, _) in release.VARIANTS.items():
            app = {"PRODUCT_BUNDLE_IDENTIFIER": bundle, "IPHONEOS_DEPLOYMENT_TARGET": "17.0",
                   "MARKETING_VERSION": "0.3.0", "CURRENT_PROJECT_VERSION": "999"}
            rows = [{"target": "WoowAssistant", "buildSettings": app},
                    {"target": "BotNotificationService", "buildSettings": dict(app, PRODUCT_BUNDLE_IDENTIFIER=extension)}]
            release.verify_settings(rows, variant)
            other = "bot" if variant == "store" else "store"
            with self.assertRaises(release.ReleaseError): release.verify_settings(rows, other)
            mixed = copy.deepcopy(rows)
            mixed[1]["buildSettings"]["PRODUCT_BUNDLE_IDENTIFIER"] = release.VARIANTS[other][1]
            with self.assertRaises(release.ReleaseError): release.verify_settings(mixed, variant)

    def test_cli_defaults_to_store_and_rejects_bot_before_build(self):
        with patch.object(sys, "argv", ["release_ios.py", "build"]), \
             patch.object(release, "build", return_value={}) as build, redirect_stdout(io.StringIO()):
            self.assertEqual(release.main(), 0)
            self.assertEqual(build.call_args.args[-1], "store")
        for args in (["build", "--variant", "bot"], ["preflight", "--signed", "--variant", "bot"]):
            with self.subTest(args=args), patch.object(sys, "argv", ["release_ios.py", *args]), \
                 patch.object(release, "build") as build, patch.object(release, "toolchain") as toolchain, \
                 patch.object(release, "signing_material") as signing, redirect_stderr(io.StringIO()):
                with self.assertRaises(SystemExit) as failure: release.main()
                self.assertEqual(failure.exception.code, 2)
                build.assert_not_called(); toolchain.assert_not_called(); signing.assert_not_called()

    def test_cli_rejects_bot_upload_and_packaging_before_boundary(self):
        for module, argv, target in (
            (upload, ["release_testflight.py", "--release", "/synthetic", "--variant", "bot"], "upload"),
            (device, ["release_device_artifact.py", "--release", "/synthetic", "--output", "/output", "--variant", "bot"], "package"),
        ):
            with self.subTest(target=target), patch.object(sys, "argv", argv), \
                 patch.object(module, target) as boundary, redirect_stderr(io.StringIO()):
                with self.assertRaises(SystemExit) as failure: module.main()
                self.assertEqual(failure.exception.code, 2)
                boundary.assert_not_called()

    def test_programmatic_bot_release_rejected_before_secrets_tools_or_mutation(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder); output = root / "release"
            with patch.object(release, "toolchain") as toolchain, patch.object(release, "require_secrets") as secrets, \
                 patch.object(release, "run") as run:
                with self.assertRaises(release.ReleaseError): release.build(root, output, True, "app-store-connect", "42", "bot")
                with self.assertRaises(release.ReleaseError):
                    with release.signing_material("app-store-connect", "bot"): pass
                with self.assertRaises(release.ReleaseError): release.resolve_and_verify_settings([], {}, "bot")
                with patch.object(Path, "read_bytes") as read:
                    with self.assertRaises(release.ReleaseError):
                        release.verify_app(root / "legacy.app", signed=True, variant="bot")
                    read.assert_not_called()
                toolchain.assert_not_called(); secrets.assert_not_called(); run.assert_not_called()
            self.assertFalse(output.exists())
            with patch.object(upload, "upload_tool") as tool, patch.object(upload, "credentials") as credentials, \
                 patch.object(upload, "verified_export") as verified:
                with self.assertRaises(release.ReleaseError): upload.upload(root, "bot")
                tool.assert_not_called(); credentials.assert_not_called(); verified.assert_not_called()
            class SecretAccessForbidden(dict):
                def get(self, *args): raise AssertionError("passphrase accessed")
            with patch.object(device, "verified_export") as verified, patch.object(device, "_crypt") as crypt:
                with self.assertRaises(release.ReleaseError):
                    device.package(root, output, SecretAccessForbidden(), variant="bot")
                verified.assert_not_called(); crypt.assert_not_called()
            self.assertFalse(output.exists())

    def test_signing_graph_only_allows_store_and_never_mutates_for_bot(self):
        bundle, extension, _ = release.VARIANTS["store"]
        graph = {"objects": {
            "app": {"isa": "PBXNativeTarget", "name": "WoowAssistant", "productType": "com.apple.product-type.application", "buildConfigurationList": "ac"},
            "ext": {"isa": "PBXNativeTarget", "name": "BotNotificationService", "productType": "com.apple.product-type.app-extension", "buildConfigurationList": "ec"},
            "ac": {"buildConfigurations": ["a"]}, "ec": {"buildConfigurations": ["e"]},
            "a": {"name": "Release", "buildSettings": {"PRODUCT_BUNDLE_IDENTIFIER": bundle}},
            "e": {"name": "Release", "buildSettings": {"PRODUCT_BUNDLE_IDENTIFIER": extension}}}}
        previous = copy.deepcopy(graph)
        with self.assertRaises(release.ReleaseError):
            release.configure_signing(graph, TEAM, "certificate", PROFILE_ID, EXTENSION_PROFILE_ID, "bot")
        self.assertEqual(graph, previous)
        release.configure_signing(graph, TEAM, "certificate", PROFILE_ID, EXTENSION_PROFILE_ID, "store")
        self.assertEqual(graph["objects"]["a"]["buildSettings"]["PROVISIONING_PROFILE_SPECIFIER"], PROFILE_ID)
        self.assertEqual(graph["objects"]["e"]["buildSettings"]["PROVISIONING_PROFILE_SPECIFIER"], EXTENSION_PROFILE_ID)

    def test_product_verifier_checks_both_bundle_ids(self):
        for variant, (bundle, extension, _) in release.VARIANTS.items():
            with self.subTest(variant=variant), tempfile.TemporaryDirectory() as folder:
                app = Path(folder)
                info = {"CFBundleIdentifier": bundle, "CFBundleExecutable": "App", "MinimumOSVersion": "17.0",
                        "DTPlatformName": "iphoneos", "CFBundleVersion": "999", "CFBundleShortVersionString": "0.3.0",
                        "UIFileSharingEnabled": True, "LSSupportsOpeningDocumentsInPlace": True, **MEDIA_PURPOSES}
                (app / "Info.plist").write_bytes(plistlib.dumps(info))
                copy_privacy_manifest(app)
                appex = add_extension(app, info)
                ext = plistlib.loads((appex / "Info.plist").read_bytes())
                ext["CFBundleIdentifier"] = extension
                (appex / "Info.plist").write_bytes(plistlib.dumps(ext))
                def run(args, _label, **_kwargs):
                    if "-archs" in args: return b"arm64"
                    return b"Load command 1\ncmd LC_BUILD_VERSION\nplatform IOS\nminos 17.0\nsdk 26.2\n"
                with patch.object(release, "run", side_effect=run):
                    result = release.verify_app(app, variant=variant)
                    self.assertEqual((result["variant"], result["bundle_id"], result["extension_bundle_id"]),
                                     (variant, bundle, extension))
                    other = "bot" if variant == "store" else "store"
                    with self.assertRaises(release.ReleaseError): release.verify_app(app, variant=other)
                    ext["CFBundleIdentifier"] = release.VARIANTS[other][1]
                    (appex / "Info.plist").write_bytes(plistlib.dumps(ext))
                    with self.assertRaises(release.ReleaseError): release.verify_app(app, variant=variant)

    def test_export_rejects_retired_identity_and_mismatched_manifest(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder); (root / "export").mkdir()
            ipa = root / "export/App.ipa"; ipa.write_bytes(b"synthetic")
            bundle, extension, _ = release.VARIANTS["store"]
            bot, bot_extension, _ = release.VARIANTS["bot"]
            report = {"variant": "store", "bundle_id": bundle, "extension_bundle_id": extension,
                      "signature_verified": True, "artifact_kind": "signed-local-export",
                      "export_method": "app-store-connect", "ipa_sha256": hashlib.sha256(ipa.read_bytes()).hexdigest()}
            def save(value): (root / "report.json").write_text(json.dumps(value))
            save(report)
            self.assertEqual(upload.verified_export(root)[0], ipa.resolve())
            with self.assertRaises(release.ReleaseError): upload.verified_export(root, variant="bot")
            for key, value in (("variant", "bot"), ("bundle_id", bot),
                               ("extension_bundle_id", bot_extension), ("ipa_sha256", "0" * 64)):
                save(dict(report, **{key: value}))
                with self.subTest(key=key), self.assertRaises(release.ReleaseError): upload.verified_export(root)
            save(dict(report, variant="bot", bundle_id=bot, extension_bundle_id=bot_extension))
            with patch.object(upload, "upload_tool") as tool, patch.object(upload, "credentials") as credentials:
                with self.assertRaises(release.ReleaseError): upload.upload(root)
                tool.assert_not_called(); credentials.assert_not_called()
            self.assertFalse((root / "upload-report.json").exists())

    def test_bot_device_report_is_rejected_before_passphrase_or_output(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder); source = root / "release"; (source / "export").mkdir(parents=True)
            ipa = source / "export/App.ipa"; ipa.write_bytes(b"synthetic")
            bundle, extension, _ = release.VARIANTS["bot"]
            report = {"variant": "bot", "bundle_id": bundle, "extension_bundle_id": extension,
                      "signature_verified": True, "artifact_kind": "signed-local-export", "export_method": "release-testing",
                      "ipa_sha256": hashlib.sha256(ipa.read_bytes()).hexdigest(), "minimum_os": "17.0",
                      "platform": "iphoneos", "build_number": "999"}
            (source / "report.json").write_text(json.dumps(report))
            class SecretAccessForbidden(dict):
                def get(self, *args): raise AssertionError("passphrase accessed")
            with patch.object(device, "_crypt") as crypt, self.assertRaises(release.ReleaseError):
                device.package(source, root / "out", SecretAccessForbidden(), variant="store")
            crypt.assert_not_called(); self.assertFalse((root / "out").exists())

    def test_workflow_passes_only_store_to_every_release_boundary(self):
        workflow = (Path(__file__).resolve().parents[1] / ".github/workflows/release-ios.yml").read_text()
        for name in ("release_ios.py preflight", "release_ios.py build --build-number",
                     "release_ios.py build --signed", "release_device_artifact.py", "release_testflight.py"):
            line = next(line for line in workflow.splitlines() if "run: python3 scripts/" + name in line)
            self.assertIn("--variant store", line)
        self.assertNotIn("inputs.variant", workflow)
        self.assertNotIn("IOS_BOT_PROVISION_PROFILE_BASE64", workflow)
        self.assertNotIn("IOS_BOT_EXTENSION_PROVISION_PROFILE_BASE64", workflow)
        self.assertIn("secrets.IOS_PROVISION_PROFILE_BASE64", workflow)
        self.assertIn("secrets.IOS_EXTENSION_PROVISION_PROFILE_BASE64", workflow)


if __name__ == "__main__":
    unittest.main()

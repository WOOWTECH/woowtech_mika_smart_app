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
from contextlib import nullcontext, redirect_stdout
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

    def test_project_spec_and_isolated_bot_configuration(self):
        root = Path(__file__).resolve().parents[1]
        for variant, (_, _, spec) in release.VARIANTS.items():
            with self.subTest(variant=variant), tempfile.TemporaryDirectory() as folder:
                with patch.object(release, "run") as run:
                    release.generate_project(root, Path(folder), variant)
                self.assertEqual(run.call_args.args[0][3], str(root / spec))
                if variant == "bot":
                    for name in ("Info-WoowtechBot.plist", "WoowtechBot.entitlements"):
                        self.assertEqual((Path(folder) / "Configuration" / name).read_bytes(),
                                         (root / "Configuration" / name).read_bytes())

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

    def test_cli_defaults_to_store_and_routes_bot_to_build(self):
        for args, expected in ((["build"], "store"), (["build", "--variant", "bot"], "bot")):
            with self.subTest(variant=expected), patch.object(sys, "argv", ["release_ios.py", *args]), \
                 patch.object(release, "build", return_value={}) as build, redirect_stdout(io.StringIO()):
                self.assertEqual(release.main(), 0)
                self.assertEqual(build.call_args.args[-1], expected)

    def test_cli_routes_bot_through_preflight_upload_and_device_packaging(self):
        with patch.object(sys, "argv", ["release_ios.py", "preflight", "--signed", "--variant", "bot"]), \
             patch.object(release, "toolchain", return_value={}), \
             patch.object(release, "signing_material", return_value=nullcontext()) as signing, redirect_stdout(io.StringIO()):
            self.assertEqual(release.main(), 0)
            signing.assert_called_once_with("app-store-connect", "bot")
        with patch.object(sys, "argv", ["release_testflight.py", "--release", "/synthetic", "--variant", "bot"]), \
             patch.object(upload, "upload", return_value={}) as send, redirect_stdout(io.StringIO()):
            self.assertEqual(upload.main(), 0)
            self.assertEqual(send.call_args.args[1], "bot")
        with patch.object(sys, "argv", ["release_device_artifact.py", "--release", "/synthetic", "--output", "/output", "--variant", "bot"]), \
             patch.object(device, "package", return_value={}) as package, redirect_stdout(io.StringIO()):
            self.assertEqual(device.main(), 0)
            self.assertEqual(package.call_args.kwargs["variant"], "bot")

    def test_signing_graph_rejects_cross_variant_targets(self):
        for variant, (bundle, extension, _) in release.VARIANTS.items():
            graph = {"objects": {
                "app": {"isa": "PBXNativeTarget", "name": "WoowAssistant", "productType": "com.apple.product-type.application", "buildConfigurationList": "ac"},
                "ext": {"isa": "PBXNativeTarget", "name": "BotNotificationService", "productType": "com.apple.product-type.app-extension", "buildConfigurationList": "ec"},
                "ac": {"buildConfigurations": ["a"]}, "ec": {"buildConfigurations": ["e"]},
                "a": {"name": "Release", "buildSettings": {"PRODUCT_BUNDLE_IDENTIFIER": bundle}},
                "e": {"name": "Release", "buildSettings": {"PRODUCT_BUNDLE_IDENTIFIER": extension}}}}
            other = "bot" if variant == "store" else "store"
            with self.assertRaises(release.ReleaseError):
                release.configure_signing(copy.deepcopy(graph), TEAM, "certificate", PROFILE_ID, EXTENSION_PROFILE_ID, other)
            release.configure_signing(graph, TEAM, "certificate", PROFILE_ID, EXTENSION_PROFILE_ID, variant)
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

    def test_export_rejects_mismatched_variant_bundle_extension_or_digest(self):
        for variant, (bundle, extension, _) in release.VARIANTS.items():
            with self.subTest(variant=variant), tempfile.TemporaryDirectory() as folder:
                root = Path(folder); (root / "export").mkdir()
                ipa = root / "export/App.ipa"; ipa.write_bytes(b"synthetic")
                report = {"variant": variant, "bundle_id": bundle, "extension_bundle_id": extension,
                          "signature_verified": True, "artifact_kind": "signed-local-export",
                          "export_method": "app-store-connect", "ipa_sha256": hashlib.sha256(ipa.read_bytes()).hexdigest()}
                def save(value): (root / "report.json").write_text(json.dumps(value))
                save(report)
                self.assertEqual(upload.verified_export(root, variant=variant)[0], ipa.resolve())
                other = "bot" if variant == "store" else "store"
                with self.assertRaises(release.ReleaseError): upload.verified_export(root, variant=other)
                for key, value in (("variant", other), ("bundle_id", release.VARIANTS[other][0]),
                                   ("extension_bundle_id", release.VARIANTS[other][1]), ("ipa_sha256", "0" * 64)):
                    bad = dict(report, **{key: value}); save(bad)
                    with self.subTest(key=key), self.assertRaises(release.ReleaseError):
                        upload.verified_export(root, variant=variant)

    def test_bot_device_manifest_is_bound_to_the_bot_identity(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder); source = root / "release"; (source / "export").mkdir(parents=True)
            ipa = source / "export/App.ipa"; ipa.write_bytes(b"synthetic")
            bundle, extension, _ = release.VARIANTS["bot"]
            report = {"variant": "bot", "bundle_id": bundle, "extension_bundle_id": extension,
                      "signature_verified": True, "artifact_kind": "signed-local-export", "export_method": "release-testing",
                      "ipa_sha256": hashlib.sha256(ipa.read_bytes()).hexdigest(), "minimum_os": "17.0",
                      "platform": "iphoneos", "build_number": "999"}
            (source / "report.json").write_text(json.dumps(report))
            def crypt(args, _password):
                dest = Path(args[args.index("-out") + 1])
                dest.write_bytes(b"encrypted synthetic data" if "-e" in args else ipa.read_bytes())
            with patch.object(device, "_crypt", side_effect=crypt):
                manifest = device.package(source, root / "out", {device.PASSPHRASE_NAME: "a" * 32}, variant="bot")
            self.assertEqual((manifest["variant"], manifest["bundle_id"], manifest["extension_bundle_id"]),
                             ("bot", bundle, extension))
            with self.assertRaises(release.ReleaseError):
                device.package(source, root / "wrong", {device.PASSPHRASE_NAME: "a" * 32}, variant="store")

    def test_workflow_passes_variant_to_every_release_boundary(self):
        workflow = (Path(__file__).resolve().parents[1] / ".github/workflows/release-ios.yml").read_text()
        for name in ("release_ios.py preflight", "release_ios.py build --build-number",
                     "release_ios.py build --signed", "release_device_artifact.py", "release_testflight.py"):
            line = next(line for line in workflow.splitlines() if "run: python3 scripts/" + name in line)
            self.assertIn('--variant "$VARIANT"', line)
        self.assertIn("secrets[inputs.variant == 'bot' && 'IOS_BOT_PROVISION_PROFILE_BASE64' || 'IOS_PROVISION_PROFILE_BASE64']", workflow)
        self.assertIn("IOS_BOT_EXTENSION_PROVISION_PROFILE_BASE64", workflow)


if __name__ == "__main__":
    unittest.main()

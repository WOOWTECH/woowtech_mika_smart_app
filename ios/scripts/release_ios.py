#!/usr/bin/env python3
"""Offline device build / signed export. Never contacts App Store Connect.

Python 3.9+, macOS + full Xcode + XcodeGen. Signing material comes only from
environment secrets; diagnostics deliberately omit subprocess output/arguments.
"""
import argparse
import base64
import datetime as dt
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import uuid
from contextlib import contextmanager
from xml.parsers.expat import ExpatError

BUNDLE_ID = "io.woowtech.assistant"
# The notification service extension in PlugIns (woowtechbot previews), signed with its own explicit profile.
EXTENSION_BUNDLE_ID = BUNDLE_ID + ".NotificationService"
VARIANTS = {
    "store": (BUNDLE_ID, EXTENSION_BUNDLE_ID, "project.yml"),
    "bot": (BUNDLE_ID + ".bot", BUNDLE_ID + ".bot.NotificationService", "project-woowtechbot.yml"),
}
# Legacy metadata remains available for read-only artifact inspection; it is
# never a release choice and must not be aliased to the Store identity.
RELEASE_VARIANTS = ("store",)
SCHEME = "WoowAssistant"
SECRET_NAMES = (
    "IOS_SIGNING_CERTIFICATE_BASE64", "IOS_SIGNING_CERTIFICATE_PASSWORD",
    "IOS_PROVISION_PROFILE_BASE64", "IOS_TEAM_ID", "IOS_KEYCHAIN_PASSWORD",
    "IOS_EXTENSION_PROVISION_PROFILE_BASE64",
)
# Release ATS may only allow local networking (woowtechbot, model and MCP services on the person's own network).
RELEASE_ATS = {"NSAllowsLocalNetworking": True}
THIRD_PARTY_NOTICES_SHA256 = "fa1a3054aaa68a2729906791c1f555843d82c1ff4f320dc45e9828604aa8486f"


class ReleaseError(Exception):
    pass


def variant_details(variant):
    try:
        return VARIANTS[variant]
    except (KeyError, TypeError):
        raise ReleaseError("不支援此 App 版本。") from None


def require_release_variant(variant):
    if variant != "store":
        raise ReleaseError("僅支援 io.woowtech.assistant 發行；舊 Bot 版本不可建置、簽章、匯出或上傳。")
    return variant_details(variant)


class ReleaseToolError(ReleaseError):
    """Closed published metadata, without command arguments or child output."""
    def __init__(self, message, category):
        if category not in {"timeout", "launchFailed", "nonzeroExit"}:
            raise ValueError("Unknown tool failure category")
        super().__init__(message)
        self.category = category


def run(args, label, timeout=120, env=None, diagnostic_log=None):
    """Do not echo commands: security arguments may contain passwords."""
    if env is None:
        env = {k: v for k, v in os.environ.items() if k not in SECRET_NAMES}
    try:
        result = subprocess.run(args, capture_output=True, timeout=timeout, env=env)
    except subprocess.TimeoutExpired as error:
        if diagnostic_log is not None:
            diagnostic_log.write_bytes((error.stdout or b"") + (error.stderr or b""))
        raise ReleaseToolError(label + "：工具執行逾時。", "timeout") from None
    except OSError:
        raise ReleaseToolError(label + "：工具不存在或執行逾時。", "launchFailed") from None
    if diagnostic_log is not None:
        diagnostic_log.write_bytes(result.stdout + result.stderr)
    if result.returncode:
        raise ReleaseToolError(label + "：失敗（退出碼 %d；未輸出可能含憑證的內容）。" % result.returncode, "nonzeroExit")
    return result.stdout


def version(value):
    if not re.fullmatch(r"\d+\.\d+(?:\.\d+)?", str(value)):
        raise ReleaseError("版本資料格式無效。")
    return tuple(int(x) for x in value.split(".")) + (0,) * (3 - len(value.split(".")))


def require_secrets(env):
    missing = [name for name in SECRET_NAMES if not env.get(name, "").strip()]
    if missing:
        raise ReleaseError("缺少 GitHub Actions secrets：" + ", ".join(missing))
    if not re.fullmatch(r"[A-Z0-9]{10}", env["IOS_TEAM_ID"]):
        raise ReleaseError("IOS_TEAM_ID 必須為 10 位英數字元。")


def decode_secret(value, label):
    try:
        data = base64.b64decode("".join(value.split()), validate=True)
    except (ValueError, base64.binascii.Error):
        raise ReleaseError(label + "：不是有效的 Base64。") from None
    if not data:
        raise ReleaseError(label + "：不可為空。")
    return data


def validate_profile(profile, team, method, now=None, bundle_id=BUNDLE_ID):
    """Require an explicit app ID and distribution profile; no wildcard fallback."""
    now = now or dt.datetime.now(dt.timezone.utc)
    expiry = profile.get("ExpirationDate")
    if not isinstance(expiry, dt.datetime):
        raise ReleaseError("描述檔缺少到期日。")
    if expiry.replace(tzinfo=dt.timezone.utc) <= now:
        raise ReleaseError("描述檔已到期；需提供仍有效的描述檔。")
    entitlements = profile.get("Entitlements", {})
    prefixes = profile.get("ApplicationIdentifierPrefix", [])
    app_ids = [prefix + "." + bundle_id for prefix in prefixes if isinstance(prefix, str)]
    if (profile.get("TeamIdentifier") != [team]
            or entitlements.get("com.apple.developer.team-identifier") != team
            or entitlements.get("application-identifier") not in app_ids):
        raise ReleaseError("描述檔的 Team／明確 App ID 與專案不符。")
    if "iOS" not in profile.get("Platform", []):
        raise ReleaseError("描述檔不支援 iOS。")
    if entitlements.get("get-task-allow") is not False or profile.get("ProvisionsAllDevices"):
        raise ReleaseError("僅接受 App Store 或 Ad Hoc distribution 描述檔。")
    has_devices = bool(profile.get("ProvisionedDevices"))
    if method not in ("app-store-connect", "release-testing"):
        raise ReleaseError("不支援此匯出方式。")
    if has_devices != (method == "release-testing"):
        raise ReleaseError("描述檔類型與匯出方式不符。")
    # Both app targets request push even when the Store UI disables it.
    # Distribution profiles must authorize production; extensions need no APNs entitlement.
    if bundle_id in (VARIANTS["store"][0], VARIANTS["bot"][0]) and entitlements.get("aps-environment") != "production":
        raise ReleaseError("App 描述檔缺少 production APNs entitlement。")
    try:
        profile_id = str(uuid.UUID(profile["UUID"])).upper()
    except (KeyError, ValueError, TypeError, AttributeError):
        raise ReleaseError("描述檔 UUID 無效。") from None
    certs = profile.get("DeveloperCertificates", [])
    if not certs or not all(isinstance(cert, bytes) for cert in certs):
        raise ReleaseError("描述檔缺少簽章憑證。")
    return profile_id, {hashlib.sha1(cert).hexdigest().upper() for cert in certs}


def matching_identity(output, allowed):
    matches = re.findall(r'^\s*\d+\) ([A-Fa-f0-9]{40}) "(Apple Distribution|iPhone Distribution)[^"\n]*"', output, re.M)
    identities = {digest.upper() for digest, _ in matches} & allowed
    if len(identities) != 1:
        raise ReleaseError("需有且僅有一個與描述檔相符的有效 distribution 憑證及私鑰。")
    return identities.pop()


def toolchain(signed=False):
    if signed:
        require_secrets(os.environ)
    xcode = run(["xcodebuild", "-version"], "需要完整 Xcode，Command Line Tools 不足").decode().strip()
    sdk = run(["xcrun", "--sdk", "iphoneos", "--show-sdk-version"], "需要 iPhoneOS SDK").decode().strip()
    if signed and version(sdk) < (26, 0, 0):
        raise ReleaseError("簽章匯出要求 iOS 26 SDK 以上；請使用 Xcode 26 以上。")
    if not shutil.which("xcodegen"):
        raise ReleaseError("缺少 XcodeGen；請使用流程中固定版本與 SHA-256 檢查的安裝步驟。")
    return {"xcode": xcode, "iphoneos_sdk": sdk}


def configure_signing(project, team, identity, profile_id, extension_profile_id, variant="store"):
    """Modify only the disposable generated project, not project.yml.

    App provisioning must NOT be applied globally to dependent frameworks; the
    notification extension gets its own profile.
    """
    bundle_id, extension_bundle_id, _ = require_release_variant(variant)
    objects = project["objects"]
    found, extensions = False, 0
    for target in objects.values():
        if target.get("isa") != "PBXNativeTarget":
            continue
        app = target.get("productType") == "com.apple.product-type.application"
        extension = target.get("productType") == "com.apple.product-type.app-extension"
        if app and target.get("name") != SCHEME:
            raise ReleaseError("目前僅支援單一 WoowAssistant App；其他 App 需要獨立描述檔。")
        configs = objects[target["buildConfigurationList"]]["buildConfigurations"]
        for config_id in configs:
            config = objects[config_id]
            if config["name"] != "Release":
                continue
            settings = config.setdefault("buildSettings", {})
            settings.update(CODE_SIGN_STYLE="Manual", DEVELOPMENT_TEAM=team,
                            CODE_SIGN_IDENTITY=identity, PROVISIONING_PROFILE="",
                            PROVISIONING_PROFILE_SPECIFIER=profile_id if app else extension_profile_id if extension else "")
            if app:
                if settings.get("PRODUCT_BUNDLE_IDENTIFIER") != bundle_id:
                    raise ReleaseError("App Bundle ID 與簽章設定不符。")
                found = True
            if extension:
                if settings.get("PRODUCT_BUNDLE_IDENTIFIER") != extension_bundle_id:
                    raise ReleaseError("通知擴充功能 Bundle ID 與簽章設定不符。")
                extensions += 1
    if not found:
        raise ReleaseError("找不到 App 的 Release 設定。")
    if extensions != 1:
        raise ReleaseError("找不到唯一的通知擴充功能 Release 設定；其他擴充功能需要獨立描述檔。")


def verify_settings(rows, variant="store"):
    bundle_id, extension_bundle_id, _ = variant_details(variant)
    apps = [r for r in rows if r.get("target") == SCHEME]
    if len(apps) != 1:
        raise ReleaseError("找不到唯一的 App 建置設定。")
    for row in rows:
        settings = row.get("buildSettings", {})
        minimum = settings.get("IPHONEOS_DEPLOYMENT_TARGET")
        if minimum and version(minimum) > (17, 0, 0):
            raise ReleaseError("建置目標最低版本高於 iOS 17.0。")
    app = apps[0]["buildSettings"]
    if app.get("PRODUCT_BUNDLE_IDENTIFIER") != bundle_id or version(app.get("IPHONEOS_DEPLOYMENT_TARGET", "")) != (17, 0, 0):
        raise ReleaseError("App 必須保留指定 Bundle ID 與 iOS 17.0 最低版本。")
    # App Store Connect rejects an extension whose version or build differs from its app's.
    extensions = [r["buildSettings"] for r in rows
                  if r.get("buildSettings", {}).get("PRODUCT_BUNDLE_IDENTIFIER") == extension_bundle_id]
    if len(extensions) != 1:
        raise ReleaseError("通知擴充功能的建置設定缺少或不唯一。")
    if any(extensions[0].get(key) != app.get(key)
           for key in ("MARKETING_VERSION", "CURRENT_PROJECT_VERSION")):
        raise ReleaseError("通知擴充功能的版本或建置編號與 App 不同。")


def verify_macho(output):
    # LC_BUILD_VERSION also contains a linker tool's `version` (e.g. 1230.1).
    # That tool version is not an OS requirement. Parse each load command by kind.
    minimums = []
    for kind, section in re.findall(r"cmd LC_(BUILD_VERSION|VERSION_MIN_IPHONEOS)\b(.*?)(?=cmd LC_|\Z)", output, re.S):
        if kind == "BUILD_VERSION":
            if re.findall(r"^\s*platform\s+(\S+)\s*$", section, re.M) not in [["IOS"], ["2"]]:
                raise ReleaseError("Mach-O 不是 iPhoneOS 平台。")
            field = "minos"
        else:
            field = "version"
        values = re.findall(r"^\s*" + field + r"\s+(\d+\.\d+(?:\.\d+)?)\s*$", section, re.M)
        if len(values) != 1:
            raise ReleaseError("Mach-O 最低系統版本欄位缺少或不唯一。")
        minimums.extend(values)
    if not minimums or any(version(v) > (17, 0, 0) for v in minimums):
        raise ReleaseError("Mach-O 最低系統版本無法驗證或高於 iOS 17.0。")


def verify_required_reasons(app):
    # Audit packaged resources in each bundle that directly uses these APIs.
    # App: settings, elapsed timers, selected-file metadata, generated-cache
    # timestamps, and attachment write-space checks. Frameworks: own settings;
    # Browser: pending-upload folder dates and run-timeline step timing;
    # Documents: audio temp/selected-file metadata and write-space checks;
    # Persistence: own-file attributes and transfer expiry timers.
    required = {
        ".": {
            "UserDefaults": ("CA92.1",),
            "SystemBootTime": ("35F9.1",),
            "FileTimestamp": ("3B52.1", "C617.1"),
            "DiskSpace": ("E174.1",),
        },
        "Frameworks/AssistantModels.framework": {"UserDefaults": ("CA92.1",)},
        "Frameworks/AssistantSkills.framework": {"UserDefaults": ("CA92.1",)},
        "Frameworks/AssistantBrowser.framework": {"FileTimestamp": ("C617.1",), "SystemBootTime": ("35F9.1",)},
        "Frameworks/AssistantDocuments.framework": {"FileTimestamp": ("3B52.1", "C617.1"), "DiskSpace": ("E174.1",)},
        "Frameworks/AssistantPersistence.framework": {"FileTimestamp": ("C617.1",), "SystemBootTime": ("35F9.1",)},
    }
    for relative, categories in required.items():
        label = "App" if relative == "." else relative
        try:
            privacy = plistlib.loads((app / relative / "PrivacyInfo.xcprivacy").read_bytes())
        except (OSError, ValueError, plistlib.InvalidFileException):
            raise ReleaseError(label + " 缺少可讀取的 PrivacyInfo.xcprivacy。") from None
        entries = privacy.get("NSPrivacyAccessedAPITypes") if isinstance(privacy, dict) else None
        if not isinstance(entries, list) or any(not isinstance(entry, dict) for entry in entries):
            raise ReleaseError(label + " 的 required-reason API 宣告格式不正確。")
        for suffix, expected in categories.items():
            category = "NSPrivacyAccessedAPICategory" + suffix
            matches = [entry for entry in entries if entry.get("NSPrivacyAccessedAPIType") == category]
            reasons = matches[0].get("NSPrivacyAccessedAPITypeReasons") if len(matches) == 1 else None
            if (not isinstance(reasons, list) or any(not isinstance(value, str) for value in reasons)
                    or not set(expected).issubset(reasons)):
                raise ReleaseError(label + " 缺少正確且唯一的 required-reason API 宣告：" + category)


def verify_signed_entitlements(app, extension, signing, method, variant):
    """Verify the signed claims against the actual embedded distribution profiles.

    Neither the decoded profiles nor codesign output is returned or logged.
    Profile prefixes, not Team ID, define legacy keychain namespaces.
    """
    if not isinstance(signing, dict) or method not in ("app-store-connect", "release-testing"):
        raise ReleaseError("缺少已驗證的簽章上下文。")
    team = signing.get("team")
    bundle, extension_bundle, _ = variant_details(variant)
    expected_ids = (signing.get("profile_id"), signing.get("extension_profile_id"))
    expected_hashes = (signing.get("profile_sha256"), signing.get("extension_profile_sha256"))
    if (not isinstance(team, str) or not all(isinstance(value, str) for value in expected_ids)
            or not all(isinstance(value, str) and re.fullmatch(r"[0-9a-f]{64}", value) for value in expected_hashes)):
        raise ReleaseError("缺少已驗證的簽章上下文。")

    signed_claims = []
    for path, bundle_id, expected_id, expected_hash in ((app, bundle, expected_ids[0], expected_hashes[0]),
                                                         (extension, extension_bundle, expected_ids[1], expected_hashes[1])):
        try:
            if hashlib.sha256((path / "embedded.mobileprovision").read_bytes()).hexdigest() != expected_hash:
                raise ReleaseError("內嵌描述檔與已選描述檔不符。")
            profile = plistlib.loads(run(["security", "cms", "-D", "-i", str(path / "embedded.mobileprovision")],
                                         "驗證內嵌描述檔"))
            claims = plistlib.loads(run(["codesign", "-d", "--entitlements", "-", "--xml", str(path)],
                                        "驗證簽章權限"))
            if not isinstance(profile, dict) or not isinstance(claims, dict):
                raise ValueError("invalid plist")
            profile_id, allowed = validate_profile(profile, team, method, bundle_id=bundle_id)
            if profile_id != expected_id or signing.get("identity") not in allowed:
                raise ReleaseError("內嵌描述檔與已選簽章資料不符。")
            permitted = profile["Entitlements"]
            app_id = permitted["application-identifier"]
            if (claims.get("application-identifier") != app_id
                    or claims.get("com.apple.developer.team-identifier") != team
                    or ("get-task-allow" in claims and claims["get-task-allow"] is not False)):
                raise ReleaseError("簽章 App ID、Team 或除錯權限不符。")
            prefix = app_id[:-(len(bundle_id) + 1)]
            preview = prefix + "." + bundle + ".push-preview"
            expected_groups = [prefix + "." + bundle, preview] if path == app else [preview]
            groups = claims.get("keychain-access-groups")
            allowed_groups = permitted.get("keychain-access-groups")
            if (not isinstance(groups, list) or groups != expected_groups
                    or not isinstance(allowed_groups, list)
                    or any(not isinstance(value, str) for value in allowed_groups)):
                raise ReleaseError("簽章 Keychain 群組範圍不符。")
            for group in groups:
                if not any(value == group or (value.endswith(".*") and group.startswith(value[:-1]))
                           for value in allowed_groups):
                    raise ReleaseError("簽章 Keychain 群組未獲內嵌描述檔授權。")
            signed_claims.append(claims)
        except (OSError, ValueError, TypeError, KeyError, AttributeError, ExpatError, plistlib.InvalidFileException):
            raise ReleaseError("簽章權限或內嵌描述檔無法驗證。") from None
    if signed_claims[0].get("aps-environment") != "production":
        raise ReleaseError("簽章 App 缺少 production APNs entitlement。")
    if signed_claims[0]["keychain-access-groups"][1] != signed_claims[1]["keychain-access-groups"][0]:
        raise ReleaseError("App 與通知擴充功能的共享 Keychain 群組不符。")


def verify_third_party_notices(app):
    resource = app / "ThirdPartyNotices.json"
    try:
        if resource.is_symlink() or not resource.is_file():
            raise ValueError("Missing regular notice resource")
        with resource.open("rb") as handle:
            data = handle.read(128 * 1024 + 1)
        if len(data) > 128 * 1024 or hashlib.sha256(data).hexdigest() != THIRD_PARTY_NOTICES_SHA256:
            raise ValueError("Unexpected notice resource")
    except (OSError, ValueError):
        raise ReleaseError("App 缺少本版本固定的第三方授權聲明。") from None


def verify_app(app, signed=False, identity=None, expected_build_number=None, variant="store", signing=None, method=None):
    # Unsigned inspection of an existing legacy product remains read-only;
    # signed release verification can only operate on the canonical identity.
    bundle_id, extension_bundle_id, _ = (require_release_variant(variant) if signed else variant_details(variant))
    info = plistlib.loads((app / "Info.plist").read_bytes())
    if expected_build_number is not None and info.get("CFBundleVersion") != expected_build_number:
        raise ReleaseError("實際產物建置編號與指定發行編號不符。")
    if (info.get("CFBundleIdentifier") != bundle_id
            or version(info.get("MinimumOSVersion", "")) != (17, 0, 0)
            or info.get("DTPlatformName") != "iphoneos"):
        raise ReleaseError("App 不是最低 iOS 17.0 的 iPhoneOS 產物。")
    # Inspect the built product in every mode, including the extracted IPA.
    # Only local networking may relax ATS: an empty dictionary, any other key or
    # the Debug configuration's loopback exception is unexpected in Release.
    ats = info.get("NSAppTransportSecurity", RELEASE_ATS)
    if not isinstance(ats, dict) or set(ats) != set(RELEASE_ATS) or ats["NSAllowsLocalNetworking"] is not True:
        raise ReleaseError("Release App 的 NSAppTransportSecurity 只能允許 NSAllowsLocalNetworking；請檢查 Debug 測試例外是否混入產物。")
    # An attachment preview's share menu offers Save Image; without the
    # add-only prompt, saving there terminates the app.
    for key in ("NSCameraUsageDescription", "NSMicrophoneUsageDescription", "NSSpeechRecognitionUsageDescription",
                "NSPhotoLibraryAddUsageDescription", "NSLocalNetworkUsageDescription", "NSLocationWhenInUseUsageDescription"):
        value = info.get(key)
        if not isinstance(value, str) or not value.strip():
            raise ReleaseError("Release App 缺少媒體或語音辨識權限用途說明：" + key)
    if not all(info.get(key) is True for key in ("UIFileSharingEnabled", "LSSupportsOpeningDocumentsInPlace")):
        raise ReleaseError("Release App 缺少系統檔案選擇器所需的 Documents 共享設定。")
    verify_required_reasons(app)
    if variant == "store":
        verify_third_party_notices(app)
    binaries = [app / info["CFBundleExecutable"]]
    plugins = sorted((app / "PlugIns").glob("*.appex"))
    if len(plugins) != 1:
        raise ReleaseError("App 必須內含唯一的通知擴充功能。")
    extension = plistlib.loads((plugins[0] / "Info.plist").read_bytes())
    point = extension.get("NSExtension", {}).get("NSExtensionPointIdentifier") if isinstance(extension.get("NSExtension"), dict) else None
    if (extension.get("CFBundleIdentifier") != extension_bundle_id or point != "com.apple.usernotifications.service"
            or version(extension.get("MinimumOSVersion", "")) != (17, 0, 0)
            or any(extension.get(key) != info.get(key) for key in ("CFBundleShortVersionString", "CFBundleVersion"))):
        raise ReleaseError("通知擴充功能的 Bundle ID、類型、最低系統、版本或建置編號與 App 不符。")
    binaries.append(plugins[0] / extension["CFBundleExecutable"])
    for framework in (app / "Frameworks").glob("*.framework"):
        data = plistlib.loads((framework / "Info.plist").read_bytes())
        binaries.append(framework / data["CFBundleExecutable"])
    binaries.extend((app / "Frameworks").glob("*.dylib"))
    for binary in binaries:
        arches = run(["xcrun", "lipo", "-archs", str(binary)], "檢查裝置架構").decode().split()
        if "arm64" not in arches or "x86_64" in arches:
            raise ReleaseError("裝置產物必須包含 arm64，且不可包含 x86_64。")
        loads = run(["xcrun", "otool", "-l", str(binary)], "檢查 Mach-O 最低系統版本").decode()
        sections = re.split(r"Load command \d+", loads)
        deployment = "\n".join(s for s in sections if re.search(r"cmd LC_(BUILD_VERSION|VERSION_MIN_IPHONEOS)\b", s))
        if re.search(r"platform\s+(?:IOSSIMULATOR|7)\b", deployment):
            raise ReleaseError("偵測到模擬器二進位檔。")
        try:
            verify_macho(deployment)
        except ReleaseError as error:
            raise ReleaseError(str(error) + " Binary: " + str(binary.relative_to(app)) + "\n" + deployment.strip()) from None
    if signed:
        if not (app / "embedded.mobileprovision").is_file() or not (plugins[0] / "embedded.mobileprovision").is_file():
            raise ReleaseError("簽章 App 或通知擴充功能缺少內嵌描述檔。")
        run(["codesign", "--verify", "--deep", "--strict", str(app)], "驗證 App 與內嵌程式簽章")
        run(["codesign", "--verify", "--strict", str(plugins[0])], "驗證通知擴充功能簽章")
        # codesign --verify alone also accepts ad-hoc signatures. Require the
        # actual certificate used by this build, not merely an intact seal.
        with tempfile.TemporaryDirectory(prefix="woow-cert-check-") as directory:
            for index, target in enumerate((app, plugins[0])):
                prefix = str(Path(directory) / ("cert%d-" % index))
                # The optional long-option value must use '='; a separate prefix
                # is interpreted by codesign as another code path to inspect.
                run(["codesign", "-d", "--extract-certificates=" + prefix, str(target)], "驗證簽章憑證")
                leaf = Path(prefix + "0")
                if not identity or not leaf.is_file() or hashlib.sha1(leaf.read_bytes()).hexdigest().upper() != identity:
                    raise ReleaseError("App 或通知擴充功能未使用指定 distribution 憑證簽章。")
        if not isinstance(signing, dict) or signing.get("identity") != identity:
            raise ReleaseError("簽章身分與已驗證的簽章上下文不符。")
        verify_signed_entitlements(app, plugins[0], signing, method, variant)
    return {"variant": variant, "bundle_id": bundle_id, "extension_bundle_id": extension_bundle_id,
            "minimum_os": "17.0", "platform": "iphoneos",
            "verified_binary_count": len(binaries), "signature_verified": signed,
            "signed_entitlements_verified": signed, "production_apns_verified": signed,
            "ats_key_absent": "NSAppTransportSecurity" not in info, "ats_local_networking_only": True,
            "notification_extension_verified": True, "native_documents_enabled": True,
            "browser_media_purpose_strings_verified": True,
            "required_reason_entries_verified": True,
            "third_party_notices_verified": variant == "store"}


@contextmanager
def signing_material(method, variant="store"):
    bundle_id, extension_bundle_id, _ = require_release_variant(variant)
    require_secrets(os.environ)
    env = os.environ
    with tempfile.TemporaryDirectory(prefix="woow-signing-") as directory:
        folder = Path(directory)
        certificate = folder / "certificate.p12"
        profile_file = folder / "profile.mobileprovision"
        extension_file = folder / "extension.mobileprovision"
        certificate.write_bytes(decode_secret(env[SECRET_NAMES[0]], SECRET_NAMES[0]))
        profile_file.write_bytes(decode_secret(env[SECRET_NAMES[2]], SECRET_NAMES[2]))
        extension_file.write_bytes(decode_secret(env[SECRET_NAMES[5]], SECRET_NAMES[5]))
        for secret_file in (certificate, profile_file, extension_file):
            secret_file.chmod(0o600)
        profile = plistlib.loads(run(["security", "cms", "-D", "-i", str(profile_file)], "解碼描述檔"))
        profile_id, allowed = validate_profile(profile, env["IOS_TEAM_ID"], method, bundle_id=bundle_id)
        extension = plistlib.loads(run(["security", "cms", "-D", "-i", str(extension_file)], "解碼擴充功能描述檔"))
        extension_id, extension_allowed = validate_profile(extension, env["IOS_TEAM_ID"], method,
                                                           bundle_id=extension_bundle_id)
        if extension_id == profile_id:
            raise ReleaseError("App 與通知擴充功能需要各自的描述檔。")
        # One distribution certificate signs both.
        allowed &= extension_allowed
        keychain = folder / "signing.keychain-db"
        password = env["IOS_KEYCHAIN_PASSWORD"]
        original = shlex.split(run(["security", "list-keychains", "-d", "user"], "讀取鑰匙圈搜尋清單").decode())
        installed = []
        try:
            run(["security", "create-keychain", "-p", password, str(keychain)], "建立暫存鑰匙圈")
            run(["security", "set-keychain-settings", "-lut", "7200", str(keychain)], "設定暫存鑰匙圈")
            run(["security", "unlock-keychain", "-p", password, str(keychain)], "解鎖暫存鑰匙圈")
            run(["security", "import", str(certificate), "-P", env[SECRET_NAMES[1]], "-k", str(keychain),
                 "-T", "/usr/bin/codesign", "-T", "/usr/bin/security"], "匯入既有簽章憑證")
            run(["security", "set-key-partition-list", "-S", "apple-tool:,apple:,codesign:", "-s", "-k", password, str(keychain)], "允許建置工具使用暫存金鑰")
            run(["security", "list-keychains", "-d", "user", "-s", str(keychain)] + original, "設定暫存搜尋清單")
            identity = matching_identity(run(["security", "find-identity", "-v", "-p", "codesigning", str(keychain)], "驗證可用簽章身分").decode(), allowed)
            for installed_id, source in ((profile_id, profile_file), (extension_id, extension_file)):
                for relative in ("Library/MobileDevice/Provisioning Profiles", "Library/Developer/Xcode/UserData/Provisioning Profiles"):
                    destination = Path.home() / relative / (installed_id + ".mobileprovision")
                    destination.parent.mkdir(parents=True, exist_ok=True)
                    # Exclusive creation preserves any pre-existing user profile.
                    try:
                        with destination.open("xb") as handle:
                            installed.append(destination)
                            handle.write(source.read_bytes())
                        destination.chmod(0o600)
                    except FileExistsError:
                        raise ReleaseError("同 UUID 描述檔已存在；拒絕覆寫。請使用乾淨的 CI runner。") from None
            yield {"team": env["IOS_TEAM_ID"], "identity": identity, "profile_id": profile_id,
                   "extension_profile_id": extension_id, "keychain": str(keychain),
                   "profile_sha256": hashlib.sha256(profile_file.read_bytes()).hexdigest(),
                   "extension_profile_sha256": hashlib.sha256(extension_file.read_bytes()).hexdigest()}
        finally:
            errors = []
            for args in (["security", "list-keychains", "-d", "user", "-s"] + original,
                         ["security", "delete-keychain", str(keychain)]):
                try:
                    run(args, "清理暫存簽章資料")
                except ReleaseError as error:
                    errors.append(str(error))
            for path in installed:
                path.unlink(missing_ok=True)
            if errors:
                raise ReleaseError("暫存鑰匙圈清理未完整成功；需由 runner 管理員檢查。")


def generate_project(root, output, variant="store"):
    _, _, spec = require_release_variant(variant)
    run(["xcodegen", "generate", "--spec", str(root / spec), "--project", str(output)], "產生獨立建置專案")
    # XcodeGen rebases source paths, but not explicit INFOPLIST_FILE / CODE_SIGN_ENTITLEMENTS
    # settings. Keep the isolated Debug project usable without changing Release settings.
    configuration = output / "Configuration"
    names = ["Info-Debug.plist", "Info-Release.plist", "WoowAssistant.entitlements",
             "BotNotificationService.entitlements", "BotNotificationService/Info.plist"]
    for name in names:
        (configuration / name).parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(root / "Configuration" / name, configuration / name)
    # Firebase resolves to the versions the Bot app was verified with.
    packages = output / (SCHEME + ".xcodeproj") / "project.xcworkspace/xcshareddata/swiftpm"
    packages.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(root / "Configuration/BotFirebase-Package.resolved", packages / "Package.resolved")
    return output / (SCHEME + ".xcodeproj")


def resolve_and_verify_settings(common, child_env, variant="store"):
    require_release_variant(variant)
    # A cold Xcode cache can resolve and download packages during
    # -showBuildSettings. Give that network-dependent phase its own bound,
    # then inspect settings only after the checked-in graph is ready.
    locked = common + ["-onlyUsePackageVersionsFromResolvedFile"]
    run(locked + ["-resolvePackageDependencies"], "解析固定版本套件", timeout=1200, env=child_env)
    settings = run(locked + ["-showBuildSettings", "-json"], "檢查實際最低系統設定",
                   timeout=300, env=child_env)
    rows = json.loads(settings)
    # -showBuildSettings for a scheme can omit implicit dependencies. Query the
    # extension target explicitly when it was omitted, with the same SDK,
    # configuration and build-number override, before enforcing all checks.
    if not any(row.get("target") == "BotNotificationService" for row in rows):
        # -destination and -derivedDataPath belong to scheme invocations.
        # Construct the target command explicitly instead of inheriting them.
        extension_args = [common[0], "-project", common[common.index("-project") + 1],
                          "-target", "BotNotificationService",
                          "-configuration", common[common.index("-configuration") + 1],
                          "-sdk", common[common.index("-sdk") + 1],
                          "-onlyUsePackageVersionsFromResolvedFile"]
        extension_args.extend(arg for arg in common if arg.startswith("CURRENT_PROJECT_VERSION="))
        extension = run(extension_args + ["-showBuildSettings", "-json"], "檢查通知擴充功能設定",
                        timeout=300, env=child_env)
        rows.extend(json.loads(extension))
    verify_settings(rows, variant)


def build(root, output, signed, method, build_number=None, variant="store"):
    bundle_id, extension_bundle_id, _ = require_release_variant(variant)
    if signed and build_number is None:
        raise ReleaseError("簽章交付必須明確提供建置編號，並先與 App Store Connect 核對。")
    if build_number is not None and not re.fullmatch(r"[1-9][0-9]{0,17}", build_number):
        raise ReleaseError("建置編號必須是 1 至 18 位正整數。")
    metadata = toolchain(signed)
    output.mkdir(parents=True, exist_ok=False)  # never reuse stale products
    project = generate_project(root, output, variant)
    common = ["xcodebuild", "-project", str(project), "-scheme", SCHEME, "-configuration", "Release",
              "-sdk", "iphoneos", "-destination", "generic/platform=iOS",
              "-derivedDataPath", str(output / "DerivedData")]
    if build_number is not None:
        common.append("CURRENT_PROJECT_VERSION=" + build_number)
        metadata["build_number"] = build_number
    # Do not leak signing secrets to project build phases / dependency tools.
    child_env = {k: v for k, v in os.environ.items() if k not in SECRET_NAMES}
    resolve_and_verify_settings(common, child_env, variant)
    if not signed:
        run(common + ["build", "CODE_SIGNING_ALLOWED=NO", "CODE_SIGNING_REQUIRED=NO", "CODE_SIGN_IDENTITY="],
            "未簽章裝置建置", timeout=2400, env=child_env, diagnostic_log=output / "device-build.log")
        app = output / "DerivedData/Build/Products/Release-iphoneos/WoowAssistant.app"
        metadata.update(verify_app(app, expected_build_number=build_number, variant=variant))
        metadata["artifact_kind"] = "unsigned-device-build-not-installable"
    else:
        with signing_material(method, variant) as signing:
            pbx = project / "project.pbxproj"
            graph = json.loads(run(["plutil", "-convert", "json", "-o", "-", str(pbx)], "讀取產生的專案"))
            configure_signing(graph, signing["team"], signing["identity"], signing["profile_id"], signing["extension_profile_id"], variant)
            pbx.write_bytes(plistlib.dumps(graph))
            archive = output / "WoowAssistant.xcarchive"
            run(common + ["-archivePath", str(archive), "archive", "CODE_SIGNING_ALLOWED=YES",
                          "OTHER_CODE_SIGN_FLAGS=--keychain " + signing["keychain"]], "簽章封存", timeout=2400, env=child_env)
            verify_app(archive / "Products/Applications/WoowAssistant.app", signed=True, identity=signing["identity"], expected_build_number=build_number, variant=variant, signing=signing, method=method)
            options = {"method": method, "destination": "export", "signingStyle": "manual",
                       "teamID": signing["team"], "signingCertificate": signing["identity"],
                       "provisioningProfiles": {bundle_id: signing["profile_id"],
                                                extension_bundle_id: signing["extension_profile_id"]},
                       "manageAppVersionAndBuildNumber": False, "stripSwiftSymbols": True,
                       "uploadSymbols": False}
            # This file and profile metadata are deliberately not CI artifacts.
            with tempfile.TemporaryDirectory(prefix="woow-export-") as private:
                options_path = Path(private) / "ExportOptions.plist"
                options_path.write_bytes(plistlib.dumps(options))
                run(["xcodebuild", "-exportArchive", "-archivePath", str(archive), "-exportPath", str(output / "export"),
                     "-exportOptionsPlist", str(options_path)], "本地匯出簽章 IPA", timeout=1200, env=child_env)
                ipas = list((output / "export").glob("*.ipa"))
                if len(ipas) != 1:
                    raise ReleaseError("匯出未產生唯一的簽章 IPA。")
                expanded = Path(private) / "expanded"
                run(["ditto", "-x", "-k", str(ipas[0]), str(expanded)], "檢查匯出產物")
                apps = list((expanded / "Payload").glob("*.app"))
                if len(apps) != 1:
                    raise ReleaseError("IPA 中找不到唯一的 App。")
                metadata.update(verify_app(apps[0], signed=True, identity=signing["identity"], expected_build_number=build_number, variant=variant, signing=signing, method=method))
                metadata["ipa_sha256"] = hashlib.sha256(ipas[0].read_bytes()).hexdigest()
            metadata.update(artifact_kind="signed-local-export", export_method=method)
    metadata.update(runtime_tested=False, uploaded=False)
    (output / "report.json").write_text(json.dumps(metadata, ensure_ascii=False, indent=2) + "\n")
    return metadata


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["preflight", "build"])
    parser.add_argument("--signed", action="store_true")
    parser.add_argument("--variant", choices=RELEASE_VARIANTS, default="store")
    parser.add_argument("--export-method", choices=["app-store-connect", "release-testing"], default="app-store-connect")
    parser.add_argument("--output", type=Path, default=Path("build/release"))
    parser.add_argument("--build-number", help="Positive numeric build number; signed delivery requires one checked against App Store Connect")
    args = parser.parse_args()
    try:
        if args.command == "preflight":
            result = toolchain(args.signed)
            result.update(variant=args.variant, bundle_id=variant_details(args.variant)[0],
                          extension_bundle_id=variant_details(args.variant)[1], signing_material_verified=False)
            if args.signed:
                with signing_material(args.export_method, args.variant):
                    result["signing_material_verified"] = True
        else:
            result = build(Path(__file__).resolve().parents[1], args.output.resolve(), args.signed, args.export_method, args.build_number, args.variant)
        print(json.dumps(result, ensure_ascii=False, indent=2))
    except (ReleaseError, OSError, ValueError, KeyError, plistlib.InvalidFileException):
        error = sys.exc_info()[1]
        print(str(error) if isinstance(error, ReleaseError) else "發佈檢查失敗：輸入或產物格式不符；未顯示私密資料。", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())

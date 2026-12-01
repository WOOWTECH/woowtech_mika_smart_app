#!/usr/bin/env python3
"""Explicit App Store Connect upload of this run's verified signed export.

Acceptance by Transporter is not processing completion or TestFlight availability.
No retries, tester invitations, store submission, or signing-material creation.
"""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import uuid

from release_ios import ReleaseError, SECRET_NAMES, RELEASE_VARIANTS, require_release_variant

UPLOAD_SECRETS = ("ASC_KEY_ID", "ASC_ISSUER_ID", "ASC_PRIVATE_KEY_BASE64")
TRANSPORTER = Path("/usr/local/itms/bin/iTMSTransporter")
OVERRIDE_PATH = "WOOW_IOS_UPLOAD_TOOL_PATH"
OVERRIDE_KIND = "WOOW_IOS_UPLOAD_TOOL_KIND"


def child_environment(env):
    # Never let discovery, signature checks, help probes, or the uploader
    # inherit release credentials or an unrelated private-key search directory.
    excluded = SECRET_NAMES + UPLOAD_SECRETS + ("API_PRIVATE_KEYS_DIR",)
    return {key: value for key, value in env.items() if key not in excluded}


def xcode_tool(name, env):
    try:
        result = subprocess.run(["/usr/bin/xcrun", "--find", name], capture_output=True, text=True,
                                timeout=15, env=child_environment(env))
    except (OSError, subprocess.TimeoutExpired):
        return None
    path = result.stdout.strip()
    return Path(path) if result.returncode == 0 and path.startswith("/") and "\n" not in path else None


def apple_signed(path, env):
    try:
        result = subprocess.run(["/usr/bin/codesign", "--verify", "--strict", "-R", "=anchor apple", str(path)],
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=15,
                                env=child_environment(env))
        return result.returncode == 0
    except (OSError, subprocess.TimeoutExpired):
        return False


def supports_interface(path, kind, env):
    flags = ["-m", "-assetFile", "-apiKey", "-apiIssuer"] if kind == "transporter" else [
        "--upload-app", "--api-key", "--api-issuer", "./private_keys"]
    try:
        result = subprocess.run([str(path), "-help" if kind == "transporter" else "--help"],
                                capture_output=True, timeout=15, env=child_environment(env))
    except (OSError, subprocess.TimeoutExpired):
        return False
    output = result.stdout + result.stderr
    return result.returncode == 0 and len(output) <= 131072 and all(flag.encode() in output for flag in flags)


def upload_tool(env):
    override = env.get(OVERRIDE_PATH, "")
    kind = env.get(OVERRIDE_KIND, "")
    if override or kind:
        if not override or kind not in ("transporter", "altool") or not Path(override).is_absolute():
            raise ReleaseError("上傳工具 override 不完整或格式不符；尚未嘗試上傳。")
        path = Path(override)
        if not (path.is_file() and os.access(path, os.X_OK) and apple_signed(path, env)
                and supports_interface(path, kind, env)):
            raise ReleaseError("指定工具的 Apple 簽章或介面驗證失敗；尚未嘗試上傳。")
        return kind, path
    # Preserve the existing CI path, installed by the separately verified
    # Transporter installer. Its entry point may be an unsigned shell script.
    if TRANSPORTER.is_file() and os.access(TRANSPORTER, os.X_OK):
        return "transporter", TRANSPORTER
    for candidate_kind, name in (("transporter", "iTMSTransporter"), ("altool", "altool")):
        path = xcode_tool(name, env)
        if path and path.is_file() and os.access(path, os.X_OK) and apple_signed(path, env) \
                and supports_interface(path, candidate_kind, env):
            return candidate_kind, path
    raise ReleaseError("尚未找到可用的 Apple 上傳工具；尚未嘗試上傳。")


def credentials(env):
    if any(not env.get(name, "").strip() for name in UPLOAD_SECRETS):
        raise ReleaseError("缺少 App Store Connect 上傳 secrets；尚未嘗試上傳。")
    key_id = env["ASC_KEY_ID"].strip()
    issuer = env["ASC_ISSUER_ID"].strip()
    if not re.fullmatch(r"[A-Z0-9]{10}", key_id):
        raise ReleaseError("ASC_KEY_ID 格式不符。")
    try:
        uuid.UUID(issuer)
        key = base64.b64decode(env["ASC_PRIVATE_KEY_BASE64"], validate=True)
    except (ValueError, TypeError):
        raise ReleaseError("App Store Connect 認證格式不符。") from None
    if len(key) > 16384 or not re.fullmatch(
            rb"-----BEGIN PRIVATE KEY-----\r?\n[A-Za-z0-9+/=\r\n]+-----END PRIVATE KEY-----\s*", key):
        raise ReleaseError("私鑰不是預期的 PKCS#8 PEM；尚未嘗試上傳。")
    return key_id, issuer, key


def verified_export(folder, method="app-store-connect", variant="store"):
    bundle_id, extension_bundle_id, _ = require_release_variant(variant)
    if method not in ("app-store-connect", "release-testing"):
        raise ReleaseError("不支援的簽章匯出類型。")
    report = json.loads((folder / "report.json").read_text())
    if not (isinstance(report, dict) and report.get("signature_verified") is True
            and report.get("variant") == variant and report.get("bundle_id") == bundle_id
            and report.get("extension_bundle_id") == extension_bundle_id
            and report.get("artifact_kind") == "signed-local-export"
            and report.get("export_method") == method):
        raise ReleaseError("只接受同一次建置已驗證且匯出模式相符的簽章 IPA。")
    ipas = list((folder / "export").glob("*.ipa"))
    if len(ipas) != 1 or ipas[0].is_symlink() or not ipas[0].is_file():
        raise ReleaseError("找不到唯一、一般檔案形式的 IPA。")
    digest = hashlib.sha256()
    with ipas[0].open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    if digest.hexdigest() != report.get("ipa_sha256"):
        raise ReleaseError("IPA 與已驗證簽章產物的 SHA-256 不符。")
    return ipas[0].resolve(), digest.hexdigest()


def upload(folder, variant="store"):
    bundle_id, extension_bundle_id, _ = require_release_variant(variant)
    # A prior attempt, even one whose completion is unknown, must not be sent
    # again implicitly. A fresh CI build has its own unique build number.
    output = folder / "upload-report.json"
    if output.exists():
        raise ReleaseError("已有上傳紀錄；請先查核 Apple 狀態，不會自動重送。")
    # Reject a legacy or mismatched report before discovering tools or reading
    # any ASC secret, including when the caller requested the Store variant.
    ipa, digest = verified_export(folder, variant=variant)
    tool_kind, tool = upload_tool(os.environ)
    key_id, issuer, key = credentials(os.environ)
    report = {"variant": variant, "bundle_id": bundle_id, "extension_bundle_id": extension_bundle_id, "ipa_sha256": digest,
              "tool_kind": tool_kind,
              "upload_attempted": False, "upload_accepted": None,
              "processing_verified": False, "testflight_available": None}

    def save():
        temporary = folder / "upload-report.json.tmp"
        temporary.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
        temporary.replace(output)

    with tempfile.TemporaryDirectory(prefix="woow-asc-") as directory:
        private = Path(directory) / "private_keys"
        private.mkdir(mode=0o700)
        key_file = private / ("AuthKey_" + key_id + ".p8")
        with key_file.open("xb") as handle:
            os.chmod(key_file, 0o600)
            handle.write(key)
        # Transporter documents cwd/private_keys as its first lookup path.
        # Do not copy keys into HOME or expose secret env vars to the tool.
        env = child_environment(os.environ)
        report["upload_attempted"] = True
        save()
        try:
            command = ([str(tool), "-m", "upload", "-assetFile", str(ipa), "-apiKey", key_id, "-apiIssuer", issuer]
                       if tool_kind == "transporter" else
                       [str(tool), "--upload-app", "-f", str(ipa), "--api-key", key_id, "--api-issuer", issuer])
            completed = subprocess.run(command, cwd=directory, env=env,
                capture_output=True, timeout=1800)
        except subprocess.TimeoutExpired:
            report["timed_out"] = True
            raise ReleaseError("上傳逾時，Apple 是否已接收尚未確認；請查核後再決定，不自動重送。") from None
        except OSError:
            report["upload_attempted"] = False
            raise ReleaseError("無法啟動 Apple 上傳工具。") from None
        else:
            report["exit_code"] = completed.returncode
            report["upload_accepted"] = True if completed.returncode == 0 else None
            if completed.returncode:
                raise ReleaseError("Apple 上傳工具未回報成功；請在 App Store Connect 查核，不自動重送。")
        finally:
            # Raw Transporter output can contain account details; never publish
            # it in Actions logs or public artifacts. Keep fixed outcome fields.
            save()
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--release", type=Path, default=Path("build/release"))
    parser.add_argument("--variant", choices=RELEASE_VARIANTS, default="store")
    args = parser.parse_args()
    try:
        print(json.dumps(upload(args.release.resolve(), args.variant), ensure_ascii=False, indent=2))
    except (ReleaseError, OSError, ValueError, TypeError):
        error = sys.exc_info()[1]
        print(str(error) if isinstance(error, ReleaseError) else "上傳前置檢查失敗；未顯示私密內容。", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())

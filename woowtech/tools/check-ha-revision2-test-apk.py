#!/usr/bin/env python3
"""Fail the device build if the pinned fixture is missing or altered in the test APK."""

import hashlib
import sys
import zipfile

ASSET = "assets/ha-revision2/workspace-test-input.tar.gz.bin"
SHA256 = "5c56c1afebe00cac749f8a9933091195bb476c95f2c5ea107ebb24697d6f219c"


def main() -> None:
    if len(sys.argv) != 2:
        sys.exit("usage: check-ha-revision2-test-apk.py <androidTest.apk>")
    try:
        with zipfile.ZipFile(sys.argv[1]) as apk:
            if apk.namelist().count(ASSET) != 1:
                sys.exit(f"test APK must contain exactly one {ASSET}")
            digest = hashlib.sha256(apk.read(ASSET)).hexdigest()
            if digest != SHA256:
                sys.exit(f"test APK fixture SHA-256 mismatch: {digest}")
    except (OSError, zipfile.BadZipFile) as exc:
        sys.exit(f"cannot inspect test APK: {exc}")
    print(f"test APK fixture verified: {ASSET} sha256={digest}")


if __name__ == "__main__":
    main()

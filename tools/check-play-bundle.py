#!/usr/bin/env python3
"""Reject direct-download runtime components while permitting native QR scanning."""

import re
import sys
import zipfile


# The Play native-pairing scanner bundles these exact Google ML Kit barcode
# resources. Other ML Kit assets remain forbidden, including text recognition.
BARCODE_RESOURCES = frozenset({
    "base/assets/mlkit_barcode_models/barcode_ssd_mobilenet_v1_dmp25_quant.tflite",
    "base/assets/mlkit_barcode_models/oned_auto_regressor_mobile.tflite",
    "base/assets/mlkit_barcode_models/oned_feature_extractor_mobile.tflite",
    "base/root/play-services-mlkit-barcode-scanning.properties",
})
FORBIDDEN = re.compile(r"rootfs|proot|mikarun|mlkit|packages\.json", re.IGNORECASE)


def check_bundle(path):
    with zipfile.ZipFile(path) as bundle:
        return [name for name in bundle.namelist()
                if FORBIDDEN.search(name) and name not in BARCODE_RESOURCES]


def main():
    if len(sys.argv) != 2:
        raise SystemExit("Usage: check-play-bundle.py BUNDLE.aab")
    try:
        forbidden = check_bundle(sys.argv[1])
    except (OSError, zipfile.BadZipFile) as error:
        raise SystemExit(f"Cannot inspect Play bundle: {error}") from error
    if forbidden:
        print("Bundle contains a forbidden direct-download runtime component:", file=sys.stderr)
        for name in forbidden:
            print(f"  {name}", file=sys.stderr)
        raise SystemExit(1)


if __name__ == "__main__":
    main()

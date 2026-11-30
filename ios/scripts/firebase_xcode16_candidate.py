#!/usr/bin/env python3
"""Read-only preflight for a proposed Xcode 16.4 simulator graph; never builds or resolves packages."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
from urllib.parse import urlsplit

FIREBASE_REVISION = "52548902007e7beda99fcdca31f62eccc4befe38"
FIREBASE_LOCATION = "https://github.com/firebase/firebase-ios-sdk.git"
LOCK = "Xcode16Firebase-Package.resolved"
SPEC = "project-xcode16-validation.yml"


def inspect_candidate(root, xcode_version, sdk):
    """Check necessary conditions only; a passing result is not graph review or build validation."""
    if not re.fullmatch(r"Xcode 16\.4(?:\.0)?(?:\nBuild version [A-Za-z0-9]+)?\s*", xcode_version):
        raise ValueError("candidate requires the actual Xcode 16.4 toolchain")
    if sdk != "iphonesimulator":
        raise ValueError("candidate is only for explicit simulator validation")
    root = Path(root)
    spec, lock = root / SPEC, root / "Configuration" / LOCK
    if not spec.is_file() or not lock.is_file():
        raise ValueError("candidate spec or Xcode 16.4-generated lock is missing")
    if lock.stat().st_size > 1024 * 1024:
        raise ValueError("lock exceeds size limit")
    raw = lock.read_bytes()
    if len(raw) > 1024 * 1024:
        raise ValueError("lock exceeds size limit")
    try:
        graph = json.loads(raw)
    except (ValueError, UnicodeDecodeError) as error:
        raise ValueError("invalid lock JSON") from error
    if not isinstance(graph, dict) or graph.get("version") not in (2, 3) or not isinstance(graph.get("pins"), list):
        raise ValueError("unsupported lock structure")
    seen = set()
    firebase = None
    for pin in graph["pins"]:
        if not isinstance(pin, dict) or not isinstance(pin.get("identity"), str) or not pin["identity"]:
            raise ValueError("invalid pin identity")
        identity = pin["identity"]
        if identity in seen:
            raise ValueError("duplicate pin identity")
        seen.add(identity)
        location, state = pin.get("location"), pin.get("state")
        if not isinstance(location, str) or not isinstance(state, dict):
            raise ValueError("invalid pin")
        parts = urlsplit(location)
        if (pin.get("kind") != "remoteSourceControl" or parts.scheme != "https" or not parts.hostname
                or parts.username is not None or parts.password is not None or parts.query or parts.fragment
                or not isinstance(state.get("revision"), str)
                or not re.fullmatch(r"[0-9a-f]{40}", state["revision"])):
            raise ValueError("pin must use an HTTPS source and fixed revision")
        if identity == "firebase-ios-sdk":
            firebase = pin
    if (firebase is None or firebase["location"] != FIREBASE_LOCATION
            or firebase["state"].get("version") != "12.11.0"
            or firebase["state"].get("revision") != FIREBASE_REVISION):
        raise ValueError("Firebase pin does not match the candidate tag and revision")
    return {"spec": str(spec), "lock": str(lock), "sha256": hashlib.sha256(raw).hexdigest(),
            "firebase": "12.11.0", "sdk": sdk, "status": "unverified-candidate"}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sdk", required=True, choices=["iphonesimulator"])
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    try:
        version = subprocess.check_output(["xcodebuild", "-version"], text=True, timeout=30)
        result = inspect_candidate(root, version, args.sdk)
    except (OSError, subprocess.SubprocessError, ValueError) as error:
        parser.exit(1, f"candidate unavailable: {error}\n")
    print(json.dumps(result, sort_keys=True))


if __name__ == "__main__":
    main()

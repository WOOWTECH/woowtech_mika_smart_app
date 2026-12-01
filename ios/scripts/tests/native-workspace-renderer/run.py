#!/usr/bin/env python3
"""Run the fixed renderer against the repository's Swift workspace policy.

Use the team's build queue. This compiles Swift and requires Node; it does not
use Xcode, a simulator, WebKit, or a network service. Hello, profile, session
projection and the raw-session bypass guard are synthetic harness behavior.
The real product broker and its projection remain outside this check.
"""
import argparse
import hashlib
import pathlib
import subprocess
import tempfile

here = pathlib.Path(__file__).resolve().parent
repo = here.parents[3]
parser = argparse.ArgumentParser()
parser.add_argument('--revision', choices=('review-1', 'files-2', 'files-3', 'all'), default='all')
options = parser.parse_args()
expected = {
    'ios/Tests/Fixtures/native-workspace-renderer-review-1.mjs': 'd2d45f1b0572ccc989a6153ae2439696daf254bf9348ed357c46a41f190825d4',
    'ios/Tests/Fixtures/native-workspace-renderer-files-2.mjs': '1f9243e56fc3f7713050efcab027a618bd33002cc53dc6326b00787eac296b93',
    'ios/Tests/Fixtures/native-workspace-renderer-files-3.mjs': 'f90bce11241162e18b22b10a0b80a6d55befcb77b162dd300ed0197f3698a81e',
    'ios/Sources/AssistantPersistence/NativeWorkspaceRoutePolicy.swift': 'd7c1d310a42638e0703c2cff6b3dc73220ddd3ec0eb012fbcb554efa0598dcd0',
    'ios/Sources/AssistantPersistence/BotServiceModels.swift': 'a28e8313da9f0242744afca0d35c63c2601836e89d9d08d6d5e71cf94cbfe772',
}
# Require each checked file to match both the reviewed hash and this checkout's
# committed source. This catches dirty files and makes the fixture reproducible.
for name, digest in expected.items():
    path = repo / name
    actual = path.read_bytes()
    if hashlib.sha256(actual).hexdigest() != digest:
        raise SystemExit('Pinned input hash mismatch: ' + name)
    tracked = subprocess.run(['git', '-C', str(repo), 'show', 'HEAD:' + name], check=True,
                             stdout=subprocess.PIPE, timeout=15).stdout
    if actual != tracked:
        raise SystemExit('Input differs from Git HEAD: ' + name)
print('Pinned renderer and repository Swift sources match Git HEAD', flush=True)
with tempfile.TemporaryDirectory(prefix='native-workspace-renderer-') as tmp:
    binary = pathlib.Path(tmp) / 'policy-probe'
    subprocess.run(['swiftc', '-swift-version', '5', '-warnings-as-errors', '-parse-as-library',
                    str(repo / 'ios/Sources/AssistantPersistence/BotServiceModels.swift'),
                    str(repo / 'ios/Sources/AssistantPersistence/NativeWorkspaceRoutePolicy.swift'),
                    str(here / 'policy-probe.swift'), '-o', str(binary)], check=True, timeout=120)
    # Separate processes keep observations and seven-case results independent.
    for revision in (('review-1', 'files-2', 'files-3') if options.revision == 'all' else (options.revision,)):
        subprocess.run(['node', str(here / 'interoperability.mjs'), str(binary), revision],
                       check=True, timeout=30)

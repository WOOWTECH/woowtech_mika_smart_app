#!/usr/bin/env python3
"""Check the public candidate contract and vectors are exact, test-APK-only assets."""
import hashlib
from pathlib import Path
import sys
import zipfile

expected = {
    'assets/woowbot/joint-release/joint-vectors.json': (75940, '4441bf2f3a3b3fd34da993cba52860a3fb274cef280264de04ed73eeddf2ad22'),
    'assets/woowbot/joint-release/joint-contract.json': (7771, '4a868ac84563427ced65d4821d498255361502b25807fcab82166728cf545856'),
    'assets/woowbot/joint-release/revision2-signed-fixture.json': (194259, 'c9b730f81703357d8ea355cd27164cc8882d08ee0b289a79fa06b80fbb4d5b39'),
    'assets/ha-revision2/workspace-test-input.tar.gz.bin': (7983230, '5c56c1afebe00cac749f8a9933091195bb476c95f2c5ea107ebb24697d6f219c'),
}
assert len(sys.argv) == 3, 'usage: check-test-apk.py APP.apk ANDROID_TEST.apk'
with zipfile.ZipFile(Path(sys.argv[1])) as app, zipfile.ZipFile(Path(sys.argv[2])) as test:
    for name, (size, digest) in expected.items():
        assert name not in app.namelist(), f'{name} must not be in the app APK'
        assert test.namelist().count(name) == 1, f'{name} missing or duplicated'
        data = test.read(name)
        assert len(data) == size and hashlib.sha256(data).hexdigest() == digest, f'{name} changed'
    for name in ('assets/woowbot/joint-tls/ca.der', 'assets/woowbot/joint-tls/server.p12'):
        assert name not in app.namelist(), f'{name} must not be in the app APK'
        assert test.namelist().count(name) == 1 and 1 <= len(test.read(name)) <= 16384, f'{name} missing, duplicated or too large'
print('Joint fixtures and fresh synthetic TLS identity are test-APK-only assets')

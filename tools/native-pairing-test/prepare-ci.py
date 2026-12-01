#!/usr/bin/env python3
"""Stage pinned public dependencies for synthetic Direct pairing/entry tests in CI."""
import os
from pathlib import Path
import sys
import tempfile
import subprocess

workspace = Path(__file__).resolve().parents[1] / 'native-workspace-test'
sys.path.insert(0, str(workspace))
from dependencies import filename, verify

EXTRA = [
    dict(group='org.jetbrains.kotlin', artifact='kotlin-serialization-compiler-plugin-embeddable',
         version='2.1.20', size=556989,
         sha256='e696506710d2c48d017cc89ccc1ea49101799577092b7021feada95ff62fd57f'),
    dict(group='com.google.crypto.tink', artifact='tink-android', version='1.24.0', size=3508938,
         sha256='86ff5d879d4ac5e827ae3974c90fce1a25e7c2698538af833ed824efbfe4c06e'),
]

if os.environ.get('CI') != 'true' or os.environ.get('GITHUB_ACTIONS') != 'true':
    raise SystemExit('Dependency download is restricted to GitHub Actions CI')
runner_temp = Path(os.environ['RUNNER_TEMP']).resolve(strict=True)
destination = Path(os.environ['WORKSPACE_TEST_JARS'])
if destination.is_symlink() or destination.resolve(strict=True) != runner_temp / 'native-workspace-test-jars':
    raise SystemExit('Unexpected candidate dependency directory')
with tempfile.TemporaryDirectory(prefix='direct-pairing-stage-', dir=runner_temp) as stage:
    for dep in EXTRA:
        target = destination / filename(dep)
        if target.exists() or target.is_symlink():
            raise SystemExit('Unexpected existing extra dependency')
        staged = Path(stage) / filename(dep)
        path = '/'.join((dep['group'].replace('.', '/'), dep['artifact'], dep['version'], filename(dep)))
        url = 'https://repo.maven.apache.org/maven2/' + path
        subprocess.run(['curl', '-q', '--fail', '--silent', '--show-error',
                        '--proto', '=https', '--proto-redir', '=https',
                        '--connect-timeout', '20', '--max-time', '120',
                        '--retry', '3', '--retry-max-time', '180',
                        '--max-filesize', str(dep['size']), '--output', str(staged), url], check=True)
        if not verify(staged, dep):
            raise SystemExit('Extra dependency integrity check failed')
        os.replace(staged, target)
        print('Verified ' + filename(dep), flush=True)
with Path(os.environ['GITHUB_ENV']).open('a', encoding='utf-8') as env:
    env.write('TINK_JAR=' + str(destination / filename(EXTRA[1])) + '\n')

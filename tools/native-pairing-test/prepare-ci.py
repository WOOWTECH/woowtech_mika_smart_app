#!/usr/bin/env python3
"""Stage pinned public dependencies for synthetic Direct pairing/entry tests in CI."""
import os
from pathlib import Path
import sys
import tempfile
import subprocess
import shutil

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

def main():
    if os.environ.get('CI') != 'true' or os.environ.get('GITHUB_ACTIONS') != 'true':
        raise SystemExit('Dependency download is restricted to GitHub Actions CI')
    runner_temp = Path(os.environ['RUNNER_TEMP']).resolve(strict=True)
    destination = Path(os.environ['WORKSPACE_TEST_JARS'])
    if (destination.is_symlink() or not destination.is_dir() or
            destination.resolve(strict=True) != runner_temp / 'native-workspace-test-jars'):
        raise SystemExit('Unexpected candidate dependency directory')
    cache = runner_temp / 'direct-pairing-public-cache'
    names = {filename(dep) for dep in EXTRA}
    if len(names) != len(EXTRA):
        raise SystemExit('Duplicate extra dependency filename')
    for dep in EXTRA:
        target = destination / filename(dep)
        if target.exists() or target.is_symlink():
            raise SystemExit('Unexpected existing extra dependency')
    restored = cache.exists() or cache.is_symlink()
    if os.environ.get('PAIRING_PUBLIC_CACHE_HIT') == 'true' and not restored:
        raise SystemExit('Exact pairing dependency cache hit has no restored directory')
    if restored:
        if cache.is_symlink() or not cache.is_dir() or {p.name for p in cache.iterdir()} != names:
            raise SystemExit('Unexpected pairing dependency cache contents')
        for dep in EXTRA:
            entry = cache / filename(dep)
            if entry.is_symlink() or not entry.is_file() or not verify(entry, dep):
                raise SystemExit('Pairing dependency cache integrity check failed')
    with tempfile.TemporaryDirectory(prefix='direct-pairing-stage-', dir=runner_temp) as stage:
        stage = Path(stage)
        for dep in EXTRA:
            staged = stage / filename(dep)
            if restored:
                shutil.copyfile(cache / filename(dep), staged)
            else:
                path = '/'.join((dep['group'].replace('.', '/'), dep['artifact'], dep['version'], filename(dep)))
                url = 'https://repo.maven.apache.org/maven2/' + path
                subprocess.run(['curl', '-q', '--fail', '--silent', '--show-error',
                                '--proto', '=https', '--proto-redir', '=https',
                                '--connect-timeout', '20', '--max-time', '120',
                                '--retry', '3', '--retry-max-time', '180',
                                '--max-filesize', str(dep['size']), '--output', str(staged), url], check=True)
            if not verify(staged, dep):
                raise SystemExit('Extra dependency integrity check failed')
            print('Verified ' + filename(dep), flush=True)
        if not restored:
            # Only these two public pins enter the cache, never the compiler or
            # the workspace classpath, which contains other dependencies.
            with tempfile.TemporaryDirectory(prefix='direct-pairing-cache-stage-', dir=runner_temp) as cache_stage:
                cache_stage = Path(cache_stage)
                for dep in EXTRA:
                    staged = cache_stage / filename(dep)
                    shutil.copyfile(stage / filename(dep), staged)
                    if not verify(staged, dep):
                        raise SystemExit('Pairing cache publication integrity check failed')
                os.rename(cache_stage, cache)
        # Verify the full set before adding either file to the existing classpath.
        for dep in EXTRA:
            os.replace(stage / filename(dep), destination / filename(dep))
    with Path(os.environ['GITHUB_ENV']).open('a', encoding='utf-8') as env:
        env.write('TINK_JAR=' + str(destination / filename(EXTRA[1])) + '\n')


if __name__ == '__main__':
    main()

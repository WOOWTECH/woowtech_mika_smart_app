#!/usr/bin/env python3
"""Stage only pinned candidate-test JARs, verifying every byte before use."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

from dependencies import DEPENDENCIES, filename, verify

MAVEN_SOURCES = (
    'https://repo.maven.apache.org/maven2/',
    'https://maven-central.storage-download.googleapis.com/maven2/',
)


def download(dep, target):
    path = '/'.join((dep['group'].replace('.', '/'), dep['artifact'], dep['version'], filename(dep)))
    for source in MAVEN_SOURCES:
        # A failed transfer can leave partial bytes; never carry them to another source.
        target.unlink(missing_ok=True)
        try:
            subprocess.run(['curl', '-q', '--fail', '--silent', '--show-error',
                            '--proto', '=https', '--proto-redir', '=https',
                            '--connect-timeout', '10', '--max-time', '30',
                            '--retry', '2', '--retry-max-time', '45',
                            '--max-filesize', str(dep['size']), '--output', str(target),
                            source + path], check=True)
        except subprocess.CalledProcessError:
            print(f"Download failed for {filename(dep)} from {source}", flush=True)
            continue
        # A successful transfer with unexpected bytes is an integrity failure,
        # not a reason to trust another source silently.
        if not verify(target, dep):
            raise SystemExit(f'Verification failed for {filename(dep)} from {source}')
        return
    raise SystemExit(f'All dependency sources failed for {filename(dep)}')


def main():
    if os.environ.get('CI') != 'true' or os.environ.get('GITHUB_ACTIONS') != 'true':
        raise SystemExit('Dependency download is restricted to GitHub Actions CI')
    temp = Path(os.environ['RUNNER_TEMP'])
    compiler_repo = Path(os.environ['CI_VERIFIED_COMPILER_REPO'])
    destination = temp / 'native-workspace-test-jars'
    if destination.exists():
        raise SystemExit('Dependency destination already exists')
    with tempfile.TemporaryDirectory(prefix='native-workspace-stage-', dir=temp) as staging:
        stage = Path(staging)
        for dep in DEPENDENCIES:
            name = filename(dep)
            target = stage / name
            if dep['artifact'] == 'kotlin-compiler-embeddable' and dep['group'] == 'org.jetbrains.kotlin':
                source = compiler_repo / dep['group'].replace('.', '/') / dep['artifact'] / dep['version'] / name
                shutil.copyfile(source, target)
            else:
                download(dep, target)
            if not verify(target, dep):
                raise SystemExit(f'Verification failed for {name}')
            print(f"Verified {dep['group']}:{dep['artifact']}:{dep['version']} sha256={dep['sha256']}", flush=True)
        os.rename(stage, destination)
    with Path(os.environ['GITHUB_ENV']).open('a') as env:
        env.write(f'WORKSPACE_TEST_JARS={destination}\n')


if __name__ == '__main__':
    main()

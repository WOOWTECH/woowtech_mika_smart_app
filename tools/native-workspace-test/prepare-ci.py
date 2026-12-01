#!/usr/bin/env python3
"""Stage only pinned candidate-test JARs, verifying every byte before use."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

from dependencies import DEPENDENCIES, filename, verify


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
                path = '/'.join((dep['group'].replace('.', '/'), dep['artifact'], dep['version'], name))
                url = 'https://repo.maven.apache.org/maven2/' + path
                subprocess.run(['curl', '-q', '--fail', '--silent', '--show-error',
                                '--proto', '=https', '--proto-redir', '=https',
                                '--connect-timeout', '20', '--max-time', '120',
                                '--retry', '3', '--retry-max-time', '180',
                                '--max-filesize', str(dep['size']), '--output', str(target), url], check=True)
            if not verify(target, dep):
                raise SystemExit(f'Verification failed for {name}')
            print(f"Verified {dep['group']}:{dep['artifact']}:{dep['version']} sha256={dep['sha256']}", flush=True)
        os.rename(stage, destination)
    with Path(os.environ['GITHUB_ENV']).open('a') as env:
        env.write(f'WORKSPACE_TEST_JARS={destination}\n')


if __name__ == '__main__':
    main()

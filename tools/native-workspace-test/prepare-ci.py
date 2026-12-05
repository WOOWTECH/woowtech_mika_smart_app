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


def is_private_compiler(dep):
    return dep['artifact'] == 'kotlin-compiler-embeddable' and dep['group'] == 'org.jetbrains.kotlin'


def main():
    if os.environ.get('CI') != 'true' or os.environ.get('GITHUB_ACTIONS') != 'true':
        raise SystemExit('Dependency download is restricted to GitHub Actions CI')
    temp = Path(os.environ['RUNNER_TEMP'])
    compiler_repo = Path(os.environ['CI_VERIFIED_COMPILER_REPO'])
    destination = temp / 'native-workspace-test-jars'
    cache = temp / 'native-workspace-public-cache'
    if destination.exists() or destination.is_symlink():
        raise SystemExit('Dependency destination already exists')
    public = [dep for dep in DEPENDENCIES if not is_private_compiler(dep)]
    names = {filename(dep) for dep in public}
    if len({filename(dep) for dep in DEPENDENCIES}) != len(DEPENDENCIES):
        raise SystemExit('Duplicate dependency filename')
    restored = cache.exists() or cache.is_symlink()
    if os.environ.get('CANDIDATE_PUBLIC_CACHE_HIT') == 'true' and not restored:
        raise SystemExit('Exact public dependency cache hit has no restored directory')
    if restored:
        # An exact restored entry is all-or-nothing. Never mask a corrupt or
        # incomplete cache by falling back to Central, or cache the compiler repo.
        if cache.is_symlink() or not cache.is_dir() or {p.name for p in cache.iterdir()} != names:
            raise SystemExit('Unexpected public dependency cache contents')
        for dep in public:
            path = cache / filename(dep)
            if path.is_symlink() or not path.is_file() or not verify(path, dep):
                raise SystemExit(f'Invalid public dependency cache entry: {filename(dep)}')
    with tempfile.TemporaryDirectory(prefix='native-workspace-stage-', dir=temp) as staging:
        stage = Path(staging)
        for dep in DEPENDENCIES:
            name = filename(dep)
            target = stage / name
            if is_private_compiler(dep):
                source = compiler_repo / dep['group'].replace('.', '/') / dep['artifact'] / dep['version'] / name
                shutil.copyfile(source, target)
            elif restored:
                shutil.copyfile(cache / name, target)
            else:
                download(dep, target)
            if not verify(target, dep):
                raise SystemExit(f'Verification failed for {name}')
            print(f"Verified {dep['group']}:{dep['artifact']}:{dep['version']} sha256={dep['sha256']}", flush=True)
        if not restored:
            # Publish only a complete verified public set. Private compiler bytes,
            # credentials and the harness directory (later extended) never enter it.
            with tempfile.TemporaryDirectory(prefix='native-workspace-cache-stage-', dir=temp) as cache_staging:
                staged_cache = Path(cache_staging)
                for dep in public:
                    target = staged_cache / filename(dep)
                    shutil.copyfile(stage / filename(dep), target)
                    if not verify(target, dep):
                        raise SystemExit(f'Cache verification failed for {filename(dep)}')
                os.rename(staged_cache, cache)
        os.rename(stage, destination)
    with Path(os.environ['GITHUB_ENV']).open('a') as env:
        env.write(f'WORKSPACE_TEST_JARS={destination}\n')


if __name__ == '__main__':
    main()

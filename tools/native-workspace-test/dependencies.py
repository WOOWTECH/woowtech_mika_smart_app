"""Pinned, verified classpath for the candidate JVM harness."""
import hashlib
import json
import os
from pathlib import Path

HERE = Path(__file__).resolve().parent
DEPENDENCIES = json.loads((HERE / 'dependencies.json').read_text())


def filename(dep):
    return f"{dep['artifact']}-{dep['version']}.jar"


def verify(path, dep):
    try:
        if path.stat().st_size != dep['size']:
            return False
        digest = hashlib.sha256()
        with path.open('rb') as stream:
            for block in iter(lambda: stream.read(1024 * 1024), b''):
                digest.update(block)
        return digest.hexdigest() == dep['sha256']
    except OSError:
        return False


def resolve(dep):
    explicit = os.environ.get('WORKSPACE_TEST_JARS')
    if explicit:
        paths = [Path(explicit) / filename(dep)]
    else:
        cache = Path(os.environ.get('GRADLE_USER_HOME') or Path.home() / '.gradle') / 'caches/modules-2/files-2.1'
        paths = sorted((cache / dep['group'] / dep['artifact'] / dep['version']).glob(f'*/{filename(dep)}'))
    for path in paths:
        if verify(path, dep):
            return str(path)
    raise SystemExit(f"Missing or invalid SHA-256/size for {dep['group']}:{dep['artifact']}:{dep['version']}; checked {explicit or 'Gradle cache'}")

#!/usr/bin/env python3
"""Read only the nine public coordinates unresolved in run47329436070.

File presence/hash is not repository provenance or a resolved dependency. This
inventory accompanies Gradle's info report; it never deletes/refreshes caches,
changes repositories, exports a cache archive, or supplies dependencies.
"""
import hashlib
import json
import os
from pathlib import Path

COORDINATES = (
    'com.google.guava:listenablefuture:1.0',
    'org.commonmark:commonmark:0.30.1',
    'org.commonmark:commonmark-ext-gfm-tables:0.30.1',
    'org.commonmark:commonmark-ext-gfm-strikethrough:0.30.1',
    'org.jetbrains.kotlin:kotlin-stdlib:2.1.21',
    'org.jetbrains.kotlin:kotlin-stdlib-common:1.9.10',
    'org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.2',
    'org.jetbrains.kotlinx:kotlinx-coroutines-play-services:1.10.2',
    'org.tukaani:xz:1.10',
)


def inspect(cache):
    entries = []
    for coordinate in COORDINATES:
        directory = cache / 'files-2.1' / Path(*coordinate.split(':'))
        files = sorted(p for p in directory.glob('*/*') if p.is_file())
        records = []
        for path in files[:16]:
            digest = hashlib.sha256()
            with path.open('rb') as stream:
                for block in iter(lambda: stream.read(1024 * 1024), b''):
                    digest.update(block)
            records.append({'name': path.name, 'bytes': path.stat().st_size,
                            'sha256': digest.hexdigest()})
        descriptor_pattern = 'metadata-*/descriptors/' + '/'.join(coordinate.split(':')) + '/*/descriptor.bin'
        descriptors = sorted(p for p in cache.glob(descriptor_pattern) if p.is_file())
        entries.append({'coordinate': coordinate, 'files': records,
                        'truncated': len(files) > 16,
                        'descriptorCount': len(descriptors),
                        'descriptors': [{'relativePath': str(p.relative_to(cache)),
                                         'bytes': p.stat().st_size}
                                        for p in descriptors[:16]],
                        'descriptorsTruncated': len(descriptors) > 16})
    return {'schema': 1, 'diagnosticOnly': True, 'coordinates': entries,
            'metadataFormats': sorted(p.name for p in cache.glob('metadata-*') if p.is_dir()),
            'doesNotProveRepositoryProvenanceOrResolution': True}


if __name__ == '__main__':
    gradle_home = Path(os.environ.get('GRADLE_USER_HOME') or Path.home() / '.gradle')
    print(json.dumps(inspect(gradle_home / 'caches/modules-2'), indent=2))

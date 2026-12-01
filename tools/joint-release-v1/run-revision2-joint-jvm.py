#!/usr/bin/env python3
"""Verify the exact Android fixture with Kotlin on JVM; synthetic trust, no WebView."""
import hashlib
import os
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile

root = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(root / 'tools/native-workspace-test'))
from dependencies import DEPENDENCIES, resolve
scratch = Path(os.environ['JOINT_EXTERNAL_TMP']).resolve()
assert scratch.is_dir() and str(scratch).startswith('/Volumes/')
java = os.environ.get('JAVA_BIN', 'java')
tink = Path(os.environ['TINK_JAR'])
assert hashlib.sha256(tink.read_bytes()).hexdigest() == '86ff5d879d4ac5e827ae3974c90fce1a25e7c2698538af833ed824efbfe4c06e'
jars = {d['artifact']: resolve(d) for d in DEPENDENCIES}
compiler = [jars[n] for n in ['kotlin-compiler-embeddable', 'kotlin-stdlib', 'kotlin-script-runtime', 'kotlin-reflect', 'kotlin-daemon-embeddable', 'trove4j', 'kotlinx-coroutines-core-jvm', 'annotations']]
libs = [jars['kotlin-stdlib'], jars['annotations'], str(tink)]
base = root / 'app/src/profileWireTest/java/com/wangzan101/mika/woowbot'
files = [root / 'app/src/main/java/com/wangzan101/mika/woowbot/BotOrigin.kt'] + [base / n for n in ['BotProfileJson.kt', 'BotSignedProfileVerifier.kt', 'BotJointReleaseVerifier.kt', 'BotJointReleaseAcquisition.kt', 'BotRevision2SignedAssets.kt']] + [root / 'tools/joint-release-v1/Revision2JointRunner.kt']
archive = root/'app/src/profileWireTest/assets/ha-revision2/workspace-test-input.tar.gz.bin'
fixture = root/'app/src/profileWireTest/assets/woowbot/joint-release/revision2-signed-fixture.json'
assert hashlib.sha256(archive.read_bytes()).hexdigest() == '5c56c1afebe00cac749f8a9933091195bb476c95f2c5ea107ebb24697d6f219c'
with tempfile.TemporaryDirectory(prefix='revision2-joint-', dir=scratch) as tmp:
    staged = Path(tmp)/'staged'
    staged.mkdir()
    with tarfile.open(archive, 'r:gz') as tar:
        seen = set()
        for entry in tar:
            name = entry.name
            assert entry.isfile() and name not in seen and not name.startswith('/') and all(p not in ('', '.', '..') for p in name.split('/'))
            assert 0 <= entry.size <= 10_000_000
            seen.add(name)
            target = staged / name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(tar.extractfile(entry).read())
    cp = os.pathsep.join
    subprocess.run([java, '-Djava.io.tmpdir='+tmp, '-Xmx512m', '-cp', cp(compiler), 'org.jetbrains.kotlin.cli.jvm.K2JVMCompiler',
                    '-no-stdlib', '-no-reflect', '-jvm-target', '17', '-classpath', cp(libs), '-d', tmp, *map(str, files)], check=True)
    subprocess.run([java, '-Djava.io.tmpdir='+tmp, '-cp', cp([tmp, *libs]),
                    'com.wangzan101.mika.woowbot.Revision2JointRunnerKt', str(fixture), str(staged)], check=True)

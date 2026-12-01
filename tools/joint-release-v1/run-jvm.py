#!/usr/bin/env python3
"""Lightweight offline JVM preflight; all scratch goes to the caller-supplied external directory."""
import hashlib
import os
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(root / 'tools/native-workspace-test'))
from dependencies import DEPENDENCIES, resolve

tink = Path(os.environ['TINK_JAR'])
assert hashlib.sha256(tink.read_bytes()).hexdigest() == '86ff5d879d4ac5e827ae3974c90fce1a25e7c2698538af833ed824efbfe4c06e'
scratch = Path(os.environ['JOINT_EXTERNAL_TMP']).resolve()
assert scratch.is_dir() and str(scratch).startswith('/Volumes/')
jars = {d['artifact']: resolve(d) for d in DEPENDENCIES}
compiler = [jars[n] for n in ['kotlin-compiler-embeddable', 'kotlin-stdlib', 'kotlin-script-runtime', 'kotlin-reflect', 'kotlin-daemon-embeddable', 'trove4j', 'kotlinx-coroutines-core-jvm', 'annotations']]
libs = [jars['kotlin-stdlib'], jars['annotations'], str(tink)]
base = root / 'app/src/profileWireTest/java/com/wangzan101/mika/woowbot'
files = [root / 'app/src/main/java/com/wangzan101/mika/woowbot/BotOrigin.kt'] + [base / n for n in ['BotProfileJson.kt', 'BotSignedProfileVerifier.kt', 'BotJointReleaseVerifier.kt', 'BotJointReleaseFixture.kt', 'BotJointReleaseAcquisition.kt']] + [root / 'tools/joint-release-v1/VectorRunner.kt', root / 'tools/joint-release-v1/AcquisitionRunner.kt']
java = os.environ.get('JAVA_BIN', 'java')
with tempfile.TemporaryDirectory(prefix='joint-jvm-', dir=scratch) as tmp:
    cp = os.pathsep.join
    subprocess.run([java, '-Djava.io.tmpdir='+tmp, '-Xmx512m', '-cp', cp(compiler), 'org.jetbrains.kotlin.cli.jvm.K2JVMCompiler', '-no-stdlib', '-no-reflect', '-jvm-target', '17', '-classpath', cp(libs), '-d', tmp, *map(str, files)], check=True)
    subprocess.run([java, '-Djava.io.tmpdir='+tmp, '-cp', cp([tmp, *libs]), 'com.wangzan101.mika.woowbot.VectorRunnerKt', str(root/'app/src/profileWireTest/assets/woowbot/joint-release/joint-vectors.json')], check=True)

    subprocess.run([java, '-Djava.io.tmpdir='+tmp, '-cp', cp([tmp, *libs]), 'com.wangzan101.mika.woowbot.AcquisitionRunnerKt', str(root/'app/src/profileWireTest/assets/woowbot/joint-release/joint-vectors.json')], check=True)

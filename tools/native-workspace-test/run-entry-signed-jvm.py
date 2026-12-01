#!/usr/bin/env python3
"""Compile the entry with the Android-test-only signed verifier and public fixture; no network."""
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

from dependencies import DEPENDENCIES, resolve

root = Path(__file__).resolve().parents[2]
jars = {dep['artifact']: resolve(dep) for dep in DEPENDENCIES}
plugin = resolve({'group': 'org.jetbrains.kotlin', 'artifact': 'kotlin-serialization-compiler-plugin-embeddable',
                  'version': '2.1.20', 'size': 556989,
                  'sha256': 'e696506710d2c48d017cc89ccc1ea49101799577092b7021feada95ff62fd57f'})
tink = Path(os.environ['TINK_JAR'])
if hashlib.sha256(tink.read_bytes()).hexdigest() != '86ff5d879d4ac5e827ae3974c90fce1a25e7c2698538af833ed824efbfe4c06e':
    raise SystemExit('Synthetic test-only Tink jar digest mismatch')
compiler = [jars[n] for n in ['kotlin-compiler-embeddable', 'kotlin-stdlib', 'kotlin-script-runtime', 'kotlin-reflect',
                              'kotlin-daemon-embeddable', 'trove4j', 'kotlinx-coroutines-core-jvm', 'annotations']]
libs = [jars[n] for n in ['kotlin-stdlib', 'annotations', 'kotlinx-serialization-json-jvm', 'kotlinx-serialization-core-jvm',
                           'okhttp', 'okio-jvm', 'junit', 'hamcrest-core']] + [str(tink)]
java = str(Path(os.environ['JAVA_HOME']) / 'bin/java') if os.environ.get('JAVA_HOME') else shutil.which('java')
if not java:
    raise SystemExit('Java 17+ required')
main = root / 'app/src/main/java/com/wangzan101/mika/woowbot'
android_test = root / 'app/src/profileWireTest/java/com/wangzan101/mika/woowbot'
play = root / 'app/src/woowtech/java/com/wangzan101/mika/woowbot'
harness = root / 'tools/native-workspace-test'
files = [main / (n + '.kt') for n in ['BotOrigin', 'BotNativeIdentityJson', 'BotNativePairing', 'BotPairingIdentity',
                                      'PairingExchangeAudit', 'BotNativeWorkspaceRoutes']]
files += [android_test / 'BotProfileJson.kt', android_test / 'BotSignedProfileVerifier.kt',
          play / 'BotNativeStore.kt', play / 'BotNativeSessionIdentity.kt', play / 'BotNativeWorkspaceEntryCandidate.kt',
          harness / 'SignedWorkspaceEntryCandidateTest.kt']
files += sorted((root / 'tools/native-pairing-test/stubs').glob('*.kt'))
out = tempfile.mkdtemp(prefix='workspace-entry-signed-')
print('Retained synthetic compiler output:', out, flush=True)
common = ['-XX:+PerfDisableSharedMem', '-Djava.io.tmpdir=' + out]
subprocess.run([java, *common, '-Xmx512m', '-cp', os.pathsep.join(compiler), 'org.jetbrains.kotlin.cli.jvm.K2JVMCompiler',
                '-no-stdlib', '-no-reflect', '-jvm-target', '17', '-Xplugin=' + plugin, '-classpath', os.pathsep.join(libs), '-d', out,
                *map(str, files)], check=True)
subprocess.run([java, *common, '-Dworkspace.fixture.root=' + str(root), '-cp', os.pathsep.join([out] + libs),
                'org.junit.runner.JUnitCore', 'com.wangzan101.mika.woowbot.SignedWorkspaceEntryCandidateTest'], check=True)

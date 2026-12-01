#!/usr/bin/env python3
"""Compile changed identity/pairing boundaries against real Android APIs, without Gradle."""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(root / 'tools/native-workspace-test'))
from dependencies import DEPENDENCIES, resolve

jars = {dep['artifact']: resolve(dep) for dep in DEPENDENCIES}
plugin = resolve({'group': 'org.jetbrains.kotlin', 'artifact': 'kotlin-serialization-compiler-plugin-embeddable',
                  'version': '2.1.20', 'size': 556989,
                  'sha256': 'e696506710d2c48d017cc89ccc1ea49101799577092b7021feada95ff62fd57f'})
compiler = [jars[n] for n in ['kotlin-compiler-embeddable', 'kotlin-stdlib', 'kotlin-script-runtime', 'kotlin-reflect',
                               'kotlin-daemon-embeddable', 'trove4j', 'kotlinx-coroutines-core-jvm', 'annotations']]
libs = [jars[n] for n in ['kotlin-stdlib', 'annotations', 'kotlinx-serialization-json-jvm', 'kotlinx-serialization-core-jvm',
                          'okhttp', 'okio-jvm']] + [os.environ['ANDROID_JAR']]
java = str(Path(os.environ['JAVA_HOME']) / 'bin/java') if os.environ.get('JAVA_HOME') else shutil.which('java')
if not java:
    raise SystemExit('Java 17+ is required')
main = root / 'app/src/main/java/com/wangzan101/mika/woowbot'
play = root / 'app/src/woowtech/java/com/wangzan101/mika/woowbot'
other = root / 'app/src/otherbot/java/com/wangzan101/mika/woowbot'
stubs = root / 'tools/native-pairing-test/stubs'
config = (root / 'app/build.gradle.kts').read_text()
assert 'listOf("upstream", "apporo", "apporoplay")' in config and 'src/otherbot/java' in config
for n in ['BotNativeSessionIdentity', 'BotNativeWorkspaceEntryCandidate']:
    assert (play / (n + '.kt')).is_file() and not (main / (n + '.kt')).exists() and not (other / (n + '.kt')).exists()
common = [main / (n + '.kt') for n in ['BotOrigin', 'BotNativePairing', 'PairingExchangeAudit', 'BotNativeIdentityJson', 'BotPairingIdentity']]
common += [stubs / 'cipher.kt', stubs / 'buildconfig.kt']
out = Path(tempfile.mkdtemp(prefix='play-workspace-source-boundary-'))
print('Retained boundary output:', out, flush=True)
for flavor, files in [
    ('upstream', common + [other / 'BotNativeStore.kt']),
    ('woowtech', common + [play / 'BotNativeStore.kt', play / 'BotNativeSessionIdentity.kt',
                           play / 'BotNativeWorkspaceEntryCandidate.kt', main / 'BotNativeWorkspaceRoutes.kt']),
]:
    dest = out / flavor
    subprocess.run([java, '-XX:+PerfDisableSharedMem', '-Djava.io.tmpdir=' + str(out), '-Xmx384m', '-cp', os.pathsep.join(compiler),
                    'org.jetbrains.kotlin.cli.jvm.K2JVMCompiler', '-no-stdlib', '-no-reflect', '-jvm-target', '17', '-Xplugin=' + plugin,
                    '-classpath', os.pathsep.join(libs), '-d', str(dest), *map(str, files)], check=True)
    package = dest / 'com/wangzan101/mika/woowbot'
    assert (package / 'BotNativeConnection.class').is_file()
    assert (package / 'BotNativeWorkspaceEntryCandidate.class').exists() == (flavor == 'woowtech')
    assert (package / 'BotNativeSessionIdentity.class').exists() == (flavor == 'woowtech')
    print(flavor + ' changed-source boundary: PASS', flush=True)

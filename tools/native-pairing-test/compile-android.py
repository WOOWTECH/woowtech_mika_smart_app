#!/usr/bin/env python3
"""Compile candidate against a local Android SDK without Gradle or device execution."""
import os
from pathlib import Path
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
libs = [jars[n] for n in ['kotlin-stdlib', 'annotations', 'kotlinx-serialization-json-jvm', 'kotlinx-serialization-core-jvm', 'okhttp', 'okio-jvm']]
android = Path(os.environ['NATIVE_PAIRING_ANDROID_JAR'])
if not android.is_file():
    raise SystemExit('NATIVE_PAIRING_ANDROID_JAR must name an installed android.jar')
java = str(Path(os.environ['JAVA_HOME']) / 'bin/java')
main = root / 'app/src/main/java/com/wangzan101/mika/woowbot'
files = [main / (n + '.kt') for n in ['BotOrigin', 'BotNativeStore', 'BotNativeStoreFailure', 'BotNativePairing', 'BotNativeIdentityJson',
                                       'BotPairingIdentity', 'PairingExchangeAudit', 'BotNativeSessionIdentity', 'BotNativeRecoveryAuthenticator']]
files += [root / 'app/src/main/java/com/wangzan101/mika/settings/KeyCipher.kt', root / 'tools/native-pairing-test/stubs/buildconfig.kt']
with tempfile.TemporaryDirectory(prefix='native-pair-android-compile-') as out:
    subprocess.run([java, f'-Djava.io.tmpdir={out}', '-Xmx384m', '-cp', os.pathsep.join(compiler), 'org.jetbrains.kotlin.cli.jvm.K2JVMCompiler',
                    '-no-jdk', '-no-stdlib', '-no-reflect', '-jvm-target', '17', '-Xplugin=' + plugin,
                    '-classpath', os.pathsep.join([str(android)] + libs), '-d', out, *map(str, files)], check=True)
print('Android SDK compilation passed (no device execution)')

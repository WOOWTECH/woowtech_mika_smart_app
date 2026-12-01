#!/usr/bin/env python3
"""Compile real KeyCipher.kt against an in-memory synthetic JCA provider; no Android device."""
import os
from pathlib import Path
import re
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
libs = [jars[n] for n in ['kotlin-stdlib', 'annotations', 'junit', 'hamcrest-core',
                           'kotlinx-serialization-json-jvm', 'kotlinx-serialization-core-jvm',
                           'okhttp', 'okio-jvm', 'kotlinx-coroutines-core-jvm']]
java = Path(os.environ['JAVA_HOME']) / 'bin/java'
javac = Path(os.environ['JAVA_HOME']) / 'bin/javac'
fixture = root / 'tools/native-pairing-test/keystore-synthetic'
main = root / 'app/src/main/java/com/wangzan101/mika/woowbot'
stubs = root / 'tools/native-pairing-test/stubs'
sources = [root / 'app/src/main/java/com/wangzan101/mika/settings/KeyCipher.kt',
           root / 'app/src/woowtech/java/com/wangzan101/mika/woowbot/BotNativeStore.kt',
           *[main / (name + '.kt') for name in ['BotOrigin', 'BotNativePairing', 'PairingExchangeAudit']],
           *[path for path in sorted(stubs.glob('*.kt')) if path.name != 'cipher.kt'],
           fixture / 'KeyCipherProviderTest.kt', fixture / 'PlayStoreProviderTest.kt']

def run(command, label):
    result = subprocess.run(list(map(str, command)), stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    output = result.stdout + '\n' + result.stderr
    if result.returncode:
        print(label + ' failed', file=sys.stderr)
        for path, line in re.findall(r'([^\s:]+\.(?:kt|java)):(\d+)(?::\d+)?:', output):
            print(f'{Path(path).name}:{line}', file=sys.stderr)
        for name in re.findall(r'^\d+\) ([\w.$()]+)', output, re.MULTILINE):
            print(name, file=sys.stderr)
        raise SystemExit(result.returncode)
    count = re.search(r'OK \((\d+) tests?\)', output)
    print(label + ' passed' + (f' ({count.group(1)} tests)' if count else ''))

with tempfile.TemporaryDirectory(prefix='native-keycipher-jvm-') as out:
    run([javac, '-d', out, *sorted(fixture.rglob('*.java'))], 'Synthetic provider compilation')
    run([java, f'-Djava.io.tmpdir={out}', '-Xmx384m', '-cp', os.pathsep.join(compiler),
         'org.jetbrains.kotlin.cli.jvm.K2JVMCompiler', '-no-stdlib', '-no-reflect', '-jvm-target', '17',
         '-Xplugin=' + plugin, '-classpath', os.pathsep.join([out] + libs), '-d', out, *sources],
        'Actual Play store and KeyCipher compilation')
    run([java, f'-Djava.io.tmpdir={out}', '-cp', os.pathsep.join([out] + libs),
         'org.junit.runner.JUnitCore', 'com.wangzan101.mika.settings.KeyCipherProviderTest',
         'com.wangzan101.mika.woowbot.PlayStoreProviderTest'], 'Synthetic provider tests')

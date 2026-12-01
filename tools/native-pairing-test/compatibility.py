#!/usr/bin/env python3
"""Compile old/current stores separately; never emit fixture or subprocess output."""
import os
import hashlib
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(root / 'tools/native-workspace-test'))
from dependencies import DEPENDENCIES, resolve

jars = {d['artifact']: resolve(d) for d in DEPENDENCIES}
plugin = resolve({'group':'org.jetbrains.kotlin', 'artifact':'kotlin-serialization-compiler-plugin-embeddable',
                  'version':'2.1.20', 'size':556989,
                  'sha256':'e696506710d2c48d017cc89ccc1ea49101799577092b7021feada95ff62fd57f'})
compiler = [jars[n] for n in ['kotlin-compiler-embeddable','kotlin-stdlib','kotlin-script-runtime','kotlin-reflect',
                              'kotlin-daemon-embeddable','trove4j','kotlinx-coroutines-core-jvm','annotations']]
libs = [jars[n] for n in ['kotlin-stdlib','annotations','kotlinx-serialization-json-jvm','kotlinx-serialization-core-jvm',
                          'okhttp','okio-jvm','junit','hamcrest-core']]
java = str(Path(os.environ['JAVA_HOME']) / 'bin/java')
main = root / 'app/src/main/java/com/wangzan101/mika/woowbot'
harness = root / 'tools/native-pairing-test'
sources = [main / (n + '.kt') for n in ['BotOrigin','BotNativeIdentityJson','BotPairingIdentity','BotNativePairing','PairingExchangeAudit']]
sources += [harness / 'stubs' / (n + '.kt') for n in ['android','atomic','cipher','clock','system','buildconfig']]
sources += [harness / 'CompatibilityFixture.kt']

def run(cmd, label, env=None):
    p = subprocess.run(cmd, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if p.returncode:
        print(label + ' failed', file=sys.stderr)
        raise SystemExit(p.returncode)
    print(label + ' passed')

with tempfile.TemporaryDirectory(prefix='native-compat-') as tmp:
    base = Path(tmp)
    old_file = base / 'OldNativeStore.kt'
    old_bytes = subprocess.run(['git','show','beb55c12dc9abd93e7b74705081521dfd35a263f:app/src/woowtech/java/com/wangzan101/mika/woowbot/BotNativeStore.kt'],
                               cwd=root, check=True, stdout=subprocess.PIPE).stdout
    if hashlib.sha256(old_bytes).hexdigest() != '1f35e63b414231049f1c24882c9257ca5ca95a26798cb9e7ba4e41983e208b9e':
        raise SystemExit('Unexpected Play baseline source')
    old_file.write_bytes(old_bytes)
    new_file = Path(os.environ.get('NATIVE_COMPAT_SOURCE', str(root / 'app/src/woowtech/java/com/wangzan101/mika/woowbot/BotNativeStore.kt')))
    for name, store_source in [('old',old_file),('new',new_file)]:
        target = base / name
        target.mkdir()
        run([java, f'-Djava.io.tmpdir={base}', '-Xmx384m', '-cp', os.pathsep.join(compiler),
             'org.jetbrains.kotlin.cli.jvm.K2JVMCompiler', '-no-stdlib','-no-reflect','-jvm-target','17',
             '-Xplugin=' + plugin, '-classpath',os.pathsep.join(libs), '-d',str(target),
             *map(str,sources+[store_source])], name + ' compilation')
    phases = ([('old','full-init','full'), ('new','compact-create','full'), ('old','old-reject-compact','full')]
              if os.environ.get('NATIVE_COMPAT_NEGATIVE') else
              [('old','old-init','ordinary'), ('new','new-update','ordinary'),
               ('old','old-read','ordinary'), ('new','new-stage-duplicate','ordinary'),
               ('old','old-read-unconfirmed','ordinary'), ('new','new-read-blocked','ordinary'),
               ('new','new-archive-duplicate','ordinary'),
               ('old','old-read-archived','ordinary'), ('old','full-init','full'),
               ('new','full-update','full'), ('old','full-read','full')])
    for name, phase, directory in phases:
        data = base / directory
        data.mkdir(exist_ok=True)
        env = dict(os.environ, NATIVE_COMPAT_DIR=str(data), NATIVE_COMPAT_PHASE=phase)
        run([java, f'-Djava.io.tmpdir={base}', '-cp',os.pathsep.join([str(base / name)]+libs),
             'org.junit.runner.JUnitCore','com.wangzan101.mika.woowbot.CompatibilityFixture'], phase, env)

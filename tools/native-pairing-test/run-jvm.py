#!/usr/bin/env python3
"""Compile actual pairing/store code with isolated JVM stand-ins; no Gradle or network."""
import os
import re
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
                           'okhttp', 'mockwebserver', 'okio-jvm', 'junit', 'hamcrest-core', 'kotlinx-coroutines-core-jvm']]
java = str(Path(os.environ['JAVA_HOME']) / 'bin/java') if os.environ.get('JAVA_HOME') else shutil.which('java')
if not java:
    raise SystemExit('Java 17+ is required')
main = root / 'app/src/main/java/com/wangzan101/mika/woowbot'
harness = root / 'tools/native-pairing-test'
play = root / 'app/src/woowtech/java/com/wangzan101/mika/woowbot'
files = [main / (n + '.kt') for n in ['BotOrigin', 'BotNativePairing', 'PairingExchangeAudit', 'BotNativeIdentityJson',
                                      'BotPairingIdentity', 'BotNativeWorkspaceRoutes', 'BotNativeWorkspaceStartupCandidate']]
files += [play / 'BotNativeStore.kt', play / 'BotNativeSessionIdentity.kt', play / 'BotNativeWorkspaceEntryCandidate.kt',
          harness / 'PlayExistingBehaviorTest.kt', harness / 'PlayWorkspaceIdentityTest.kt',
          root / 'tools/native-workspace-test/NativeSessionIdentityTest.kt', root / 'tools/native-workspace-test/WorkspaceEntryCandidateTest.kt']
files += [p for p in sorted((harness / 'stubs').glob('*.kt')) if p.name != 'push.kt'] + sorted((harness / 'stubs-auth').glob('*.kt'))
if not os.environ.get('NATIVE_PLAY_BASELINE'):
    files += [play / 'BotNativeRecoveryAuthenticator.kt', play / 'BotNativeStoreFailure.kt', harness / 'PairingSafetyRegressionTest.kt', harness / 'ReviewStorageTest.kt', harness / 'ReviewProcessTest.kt', harness / 'CrashStoreTest.kt', harness / 'RecoveryWorkflowTest.kt', harness / 'RecoveryAuthenticationTest.kt', harness / 'RecoveryBlockersTest.kt', harness / 'PublicationRegressionTest.kt', harness / 'KeyLossRegressionTest.kt', harness / 'BackupSupportRegressionTest.kt']
if os.environ.get('NATIVE_RECOVERY_CRYPTO'):
    files[files.index(harness / 'stubs/cipher.kt')] = harness / 'stubs-crypto/cipher.kt'
    files += [harness / 'RecoveryCipherIntegrityTest.kt']
if os.environ.get('NATIVE_PLAY_BASELINE'):
    junit_classes = ['com.wangzan101.mika.woowbot.PlayExistingBehaviorTest']
elif os.environ.get('NATIVE_BACKUP_SUPPORT_ONLY'):
    junit_classes = ['com.wangzan101.mika.woowbot.BackupSupportRegressionTest']
elif os.environ.get('NATIVE_KEY_ONLY'):
    junit_classes = ['com.wangzan101.mika.woowbot.KeyLossRegressionTest']
elif os.environ.get('NATIVE_RECOVERY_CRYPTO'):
    junit_classes = ['com.wangzan101.mika.woowbot.RecoveryCipherIntegrityTest']
elif os.environ.get('NATIVE_BLOCKERS_ONLY'):
    junit_classes = ['com.wangzan101.mika.woowbot.RecoveryBlockersTest']
elif os.environ.get('NATIVE_PUBLICATION_ONLY'):
    junit_classes = ['com.wangzan101.mika.woowbot.PublicationRegressionTest']
else:
    junit_classes = ['com.wangzan101.mika.woowbot.' + name for name in [
        'PlayExistingBehaviorTest', 'PlayWorkspaceIdentityTest', 'NativeSessionIdentityTest', 'WorkspaceEntryCandidateTest', 'PairingSafetyRegressionTest', 'ReviewStorageTest',
        'ReviewProcessTest', 'CrashStoreTest', 'RecoveryWorkflowTest', 'RecoveryAuthenticationTest', 'RecoveryBlockersTest', 'PublicationRegressionTest', 'KeyLossRegressionTest', 'BackupSupportRegressionTest']]
def run_sanitized(command, label):
    # Do not display or log fixture credentials even on assertion/compiler failures.
    result = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    output = result.stdout + '\n' + result.stderr
    if result.returncode:
        failures = re.findall(r'^\d+\) ([\w.$()]+)', output, re.MULTILINE)
        print(f'{label} failed' + (': ' + ', '.join(failures) if failures else ''), file=sys.stderr)
        locations = re.findall(r'^([^:\n]+\.kt):(\d+):(\d+): error:', output, re.MULTILINE)
        for path, line, column in locations:
            print(f'{Path(path).name}:{line}:{column}', file=sys.stderr)
        for line in output.splitlines():
            if re.match(r'^\s+at com\.wangzan101\.mika\.woowbot\.[\w.$]+\([^:]+:\d+\)$', line):
                print(line, file=sys.stderr)
        raise SystemExit(result.returncode)
    count = re.search(r'OK \((\d+) tests?\)', output)
    print(f'{label} passed' + (f' ({count.group(1)} tests)' if count else ''))

with tempfile.TemporaryDirectory(prefix='native-pair-jvm-') as out:
    java_tmp = f'-Djava.io.tmpdir={out}'
    run_sanitized([java, java_tmp, '-Xmx384m', '-cp', os.pathsep.join(compiler), 'org.jetbrains.kotlin.cli.jvm.K2JVMCompiler',
                    '-no-stdlib', '-no-reflect', '-jvm-target', '17', '-Xplugin=' + plugin,
                    '-classpath', os.pathsep.join(libs), '-d', out, *map(str, files)], 'Fixture compilation')
    run_sanitized([java, java_tmp, '-cp', os.pathsep.join([out] + libs),
                    'org.junit.runner.JUnitCore', *junit_classes], 'Fixture tests')

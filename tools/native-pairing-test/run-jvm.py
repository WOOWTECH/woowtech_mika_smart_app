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
files = [main / (n + '.kt') for n in ['BotOrigin', 'BotNativeStore', 'BotNativeStoreFailure', 'BotNativePairing', 'BotNativeIdentityJson',
                                        'BotPairingIdentity', 'PairingExchangeAudit', 'BotNativeApi', 'BotLiveReply', 'BotNativeSessionIdentity']]
core = root / 'core/src/main/kotlin/com/wangzan101/mika/core/woowbot/push'
files += [core / (n + '.kt') for n in ['BotPushContract', 'BotPushHttp', 'BotNativePushHttp', 'BotPushLifecycle', 'BotPushPreview']]
files += [root / 'app/src/test/java/com/wangzan101/mika/woowbot/BotNativePairingTest.kt', main / 'push/BotNativePushConnections.kt', root / 'app/src/test/java/com/wangzan101/mika/woowbot/push/BotNativePushConnectionsTest.kt']
files += sorted((harness / 'stubs').glob('*.kt')) + sorted((harness / 'stubs-auth').glob('*.kt'))
files += [main / 'BotNativeRecoveryAuthenticator.kt', harness / 'NativePairingStoreTest.kt', harness / 'PairingSafetyRegressionTest.kt', harness / 'ReviewStorageTest.kt', harness / 'ReviewProcessTest.kt', harness / 'BaselineReviewTest.kt', harness / 'CrashStoreTest.kt', harness / 'RecoveryWorkflowTest.kt', harness / 'RecoveryAuthenticationTest.kt']
if not os.environ.get('NATIVE_RECOVERY_CRYPTO') and not os.environ.get('NATIVE_PROCESS_ONLY'):
    files += [harness / 'StoreRiskRegressionTest.kt']
if os.environ.get('NATIVE_RECOVERY_CRYPTO'):
    files[files.index(harness / 'stubs/cipher.kt')] = harness / 'stubs-crypto/cipher.kt'
    files += [harness / 'RecoveryCipherIntegrityTest.kt']
if os.environ.get('NATIVE_STORE_SOURCE'):
    files[files.index(main / 'BotNativeStore.kt')] = Path(os.environ['NATIVE_STORE_SOURCE'])
if os.environ.get('NATIVE_PROCESS_ONLY'):
    files = [p for p in files if p.name not in {'NativePairingStoreTest.kt', 'PairingSafetyRegressionTest.kt', 'ReviewStorageTest.kt', 'CrashStoreTest.kt', 'RecoveryWorkflowTest.kt', 'RecoveryAuthenticationTest.kt', 'BotNativeStoreFailure.kt'}]
    junit_classes = ['com.wangzan101.mika.woowbot.ReviewProcessTest']
    if os.environ.get('NATIVE_BASELINE_NEW'):
        junit_classes = ['com.wangzan101.mika.woowbot.BaselineReviewTest']
else:
    junit_classes = ['com.wangzan101.mika.woowbot.NativePairingStoreTest', 'com.wangzan101.mika.woowbot.PairingSafetyRegressionTest',
                     'com.wangzan101.mika.woowbot.ReviewStorageTest', 'com.wangzan101.mika.woowbot.ReviewProcessTest', 'com.wangzan101.mika.woowbot.CrashStoreTest', 'com.wangzan101.mika.woowbot.RecoveryWorkflowTest', 'com.wangzan101.mika.woowbot.RecoveryAuthenticationTest',
                     'com.wangzan101.mika.woowbot.push.BotNativePushConnectionsTest', 'com.wangzan101.mika.woowbot.BotNativePairingTest']
    if not os.environ.get('NATIVE_RECOVERY_CRYPTO'):
        junit_classes.append('com.wangzan101.mika.woowbot.StoreRiskRegressionTest')
    if os.environ.get('NATIVE_CRASH_ONLY'):
        junit_classes = ['com.wangzan101.mika.woowbot.CrashStoreTest']
    if os.environ.get('NATIVE_RECOVERY_ONLY'):
        junit_classes = ['com.wangzan101.mika.woowbot.RecoveryWorkflowTest', 'com.wangzan101.mika.woowbot.RecoveryAuthenticationTest']
    if os.environ.get('NATIVE_RECOVERY_CRYPTO'):
        junit_classes = ['com.wangzan101.mika.woowbot.RecoveryCipherIntegrityTest']
    if os.environ.get('NATIVE_STORE_RISK_ONLY'):
        junit_classes = ['com.wangzan101.mika.woowbot.StoreRiskRegressionTest']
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

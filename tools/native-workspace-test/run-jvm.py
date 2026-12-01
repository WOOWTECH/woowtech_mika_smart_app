#!/usr/bin/env python3
"""Run the candidate's callback/gate tests offline without Gradle or an Android device."""
import glob
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
cache = Path(os.environ.get('GRADLE_USER_HOME', Path.home() / '.gradle')) / 'caches/modules-2/files-2.1'

def jar(pattern):
    paths = sorted(glob.glob(str(cache / pattern)))
    if not paths:
        raise SystemExit(f'Missing cached dependency: {pattern} (Gradle cache: {cache})')
    return paths[0]

compiler = [jar(p) for p in [
    'org.jetbrains.kotlin/kotlin-compiler-embeddable/2.1.20/*/*.jar',
    'org.jetbrains.kotlin/kotlin-stdlib/2.1.20/*/*.jar',
    'org.jetbrains.kotlin/kotlin-script-runtime/2.1.20/*/*.jar',
    'org.jetbrains.kotlin/kotlin-reflect/1.6.10/*/*.jar',
    'org.jetbrains.kotlin/kotlin-daemon-embeddable/2.1.20/*/*.jar',
    'org.jetbrains.intellij.deps/trove4j/1.0.20200330/*/*.jar',
    'org.jetbrains.kotlinx/kotlinx-coroutines-core-jvm/1.8.0/*/*.jar',
    'org.jetbrains/annotations/*/*/*.jar',
]]
libs = [compiler[1], compiler[-1]] + [jar(p) for p in [
    'org.jetbrains.kotlinx/kotlinx-serialization-json-jvm/1.7.3/*/*.jar',
    'org.jetbrains.kotlinx/kotlinx-serialization-core-jvm/1.7.3/*/*.jar',
    'com.squareup.okhttp3/okhttp/4.12.0/*/*.jar', 'com.squareup.okhttp3/mockwebserver/4.12.0/*/*.jar',
    'com.squareup.okio/okio-jvm/3.6.0/*/*.jar',
    'junit/junit/4.13.2/*/*.jar', 'org.hamcrest/hamcrest-core/1.3/*/*.jar',
]]
java = str(Path(os.environ['JAVA_HOME']) / 'bin/java') if os.environ.get('JAVA_HOME') else shutil.which('java')
if not java:
    raise SystemExit('Java 17+ is required; set JAVA_HOME')
main = root / 'app/src/main/java/com/wangzan101/mika/woowbot'
test = root / 'app/src/test/java/com/wangzan101/mika/woowbot'
harness = root / 'tools/native-workspace-test'
files = [main / (name + '.kt') for name in ['BotOrigin', 'BotNativeWorkspaceGate', 'BotNativeWorkspaceCancel', 'BotNativeWorkspacePreparedOperation', 'BotNativeWorkspaceWebMessageCallback', 'BotNativeWorkspaceJsonDispatcher',
         'BotNativeWorkspaceIngressCandidate', 'BotNativeWorkspaceLifecycleCandidate', 'BotNativeWorkspaceRoutes', 'BotNativeWorkspaceHttp', 'BotNativeWorkspaceTransferQuota', 'BotNativeWorkspaceFilename',
         'BotNativeWorkspaceDownloadRequest', 'BotNativeWorkspaceDownloads', 'BotNativeWorkspaceUploads']]
files += [test / (name + '.kt') for name in ['BotNativeWorkspaceGateTest', 'BotNativeWorkspaceCancelTest',
          'BotNativeWorkspaceDownloadsTest', 'BotNativeWorkspaceUploadsTest', 'BotNativeWorkspaceHttpTest']]
files += sorted((harness / 'stubs').glob('*.kt')) + [harness / 'IntegratedIngressJsonHarnessTest.kt', harness / 'LegacyIngressRaceHarnessTest.kt', harness / 'LifecycleCandidateHarnessTest.kt', harness / 'IngressCandidateHarnessTest.kt', harness / 'CallbackHarnessTest.kt', harness / 'JsonDispatcherHarnessTest.kt', harness / 'JsonDispatcherTlsTest.kt']
with tempfile.TemporaryDirectory(prefix='workspace-callback-tests-') as out:
    subprocess.run([java, '-Xmx512m', '-cp', os.pathsep.join(compiler), 'org.jetbrains.kotlin.cli.jvm.K2JVMCompiler',
                    '-no-stdlib', '-no-reflect', '-jvm-target', '17', '-classpath', os.pathsep.join(libs),
                    '-d', out, *map(str, files)], check=True)
    subprocess.run([java, '-cp', os.pathsep.join([out] + libs + [str(root / 'app/src/test/resources')]), 'org.junit.runner.JUnitCore',
                    'com.wangzan101.mika.woowbot.BotNativeWorkspaceGateTest',
                    'com.wangzan101.mika.woowbot.BotNativeWorkspaceCancelTest',
                    'com.wangzan101.mika.woowbot.BotNativeWorkspaceDownloadsTest',
                    'com.wangzan101.mika.woowbot.BotNativeWorkspaceUploadsTest',
                    'com.wangzan101.mika.woowbot.BotNativeWorkspaceHttpTest',
                    'com.wangzan101.mika.woowbot.BotNativeWorkspaceJsonTlsTest',
                    'com.wangzan101.mika.woowbot.IntegratedIngressJsonHarnessTest',
                    'com.wangzan101.mika.woowbot.LegacyIngressRaceHarnessTest',
                    'com.wangzan101.mika.woowbot.LifecycleCandidateHarnessTest',
                    'com.wangzan101.mika.woowbot.IngressCandidateHarnessTest',
                    'com.wangzan101.mika.woowbot.CallbackHarnessTest',
                    'com.wangzan101.mika.woowbot.JsonDispatcherHarnessTest'], check=True)

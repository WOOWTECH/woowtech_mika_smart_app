#!/usr/bin/env python3
"""Run the candidate's callback/gate tests offline without Gradle or an Android device."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

from dependencies import DEPENDENCIES, resolve

root = Path(__file__).resolve().parents[2]
jars = {dep['artifact']: resolve(dep) for dep in DEPENDENCIES}
compiler = [jars[name] for name in [
    'kotlin-compiler-embeddable', 'kotlin-stdlib', 'kotlin-script-runtime', 'kotlin-reflect',
    'kotlin-daemon-embeddable', 'trove4j', 'kotlinx-coroutines-core-jvm', 'annotations',
]]
libs = [jars[name] for name in [
    'kotlin-stdlib', 'annotations', 'kotlinx-serialization-json-jvm', 'kotlinx-serialization-core-jvm',
    'okhttp', 'mockwebserver', 'okio-jvm', 'junit', 'hamcrest-core',
]]
java = str(Path(os.environ['JAVA_HOME']) / 'bin/java') if os.environ.get('JAVA_HOME') else shutil.which('java')
if not java:
    raise SystemExit('Java 17+ is required; set JAVA_HOME')
main = root / 'app/src/main/java/com/wangzan101/mika/woowbot'
test = root / 'app/src/test/java/com/wangzan101/mika/woowbot'
harness = root / 'tools/native-workspace-test'
files = [main / (name + '.kt') for name in ['BotOrigin', 'BotNativeIdentityJson', 'BotNativeSessionIdentity', 'BotNativeWorkspaceEntryCandidate', 'BotNativeWorkspaceGate', 'BotNativeWorkspaceCancel', 'BotNativeWorkspacePreparedOperation', 'BotNativeWorkspaceWebMessageCallback', 'BotNativeWorkspaceJsonDispatcher',
         'BotNativeWorkspaceIngressCandidate', 'BotNativeWorkspaceLifecycleCandidate', 'BotNativeWorkspaceEvents', 'BotNativeWorkspaceSseWireCandidate', 'BotNativeWorkspaceDeferredSseOpenCandidate', 'BotNativeWorkspaceSseDispatcherCandidate', 'BotNativeWorkspaceRoutes', 'BotNativeWorkspaceStartupCandidate', 'BotNativeWorkspaceHttp', 'BotNativeWorkspaceTransferQuota', 'BotNativeWorkspaceStagingCleanup', 'BotNativeWorkspaceFilename',
         'BotNativeWorkspaceDownloadRequest', 'BotNativeWorkspaceDownloads', 'BotNativeWorkspaceUploads', 'BotNativeWorkspaceTransferDispatcher', 'BotNativeWorkspaceCleanupExecutor', 'BotNativeWorkspaceTransferJointOwner']]
files += [test / (name + '.kt') for name in ['BotNativeWorkspaceGateTest', 'BotNativeWorkspaceCancelTest',
          'BotNativeWorkspaceDownloadsTest', 'BotNativeWorkspaceUploadsTest', 'BotNativeWorkspaceHttpTest',
          'BotNativeWorkspaceRoutesTest', 'BotNativeWorkspaceStartupCandidateTest', 'BotNativeWorkspaceEventsTest']]
files += sorted((harness / 'stubs').glob('*.kt')) + [harness / 'WorkspaceEntryCandidateTest.kt', harness / 'TransferDispatcherTest.kt', harness / 'TransferBoundaryGapTest.kt', harness / 'TransferAsyncCleanupTest.kt', harness / 'TransferJointOwnerTest.kt', harness / 'JointTransferIngressHarnessTest.kt', harness / 'HaSseRendererInteropTest.kt', harness / 'DeferredSseOpenCandidateTest.kt', harness / 'SseAsyncCleanupTest.kt', harness / 'SseWireCandidateTest.kt', harness / 'IntegratedIngressJsonHarnessTest.kt', harness / 'LegacyIngressRaceHarnessTest.kt', harness / 'LifecycleCandidateHarnessTest.kt', harness / 'IngressCandidateHarnessTest.kt', harness / 'CallbackHarnessTest.kt', harness / 'JsonDispatcherHarnessTest.kt', harness / 'JsonDispatcherTlsTest.kt', harness / 'NativeSessionIdentityTest.kt']
files += [harness / 'TransferSessionOwnershipTest.kt']
with tempfile.TemporaryDirectory(prefix='workspace-callback-tests-') as out:
    java_tmp = f'-Djava.io.tmpdir={out}'
    fixture_root = f'-Dworkspace.fixture.root={root}'
    subprocess.run([java, java_tmp, '-Xmx512m', '-cp', os.pathsep.join(compiler), 'org.jetbrains.kotlin.cli.jvm.K2JVMCompiler',
                    '-no-stdlib', '-no-reflect', '-jvm-target', '17', '-classpath', os.pathsep.join(libs),
                    '-d', out, *map(str, files)], check=True)
    classes = [
                    'com.wangzan101.mika.woowbot.NativeSessionIdentityTest',
                    'com.wangzan101.mika.woowbot.WorkspaceEntryCandidateTest',
                    'com.wangzan101.mika.woowbot.BotNativeWorkspaceGateTest',
                    'com.wangzan101.mika.woowbot.BotNativeWorkspaceRoutesTest',
                    'com.wangzan101.mika.woowbot.BotNativeWorkspaceStartupCandidateTest',
                    'com.wangzan101.mika.woowbot.BotNativeWorkspaceCancelTest',
                    'com.wangzan101.mika.woowbot.BotNativeWorkspaceDownloadsTest',
                    'com.wangzan101.mika.woowbot.BotNativeWorkspaceUploadsTest',
                    'com.wangzan101.mika.woowbot.BotNativeWorkspaceHttpTest',
                    'com.wangzan101.mika.woowbot.BotNativeWorkspaceEventsTest',
                    'com.wangzan101.mika.woowbot.SseAsyncCleanupTest',
                    'com.wangzan101.mika.woowbot.SseWireCandidateTest',
                    'com.wangzan101.mika.woowbot.DeferredSseOpenCandidateTest',
                    'com.wangzan101.mika.woowbot.HaSseRendererInteropTest',
                    'com.wangzan101.mika.woowbot.TransferDispatcherTest',
                    'com.wangzan101.mika.woowbot.TransferBoundaryGapTest',
                    'com.wangzan101.mika.woowbot.TransferAsyncCleanupTest',
                    'com.wangzan101.mika.woowbot.TransferJointOwnerTest',
                    'com.wangzan101.mika.woowbot.JointTransferIngressHarnessTest',
                    'com.wangzan101.mika.woowbot.BotNativeWorkspaceJsonTlsTest',
                    'com.wangzan101.mika.woowbot.IntegratedIngressJsonHarnessTest',
                    'com.wangzan101.mika.woowbot.LegacyIngressRaceHarnessTest',
                    'com.wangzan101.mika.woowbot.LifecycleCandidateHarnessTest',
                    'com.wangzan101.mika.woowbot.IngressCandidateHarnessTest',
                    'com.wangzan101.mika.woowbot.CallbackHarnessTest',
                    'com.wangzan101.mika.woowbot.JsonDispatcherHarnessTest',
                    'com.wangzan101.mika.woowbot.TransferSessionOwnershipTest']
    if os.environ.get('WORKSPACE_JUNIT_CLASSES'):
        classes = os.environ['WORKSPACE_JUNIT_CLASSES'].split(',')
    subprocess.run([java, java_tmp, fixture_root, '-cp', os.pathsep.join([out, str(root / 'app/src/test/resources')] + libs),
                    'org.junit.runner.JUnitCore', *classes], check=True)

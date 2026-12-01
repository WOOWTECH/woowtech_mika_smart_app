#!/usr/bin/env python3
"""Run the synthetic SSE and related callback/lifecycle JVM tests; retain compiler output in TMPDIR."""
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
files = [main / (name + '.kt') for name in [
    'BotOrigin', 'BotNativeWorkspaceGate', 'BotNativeWorkspaceCancel', 'BotNativeWorkspacePreparedOperation',
    'BotNativeWorkspaceWebMessageCallback', 'BotNativeWorkspaceJsonDispatcher', 'BotNativeWorkspaceIngressCandidate',
    'BotNativeWorkspaceLifecycleCandidate', 'BotNativeWorkspaceEvents', 'BotNativeWorkspaceSseWireCandidate',
    'BotNativeWorkspaceDeferredSseOpenCandidate', 'BotNativeWorkspaceSseDispatcherCandidate', 'BotNativeWorkspaceCleanupExecutor', 'BotNativeWorkspaceRoutes', 'BotNativeWorkspaceStartupCandidate', 'BotNativeWorkspaceHttp',
]]
files += sorted((harness / 'stubs').glob('*.kt'))
files += [harness / 'SseAsyncCleanupTest.kt', harness / 'SseWireCandidateTest.kt', harness / 'DeferredSseOpenCandidateTest.kt', harness / 'IntegratedIngressJsonHarnessTest.kt', harness / 'HaSseRendererInteropTest.kt',
          test / 'BotNativeWorkspaceEventsTest.kt', test / 'BotNativeWorkspaceGateTest.kt']
files += [harness / (name + '.kt') for name in ['CallbackHarnessTest', 'JsonDispatcherHarnessTest',
          'LegacyIngressRaceHarnessTest', 'LifecycleCandidateHarnessTest', 'IngressCandidateHarnessTest']]
out = tempfile.mkdtemp(prefix='workspace-sse-jvm-')
print(f'Retained synthetic compiler output: {out}', flush=True)
options = [f'-Dworkspace.fixture.root={root}', f'-Djava.io.tmpdir={out}', '-XX:+PerfDisableSharedMem', '-Xmx512m']
subprocess.run([java, *options, '-cp', os.pathsep.join(compiler), 'org.jetbrains.kotlin.cli.jvm.K2JVMCompiler',
                '-no-stdlib', '-no-reflect', '-jvm-target', '17', '-classpath', os.pathsep.join(libs),
                '-d', out, *map(str, files)], check=True)
subprocess.run([java, *options, '-cp', os.pathsep.join([out, str(root / 'app/src/test/resources')] + libs), 'org.junit.runner.JUnitCore',
                'com.wangzan101.mika.woowbot.SseAsyncCleanupTest',
                    'com.wangzan101.mika.woowbot.SseWireCandidateTest',
                'com.wangzan101.mika.woowbot.BotNativeWorkspaceEventsTest',
                'com.wangzan101.mika.woowbot.BotNativeWorkspaceGateTest',
                'com.wangzan101.mika.woowbot.DeferredSseOpenCandidateTest',
                'com.wangzan101.mika.woowbot.IntegratedIngressJsonHarnessTest',
                'com.wangzan101.mika.woowbot.HaSseRendererInteropTest',
                'com.wangzan101.mika.woowbot.CallbackHarnessTest',
                'com.wangzan101.mika.woowbot.JsonDispatcherHarnessTest',
                'com.wangzan101.mika.woowbot.LegacyIngressRaceHarnessTest',
                'com.wangzan101.mika.woowbot.LifecycleCandidateHarnessTest',
                'com.wangzan101.mika.woowbot.IngressCandidateHarnessTest'], check=True)

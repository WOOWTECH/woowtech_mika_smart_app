#!/usr/bin/env python3
"""Compile and test the unwired candidate offline; no Android SDK, device or network."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile

if sys.argv[1:] not in ([], ['--staging-only']):
    raise SystemExit('Usage: run-jvm.py [--staging-only]')
root = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(root / 'tools/native-workspace-test'))
from dependencies import DEPENDENCIES, resolve

needed = ['kotlin-compiler-embeddable', 'kotlin-stdlib', 'kotlin-script-runtime', 'kotlin-reflect',
          'kotlin-daemon-embeddable', 'trove4j', 'kotlinx-coroutines-core-jvm', 'annotations', 'junit', 'hamcrest-core',
          'kotlinx-serialization-json-jvm', 'kotlinx-serialization-core-jvm']
jars = {dep['artifact']: resolve(dep) for dep in DEPENDENCIES if dep['artifact'] in needed}
assert set(jars) == set(needed)
compiler = [jars[name] for name in needed[:8]]
libs = [jars[name] for name in ['kotlin-stdlib', 'annotations', 'junit', 'hamcrest-core', 'kotlinx-serialization-json-jvm', 'kotlinx-serialization-core-jvm']]
java = str(Path(os.environ['JAVA_HOME']) / 'bin/java')
main = root / 'app/src/main/java/com/wangzan101/mika/woowbot'
test = root / 'app/src/test/java/com/wangzan101/mika/woowbot/BotWebShareCandidateTest.kt'
out_root = root / 'build/web-share-candidate'
out_root.mkdir(parents=True, exist_ok=True)
with tempfile.TemporaryDirectory(dir=out_root, prefix='jvm-') as out:
    tmp = f'-Djava.io.tmpdir={out}'
    subprocess.run([java, tmp, '-Xmx512m', '-cp', os.pathsep.join(compiler), 'org.jetbrains.kotlin.cli.jvm.K2JVMCompiler',
                    '-no-stdlib', '-no-reflect', '-jvm-target', '17', '-classpath', os.pathsep.join(libs), '-d', out,
                    str(main / 'BotOrigin.kt'), str(main / 'BotWebShareCandidate.kt'),
                    str(main / 'BotWebTextShareController.kt'), str(main / 'BotWebTextShareWire.kt'), str(test),
                    *[str(main / (name + '.kt')) for name in ['BotWebSharePolicy', 'BotWebShareSession', 'BotWebShareStore', 'BotWebShareWire', 'BotWebShareOwnership']],
                    str(test.with_name('BotWebShareCoreTest.kt')),
                    str(test.with_name('BotWebTextShareControllerTest.kt'))], check=True)
    classes = ['com.wangzan101.mika.woowbot.BotWebShareCandidateTest']
    if not sys.argv[1:]:
        classes.append('com.wangzan101.mika.woowbot.BotWebTextShareControllerTest')
        classes.append('com.wangzan101.mika.woowbot.BotWebShareCoreTest')
    subprocess.run([java, tmp, '-cp', os.pathsep.join([out] + libs), 'org.junit.runner.JUnitCore', *classes], check=True)

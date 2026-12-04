#!/usr/bin/env python3
"""Run only the synthetic location controller tests; no Android runtime or device."""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(root / 'tools/native-workspace-test'))
from dependencies import DEPENDENCIES, resolve  # noqa: E402

needed = ['kotlin-compiler-embeddable', 'kotlin-stdlib', 'kotlin-script-runtime',
          'kotlin-reflect', 'kotlin-daemon-embeddable', 'trove4j',
          'kotlinx-coroutines-core-jvm', 'annotations', 'junit', 'hamcrest-core']
jars = {dep['artifact']: resolve(dep) for dep in DEPENDENCIES if dep['artifact'] in needed}
compiler = [jars[name] for name in needed[:8]]
libs = [jars[name] for name in ['kotlin-stdlib', 'annotations', 'junit', 'hamcrest-core']]
java = str(Path(os.environ['JAVA_HOME']) / 'bin/java') if os.environ.get('JAVA_HOME') else shutil.which('java')
if not java:
    raise SystemExit('Java 17 required')
main = root / 'app/src/main/java/com/wangzan101/mika/woowbot'
sources = [main / 'BotOrigin.kt', main / 'BotWebGeolocationPermissions.kt',
           root / 'app/src/test/java/com/wangzan101/mika/woowbot/BotWebGeolocationPermissionsTest.kt']
with tempfile.TemporaryDirectory(prefix='web-geolocation-') as output:
    subprocess.run([java, '-Xmx512m', '-cp', os.pathsep.join(map(str, compiler)),
                    'org.jetbrains.kotlin.cli.jvm.K2JVMCompiler', '-no-stdlib', '-no-reflect',
                    '-jvm-target', '17', '-classpath', os.pathsep.join(map(str, libs)),
                    '-d', output, *map(str, sources)], check=True)
    subprocess.run([java, '-cp', os.pathsep.join([output, *map(str, libs)]), 'org.junit.runner.JUnitCore',
                    'com.wangzan101.mika.woowbot.BotWebGeolocationPermissionsTest'], check=True)

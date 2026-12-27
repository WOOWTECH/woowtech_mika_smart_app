#!/usr/bin/env python3
"""Offline SDK/WebKit compilation of share core + unit/device sources; not an APK build."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import zipfile

root = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(root / 'tools/native-workspace-test'))
from dependencies import DEPENDENCIES, resolve

names = ['kotlin-compiler-embeddable', 'kotlin-stdlib', 'kotlin-script-runtime', 'kotlin-reflect',
         'kotlin-daemon-embeddable', 'trove4j', 'kotlinx-coroutines-core-jvm', 'annotations',
         'kotlinx-serialization-json-jvm', 'kotlinx-serialization-core-jvm', 'junit', 'hamcrest-core']
jars = {dep['artifact']: resolve(dep) for dep in DEPENDENCIES if dep['artifact'] in names}
assert set(jars) == set(names)
cache = Path(os.environ['GRADLE_USER_HOME']) / 'caches/modules-2/files-2.1'
aars = list((cache / 'androidx.webkit/webkit/1.12.1').glob('*/webkit-1.12.1.aar'))
if len(aars) != 1:
    raise SystemExit('Expected cached androidx.webkit:webkit:1.12.1 AAR')
android = Path(os.environ['ANDROID_HOME']) / 'platforms/android-36/android.jar'
java = str(Path(os.environ['JAVA_HOME']) / 'bin/java')
main = root / 'app/src/main/java/com/wangzan101/mika/woowbot'
out_root = root / 'build/web-share-candidate'
out_root.mkdir(parents=True, exist_ok=True)
with tempfile.TemporaryDirectory(dir=out_root, prefix='android-compile-') as out:
    out = Path(out)
    with zipfile.ZipFile(aars[0]) as aar:
        (out / 'webkit.jar').write_bytes(aar.read('classes.jar'))
    # Android resource generation is outside this focused compile.
    stub = out / 'R.kt'
    stub.write_text('package com.wangzan101.mika\nobject R { object string { const val bot_web_text_share_title=1; const val bot_web_text_share_confirm=2; const val bot_web_text_share_cancel=3; const val bot_web_share_title=4; const val bot_web_share_confirm=5; const val bot_web_share_cancel=6 } }\n')
    compiler = [jars[name] for name in names[:8]]
    libs = [jars[name] for name in ['kotlin-stdlib', 'annotations', 'kotlinx-serialization-json-jvm', 'kotlinx-serialization-core-jvm']]
    libs += [str(android), str(out / 'webkit.jar'), jars['junit'], jars['hamcrest-core']]
    for group, artifact, version in [('androidx.test', 'core', '1.6.1'), ('androidx.test', 'runner', '1.6.2'),
                                      ('androidx.test', 'monitor', '1.7.2'), ('androidx.test.ext', 'junit', '1.2.1')]:
        paths = list((cache / group / artifact / version).glob('*/*.aar'))
        if len(paths) != 1:
            raise SystemExit(f'Expected one cached AAR: {group}:{artifact}:{version}')
        jar = out / f'{group}-{artifact}.jar'
        with zipfile.ZipFile(paths[0]) as archive:
            jar.write_bytes(archive.read('classes.jar'))
        libs.append(str(jar))
    life = list((cache / 'androidx.lifecycle/lifecycle-common-jvm/2.8.3').glob('*/*.jar'))
    if len(life) != 1:
        raise SystemExit('Expected cached lifecycle-common-jvm')
    libs.append(str(life[0]))
    fixture = out / 'FixtureStubs.kt'
    fixture.write_text('''package com.wangzan101.mika.woowbot
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.webkit.WebResourceResponse
class BotService(val id:String, val profileName:String)
class BotRegistry { fun add(name:String, origin:String):BotService = TODO(); fun remove(id:String) {} }
object BotServices { fun supportsIsolation():Boolean = TODO(); fun registry(context:Context):BotRegistry = TODO() }
class BotServiceActivity:Activity() { companion object {
var debugWebFixture: ((String)->WebResourceResponse?)? = null
fun intent(context:Context, id:String):Intent = TODO()
} }
class BotShareInActivity:Activity()
''')
    sources = ['BotOrigin.kt', 'BotWebTextShareController.kt', 'BotWebTextShareWire.kt', 'BotWebTextShareAndroid.kt',
               'BotShareOut.kt']
    sources += [name + '.kt' for name in ['BotWebSharePolicy', 'BotWebShareSession', 'BotWebShareStore', 'BotWebShareWire',
                                          'BotWebShareOwnership', 'BotWebShareProvider', 'BotWebShareBridge', 'BotWebShareChooserActivity',
                                          'BotWebShareCandidate']]
    subprocess.run([java, f'-Djava.io.tmpdir={out}', '-Xmx512m', '-cp', os.pathsep.join(compiler),
                    'org.jetbrains.kotlin.cli.jvm.K2JVMCompiler', '-no-stdlib', '-no-reflect', '-jvm-target', '17',
                    '-classpath', os.pathsep.join(libs), '-d', str(out / 'classes'),
                    *map(str, [main / name for name in sources]), str(stub), str(fixture),
                    # Android unit compilation also uses the SDK API surface, not just the host JDK.
                    # Include the historical candidate so JDK-only calls cannot hide in retained tests.
                    *[str(root / 'app/src/test/java/com/wangzan101/mika/woowbot' / (name + '.kt'))
                      for name in ['BotWebShareCandidateTest', 'BotWebShareCoreTest', 'BotWebTextShareControllerTest']],
                    *[str(root / 'app/src/androidTest/java/com/wangzan101/mika/woowbot' / (name + '.kt'))
                      for name in ['BotWebTextShareSyntheticDeviceTest', 'BotWebShareHostDeviceTest', 'BotWebShareProviderDeviceTest']]], check=True)
    subprocess.run([str(Path(java).with_name('javac')), '-classpath', str(android), '-d', str(out / 'java-classes'),
                    str(root / 'app/src/androidTest/java/com/wangzan101/mika/woowbot/BotWebShareReceiverActivity.java')], check=True)
print('Share product + unit/device-test Kotlin/Java compiled with host/resource stubs; no APK or device execution')

#!/usr/bin/env python3
"""Offline fixture regression. Uses existing Node/JDK/Kotlin jars only; no Android/Gradle.

KOTLIN_COMPILER_CP must name the already available compiler/stdlib dependency jars.
JAVA may name the JDK executable. No dependencies are downloaded by this test.
"""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SRC = ROOT / 'app/src/androidTest/java/com/wangzan101/mika/woowbot'
KOTLIN = (SRC / 'BotWebProcessLifetimeDeviceTest.kt').read_text()
JAVA = (SRC / 'ReaderLikeWebViewControlActivity.java').read_text()


class LoadingAdmission(unittest.TestCase):
    def test_actual_kotlin_gate_loading_then_ready_and_negative_controls(self):
        compiler = os.environ['KOTLIN_COMPILER_CP']
        self.assertTrue(all(Path(p).is_file() for p in compiler.split(os.pathsep)))
        java = os.environ.get('JAVA', 'java')
        # Compile the exact Android-independent gate, not a Python reimplementation.
        gate = KOTLIN[KOTLIN.index('internal fun processLifetimeDomPhase('):]
        harness = r'''
fun main() {
    var checks = 0
    fun loading(t: Any?, r: Any?, i: Any?, a: Any?) {
        check(processLifetimeDomPhase(t, r, i, a) == "loading"); checks++
    }
    fun rejected(t: Any?, r: Any?, i: Any?, a: Any?) {
        check(runCatching { processLifetimeDomPhase(t, r, i, a) }.isFailure); checks++
    }
    // No body/fixture fields yet; title may already exist during HTML parsing.
    loading(false, "loading", false, null)
    loading(false, "complete", false, "HTML")
    loading(true, "loading", false, "HTML")
    loading(true, "interactive", true, "BODY")
    loading(true, "complete", false, null)
    loading(true, "loading", false, "not-an-allowed-target")
    for (active in listOf("BODY", "composer", "editor")) {
        check(processLifetimeDomPhase(true, "complete", true, active) == "ready"); checks++
    }
    for (active in listOf(null, "HTML", "unexpected", "", true, 1))
        rejected(true, "complete", true, active)
    rejected("true", "complete", true, "BODY")
    rejected(true, "complete", "true", "BODY")
    rejected(true, null, true, "BODY")
    rejected(true, "unknown", true, "BODY")
    rejected(null, "loading", false, null)
    println("admissionChecks=$checks")
}
'''
        with tempfile.TemporaryDirectory(prefix='process-dom-guard-') as temp:
            source, classes = Path(temp) / 'Guard.kt', Path(temp) / 'classes'
            source.write_text(gate + harness)
            compiled = subprocess.run([java, '-cp', compiler,
                'org.jetbrains.kotlin.cli.jvm.K2JVMCompiler', '-no-stdlib', '-no-reflect',
                '-jvm-target', '17', '-classpath', compiler, '-d', str(classes), str(source)],
                text=True, capture_output=True, timeout=60)
            self.assertEqual(0, compiled.returncode, compiled.stdout + compiled.stderr)
            result = subprocess.run([java, '-cp', str(classes) + os.pathsep + compiler, 'GuardKt'],
                                    text=True, capture_output=True, timeout=15)
            self.assertEqual(0, result.returncode, result.stdout + result.stderr)
            self.assertEqual('admissionChecks=20', result.stdout.strip())

    def test_actual_probe_javascript_and_asset_initialization(self):
        start = JAVA.index('web.evaluateJavascript("JSON.stringify({ready:')
        expression = JAVA[start:JAVA.index(', result -> {', start)]
        strings = [json.loads(s) for s in re.findall(r'"(?:\\.|[^"\\])*"', expression)]
        script = ''.join(strings)  # Opted-in branch; the non-opted-in ternary branch is empty.
        asset = (ROOT / 'app/src/androidTest/assets/web-focus-control/reader-like-ime.html').read_text()
        self.assertLess(asset.index('<title>'), asset.index('<textarea'))
        self.assertLess(asset.index('<textarea'), asset.index('window.events=[]'))
        body = r'''
const vm = require('node:vm');
const script = SCRIPT;
function snapshot(title, state, initialized, active) {
  const controls = initialized ? {
    composer: {value: ''}, editor: {textContent: ''}, send: {disabled: true}, status: {textContent: ''}
  } : {};
  const document = {title, readyState: state, activeElement: active, hasFocus: () => false,
    getElementById: id => controls[id]};
  const window = initialized ? {events: [], focusTrace: [], submitCount: 0, buttonCount: 0} : {};
  return JSON.parse(vm.runInNewContext(script, {document, window}));
}
const initial = snapshot('', 'complete', false, null);
const titleOnly = snapshot('輸入測試', 'loading', false, {tagName:'HTML'});
const ready = snapshot('輸入測試', 'complete', true, {tagName:'BODY'});
if (initial.ready || initial.fixtureInitialized || 'composer' in initial || 'submitCount' in initial) throw Error('initial');
if (!titleOnly.ready || titleOnly.fixtureInitialized || titleOnly.documentReadyState !== 'loading') throw Error('title alone');
if (!ready.ready || !ready.fixtureInitialized || ready.documentReadyState !== 'complete' || ready.active !== 'BODY') throw Error('ready');
console.log('javascriptChecks=3');
'''.replace('SCRIPT', json.dumps(script, ensure_ascii=False))
        result = subprocess.run([shutil.which('node') or 'node', '-e', body],
                                text=True, capture_output=True, timeout=10)
        self.assertEqual(0, result.returncode, result.stdout + result.stderr)
        self.assertEqual('javascriptChecks=3', result.stdout.strip())

    def test_loading_branch_cannot_bypass_identity_or_expand_target_pass(self):
        sample = KOTLIN[KOTLIN.index('private fun sample('):KOTLIN.index('private fun nativeReady(')]
        branch = sample.index('if (domPhase == "loading")')
        for identity in ('state.getString("nonce") == host.nonce', 'life.getInt("pid") == host.watch.pid',
                         'hash == fixtureHash', 'state.getInt("sequence") == 0'):
            self.assertLess(sample.index(identity), branch)
        self.assertIn('.put("ready", false)', sample[:branch])
        self.assertLess(sample.index('return@let', branch), sample.index('dom.get("hasFocus") is Boolean'))
        for required in ('dom.get("composer") is String', 'dom.get(key) is Int', 'dom.getJSONArray("events")'):
            self.assertGreater(sample.index(required), branch)
        for unchanged in ('s.getJSONObject("dom").getBoolean("ready")', 'd.getString("active") == "BODY"',
                          'awaitSample(host, "ready", 35_000)', 'awaitSample(host, "beforeAction", 35_000)',
                          'd.getString("active") == "composer" && d.getBoolean("hasFocus")',
                          'primary?.let { throw it }'):
            self.assertIn(unchanged, KOTLIN)
        self.assertEqual(1, KOTLIN.count('.performAction('))
        self.assertIn('.put("first", admission)', sample)
        self.assertIn('.put("last", admission)', sample)
        # Side-channel request metadata is allowed; the visible probe must stay stable.
        visible = JAVA[JAVA.index('JSONObject observation ='):JAVA.index('String text = PROBE + observation;')]
        self.assertNotIn('sampleNumber', visible)
        self.assertNotIn('sampleTimestamp', visible)


if __name__ == '__main__':
    unittest.main()

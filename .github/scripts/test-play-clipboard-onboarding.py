"""Offline identity/framing/cleanup mutations. No adb or native build."""
import copy
import hashlib
import importlib.util
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]

def load(name, file):
    spec = importlib.util.spec_from_file_location(name, HERE / file)
    module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
    return module

runner = load('onboarding_runner', 'play-clipboard-onboarding-emulator.py')
panel = load('panel_fixture', 'test-gboard-panel-results.py')
PHASES = ['before-WebView', 'product-ready', 'after-assertions', 'after-WebView-cleanup']

# Exact e366 diagnostic additions only. The product baseline below remains 9f;
# no method bodies are ignored or accepted merely by their signatures.
READINESS_RANGES = (
    (b'    internal var observeClipboardSetupReadiness: Boolean = false\n',
     b'    private val automation get()',
     '214d94f783641e6e1410a373916efe9107f62f8279b5e21dd21dd5e770b173a5', None),
    (b'        waitForHostReveal(switchLabel)\n', b'    @After fun tearDown()',
     '25f92f1eeb96d5eefceb41de007c5cfea65a252df74ea989a190874fc955b1b5',
     b'        waitFor("host did not reveal the website") {'),
    (b'    private fun webReady(observation: SetupReadiness? = null): Boolean {\n',
     b'    private fun js(view: WebView, script: String)',
     'a6563050d4fbfd6dbc2f0977b10bcbed2f9ee469a912d79fe348ec7f8392de2a',
     b'    private fun webReady(): Boolean {'),
)

def exact_range(source, start, end):
    if source.count(start) != 1 or source.count(end) != 1:
        raise ValueError('Source boundary missing/duplicated')
    a, b = source.index(start), source.index(end)
    if b <= a:
        raise ValueError('Source boundary order')
    return a, b, source[a:b]

# Reverse only the exact failure-only call site, retaining all original predicate bytes.
def strip_failure_witness(current):
    start = b'        try {\n            waitForHostReveal(switchLabel)'
    end = b'    private fun waitForHostReveal'
    a, b, block = exact_range(current, start, end)
    if hashlib.sha256(block).hexdigest() != 'c4e3af63d6d0bf425058e12a5fcf1989fd3ee264463682389d6222287b821fe0':
        raise ValueError('Unreviewed failure witness call site')
    return current[:a] + b'        waitForHostReveal(switchLabel)\n    }\n\n' + current[b:]

def verify_fixture_bytes(current, baseline):
    current = strip_failure_witness(current)
    for start, end, expected_hash, original_start in READINESS_RANGES:
        a, b, block = exact_range(current, start, end)
        if hashlib.sha256(block).hexdigest() != expected_hash:
            raise ValueError('Unreviewed readiness diagnostic change')
        original = b'' if original_start is None else exact_range(baseline, original_start, end)[2]
        current = current[:a] + original + current[b:]
    # Preserve the pre-existing body-onboarding allowance; nothing else is stripped.
    a, b, _ = exact_range(current, b'    /** 37b body-onboarding candidate', b'    /** Read only;')
    if current[:a] + current[b:] != baseline:
        raise ValueError('Unchanged fixture bytes differ from product baseline')

def service(phase):
    return (f'INSTRUMENTATION_STATUS: existing_talkback_phase={phase}\n'
            'INSTRUMENTATION_STATUS: talkback_ready=true\n'
            'INSTRUMENTATION_STATUS: talkback_visible_to_app=true\n'
            'INSTRUMENTATION_STATUS: touch_exploration_enabled=true\n'
            'INSTRUMENTATION_STATUS: automation_flags=1\nINSTRUMENTATION_STATUS_CODE: 2\n')

def output(reopen=True):
    r,s = panel.onboarding_fixtures(reopen)
    raw = panel.onboarding_raw(r,s)
    raw = raw.replace('INSTRUMENTATION_STATUS_CODE: 1\n',
        'INSTRUMENTATION_STATUS_CODE: 1\n'+''.join(service(p) for p in PHASES[:2]),1)
    end = raw.rindex('INSTRUMENTATION_STATUS: class=')
    return raw[:end]+''.join(service(p) for p in PHASES[2:])+raw[end:]

class IntegrationTests(unittest.TestCase):
    def test_both_preselected_onboarding_location_branches(self):
        for reopen in (True,False):
            self.assertEqual(runner.parse_output(output(reopen))['problems'], [])

    def test_unknown_field_or_scenario_before_adb(self):
        for field,scenario in [('editor','clipboard-onboarding'),('both','clipboard-onboarding'),
            ('textarea','clipboard-draft'),('textarea','clipboard'),('textarea','emoji'),('textarea','editing')]:
            with self.subTest(field=field,scenario=scenario), patch.object(runner,'adb') as adb:
                with self.assertRaises(ValueError): runner.main('unused',field,scenario)
                adb.assert_not_called()

    def test_local_execution_rejected(self):
        with patch.dict(runner.os.environ,{'GITHUB_ACTIONS':'false'}),patch.object(runner,'adb') as adb:
            with self.assertRaises(RuntimeError): runner.main('unused')
            adb.assert_not_called()

    def test_exact_qa_and_play_identity(self):
        line='instrumentation:io.woowtech.assistant.dev.test/androidx.test.runner.AndroidJUnitRunner (target=io.woowtech.assistant.dev)'
        self.assertEqual(len(runner.instrumentation_targets(line)),1)
        for other in ['io.woowtech.assistant','io.woowtech.agent.pocomediaqa','ioXwoowtechXassistantXdev']:
            self.assertEqual(runner.instrumentation_targets(line.replace('target='+runner.QA,'target='+other)),[])
        self.assertFalse(runner.USE_TEST_IME)

    def test_wrong_method_or_failed_terminal_never_passes(self):
        good=output()
        for bad in ['',good.replace(runner.METHOD,'actualGboardTextareaClipboardDraft'),
            good.replace('STATUS_CODE: 0','STATUS_CODE: -2'),good.replace('INSTRUMENTATION_CODE: -1','')]:
            self.assertTrue(runner.parse_output(bad)['problems'])

    def test_all_four_phases_bound_and_typed(self):
        good=output()
        for phase in PHASES:
            p=service(phase)
            for bad in [good.replace(p,''),good.replace(p,p+p),p+good,good+p,
                good.replace(p,p.replace('CODE: 2','CODE: 0')),
                good.replace(p,p.replace('automation_flags=1','automation_flags=0')),
                good.replace(p,p.replace('talkback_ready=true','talkback_ready=1')),
                good.replace(p,p.replace('touch_exploration_enabled=true','touch_exploration_enabled=false')),
                good.replace(p,p.replace('talkback_visible_to_app=true','talkback_visible_to_app=false'))]:
                self.assertTrue(runner.parse_output(bad)['problems'])

    def test_duplicate_wrong_method_and_reordered_phase_fields(self):
        good=output();p=service(PHASES[0])
        for mutation in [p.replace('INSTRUMENTATION_STATUS_CODE:', 'INSTRUMENTATION_STATUS: talkback_ready=true\nINSTRUMENTATION_STATUS_CODE:'),
            p.replace('INSTRUMENTATION_STATUS_CODE:', 'INSTRUMENTATION_STATUS: class=wrong\nINSTRUMENTATION_STATUS_CODE:')]:
            self.assertTrue(runner.parse_output(good.replace(p,mutation))['problems'])
        self.assertTrue(runner.parse_output(good.replace(PHASES[0],'temp').replace(PHASES[1],PHASES[0]).replace('temp',PHASES[1]))['problems'])

    def test_metadata_requires_exact_product_test_checkout_attempt_hash(self):
        hashes={'app-debug.apk':'a'*64,'app-debug-androidTest.apk':'b'*64}
        data=dict(sourceHead='c'*40,productSourceBaseline=runner.PRODUCT_BASELINE,
            testSource=runner.TEST_SOURCE,apkHashes=hashes,runId='123',runAttempt='1')
        runner.validate_build_source(data,'c'*40,hashes,'123','1')
        for key in data:
            for replacement in [None,'wrong',True]:
                broken=copy.deepcopy(data);broken[key]=replacement
                with self.subTest(key=key),self.assertRaises(ValueError):
                    runner.validate_build_source(broken,'c'*40,hashes,'123','1')

    def test_settings_attempt_all_restores_and_verification(self):
        before={key:'null' for key in runner.SETTINGS}
        with patch.object(runner,'adb',side_effect=['']*6+['null']*6) as adb:
            self.assertEqual(runner.restore(before),[]);self.assertEqual(adb.call_count,12)
        with patch.object(runner,'adb',side_effect=[RuntimeError()]+['']*5+['wrong']*6) as adb:
            self.assertEqual(len(runner.restore(before)),7);self.assertEqual(adb.call_count,12)

    def test_stop_unknown_active_prefix_or_command_error_never_absence(self):
        header='ACTIVITY MANAGER RUNNING PROCESSES (dumpsys activity processes)'
        with patch.object(runner,'adb',side_effect=['','NAME',header]):
            self.assertTrue(runner.stop_qa()['stopped'])
        for ps,dump in [('',''),('NAME','Unknown command'),('NAME',header+'\n  Active instrumentation:'),
            ('NAME\n'+runner.QA+':worker',header)]:
            with patch.object(runner,'adb',side_effect=['']+[v for _ in range(5) for v in (ps,dump)]),patch.object(runner.time,'sleep'):
                self.assertFalse(runner.stop_qa()['stopped'])
        with patch.object(runner,'adb',side_effect=RuntimeError()),patch.object(runner.time,'sleep'):
            self.assertFalse(runner.stop_qa()['stopped'])

    def test_original_fixture_bytes_and_three_selectors_preserved(self):
        kt='app/src/androidTest/java/com/wangzan101/mika/woowbot/'
        old=lambda f: subprocess.check_output(['git','show',runner.PRODUCT_BASELINE+':'+kt+f],cwd=ROOT)
        name='BotWebImeAccessibilityDeviceTest.kt';now=(ROOT/kt/name).read_bytes()
        verify_fixture_bytes(now,old(name))
        wrapper='BotWebExistingTalkBackDeviceTest.kt';now=(ROOT/kt/wrapper).read_bytes()
        addition=('\n    @Test fun '+runner.METHOD+'() = fixture.gboardTextareaClipboardOnboardingDraft()\n').encode()
        self.assertEqual(now.replace(addition,b''),old(wrapper))
        self.assertIn(b'BuildConfig.PLAY_EDITION',now)
        for path in ['.github/workflows/play-web-viewport-regression.yml','.github/scripts/play-viewport-regression-emulator.py',
                     kt+'GboardLanguageInventory.kt']:
            self.assertEqual((ROOT/path).read_bytes(),subprocess.check_output(['git','show',runner.PRODUCT_BASELINE+':'+path],cwd=ROOT))

    def test_failure_witness_exact_callsite_no_swallowed_or_changed_failure(self):
        path='app/src/androidTest/java/com/wangzan101/mika/woowbot/BotWebImeAccessibilityDeviceTest.kt'
        current=(ROOT/path).read_bytes()
        baseline=subprocess.check_output(['git','show',runner.PRODUCT_BASELINE+':'+path],cwd=ROOT)
        for before, after in [
            (b'if (observeClipboardSetupReadiness) ClipboardSetupFailureObservation.rethrow(failure)',
             b'if (true) ClipboardSetupFailureObservation.rethrow(failure)'),
            (b'            throw failure\n', b'            return\n'),
            (b'ClipboardSetupFailureObservation.rethrow(failure)', b'ClipboardSetupFailureObservation.rethrow(AssertionError())'),
            (b'            waitForHostReveal(switchLabel)\n', b'            waitForHostReveal(switchLabel)\n            waitForHostReveal(switchLabel)\n'),
        ]:
            self.assertIn(before,current)
            with self.assertRaises(ValueError): verify_fixture_bytes(current.replace(before,after,1),baseline)

    def test_readiness_allowance_rejects_predicate_wait_and_unrelated_changes(self):
        path='app/src/androidTest/java/com/wangzan101/mika/woowbot/BotWebImeAccessibilityDeviceTest.kt'
        current=(ROOT/path).read_bytes()
        baseline=subprocess.check_output(['git','show',runner.PRODUCT_BASELINE+':'+path],cwd=ROOT)
        mutations = [
            (b'val result = visible == true && webReady(observation)', b'val result = visible != true || webReady(observation)'),
            (b'if (observation == null) node(switchLabel)?.isVisibleToUser == true && webReady()',
             b'if (observation == null) webReady() && node(switchLabel)?.isVisibleToUser == true'),
            (b'val found = node(switchLabel)', b'node(switchLabel)\n                    val found = node(switchLabel)'),
            (b'private var ready = false', b'private var ready = true'),
            (b'internal var observeClipboardSetupReadiness: Boolean = false', b'internal var observeClipboardSetupReadiness: Boolean = true'),
            (b'view.height.also { value -> observation?.record { it.copy(height = value) } } > 0',
             b'view.height.also { value -> observation?.record { it.copy(height = value) } } >= 0'),
            (b'val deadline = SystemClock.elapsedRealtime() + 35_000', b'val deadline = SystemClock.elapsedRealtime() + 70_000'),
            (b'SystemClock.sleep(200)', b'SystemClock.sleep(1)'),
            (b'throw AssertionError(message)', b'return'),
            (b'window.submitCount++;', b'window.submitCount += 2;'),
            (b'private val automation get() = instrumentation.getUiAutomation(automationFlags)',
             b'private val automation get() = instrumentation.getUiAutomation(0)'),
            (b'findNode(automation.rootInActiveWindow, label, editable)',
             b'findNode(automation.rootInActiveWindow, label, false)'),
        ]
        # Each mutation must really change an existing byte sequence, never pass as a no-op.
        for before,after in mutations:
            with self.subTest(before=before):
                self.assertIn(before,current);self.assertNotEqual(before,after)
                with self.assertRaises(ValueError):
                    verify_fixture_bytes(current.replace(before,after,1),baseline)

    def test_readiness_allowance_rejects_missing_duplicate_and_altered_blocks(self):
        path='app/src/androidTest/java/com/wangzan101/mika/woowbot/BotWebImeAccessibilityDeviceTest.kt'
        current=(ROOT/path).read_bytes()
        baseline=subprocess.check_output(['git','show',runner.PRODUCT_BASELINE+':'+path],cwd=ROOT)
        for start,end,_,_ in READINESS_RANGES:
            a,b,block=exact_range(current,start,end)
            for altered in [current[:a]+current[b:], current[:a]+block+current[a:],
                            current[:a]+block+b'    // unreviewed increment\n'+current[b:]]:
                with self.subTest(start=start),self.assertRaises(ValueError):
                    verify_fixture_bytes(altered,baseline)

    def test_reader_default_semantics_preserved(self):
        path='app/src/androidTest/java/com/wangzan101/mika/woowbot/ExistingTalkBackFixture.kt'
        current=(ROOT/path).read_text().replace('fun setUp(beforePhase: String = "before-WebView") {','fun setUp() {').replace('assertReady(beforePhase)','assertReady("before-WebView")')
        self.assertEqual(current,subprocess.check_output(['git','show',runner.PRODUCT_BASELINE+':'+path],cwd=ROOT,text=True))

    def test_workflow_only_dispatch_one_api35_play_case(self):
        w=(ROOT/'.github/workflows/play-clipboard-onboarding.yml').read_text()
        self.assertIn('workflow_dispatch:',w);self.assertNotIn('  push:',w);self.assertNotIn('matrix:',w)
        self.assertEqual(w.count('script: python3 .github/scripts/play-clipboard-onboarding-emulator.py'),1)
        self.assertIn('target: google_apis_playstore',w);self.assertIn('api-level: 35',w)
        self.assertIn('--chinese-field textarea --scenario clipboard-onboarding',w)
        self.assertIn(runner.PRODUCT_BASELINE,w);self.assertIn(runner.TEST_SOURCE,w)
        self.assertNotIn('syntheticGeolocationTests',w)

if __name__=='__main__':unittest.main()

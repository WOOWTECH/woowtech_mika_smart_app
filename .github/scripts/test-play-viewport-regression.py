"""Offline integration/framing mutations; importing the runner never invokes adb."""
import copy
import importlib.util
import json
from pathlib import Path
import re
import unittest
from unittest.mock import patch

HERE = Path(__file__).resolve().parent


def load(name, filename):
    spec = importlib.util.spec_from_file_location(name, HERE / filename)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


runner = load('viewport_runner', 'play-viewport-regression-emulator.py')
editing = load('editing_fixture', 'test-gboard-editing-results.py')
notice = load('notice_fixture', 'test-play-notice-results.py')


def status(scenario, code):
    return (f'INSTRUMENTATION_STATUS: class={runner.CLASS}\n'
            f'INSTRUMENTATION_STATUS: test={runner.selected_method("textarea", scenario)}\n'
            f'INSTRUMENTATION_STATUS: numtests=1\nINSTRUMENTATION_STATUS_CODE: {code}\n')


def record(key, value):
    return f'INSTRUMENTATION_STATUS: {key}={json.dumps(value, ensure_ascii=False)}\nINSTRUMENTATION_STATUS_CODE: 2\n'


def service(phase):
    return (f'INSTRUMENTATION_STATUS: existing_talkback_phase={phase}\n'
            'INSTRUMENTATION_STATUS: talkback_ready=true\n'
            'INSTRUMENTATION_STATUS: talkback_visible_to_app=true\n'
            'INSTRUMENTATION_STATUS: touch_exploration_enabled=true\n'
            'INSTRUMENTATION_STATUS: automation_flags=1\nINSTRUMENTATION_STATUS_CODE: 2\n')


def chinese():
    o = editing.payload('textarea')
    o.update(phase='complete', searchTextIsSetupOnly=True, typingAttempts=8, phoneticKeyAttempts=6,
             phoneticKeyActions=6, candidateAttempts=2, candidateActions=2, languageSwitchAttempts=1,
             languageSwitchActions=1, chineseStageCount=17, repeatClickAttempts=1, reopenClickAttempts=1,
             configuredLanguageUiVerified=True, sameWebViewAndDocumentAfterReturn=True,
             automationRestore={'verified': True}, fieldWindowId=5, nativeWindowId=5,
             fieldLookup=dict(fieldId='composer',fieldKind='textarea',complete=True,truncated=False,
                              matchingNodes=1,visitedNodes=15,queryElapsedMs=25))
    empty = dict(o['editing']['states'][0]['dom'], value='', valueLength=0, inputs=0,
                 focusout=0, documentFocusout=0)
    o['domBefore'] = dict(empty)
    o['domAfterReturn'] = dict(empty)
    names = ['beforeLanguageSwitch', 'beforeKeys', 'afterKey_ㄋ', 'afterKey_ㄧ', 'afterKey_ˇ',
             'beforeRepeatClick', 'immediatelyBeforeRepeatClick', 'afterRepeatClick',
             'candidateCommitted', 'hiddenCommittedDraft', 'reopenedCommittedDraft']
    o['chineseStates'] = [dict(name=n, dom=dict(empty, **(
        dict(value='你', valueLength=1, inputs=1) if i >= 8 else {}))) for i, n in enumerate(names)]
    o['languageDownloadAdmission'] = dict(quietUiObserved=True, modelReadinessProven=False,
        typingAttempts=0, elapsedMs=22000, observations=[dict(elapsedMs=20000+i*1000,
        internetValidated=True, zhuyinLayoutVisible=True, pendingDownloadNotice=False,
        quietSamples=i+1) for i in range(3)])
    stages = []
    for i, name in enumerate(runner.CHINESE_STAGES):
        screen = dict(complete=True)
        if name == 'search_field':
            screen.update(setupSearchText='Chinese', setTextAttempts=1, setTextAccepted=True)
        if name.startswith('phonetic_key_') or name == 'candidate_ni':
            node = dict(index=1, visible=True, enabled=True, actions=[16])
            screen.update(nodes=[node], action=dict(actionIndex=1, attempts=1, accepted=True))
            if name == 'candidate_ni':
                screen['expectedCandidateCharacter'] = '你'
                node['description'] = '你好的你'
            else:
                symbol = name.removeprefix('phonetic_key_')
                label, resource = {'ㄋ': ('讷', 'key_pos_2_1'), 'ㄧ': ('衣', 'key_pos_1_6'),
                                   'ˇ': ('三聲', 'key_pos_0_2')}[symbol]
                screen['requestedSymbol'] = symbol
                node.update(description=label, resource='com.google.android.inputmethod.latin:id/' + resource)
        stages.append(dict(stage=name, sequence=i, status='observed', screen=screen))
    return o, stages


def output(scenario, o=None, stages=None):
    if scenario == 'editing':
        if o is None:
            o, stages = chinese()
        body = ''.join(record('gboard_chinese_stage', s) for s in stages)
        body += record('gboard_traditional_chinese', o)
    else:
        if o is None:
            o = notice.payload()
            if scenario == 'viewport-fit':
                o.update(scenario=scenario, requiresScroll=False, fontScale=1.0,
                         fitWithoutScrolling=True, scrollActions=[])
        body = record('play_notice_result', o)
    return (status(scenario, 1) + ''.join(service(p) for p in runner.SERVICE_PHASES[:2]) + body +
            ''.join(service(p) for p in runner.SERVICE_PHASES[2:]) + status(scenario, 0) + 'INSTRUMENTATION_CODE: -1\n')


class ViewportIntegrationTest(unittest.TestCase):
    def test_exact_three_synthetic_positive_receipts(self):
        for scenario in runner.SCENARIOS:
            with self.subTest(scenario=scenario):
                self.assertEqual(runner.parse_output(output(scenario), 'textarea', scenario)['problems'], [])

    def test_unknown_field_scenario_rejected_before_device_access(self):
        with patch.object(runner, 'adb', side_effect=AssertionError('device must not be called')):
            for field, scenario in [('editor', 'editing'), ('unknown', 'viewport'), ('textarea', 'clipboard'),
                                     ('textarea', 'emoji'), ('textarea', 'notice-interruption')]:
                with self.subTest(field=field, scenario=scenario), self.assertRaises(ValueError):
                    runner.main('unused', field, scenario)

    def test_old_other_or_failed_method_never_satisfies_selection(self):
        for scenario in runner.SCENARIOS:
            good = output(scenario)
            method = runner.selected_method('textarea', scenario)
            for bad in (good.replace(method, 'anotherMethod'),
                        good.replace(runner.CLASS, 'com.wangzan101.mika.woowbot.BotWebRealServiceProductDeviceTest'),
                        good.replace(status(scenario, 0), status(scenario, -2)), ''):
                with self.subTest(scenario=scenario):
                    self.assertTrue(runner.parse_output(bad, 'textarea', scenario)['problems'])

    def test_every_service_phase_missing_duplicate_late_or_wrong_flags_fails(self):
        for scenario in runner.SCENARIOS:
            good = output(scenario)
            for phase in runner.SERVICE_PHASES:
                for bad in (good.replace(service(phase), ''), good.replace(service(phase), service(phase)*2),
                            good + service(phase), service(phase) + good,
                            good.replace(service(phase), service(phase).replace('automation_flags=1', 'automation_flags=0')),
                            good.replace(service(phase), service(phase).replace('talkback_ready=true', 'talkback_ready=false'))):
                    self.assertTrue(runner.parse_output(bad, 'textarea', scenario)['problems'])

    def test_missing_duplicate_malformed_or_wrong_code_stage_fails(self):
        o, stages = chinese(); good = output('editing', o, stages)
        line = record('gboard_chinese_stage', stages[0])
        for bad in (good.replace(line, ''), good.replace(line, line*2), good+line,
                    good.replace(line, line.replace('CODE: 2', 'CODE: 0')),
                    good.replace(line, line.replace('"sequence": 0', '"sequence": 0, "sequence": 0')),
                    good.replace(line, line.replace('{', '[', 1))):
            self.assertTrue(runner.parse_output(bad, 'textarea', 'editing')['problems'])

    def test_changed_counts_cleanup_and_keyboard_identity_are_rejected(self):
        for mutate in (
            lambda o,s: o.update(typingAttempts=7),
            lambda o,s: o.update(phoneticKeyActions=True),
            lambda o,s: o['editing'].update(clipboardCleared=False),
            lambda o,s: o['automationRestore'].update(verified=False),
            lambda o,s: o['automationRestore'].update(selectedImeErrorType='AssertionError'),
            lambda o,s: o.update(nativeWindowId=6),
            lambda o,s: o['fieldLookup'].update(complete=False),
            lambda o,s: s[9]['screen']['action'].update(accepted=False),
            lambda o,s: s[9]['screen']['action'].update(attempts=2),
            lambda o,s: s[9]['screen']['nodes'][0].update(description='N'),
            lambda o,s: s[12]['screen']['nodes'][0].update(description='wrong candidate'),
            lambda o,s: o['languageDownloadAdmission'].update(modelReadinessProven=True),
            lambda o,s: o['languageDownloadAdmission']['observations'][-1].update(pendingDownloadNotice=True),
        ):
            o,s=chinese(); mutate(o,s)
            self.assertTrue(runner.parse_output(output('editing',o,s),'textarea','editing')['problems'])

    def test_chinese_field_and_hide_reopen_counter_mutations_fail(self):
        for i in range(11):
            for key, value in [('fieldId','editor'), ('otherFieldEvents',1), ('activeField',False)]:
                o,s=chinese(); o['chineseStates'][i]['dom'][key]=value
                self.assertTrue(runner.parse_output(output('editing',o,s),'textarea','editing')['problems'])
        for i in (9,10):
            o,s=chinese(); o['chineseStates'][i]['dom']['updates'] += 1
            self.assertTrue(runner.parse_output(output('editing',o,s),'textarea','editing')['problems'])

    def test_notice_does_not_accept_keyboard_evidence(self):
        o,s=chinese()
        text=output('viewport').replace(status('viewport',0), record('gboard_chinese_stage',s[0])+status('viewport',0))
        self.assertTrue(runner.parse_output(text,'textarea','viewport')['problems'])

    def test_kotlin_and_dispatch_matrix_contract(self):
        root=HERE.parents[1]
        wrapper=(root/'app/src/androidTest/java/com/wangzan101/mika/woowbot/BotWebExistingTalkBackDeviceTest.kt').read_text()
        for scenario in runner.SCENARIOS:
            self.assertEqual(len(re.findall(r'@Test fun '+runner.selected_method('textarea',scenario)+r'\(',wrapper)),1)
        self.assertIn('assertTrue("This cohort requires the Play APK variant", BuildConfig.PLAY_EDITION)',wrapper)
        workflow=(root/'.github/workflows/play-web-viewport-regression.yml').read_text()
        self.assertIn('  workflow_dispatch:', workflow)
        self.assertIn('branches: [codex/play-web-share-focus-1203, codex/play-web-viewport-location-1205]',workflow)
        self.assertIn('scenario: [editing, viewport-fit, viewport]',workflow)
        self.assertIn('api-level: 35',workflow)
        self.assertIn('target: google_apis_playstore',workflow)
        self.assertIn('--chinese-field textarea --scenario ${{ matrix.scenario }}',workflow)
        self.assertIn(runner.PRODUCT_BASELINE,workflow)

    def test_artifact_cannot_borrow_other_build_or_attempt(self):
        hashes = {'app-debug.apk': 'a' * 64, 'app-androidTest.apk': 'b' * 64}
        source = dict(sourceHead='c' * 40, productSourceBaseline=runner.PRODUCT_BASELINE,
                      apkHashes=hashes, runId='123', runAttempt='1')
        runner.validate_build_source(source, 'c' * 40, hashes, '123', '1')
        for key, value in [('sourceHead', 'd' * 40), ('productSourceBaseline', 'd' * 40),
                           ('apkHashes', {}), ('runId', '124'), ('runAttempt', '2'),
                           ('runId', 123), ('runAttempt', 1)]:
            with self.subTest(key=key, value=value), self.assertRaises(ValueError):
                runner.validate_build_source(dict(source, **{key: value}), 'c' * 40, hashes, '123', '1')
        for key in source:
            missing = dict(source)
            del missing[key]
            with self.subTest(missing=key), self.assertRaises(ValueError):
                runner.validate_build_source(missing, 'c' * 40, hashes, '123', '1')


if __name__ == '__main__':
    unittest.main()

#!/usr/bin/env python3
"""Play-edition QA with real installed TalkBack on a disposable Play-image emulator.

No Google account, downloaded APK, or synthetic reader substitution. An absent
service is an explicit setup failure, not a skipped/passed TalkBack test. This uses
UiAutomation actions while TalkBack runs; it does not verify speech or gestures.
"""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import time

PRODUCT_BASELINE = 'eb864672b04184abecf042f0bbb985fa36551cc5'
PACKAGE = 'com.google.android.marvin.talkback'
COMPONENT = PACKAGE + '/' + PACKAGE + '.TalkBackService'
ADB = ['adb', '-s', 'emulator-5554']
QA = 'io.woowtech.assistant.dev'
SETTINGS = ('enabled_accessibility_services', 'accessibility_enabled', 'touch_exploration_enabled',
            'default_input_method', 'enabled_input_methods', 'selected_input_method_subtype')
CLASS = 'com.wangzan101.mika.woowbot.BotWebExistingTalkBackDeviceTest'
# Fixed integration slice: no editor, panels, history or picker/Home selectors.
EDITING_METHODS = {'textarea': 'actualGboardTraditionalChineseTextareaEditing'}
NOTICE_SCALES = {'viewport': '2.0', 'viewport-fit': '1.0'}
NOTICE_METHODS = {'viewport': 'playLoginNoticeScrollAndCancelPreservesDraft',
                  'viewport-fit': 'playLoginNoticeCancelPreservesDraft'}
SCENARIOS = ('editing', 'viewport-fit', 'viewport')

def selected_method(field, scenario):
    if field != 'textarea' or scenario not in SCENARIOS:
        raise ValueError('Only the three fixed Play textarea integration cases are allowed')
    return EDITING_METHODS[field] if scenario == 'editing' else NOTICE_METHODS[scenario]


def instrumentation_targets(output):
    return re.findall(r'instrumentation:(\S+)/(\S+) \(target=' + re.escape(QA) + r'\)', output)


def validate_build_source(build_source, checkout, apk_hashes, run_id, run_attempt):
    if (not isinstance(build_source, dict) or
            build_source.get('sourceHead') != checkout or
            build_source.get('productSourceBaseline') != PRODUCT_BASELINE or
            build_source.get('apkHashes') != apk_hashes or
            build_source.get('runId') != run_id or
            build_source.get('runAttempt') != run_attempt):
        raise ValueError('Build source, attempt or APK hashes do not match fixed artifact')

GBOARD_INVENTORY_VERSION = '14.2.09.629370537-preload-x86_64'
GBOARD_KEY_DESCRIPTION = 'N'
GBOARD_EXPECTED_CHARACTER = 'N'
TEST_IME_CLASS = 'com.wangzan101.mika.woowbot.TestCompositionInputMethodService'
GBOARD_IME = 'com.google.android.inputmethod.latin/com.android.inputmethod.latin.LatinIME'


def adb(*args, timeout=90):
    # adb shell joins argument strings; quote once for the DEVICE shell, including
    # empty settings and enabled_input_methods values containing subtype semicolons.
    if args and args[0] == 'shell':
        args = ('shell', shlex.join(args[1:]))
    result = subprocess.run([*ADB, *args], capture_output=True, text=True, timeout=timeout)
    if result.returncode:
        raise RuntimeError('emulator command failed: ' + repr(args) + ': ' + result.stderr)
    return result.stdout.strip()


def restore(before):
    errors = []
    for key in SETTINGS:
        try:
            if before[key] == 'null':
                adb('shell', 'settings', 'delete', 'secure', key)
            else:
                adb('shell', 'settings', 'put', 'secure', key, before[key])
        except Exception as error:
            errors.append(type(error).__name__ + ': ' + key)
    for key in SETTINGS:
        try:
            if adb('shell', 'settings', 'get', 'secure', key) != before[key]:
                errors.append('setting did not restore: ' + key)
        except Exception as error:
            errors.append(type(error).__name__ + ': verify ' + key)
    return errors



def restore_font_scale(before):
    errors = []
    try:
        if before == 'null':
            adb('shell', 'settings', 'delete', 'system', 'font_scale')
        else:
            adb('shell', 'settings', 'put', 'system', 'font_scale', before)
        if adb('shell', 'settings', 'get', 'system', 'font_scale') != before:
            errors.append('font_scale did not restore')
    except Exception as error:
        errors.append(type(error).__name__ + ': restore font_scale')
    return errors


SERVICE_PHASES = ('before-WebView', 'product-ready', 'after-assertions', 'after-WebView-cleanup')
CHINESE_STAGES = ('catalog_search', 'search_field', 'traditional_language', 'taiwan_or_layout',
                  'zhuyin_layout', 'save_zhuyin', 'configured_zhuyin', 'activate_zhuyin',
                  'language_download_quiet', 'phonetic_key_ㄋ', 'phonetic_key_ㄧ', 'phonetic_key_ˇ',
                  'candidate_ni', 'phonetic_key_ㄋ', 'phonetic_key_ㄧ', 'phonetic_key_ˇ', 'candidate_ni')


def audit_lifecycle(raw, expected, scenario):
    """Supplement functional audits with exact method-bound service/UI evidence.

    This never turns a failed JUnit method into success. All data are observations
    from the one selected method; no action or retry is performed by this parser.
    """
    errors, phases, stages, receipts = [], [], [], []
    if not isinstance(raw, str) or len(raw.encode('utf-8')) > 8 * 1024 * 1024:
        return {'valid': False, 'errors': ['Invalid or oversized raw output'], 'servicePhases': [], 'chineseStageCount': 0}
    block, active, terminal = {}, False, False

    def unique(pairs):
        obj = {}
        for key, value in pairs:
            if key in obj:
                raise ValueError('duplicate JSON key')
            obj[key] = value
        return obj

    def no_constant(_):
        raise ValueError('nonfinite JSON')

    for line in raw.splitlines():
        match = re.fullmatch(r'INSTRUMENTATION_STATUS: ([^=]+)=(.*)', line)
        if match:
            if terminal or match[1] in block:
                errors.append('Duplicate or post-terminal status field')
            block[match[1]] = match[2]
        if line.startswith('INSTRUMENTATION_CODE:'):
            if block or active or terminal:
                errors.append('Invalid terminal state')
            terminal = True
        match = re.fullmatch(r'INSTRUMENTATION_STATUS_CODE: (-?\d+)', line)
        if not match:
            continue
        code = int(match[1])
        identity = block.get('class', '') + '#' + block.get('test', '')
        if code == 1:
            if active or terminal or identity != expected:
                errors.append('Invalid method start')
            active = identity == expected
        keys = ('existing_talkback_phase', 'gboard_chinese_stage', 'gboard_traditional_chinese')
        if any(key in block for key in keys):
            if (terminal or not active or code != 2 or
                    (('class' in block or 'test' in block) and identity != expected)):
                errors.append('Observation outside exact active method/status2')
            if 'existing_talkback_phase' in block:
                phases.append({key: block.get(key) for key in (
                    'existing_talkback_phase', 'talkback_ready', 'talkback_visible_to_app',
                    'touch_exploration_enabled', 'automation_flags')})
            for key, out, limit in (('gboard_chinese_stage', stages, 192 * 1024),
                                    ('gboard_traditional_chinese', receipts, 440 * 1024)):
                if key in block:
                    try:
                        if len(block[key].encode()) > limit:
                            raise ValueError('receipt cap')
                        value = json.loads(block[key], object_pairs_hook=unique, parse_constant=no_constant)
                        if not isinstance(value, dict):
                            raise ValueError('object required')
                        out.append(value)
                    except (ValueError, RecursionError):
                        errors.append('Malformed or oversized ' + key)
        if code in (0, -1, -2, -3, -4):
            active = False
        block = {}
    if block or active or not terminal:
        errors.append('Incomplete lifecycle framing')
    if ([p['existing_talkback_phase'] for p in phases] != list(SERVICE_PHASES) or
            any(p['talkback_ready'] != 'true' or p['talkback_visible_to_app'] != 'true' or
                p['touch_exploration_enabled'] != 'true' or p['automation_flags'] != '1' for p in phases)):
        errors.append('Four exact bound TalkBack phases required')
    if scenario == 'editing':
        try:
            if len(receipts) != 1 or len(stages) != len(CHINESE_STAGES):
                raise ValueError('one Chinese receipt and 17 stages required')
            o = receipts[0]
            required = dict(phase='complete', status='observed', manualConnections=0, webTextInjection=False,
                searchTextIsSetupOnly=True, typingAttempts=8, phoneticKeyAttempts=6, phoneticKeyActions=6,
                candidateAttempts=2, candidateActions=2, languageSwitchAttempts=1, languageSwitchActions=1,
                chineseStageCount=17, repeatClickAttempts=1, reopenClickAttempts=1,
                configuredLanguageUiVerified=True, languageSelectionVerified=True, committedChineseVerified=True,
                committedDraftReopenVerified=True, sameWebViewAndDocumentAfterReturn=True)
            if any(type(o.get(k)) is not type(v) or o[k] != v for k, v in required.items()):
                raise ValueError('Chinese action count or functional evidence mismatch')
            restore_state = o.get('automationRestore', {})
            if (restore_state.get('verified') is not True or
                    any(k.endswith('ErrorType') for k in restore_state)):
                raise ValueError('UiAutomation restoration unverified')
            for i, stage in enumerate(stages):
                screen = stage.get('screen', {})
                if (stage.get('stage') != CHINESE_STAGES[i] or type(stage.get('sequence')) is not int or
                        stage['sequence'] != i or stage.get('status') != 'observed' or
                        'failureType' in stage or screen.get('complete') is not True):
                    raise ValueError('Incomplete or unordered Chinese stage')
                action = screen.get('action')
                if action is not None and (type(action.get('attempts')) is not int or
                        action['attempts'] != 1 or action.get('accepted') is not True):
                    raise ValueError('Chinese action refused or repeated')
                if stage['stage'] == 'search_field' and (screen.get('setupSearchText') != 'Chinese' or
                        type(screen.get('setTextAttempts')) is not int or screen['setTextAttempts'] != 1 or
                        screen.get('setTextAccepted') is not True):
                    raise ValueError('Setup-only search not observed')
                symbol = stage['stage'].removeprefix('phonetic_key_')
                if stage['stage'].startswith('phonetic_key_') or stage['stage'] == 'candidate_ni':
                    action = screen['action']
                    if type(action.get('actionIndex')) is not int:
                        raise ValueError('Action index must be an integer')
                    targets = [n for n in screen['nodes'] if type(n.get('index')) is int and n['index'] == action['actionIndex']]
                    if len(targets) != 1:
                        raise ValueError('Unique actual key/candidate target missing')
                    node = targets[0]
                    if node.get('visible') is not True or node.get('enabled') is not True or 16 not in node.get('actions', []):
                        raise ValueError('Key/candidate was not actionable')
                    if symbol in ('ㄋ', 'ㄧ', 'ˇ'):
                        spoken, resource = {'ㄋ': ('讷', 'key_pos_2_1'), 'ㄧ': ('衣', 'key_pos_1_6'),
                                            'ˇ': ('三聲', 'key_pos_0_2')}[symbol]
                        if (screen.get('requestedSymbol') != symbol or node.get('description') != spoken or
                                node.get('resource') != 'com.google.android.inputmethod.latin:id/' + resource):
                            raise ValueError('Observed phonetic key identity mismatch')
                    elif (screen.get('expectedCandidateCharacter') != '你' or not any(
                            isinstance(v, str) and (v in ('你', '你好的你') or v.startswith(('你,', '你，')))
                            for v in (node.get('text'), node.get('description')))):
                        raise ValueError('Observed candidate identity mismatch')
            quiet = o['languageDownloadAdmission']
            samples = quiet['observations']
            if (quiet.get('quietUiObserved') is not True or quiet.get('modelReadinessProven') is not False or
                    type(quiet.get('typingAttempts')) is not int or quiet['typingAttempts'] != 0 or
                    type(quiet.get('elapsedMs')) is not int or not 20000 <= quiet['elapsedMs'] <= 120000 or
                    not 3 <= len(samples) <= 128 or [s.get('quietSamples') for s in samples[-3:]] != [1, 2, 3] or
                    any(s.get('internetValidated') is not True or s.get('zhuyinLayoutVisible') is not True or
                        s.get('pendingDownloadNotice') is not False or s['elapsedMs'] < 20000 for s in samples[-3:]) or
                    any(samples[i]['elapsedMs'] - samples[i-1]['elapsedMs'] < 900 for i in range(1, len(samples)))):
                raise ValueError('Bounded quiet-language admission missing')
            verify_chinese_states(o)
        except (KeyError, IndexError, TypeError, AttributeError, ValueError) as failure:
            errors.append('Chinese context invalid: ' + (str(failure) if isinstance(failure, ValueError) else type(failure).__name__))
    elif stages or receipts:
        errors.append('Notice method contains unrelated keyboard receipts')
    return {'valid': not errors, 'errors': errors, 'servicePhases': phases, 'chineseStageCount': len(stages)}


def verify_chinese_states(o):
    names = ('beforeLanguageSwitch', 'beforeKeys', 'afterKey_ㄋ', 'afterKey_ㄧ', 'afterKey_ˇ',
             'beforeRepeatClick', 'immediatelyBeforeRepeatClick', 'afterRepeatClick',
             'candidateCommitted', 'hiddenCommittedDraft', 'reopenedCommittedDraft')
    states = o['chineseStates']
    if [s['name'] for s in states] != list(names):
        raise ValueError('Eleven exact Chinese states required')
    counts = ('starts', 'updates', 'ends', 'inputs', 'focusout', 'documentFocusout', 'submitCount', 'buttonCount')
    doms = {s['name']: s['dom'] for s in states}
    for dom in [o['domBefore'], o['domAfterReturn'], *doms.values()]:
        if (dom.get('fieldId') != 'composer' or dom.get('fieldKind') != 'textarea' or
                dom.get('otherFieldEmpty') is not True or type(dom.get('otherFieldEvents')) is not int or dom['otherFieldEvents'] != 0 or
                dom.get('valueTruncated') is not False or any(k in dom for k in ('activeEditor', 'textareaEmpty')) or
                any(type(dom.get(k)) is not int or dom[k] < 0 for k in counts) or dom['submitCount'] != 0 or dom['buttonCount'] != 0):
            raise ValueError('Selected/other field or counters mismatch')
    for dom in [o['domBefore'], *doms.values()]:
        if dom.get('activeField') is not True or dom.get('documentFocused') is not True:
            raise ValueError('Chinese field lost focus')
    for dom in (o['domBefore'], o['domAfterReturn']):
        if dom.get('value') != '' or type(dom.get('valueLength')) is not int or dom['valueLength'] != 0 or any(
                dom[k] != 0 for k in ('starts', 'updates', 'ends', 'inputs')):
            raise ValueError('Settings typed into the synthetic field')
    if doms['beforeLanguageSwitch']['value'] != '':
        raise ValueError('Nonempty initial Chinese draft')
    for a, b in (('beforeLanguageSwitch', 'beforeKeys'), ('immediatelyBeforeRepeatClick', 'afterRepeatClick'),
                 ('candidateCommitted', 'hiddenCommittedDraft'), ('hiddenCommittedDraft', 'reopenedCommittedDraft')):
        if any(doms[a][k] != doms[b][k] for k in ('value', 'valueLength') + counts):
            raise ValueError('Draft or events changed across action boundary')
    for name in names[-3:]:
        d = doms[name]
        if d['value'] != '你' or type(d.get('valueLength')) is not int or d['valueLength'] != 1 or d['inputs'] < 1 or d['starts'] != d['ends']:
            raise ValueError('Committed Chinese draft not preserved')
    lookup = o['fieldLookup']
    if (lookup.get('fieldId') != 'composer' or lookup.get('fieldKind') != 'textarea' or
            lookup.get('complete') is not True or lookup.get('truncated') is not False or
            type(lookup.get('matchingNodes')) is not int or lookup['matchingNodes'] != 1 or
            type(lookup.get('visitedNodes')) is not int or not 1 <= lookup['visitedNodes'] <= 256 or
            type(lookup.get('queryElapsedMs')) is not int or not 0 <= lookup['queryElapsedMs'] <= 12000 or
            type(o.get('fieldWindowId')) is not int or o['fieldWindowId'] < 0 or
            type(o.get('nativeWindowId')) is not int or o['fieldWindowId'] != o['nativeWindowId']):
        raise ValueError('Selected field/window lookup unverified')


def parse_output(output, chinese_field='textarea', scenario='editing'):
    if scenario not in SCENARIOS:
        raise ValueError('Unknown keyboard scenario')
    spec = importlib.util.spec_from_file_location('results', '.github/scripts/web-share-results.py')
    parser = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(parser)
    expected = {CLASS + '#' + selected_method(chinese_field, scenario)}
    observed, problems = parser.parse_results(output, expected)
    result = {'expected': sorted(expected), 'observed': observed,
              'missingMethods': sorted(expected - set(observed)), 'problems': problems}
    if scenario == 'editing':
        spec = importlib.util.spec_from_file_location('editing_results', '.github/scripts/gboard-editing-results.py')
        audit = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(audit)
        result['editingAudit'] = audit.audit(output, chinese_field)
        if not result['editingAudit']['valid']:
            problems.extend(result['editingAudit']['errors'])
    if scenario in ('viewport', 'viewport-fit'):
        spec = importlib.util.spec_from_file_location('notice_results', '.github/scripts/play-notice-results.py')
        audit = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(audit)
        result['noticeAudit'] = audit.audit(output, scenario)
        if not result['noticeAudit']['valid']:
            problems.extend(result['noticeAudit']['errors'])
    lifecycle = audit_lifecycle(output, next(iter(expected)), scenario)
    result['integrationAudit'] = lifecycle
    problems.extend(lifecycle['errors'])
    return result


def stop_qa():
    # Only the disposable QA package. Stopping host adb alone leaves am instrument alive.
    errors = []
    try:
        adb('shell', 'am', 'force-stop', QA)
    except Exception as error:
        errors.append(type(error).__name__ + ': stop QA')
    for _ in range(5):
        try:
            processes = adb('shell', 'ps', '-A', '-o', 'NAME').splitlines()
            if not processes or processes[0].strip() != 'NAME':
                raise RuntimeError('Invalid process list')
            process_gone = not any(p == QA or p.startswith(QA + ':') for p in processes)
            state = adb('shell', 'dumpsys', 'activity', 'processes', QA)
            if not state.startswith('ACTIVITY MANAGER RUNNING PROCESSES (dumpsys activity processes)'):
                raise RuntimeError('Unknown or incomplete activity dump')
            # API35 processes <package> includes dumpActiveInstruments filtered by
            # target or instrumentation package. No section means none, only after
            # validating the real dump header (unknown commands may exit zero).
            instrument_gone = '  Active instrumentation:' not in state
            if process_gone and instrument_gone:
                return {'stopped': True, 'errors': errors}
        except Exception as error:
            errors.append(type(error).__name__ + ': verify QA stop')
        time.sleep(1)
    return {'stopped': False, 'errors': errors}


def main(apk_dir, chinese_field='textarea', scenario='editing'):
    if scenario not in SCENARIOS:
        raise ValueError('Unknown keyboard scenario')
    method = selected_method(chinese_field, scenario)
    if os.environ.get('GITHUB_ACTIONS') != 'true':
        raise RuntimeError('GitHub disposable emulator required; refusing local/physical execution')
    receipt = {'workflowHead': os.environ['GITHUB_SHA'], 'apkSourceHead': os.environ['GITHUB_SHA'],
               'productSourceBaseline': PRODUCT_BASELINE, 'distribution': 'play', 'qaPackage': QA,
               'scope': ('real TalkBack service plus stock Gboard Traditional Chinese, AX selection/paste, '
                         'real-key replacement and draft reopening; not clipboard menu, emoji picker, gestures, speech or POCO'
                         if scenario == 'editing' else
                         'real TalkBack service plus stock Gboard Traditional Chinese configuration and semantic key/candidate/reopen candidate; not gestures, speech or POCO'),
               'gboardPrivatePreferencesRestored': False, 'disposableAvdRequired': True,
               'chineseField': chinese_field, 'scenario': scenario, 'selectedMethod': CLASS + '#' + method,
               'setupComplete': False, 'testsStarted': False, 'settingsWritten': False}
    if scenario in NOTICE_SCALES:
        receipt['scope'] = ('portrait native notice scroll and browser confirmation cancellation with a seeded '
                            'synthetic draft and actual IME at font scale ' + NOTICE_SCALES[scenario] +
                            '; not keyboard typing, landscape or external login')
    before = None
    font_before = None
    test_ime = None
    test_package = None
    phase = 'emulator_admission'
    exit_code = 1
    try:
        checkout = subprocess.check_output(['git', 'rev-parse', 'HEAD'], text=True).strip()
        if checkout != os.environ['GITHUB_SHA']:
            raise RuntimeError('Workflow and checked-out source differ')
        receipt['checkoutHead'] = checkout
        if adb('shell', 'getprop', 'ro.kernel.qemu') != '1' or adb('shell', 'getprop', 'ro.build.version.sdk') != '35':
            raise RuntimeError('Only the fresh API 35 emulator is allowed')
        receipt['fingerprint'] = adb('shell', 'getprop', 'ro.build.fingerprint')
        receipt['webview'] = adb('shell', 'dumpsys', 'webviewupdate')
        receipt['talkBackInstalled'] = ('package:' + PACKAGE) in adb('shell', 'pm', 'list', 'packages', PACKAGE).splitlines()
        if not receipt['talkBackInstalled']:
            raise RuntimeError('Official Play emulator has no preinstalled TalkBack; no tests executed')
        phase = 'service_identity'
        info = adb('shell', 'dumpsys', 'package', PACKAGE)
        receipt['talkBackVersion'] = re.findall(r'^\s*versionName=(.+)$', info, re.M)
        declared = adb('shell', 'cmd', 'package', 'query-services', '--brief', '--components',
                       '-a', 'android.accessibilityservice.AccessibilityService', '-p', PACKAGE).splitlines()
        # PackageManager flattens a same-package service as package/.Class.
        # Normalize only that documented component form, then require exact identity.
        components = [package + '/' + (package + service if service.startswith('.') else service)
                      for line in declared if '/' in line for package, service in [line.split('/', 1)]]
        receipt['declaredServices'] = components
        if components.count(COMPONENT) != 1:
            raise RuntimeError('Expected exactly one official TalkBack service component')
        apks = list(Path(apk_dir).rglob('*.apk'))
        apps = [p for p in apks if p.name.endswith('-debug.apk')]
        tests = [p for p in apks if p.name.endswith('-androidTest.apk')]
        if len(apps) != 1 or len(tests) != 1:
            raise RuntimeError('Expected exactly one fixed app and test APK')
        receipt['apkHashes'] = {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in apks}
        build_source = json.loads((Path(apk_dir) / 'build-source.json').read_text())
        validate_build_source(build_source, receipt['checkoutHead'], receipt['apkHashes'],
                              os.environ['GITHUB_RUN_ID'], os.environ['GITHUB_RUN_ATTEMPT'])
        receipt['buildSource'] = build_source
        phase = 'qa_install'
        for apk in (apps[0], tests[0]):
            if 'Success' not in adb('install', '-r', '-t', str(apk), timeout=180):
                raise RuntimeError('QA APK installation failed')
        matches = instrumentation_targets(adb('shell', 'pm', 'list', 'instrumentation'))
        if len(matches) != 1:
            raise RuntimeError('Expected only the isolated QA instrumentation target')
        before = {key: adb('shell', 'settings', 'get', 'secure', key) for key in SETTINGS}
        receipt['settingsBefore'] = dict(before)
        if before['enabled_accessibility_services'] not in ('null', '') or before['accessibility_enabled'] not in ('null', '0'):
            raise RuntimeError('Fresh emulator unexpectedly has an enabled service; refusing to replace it')
        if before['default_input_method'] in ('null', ''):
            raise RuntimeError('Original selected keyboard missing; cannot guarantee restoration')
        test_package = matches[0][0]
        if test_package != QA + '.test':
            raise RuntimeError('Unexpected test APK package')
        test_ime = test_package + '/' + TEST_IME_CLASS
        receipt['originalIme'] = before['default_input_method']
        receipt['testImeTouched'] = False
        receipt['testImeSelected'] = False
        phase = 'stock_gboard_admission'
        if before['default_input_method'] != GBOARD_IME:
            raise RuntimeError('Fresh stock Gboard is not selected; no automatic keyboard change')
        if test_ime in adb('shell', 'ime', 'list', '-s').splitlines():
            raise RuntimeError('Synthetic test IME must remain disabled for Gboard observation')
        receipt['syntheticImeDisabledVerified'] = True
        receipt['stockGboardSelected'] = True
        info = adb('shell', 'dumpsys', 'package', 'com.google.android.inputmethod.latin')
        receipt['gboardVersion'] = re.findall(r'^\s*versionName=(.+)$', info, re.M)
        if len(receipt['gboardVersion']) != 1:
            raise RuntimeError('Cannot identify the single installed stock Gboard version')
        if receipt['gboardVersion'] != [GBOARD_INVENTORY_VERSION]:
            raise RuntimeError('Stock Gboard version differs from the fixed selector inventory')
        receipt['keyboardSelector'] = {'description': GBOARD_KEY_DESCRIPTION,
            'expectedCharacter': GBOARD_EXPECTED_CHARACTER, 'inventoryRun': 47257664800,
            'inventorySource': '906a5855927a4d857a17a4f8c7865815e3ffb548'}
        if scenario in NOTICE_SCALES:
            phase = 'notice_font_scale'
            font_before = adb('shell', 'settings', 'get', 'system', 'font_scale')
            receipt['fontScaleBefore'] = font_before
            receipt['fontScaleRequested'] = NOTICE_SCALES[scenario]
            # Fresh AVD only; instrumented view independently checks the applied config.
            adb('shell', 'settings', 'put', 'system', 'font_scale', NOTICE_SCALES[scenario])
            if adb('shell', 'settings', 'get', 'system', 'font_scale') != NOTICE_SCALES[scenario]:
                raise RuntimeError('Notice font-scale setting not applied')
        phase = 'service_enable'
        receipt['settingsWritten'] = True
        adb('shell', 'settings', 'put', 'secure', 'enabled_accessibility_services', COMPONENT)
        adb('shell', 'settings', 'put', 'secure', 'accessibility_enabled', '1')
        deadline = time.monotonic() + 45
        while time.monotonic() < deadline:
            state = adb('shell', 'dumpsys', 'accessibility')
            if PACKAGE in state and 'touchExplorationEnabled=true' in state:
                break
            time.sleep(1)
        else:
            Path('talkback-service-setup.txt').write_text(state)
            raise RuntimeError('TalkBack did not become ready within the fixed setup deadline')
        # Instrumentation independently verifies bound service identity, spoken-feedback
        # capability, touch exploration, and unchanged settings before/after each method.
        receipt['setupComplete'] = True
        phase = 'instrumentation'
        receipt['testsStarted'] = True
        selectors = CLASS + '#' + method
        ime_args = ['-e', 'observeGboardKeyboard', 'true', '-e', 'gboardProbeFreshEmulator', 'true',
                    '-e', 'gboardProbeSyntheticImeDisabled', 'true',
                    '-e', 'gboardLanguageInventory', 'true', '-e', 'gboardChineseDisposable', 'true',
                    '-e', 'expectedGboardKeyDescription', GBOARD_KEY_DESCRIPTION,
                    '-e', 'expectedGboardCharacter', GBOARD_EXPECTED_CHARACTER]
        if scenario == 'editing':
            ime_args.extend(['-e', 'gboardEditingDisposable', 'true'])
        if scenario in NOTICE_SCALES:
            ime_args.extend(['-e', 'observePlayNoticeViewport', 'true', '-e', 'playNoticeFreshEmulator', 'true',
                             '-e', 'playNoticeFontScale', NOTICE_SCALES[scenario]])
        run = subprocess.run([*ADB, 'shell', 'am', 'instrument', '-w', '-r', '-e', 'class', selectors,
                              '-e', 'observeExistingTalkBack', 'true', '-e', 'expectedProductWebView', 'preserving',
                              *ime_args,
                              '/'.join(matches[0])], capture_output=True, text=True, timeout=900)
        output = run.stdout + run.stderr
        receipt['instrumentationProcess'] = {'returnCode': run.returncode,
            'stdoutBytes': len(run.stdout.encode()), 'stderrBytes': len(run.stderr.encode())}
        Path('talkback-instrumentation.txt').write_text(output)
        phase = 'result_validation'
        receipt.update(parse_output(output, chinese_field, scenario))
        if run.returncode != 0:
            receipt['problems'].append('Instrumentation process exit=' + str(run.returncode))
            # Fresh synthetic AVD only. Read bounded crash diagnostics before cleanup;
            # do not restart, retry, or reinterpret an incomplete method as passed.
            try:
                crash = subprocess.run([*ADB, 'logcat', '-d', '-b', 'crash', '-t', '200'],
                                       capture_output=True, text=True, timeout=15)
                data = crash.stdout.encode()
                receipt['crashDiagnostic'] = {'returnCode': crash.returncode,
                    'bytes': len(data), 'truncated': len(data) > 256 * 1024}
                Path('talkback-crash.txt').write_bytes(data[:256 * 1024])
            except Exception as error:
                receipt['crashDiagnostic'] = {'errorType': type(error).__name__}
        exit_code = int(bool(receipt['problems']))
    except subprocess.TimeoutExpired as error:
        def text(data): return data.decode(errors='replace') if isinstance(data, bytes) else (data or '')
        partial = text(error.stdout) + text(error.stderr)
        Path('talkback-timeout-' + phase + '.txt').write_text(partial)
        receipt['timeoutPhase'] = phase
        if phase == 'instrumentation':
            receipt.update(parse_output(partial, chinese_field, scenario))
        receipt['error'] = 'Bounded emulator command or instrumentation timeout; no retry'
    except Exception as error:
        receipt['error'] = str(error)
    finally:
        if receipt['testsStarted']:
            receipt['qaCleanup'] = stop_qa()
            if not receipt['qaCleanup']['stopped'] or receipt['qaCleanup']['errors']:
                exit_code = 1
        if before is not None and receipt['settingsWritten']:
            receipt['restorationErrors'] = restore(before)
            receipt['settingsRestored'] = not receipt['restorationErrors']
            if receipt['restorationErrors']:
                exit_code = 1
        if font_before is not None:
            receipt['fontScaleRestorationErrors'] = restore_font_scale(font_before)
            receipt['fontScaleRestored'] = not receipt['fontScaleRestorationErrors']
            if not receipt['fontScaleRestored']:
                exit_code = 1
        receipt['exitCode'] = exit_code
        Path('talkback-receipt.json').write_text(json.dumps(receipt, ensure_ascii=False, indent=2) + '\n')
        print(json.dumps({k: receipt.get(k) for k in ('talkBackInstalled', 'setupComplete', 'testsStarted', 'settingsRestored', 'error', 'exitCode')}))
    return exit_code


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('apk_dir')
    parser.add_argument('--chinese-field', choices=tuple(EDITING_METHODS), default='textarea')
    parser.add_argument('--scenario', choices=SCENARIOS, default='editing')
    args = parser.parse_args()
    raise SystemExit(main(args.apk_dir, args.chinese_field, args.scenario))

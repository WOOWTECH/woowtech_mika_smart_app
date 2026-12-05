#!/usr/bin/env python3
"""Offline audit: a fully observed target failure is eligible, never passed.

The cbe warm validator is reused only for unchanged identity/cleanup/focus contracts.
No snapshot sidechannel or query-history admission is used by this experiment.
"""
import copy
import hashlib
import importlib.util
import json
from pathlib import Path
import re

HERE = Path(__file__).resolve().parent
SELECTOR = 'com.wangzan101.mika.woowbot.BotWebHostDwellDeviceTest#textareaActionClickAfterElevenHosts'
KEY = 'webview_host_dwell'
CAP = 128 * 1024
ARMS = ('immediate', 'dwell9000')
SCOPE = 'warm_predecessor_ready_to_close_dwell_not_original_method_replay'
FIXTURE_SHA = 'af5256332d4ee294cdaf901020329abc3be3b14db9e180192902ff714af5c9c1'
PACKAGE = 'io.woowtech.agent.pocomediaqa'


def module(filename):
    spec = importlib.util.spec_from_file_location('host_dwell_' + filename, HERE / filename)
    result = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(result)
    return result


BASE = module('web-process-lifetime.py')
SHARE = module('web-share-results.py')


def need(value, message):
    if not value:
        raise ValueError(message)


def integer(value, low=0, high=2**63 - 1):
    return type(value) is int and low <= value <= high


def token(value):
    return type(value) is str and re.fullmatch('[0-9a-f-]{36}', value) is not None


def unique_object(pairs):
    out = {}
    for key, value in pairs:
        need(key not in out, 'duplicate JSON key')
        out[key] = value
    return out


def bound_record(raw):
    fields, records = {}, []
    active, pending, ended = None, None, False
    for line in raw.splitlines():
        match = re.fullmatch(r'INSTRUMENTATION_STATUS: (class|test)=(.*)', line)
        if match:
            need(match[1] not in fields, 'duplicate method field')
            fields[match[1]] = match[2]
        if line.startswith('INSTRUMENTATION_STATUS: ' + KEY + '='):
            need(not ended and active == SELECTOR and pending is None, 'receipt outside active method')
            pending = line.split('=', 1)[1]
            need(len(pending.encode()) <= CAP, 'receipt cap')
        code = re.fullmatch(r'INSTRUMENTATION_STATUS_CODE: (-?\d+)', line)
        if code:
            method = fields.get('class', '') + '#' + fields.get('test', '')
            if pending is not None:
                need(code[1] == '2' and active == SELECTOR and not ended, 'receipt not status2')
                need(not fields or method == SELECTOR, 'receipt method mismatch')
                records.append(json.loads(pending, object_pairs_hook=unique_object,
                                          parse_constant=lambda _: (_ for _ in ()).throw(ValueError('nonfinite JSON'))))
                pending = None
            if code[1] == '1':
                active = method
            elif code[1] != '2':
                active = None
            fields = {}
        if line.startswith('INSTRUMENTATION_CODE:'):
            need(pending is None, 'unsettled receipt at terminal')
            ended, active = True, None
    need(pending is None and len(records) == 1, 'missing/duplicate/unsettled receipt')
    return records[0]


def sample(s, fixture, idle=False):
    need(type(s) is dict, 'sample object')
    for k in ('complete', 'rootPackageMatched', 'nativeWindowMatched', 'readerVisibleToHost'):
        need(s.get(k) is True, 'sample ' + k)
    need(s.get('truncated') is False, 'truncated sample')
    need(integer(s.get('elapsedRealtimeMs')) and integer(s.get('durationMs'), 0, 999), 'sample timing')
    need(integer(s.get('windowId')) and integer(s.get('nodes'), 1, 256), 'sample window/nodes')
    need(integer(s.get('webNodes'), 1, s['nodes']), 'WebView nodes')
    for k in ('editableNodes', 'buttonNodes', 'textareaMatches'):
        need(integer(s.get(k), 0, s['nodes']), 'sample ' + k)
    need(s['textareaMatches'] <= s['editableNodes'], 'target counts')
    children = s.get('webChildren')
    need(type(children) is list and len(children) == s['webNodes'] and
         all(integer(n, 0, 256) for n in children), 'WebView child counts')
    need(s.get('fixtureSha256') == fixture and s.get('providerPackage') == 'com.android.webview' and
         s.get('providerVersion') == '124.0.6367.219', 'fixture/provider changed')
    native, dom = s.get('native', {}), s.get('dom', {})
    for k in ('attached', 'shown', 'windowFocus', 'imeKnown'):
        need(native.get(k) is True, 'native ' + k)
    for k in ('imeVisible', 'viewFocus'):
        need(type(native.get(k)) is bool, 'native boolean ' + k)
    need(integer(native.get('windowId')) and native['windowId'] == s['windowId'] and
         integer(native.get('width'), 1) and integer(native.get('height'), 1), 'native window/layout')
    need(dom.get('ready') is True and dom.get('composerEmpty') is True and dom.get('editorEmpty') is True, 'DOM ready/content')
    need(type(dom.get('hasFocus')) is bool and dom.get('active') in ('BODY', 'composer', 'editor'), 'DOM focus')
    for k in ('events', 'trace', 'composerFocusin', 'focusout', 'submitCount', 'buttonCount'):
        need(integer(dom.get(k)), 'DOM counter ' + k)
    if idle:
        need(dom['active'] == 'BODY' and native['imeVisible'] is False and
             all(dom[k] == 0 for k in ('events', 'trace', 'composerFocusin', 'focusout', 'submitCount', 'buttonCount')), 'idle state')


def validate(r, arm):
    need(type(r) is dict and arm in ARMS and r.get('arm') == arm and r.get('scope') == SCOPE, 'arm/scope')
    need(r.get('fixtureSha256') == FIXTURE_SHA and r.get('targetObservationComplete') is True, 'fixture/target observation')
    normalized = copy.deepcopy(r)
    normalized.update(arm='warm', scope='eleven_no_input_hosts_not_original_method_replay')
    verified = BASE.validate_record(normalized, 'warm')
    need(type(r.get('errorTypes')) is list and len(r['errorTypes']) <= 16 and
         all(type(x) is str and re.fullmatch(r'[A-Za-z_$][A-Za-z0-9_$]{0,95}', x) for x in r['errorTypes']), 'error types')
    boundary = r['boundary']
    need(type(boundary.get('polls')) is int and boundary['polls'] == 20 and
         integer(boundary.get('startElapsedRealtimeMs')), 'fixed boundary')
    need(boundary.get('before') == boundary['after'], 'warm lifetime changed at boundary')
    need(type(boundary['after'].get('deathAtElapsedRealtimeMs')) is int, 'death timestamp type')
    previous_end = -1
    for index, cycle in enumerate(r['cycles'], 1):
        for k in ('startMs', 'endMs', 'elapsedMs', 'pollCount'):
            need(integer(cycle.get(k)), 'cycle ' + k)
        need(cycle['elapsedMs'] == cycle['endMs'] - cycle['startMs'] and
             cycle['startMs'] >= previous_end, 'cycle time/order')
        previous_end = cycle['endMs']
        ready = cycle['ready']
        sample(ready, r['fixtureSha256'], idle=True)
        obs = cycle.get('observations')
        need(type(obs) is dict, 'per-host observations missing')
        keys = ['ready'] if index < 12 else ['ready', 'beforeAction'] + (['afterAction'] if 'afterAction' in cycle else [])
        need(set(obs) == set(keys), 'phase set')
        need(integer(cycle['pollCount'], 1, 512) and
             cycle['pollCount'] == sum(o.get('polls', -1000) for o in obs.values()), 'poll accounting')
        end = cycle['startMs']
        for key in keys:
            o = obs[key]
            need(type(o) is dict and integer(o.get('polls'), 1, 512) and
                 integer(o.get('completedPolls'), 1, 512) and o['polls'] == o['completedPolls'], 'incomplete poll delivery')
            for k in ('incompletePolls', 'loadingPolls', 'missingPolls'):
                need(integer(o.get(k), 0, o['polls']), 'poll classification ' + k)
            for k in ('startMs', 'endMs', 'elapsedMs', 'timeoutMs'):
                need(integer(o.get(k)), 'phase clock ' + k)
            need(o['timeoutMs'] == (8000 if key == 'afterAction' else 35000) and
                 o['startMs'] >= end and o['endMs'] >= o['startMs'] and
                 o['elapsedMs'] == o['endMs'] - o['startMs'] and o['endMs'] <= cycle['endMs'], 'phase timing')
            end = o['endMs']
            need(type(o.get('conditionMet')) is bool, 'condition type')
            if key == 'ready' or r['targetStatus'] == 'passed' or index < 12:
                need(o['conditionMet'] is True, 'phase not reached')
            if o['conditionMet']:
                need(o['elapsedMs'] < o['timeoutMs'], 'late condition')
            else:
                need(o['elapsedMs'] >= o['timeoutMs'], 'shortened timeout')
            last = cycle[key]
            sample(last, r['fixtureSha256'], idle=key != 'afterAction')
            need(last['windowId'] == ready['windowId'], 'host window changed')
            need(o['startMs'] <= last['elapsedRealtimeMs'] <=
                 last['elapsedRealtimeMs'] + last['durationMs'] <= o['endMs'], 'sample outside phase')
            if o['missingPolls']:
                for name in ('firstMissing', 'lastMissing'):
                    missing = o.get(name)
                    sample(missing, r['fixtureSha256'], idle=key != 'afterAction')
                    need(missing['windowId'] == ready['windowId'], 'missing sample from other host window')
                    need(missing['editableNodes'] == missing['buttonNodes'] == missing['textareaMatches'] == 0,
                         'missing observation contains controls')
                    need(o['startMs'] <= missing['elapsedRealtimeMs'] <=
                         missing['elapsedRealtimeMs'] + missing['durationMs'] <= o['endMs'], 'missing observation clock')
                need(o['firstMissing']['elapsedRealtimeMs'] <= o['lastMissing']['elapsedRealtimeMs'], 'missing order')
                if o['missingPolls'] == 1:
                    need(o['firstMissing'] == o['lastMissing'], 'single missing observation changed')
            else:
                need('firstMissing' not in o and 'lastMissing' not in o, 'unaccounted missing sample')
            if last['editableNodes'] == last['buttonNodes'] == 0:
                need(o['missingPolls'] > 0 and o['lastMissing'] == last, 'last missing sample lost')
        if index < 12:
            d = cycle.get('dwell', {})
            for k in ('requestedMs', 'startMs', 'endMs', 'actualMs', 'pollsBefore', 'pollsAfter'):
                need(integer(d.get(k)), 'dwell ' + k)
            need(d['requestedMs'] == (9000 if arm == 'dwell9000' else 0) and
                 d['startMs'] >= end and d['endMs'] <= cycle['endMs'] and
                 d['actualMs'] == d['endMs'] - d['startMs'] >= d['requestedMs'], 'dwell duration')
            need(d['pollsBefore'] == d['pollsAfter'] == cycle['pollCount'], 'query during dwell')
        else:
            need('dwell' not in cycle, 'target dwell changed')
            need(cycle['actionAttempts'] == r['actionAttempts'], 'target attempts')
            if r['actionAttempts']:
                need(obs['beforeAction']['conditionMet'] is True and cycle['beforeAction']['textareaMatches'] == 1,
                     'action without unique target')
                need(cycle.get('actionAccepted') is r['actionAccepted'], 'action result mismatch')
        if index == 11:
            need(boundary['startElapsedRealtimeMs'] >= cycle['endMs'], 'boundary before close')
        if index == 12:
            need(cycle['startMs'] >= boundary['startElapsedRealtimeMs'] + boundary['actualDelayMs'], 'target before boundary')
    target = r['cycles'][-1]
    if not verified['targetPassed']:
        need(bool(r['errorTypes']), 'failed without error')
        phase = target.get('failurePhase')
        need(type(target.get('errorType')) is str and target['errorType'] in r['errorTypes'], 'target error')
        need(phase in ('target_readiness', 'target_action_click', 'target_dom_focus'), 'not a target observation failure')
        if phase == 'target_readiness':
            need(r['actionAttempts'] == 0 and r['actionAccepted'] is None and
                 target['observations']['beforeAction']['conditionMet'] is False and 'afterAction' not in target,
                 'readiness failure with action/recovery')
        elif phase == 'target_action_click':
            need(r['actionAttempts'] == 1 and r['actionAccepted'] is False and 'afterAction' not in target, 'click failure')
        else:
            need(r['actionAttempts'] == 1 and r['actionAccepted'] is True and 'afterAction' in target, 'focus failure')
    return verified


def audit(raw, arm):
    observed, problems = SHARE.parse_results(raw, {SELECTOR})
    result = dict(valid=False, contrastEligible=False, targetPassed=False, observed=observed, errors=[], problems=problems)
    try:
        record = bound_record(raw)
        result['record'] = record
        verified = validate(record, arm)
        need(observed == {SELECTOR: 'passed' if verified['targetPassed'] else 'failed'}, 'JUnit/receipt mismatch')
        allowed = {SELECTOR + ': failed', 'JUnit reported assertion failures'} if not verified['targetPassed'] else set()
        need(not any(p not in allowed for p in problems), 'instrumentation incomplete')
        result.update(valid=True, contrastEligible=True, targetPassed=verified['targetPassed'], provider=verified['provider'])
    except (ValueError, KeyError, TypeError, AttributeError) as error:
        result['errors'].append(str(error))
    return result


def audit_receipt(receipt, raw, arm, source):
    """Replay raw; bind one fixed source, APK pair, provider, arm and verified cleanup."""
    need(type(source) is str and re.fullmatch('[a-f0-9]{40}', source) and receipt.get('source') == source, 'source')
    need(receipt.get('arm') == arm and arm in ARMS, 'runner arm')
    need(receipt.get('rawSHA256') == hashlib.sha256(raw.encode()).hexdigest(), 'raw hash')
    need(type(receipt.get('exitCode')) is int and receipt['exitCode'] == 0, 'command exit')
    need(receipt.get('runnerErrors') == [] and receipt.get('priorSettingsCaptured') is True, 'runner errors/settings')
    env = receipt.get('environment', {})
    need(env.get('sdk') == '35' and type(env.get('fingerprint')) is str and bool(env['fingerprint']), 'environment')
    need(re.findall(r'Current WebView package \(name, version\): \(([^,]+), ([^)]+)\)', env.get('webview', '')) ==
         [('com.android.webview', '124.0.6367.219')], 'environment provider')
    apks = receipt.get('apks')
    need(type(apks) is list and len(apks) == 2, 'APK count')
    for apk, package in zip(apks, (PACKAGE, PACKAGE + '.test')):
        need(type(apk) is dict and apk.get('package') == package and integer(apk.get('bytes'), 1) and
             type(apk.get('sha256')) is str and re.fullmatch('[a-f0-9]{64}', apk['sha256']), 'APK identity')
    build = receipt.get('build', {})
    need(type(build) is dict and type(build.get('schema')) is int and build['schema'] == 1 and
         build.get('source') == source and build.get('apks') == apks and
         all(type(build.get(k)) is str and re.fullmatch('[1-9][0-9]*', build[k]) for k in ('runId', 'runAttempt')),
         'build source/run/attempt/APK manifest')
    cleanup = receipt.get('cleanup', {})
    need(cleanup.get('verified') is True and cleanup.get('processesStopped') is True and cleanup.get('errors') == [], 'runner cleanup')
    restored = cleanup.get('settingsRestored', {})
    need(set(restored) == {'enabled_accessibility_services', 'accessibility_enabled'}, 'restore keys')
    need(all(v.get('attempted') is True and v.get('verified') is True for v in restored.values()), 'restore incomplete')
    replay = audit(raw, arm)
    need(replay['valid'], 'raw replay invalid: ' + str(replay['errors']))
    for k in ('valid', 'methodAuditValid', 'contrastEligible'):
        need(receipt.get(k) is True, 'runner ' + k)
    need(type(receipt.get('targetPassed')) is bool and receipt['targetPassed'] is replay['targetPassed'], 'target relabeled')
    need(receipt.get('record') == replay['record'] and receipt.get('observed') == replay['observed'] and
         receipt.get('errors') == replay['errors'] and receipt.get('problems') == replay['problems'], 'stored replay disagrees with raw')
    return replay


def compare_receipts(left, left_raw, right, right_raw, source):
    a = audit_receipt(left, left_raw, 'immediate', source)
    b = audit_receipt(right, right_raw, 'dwell9000', source)
    need(left['apks'] == right['apks'] and left['build'] == right['build'], 'different APK pair/build')
    for key in ('fingerprint', 'sdk', 'webview'):
        # dumpsys can include instance-specific lines: compare the fixed provider parsed above,
        # not unrelated dynamic dump contents.
        if key != 'webview':
            need(left['environment'][key] == right['environment'][key], 'environment differs: ' + key)
    for key in ('fixtureSha256', 'settingsSha256'):
        need(a['record'][key] == b['record'][key], 'comparison differs: ' + key)
    return dict(comparisonEligible=True, immediateTargetPassed=a['targetPassed'], dwellTargetPassed=b['targetPassed'])

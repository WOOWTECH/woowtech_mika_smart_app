"""Offline, fail-closed receipts for the explicit AX query-history experiment.

No device/runner entry point. audit(raw, arm) preserves eligible target failures.
The old process-lifetime parser and schema are deliberately not changed.
"""
import importlib.util
import json
from pathlib import Path
import re

SELECTOR = ('com.wangzan101.mika.woowbot.BotWebAxQueryHistoryDeviceTest'
            '#textareaActionClickAfterElevenHosts')
KEY = 'webview_ax_query_history'
CAP = 128 * 1024
SCHEDULE = {'offsetsMs': [0, 3000, 6000], 'durationMs': 9000,
            'startToleranceMs': 500, 'slotBudgetMs': 2500}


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


def native_dom(sample, fixture, idle=True):
    need(type(sample) is dict, 'sample object')
    meta = sample.get('snapshot', {})
    need(meta.get('status') == 'observed', 'snapshot unavailable')
    for key in ('requestNumber', 'sampleNumber', 'requestAtMs', 'replyAtMs', 'receivedAtMs', 'sampleAtMs'):
        need(integer(meta.get(key), 1), 'snapshot ' + key)
    need(meta['requestAtMs'] <= meta['replyAtMs'] <= meta['receivedAtMs'] <= meta['requestAtMs'] + 1200,
         'snapshot delivery deadline')
    need(meta['replyAtMs'] - meta['requestAtMs'] <= 1000 and meta['sampleAtMs'] <= meta['replyAtMs'] and
         meta['replyAtMs'] - meta['sampleAtMs'] <= 500, 'snapshot reply/freshness')
    need(integer(meta.get('ageAtReceiveMs'), 0, 750) and
         meta['ageAtReceiveMs'] == meta['receivedAtMs'] - meta['sampleAtMs'], 'snapshot age')
    need(sample.get('fixtureSha256') == fixture and sample.get('readerVisibleToHost') is True, 'fixture/reader')
    need(sample.get('providerPackage') == 'com.android.webview' and
         sample.get('providerVersion') == '124.0.6367.219', 'fixed provider')
    n, d = sample.get('native', {}), sample.get('dom', {})
    for key in ('attached', 'shown', 'windowFocus', 'imeKnown'):
        need(n.get(key) is True, 'native ' + key)
    for key in ('viewFocus', 'imeVisible'):
        need(type(n.get(key)) is bool, 'native boolean ' + key)
    need(integer(n.get('width'), 1) and integer(n.get('height'), 1) and integer(n.get('windowId')), 'native geometry')
    need(d.get('ready') is True and d.get('composerEmpty') is True and d.get('editorEmpty') is True, 'DOM ready/content')
    need(type(d.get('hasFocus')) is bool and d.get('active') in ('BODY', 'composer', 'editor'), 'DOM focus type')
    for key in ('events', 'trace', 'composerFocusin', 'focusout', 'submitCount', 'buttonCount'):
        need(integer(d.get(key)), 'DOM counter ' + key)
    if idle:
        need(n['imeVisible'] is False and d['active'] == 'BODY', 'pre-input state')
        need(all(d[k] == 0 for k in ('events', 'trace', 'composerFocusin', 'focusout', 'submitCount', 'buttonCount')), 'pre-input events')
    return meta, n, d


def ax(sample, queried):
    need(sample.get('axQueried') is queried, 'AX arm evidence')
    tree = sample.get('ax')
    if not queried:
        need('ax' in sample and tree is None, 'unqueried cannot report tree')
        return
    need(type(tree) is dict, 'AX tree missing')
    for key in ('complete', 'rootPackageMatched', 'nativeWindowMatched'):
        need(tree.get(key) is True, 'AX ' + key)
    need(tree.get('truncated') is False, 'AX truncated')
    need(integer(tree.get('startMs'), 1) and integer(tree.get('durationMs'), 0, 999), 'AX timing')
    need(tree['startMs'] >= sample['snapshot']['receivedAtMs'], 'AX before side-channel')
    need(integer(tree.get('windowId')) and tree['windowId'] == sample['native']['windowId'], 'AX window')
    need(integer(tree.get('nodes'), 1, 256) and integer(tree.get('webNodes'), 1, tree['nodes']), 'AX nodes')
    for key in ('editableNodes', 'buttonNodes', 'textareaMatches'):
        need(integer(tree.get(key), 0, tree['nodes']), 'AX counts')
    need(tree['textareaMatches'] <= tree['editableNodes'], 'AX target count')
    children = tree.get('webChildren')
    need(type(children) is list and len(children) == tree['webNodes'] and
         all(integer(x, 0, 256) for x in children), 'AX child counts')


def validate(record, arm):
    r = record
    need(type(r) is dict and type(r.get('schema')) is int and r['schema'] == 1, 'schema')
    need(arm in ('traverse', 'no_query') and r.get('arm') == arm, 'arm')
    need(r.get('scope') == 'explicit_predecessor_ax_traversal_not_all_system_queries', 'scope')
    need(r.get('schedule') == SCHEDULE and all(type(x) is int for x in r['schedule']['offsetsMs']) and
         all(type(r['schedule'][k]) is int for k in ('durationMs', 'startToleranceMs', 'slotBudgetMs')), 'schedule')
    for key in ('contrastEligible', 'predecessorsAllPassed', 'allCycleCleanupPassed', 'sameReaderLifetime',
                'processBoundaryVerified', 'settingsUnchanged', 'replyCountsVerified', 'watcherCleanup',
                'methodCleanup', 'targetProcessAliveAfterCleanup', 'measurementValid', 'targetObservationValid'):
        need(r.get(key) is True, key)
    for key in ('fixtureSha256', 'settingsSha256'):
        need(type(r.get(key)) is str and re.fullmatch('[0-9a-f]{64}', r[key]), key)
    need(type(r.get('manualConnections')) is int and r['manualConnections'] == 0, 'manual connection')
    need(integer(r.get('instrumentationPid'), 1), 'instrumentation PID')
    reader = r.get('readerBefore')
    need(type(reader) is dict and reader == r.get('readerAfter'), 'reader lifetime')
    need(integer(reader.get('pid'), 1) and reader['pid'] != r['instrumentationPid'] and
         integer(reader.get('generation'), 1), 'reader identity')
    need(reader.get('connected') is True and reader.get('readerProcess') is True and
         token(reader.get('processToken')) and token(reader.get('serviceToken')), 'reader binding')
    need(r.get('targetStatus') in ('passed', 'failed'), 'target not executed')
    passed = r['targetStatus'] == 'passed'
    need(r.get('status') == r['targetStatus'] and r.get('originalFailureRetained') is (not passed), 'original result')
    need(integer(r.get('actionAttempts'), 0, 1) and type(r.get('actionAccepted')) in (bool, type(None)), 'action result')
    need(r['actionAttempts'] != 0 or r['actionAccepted'] is None, 'action without attempt')
    need(integer(r.get('explicitPredecessorTraversals')) and r['explicitPredecessorTraversals'] == (33 if arm == 'traverse' else 0), 'predecessor traversals')
    need(integer(r.get('targetTraversals'), 1, 512), 'target traversal count')
    cycles = r.get('cycles')
    need(type(cycles) is list and len(cycles) == 12, 'twelve cycles')
    host, instances = None, set()
    for index, c in enumerate(cycles, 1):
        need(type(c) is dict and type(c.get('index')) is int and c['index'] == index, 'cycle order')
        need(c.get('role') == ('target' if index == 12 else 'predecessor'), 'cycle role')
        need(c.get('status') == (r['targetStatus'] if index == 12 else 'passed'), 'cycle status')
        need(type(c.get('actionAttempts')) is int and c['actionAttempts'] == (r['actionAttempts'] if index == 12 else 0), 'cycle action')
        need(type(c.get('manualConnections')) is int and c['manualConnections'] == 0, 'cycle connection')
        ident = c.get('identity', {})
        need(integer(ident.get('pid'), 1) and ident['pid'] not in (reader['pid'], r['instrumentationPid']), 'host process')
        need(token(ident.get('processToken')) and token(ident.get('instance')) and ident['instance'] not in instances, 'host token/instance')
        instances.add(ident['instance'])
        pair = (ident['pid'], ident['processToken'])
        if host is None:
            host = pair
        need(pair == host, 'host process replaced')
        need(ident.get('savedStateNull') is True and ident.get('exitAfterClose') is False and
             ident.get('distinctFromInstrumentationAndReader') is True, 'host lifecycle')
        clean = c.get('cleanup', {})
        need(clean.get('status') == 'passed' and type(clean.get('ackCount')) is int and clean['ackCount'] == 1, 'cleanup ACK')
        for key in ('callbacksRemoved', 'receiverRemoved', 'viewDetached', 'webDestroyed', 'superDestroyed', 'identityMatched'):
            need(clean.get(key) is True, 'cleanup ' + key)
        previous, native, _ = native_dom(c.get('ready'), r['fixtureSha256'])
        ax(c['ready'], False)
        if index < 12:
            sampling = c.get('sampling', {})
            need(sampling.get('verified') is True and integer(sampling.get('startMs'), 1) and
                 integer(sampling.get('elapsedMs'), 9000, 9500), 'sampling completion')
            need(sampling['startMs'] >= previous['receivedAtMs'], 'sampling before ready')
            slots = sampling.get('slots')
            need(type(slots) is list and len(slots) == 3, 'three fixed slots')
            for number, (slot, offset) in enumerate(zip(slots, SCHEDULE['offsetsMs'])):
                need(type(slot.get('index')) is int and slot['index'] == number and
                     type(slot.get('offsetMs')) is int and slot['offsetMs'] == offset, 'slot order')
                need(integer(slot.get('actualStartMs'), offset, offset + 500) and
                     integer(slot.get('actualEndMs'), slot['actualStartMs'], offset + 3000) and
                     slot['actualEndMs'] - slot['actualStartMs'] <= 2500, 'slot deadline')
                meta, n, _ = native_dom(slot.get('sample'), r['fixtureSha256'])
                need(meta['requestNumber'] == previous['requestNumber'] + 1 and meta['sampleNumber'] >= previous['sampleNumber'], 'slot freshness sequence')
                need(meta['requestAtMs'] >= sampling['startMs'] + slot['actualStartMs'] and
                     meta['receivedAtMs'] <= sampling['startMs'] + slot['actualEndMs'], 'slot clock binding')
                need(n['windowId'] == native['windowId'], 'predecessor window changed')
                ax(slot['sample'], arm == 'traverse')
                if arm == 'traverse':
                    tree = slot['sample']['ax']
                    need(tree['startMs'] + tree['durationMs'] <= sampling['startMs'] + slot['actualEndMs'], 'AX outside slot')
                previous = meta
        else:
            need('sampling' not in c, 'target is not a predecessor')
            stage = c.get('failurePhase')
            if not passed:
                need(stage in ('target_readiness', 'target_action_click', 'target_dom_focus'), 'failure outside target')
                need(type(c.get('errorType')) is str and bool(c['errorType']), 'missing target error')
            last = c.get('afterAction' if passed or stage == 'target_dom_focus' else 'beforeAction')
            meta, n, dom = native_dom(last, r['fixtureSha256'], idle=not(passed or stage == 'target_dom_focus'))
            ax(last, True)
            need(meta['requestNumber'] > previous['requestNumber'] and n['windowId'] == native['windowId'], 'target sample binding')
            if r['actionAttempts'] == 1:
                pre = c.get('beforeAction')
                native_dom(pre, r['fixtureSha256']); ax(pre, True)
                need(pre['ax']['textareaMatches'] == 1 and c.get('actionAccepted') is r['actionAccepted'], 'single target action')
            if passed:
                need(r['actionAttempts'] == 1 and r['actionAccepted'] is True and r.get('errorTypes') == [], 'passed action/error')
                need(dom['active'] == 'composer' and dom['hasFocus'] is True and dom['composerFocusin'] == 1, 'target focus')
                need(all(dom[k] == 0 for k in ('events', 'focusout', 'submitCount', 'buttonCount')), 'target events')
    boundary = r.get('boundary', {})
    need(boundary.get('verified') is True and type(boundary.get('quietDelayMs')) is int and boundary['quietDelayMs'] == 2000,
         'boundary verified')
    need(type(boundary.get('polls')) is int and boundary['polls'] == 20 and
         integer(boundary.get('actualDelayMs'), 2000, 2500) and integer(boundary.get('startElapsedRealtimeMs'), 1), 'boundary timing')
    last_schedule = cycles[10]['sampling']
    need(boundary['startElapsedRealtimeMs'] >= last_schedule['startMs'] + last_schedule['elapsedMs'] and
         cycles[11]['ready']['snapshot']['requestAtMs'] >= boundary['startElapsedRealtimeMs'] + boundary['actualDelayMs'], 'boundary order')
    for key in ('before', 'after'):
        b = boundary.get(key, {})
        need((b.get('pid'), b.get('processToken')) == host and b.get('binderAlive') is True, 'boundary lifetime')
        need(type(b.get('deathCount')) is int and b['deathCount'] == 0 and
             type(b.get('deathAtElapsedRealtimeMs')) is int and b['deathAtElapsedRealtimeMs'] == -1, 'unexpected host death')
    return passed


def audit(raw, arm):
    path = Path(__file__).with_name('web-share-results.py')
    spec = importlib.util.spec_from_file_location('query_history_method_parser', path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    observed, problems = module.parse_results(raw, {SELECTOR})
    result = {'valid': False, 'errors': [], 'observed': observed, 'contrastEligible': False, 'targetPassed': False}
    try:
        record = bound_record(raw)
        result['record'] = record
        passed = validate(record, arm)
        need(observed == {SELECTOR: 'passed' if passed else 'failed'}, 'JUnit/receipt mismatch')
        allowed = set() if passed else {SELECTOR + ': failed', 'JUnit reported assertion failures'}
        need(not any(p not in allowed for p in problems), 'incomplete or erroneous JUnit framing')
        result.update(valid=True, contrastEligible=True, targetPassed=passed)
    except (ValueError, KeyError, TypeError, IndexError, AttributeError) as error:
        result['errors'].append(str(error))
    return result

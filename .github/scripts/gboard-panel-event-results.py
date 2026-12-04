"""Strict passive trace audit, independent of the functional panel acceptance gate.

valid means this bounded diagnostic is internally consistent, NOT a test pass.
JUnit failures remain methodOutcome=failed. OS/service/setting restoration still
belongs to the runner. No timing or event pattern is classified as a root cause.
"""
import copy
import importlib.util
import json
from pathlib import Path
import re

_spec = importlib.util.spec_from_file_location('_trace_panel', Path(__file__).with_name('gboard-panel-results.py'))
_panel = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_panel)
CLASS = _panel._framing.CLASS
METHOD = CLASS + '#actualGboardEditorClipboardDraft'
KEY = 'gboard_panel_event_trace'
STAGE = 'gboard_panel_stage'
RESULT = 'gboard_panel_result'
LIMITS = {KEY: 32 * 1024, STAGE: 192 * 1024, RESULT: 32 * 1024}
BOUNDARIES = ('query_completed', 'refresh_started', 'refresh_completed', 'action_started', 'action_finished')
ACTION_STAGES = ('clipboard_focus_enable', 'clipboard_enable')


def _int(value, low=0, high=2**53 - 1):
    return type(value) is int and low <= value <= high


def _read(raw, errors):
    """One exact method; failures -1/-2 allowed, skips/crashes/incomplete rejected."""
    block, records = {}, []
    starts = finishes = terminals = 0
    active = False
    outcome = 'unknown'
    for line in raw.splitlines():
        if line.startswith('INSTRUMENTATION_STATUS:'):
            match = re.fullmatch(r'INSTRUMENTATION_STATUS: ([^=]+)=(.*)', line)
            if match is None:
                errors.append('Malformed status field')
                continue
            key, value = match.groups()
            if key in block or terminals:
                errors.append('Duplicate or post-terminal status field')
            block[key] = value
        elif line.startswith('INSTRUMENTATION_STATUS_CODE:'):
            code = line.removeprefix('INSTRUMENTATION_STATUS_CODE: ')
            identity = block.get('class', '') + '#' + block.get('test', '')
            if terminals or (('class' in block or 'test' in block) and identity != METHOD):
                errors.append('Wrong method or late status block')
            if 'numtests' in block and block['numtests'] != '1':
                errors.append('Expected exactly one selected method')
            keys = set(block) & LIMITS.keys()
            if len(keys) > 1:
                errors.append('Multiple diagnostic payloads in one status block')
            for key in keys:
                if code != '2' or not active:
                    errors.append('Receipt outside exact active status2 method')
                try:
                    if len(block[key].encode('utf-8')) > LIMITS[key]:
                        raise ValueError('Cap')
                    payload = json.loads(block[key], object_pairs_hook=_panel._framing._unique_object,
                                         parse_constant=_panel._framing._no_constant)
                    if not isinstance(payload, dict):
                        raise ValueError('Object')
                    records.append((key, payload))
                except (ValueError, UnicodeError, RecursionError):
                    errors.append('Malformed, duplicate-member or oversized JSON')
            if code == '1':
                if starts or finishes or active or identity != METHOD or block.get('numtests') != '1':
                    errors.append('Invalid exact method start')
                starts += 1
                active = True
            elif code in ('0', '-1', '-2'):
                if not active or starts != 1 or finishes or identity != METHOD or block.get('numtests') != '1':
                    errors.append('Invalid exact method completion')
                finishes += 1
                active = False
                outcome = 'passed' if code == '0' else 'failed'
            elif code != '2':
                errors.append('Unknown or skipped method status')
            block = {}
        elif line.startswith('INSTRUMENTATION_CODE:'):
            if line != 'INSTRUMENTATION_CODE: -1' or terminals or block or active or (starts, finishes) != (1, 1):
                errors.append('Invalid instrumentation terminal')
            terminals += 1
        elif line.startswith(('INSTRUMENTATION_FAILED:', 'INSTRUMENTATION_ABORTED:',
                              'INSTRUMENTATION_RESULT: shortMsg=')):
            errors.append('Instrumentation crashed or aborted')
        elif 'FAILURES!!!' in line and outcome == 'passed':
            errors.append('Failure summary contradicts method success')
    if block or active or (starts, finishes, terminals) != (1, 1, 1):
        errors.append('Incomplete or duplicate instrumentation lifecycle')
    return records, outcome


def _trace(trace, errors):
    def require(condition, path):
        if not condition:
            errors.append('Invalid trace.' + path)

    constants = dict(schema=1, diagnosticOnly=True, method=METHOD, panel='clipboard-draft', fieldId='editor',
                     packageFilter=_panel.PACKAGE, status='observed', truncated=False, droppedEvents=0,
                     eventLimit=64, markerLimit=16, receiptByteLimit=32768,
                     listenerInstalled=True, listenerRemovalAttempted=True, listenerRemovalReturned=True,
                     leasePoisoned=False, listenerOwnership='exclusive_fresh_single_method_attested',
                     previousListenerVerified=False, previousListenerGetterAvailable=False,
                     lateCallbacksExcluded=True, callbacksDrained=False, eventTimesMayBeOutOfOrder=True,
                     deliveryMayBeDelayedOrCoalesced=True, eventAbsenceProvesNoTransition=False,
                     additionalActions=0, sourceQueries=0, serviceInfoChanged=False)
    for key, value in constants.items():
        require(type(trace.get(key)) is type(value) and trace[key] == value, key)
    required = set(constants) | {'expectedWindowId', 'stoppedAtUptime', 'originalFailureRetained', 'events', 'markers'}
    require(set(trace) in (required, required | {'originalFailureType'}), 'fields')
    require(_int(trace.get('expectedWindowId'), 0, 2**31 - 1), 'expectedWindowId')
    stop = trace.get('stoppedAtUptime')
    require(_int(stop), 'stoppedAtUptime')
    require(type(trace.get('originalFailureRetained')) is bool, 'originalFailureRetained')
    if trace.get('originalFailureRetained') is True:
        failure = trace.get('originalFailureType')
        require(isinstance(failure, str) and re.fullmatch(r'[A-Za-z_$][A-Za-z0-9_$]{0,63}', failure) is not None,
                'originalFailureType')
    else:
        require('originalFailureType' not in trace, 'unexpectedFailureType')
    events, markers = trace.get('events'), trace.get('markers')
    require(isinstance(events, list) and len(events) <= 64, 'events')
    require(isinstance(markers, list) and 1 <= len(markers) <= 16, 'markers')
    if not _int(stop) or not isinstance(events, list) or not isinstance(markers, list):
        return
    for event in events:
        if not isinstance(event, dict):
            errors.append('Invalid trace.event object')
            continue
        require(set(event) == {'type', 'eventTime', 'receivedUptime', 'contentChangeFlags', 'windowId'}, 'event fields')
        kind = event.get('type')
        require(_int(kind, 1, 2**30) and kind & (kind - 1) == 0, 'event.type')
        received = event.get('receivedUptime')
        require(_int(received, 0, stop), 'event.receivedUptime')
        require(_int(event.get('eventTime'), 0, received if _int(received) else 0), 'event.eventTime')
        require(_int(event.get('contentChangeFlags'), 0, 2**31 - 1), 'event.contentChangeFlags')
        require(_int(event.get('windowId')) and event['windowId'] == trace.get('expectedWindowId'), 'event.windowId')
    # Event production times need NOT be ordered or newer than listener installation.
    # A queued event can arrive late; absence and order do not establish causality.
    previous = 0
    for marker in markers:
        if not isinstance(marker, dict):
            errors.append('Invalid trace.marker object')
            continue
        require(set(marker) == {'stage', 'boundary', 'uptime'}, 'marker fields')
        require(_int(marker.get('uptime'), previous, stop), 'marker.uptime')
        if _int(marker.get('uptime')):
            previous = marker['uptime']


def audit(raw):
    """Return diagnostic validity AND unmodified JUnit outcome, never functional pass."""
    errors = []
    result = dict(valid=False, errors=errors, diagnosticOnly=True, methodOutcome='unknown',
                  traceStatus='unavailable', functionalPassEstablished=False)
    if not isinstance(raw, str):
        errors.append('Expected raw instrumentation text')
        return result
    try:
        if len(raw.encode('utf-8')) > 8 * 1024 * 1024:
            raise ValueError('Cap')
    except (UnicodeError, ValueError):
        errors.append('Invalid or oversized raw input')
        return result
    records, outcome = _read(raw, errors)
    result['methodOutcome'] = outcome
    traces = [(i, value) for i, (key, value) in enumerate(records) if key == KEY]
    finals = [(i, value) for i, (key, value) in enumerate(records) if key == RESULT]
    stages = [(i, value) for i, (key, value) in enumerate(records) if key == STAGE]
    if len(finals) != 1:
        errors.append('Exactly one panel result required')
        return result
    final_index, final = finals[0]
    if final_index != len(records) - 1:
        errors.append('Diagnostic or stage after final panel result')
    for key, value in dict(schema=1, panel='clipboard-draft', fieldId='editor', fieldKind='contenteditable',
                           historyCleanupRequested=False, manualConnections=0, webTextInjection=False,
                           axPasteUsed=False).items():
        if type(final.get(key)) is not type(value) or final[key] != value:
            errors.append('Invalid panel identity/scope: ' + key)
    if final.get('status') not in ('passed', 'failed') or (outcome == 'passed' and final['status'] != 'passed'):
        errors.append('Panel failure contradicts JUnit outcome')
    opt_in = final.get('clipboardOptInRequired')
    if type(opt_in) is not bool:
        errors.append('Missing typed opt-in admission')
    names = [s.get('stage') for _, s in stages]
    if (not all(isinstance(n, str) for n in names) or len(set(n for n in names if isinstance(n, str))) != len(names)
            or len(stages) > 20):
        errors.append('Duplicate, malformed or excessive panel stages')
    for sequence, (_, stage) in enumerate(stages):
        if not _int(stage.get('sequence')) or stage['sequence'] != sequence or stage.get('status') not in ('observed', 'failed'):
            errors.append('Invalid stage sequence/status')
    if names[:2] != ['open_clipboard_panel', 'clipboard_admission']:
        errors.append('Missing ordered clipboard admission')
        return result
    admission = stages[1][1]
    screen = admission.get('screen')
    if admission.get('status') != 'observed' or not _panel._screen(screen) or not _panel._clipboard_header(screen['nodes']):
        errors.append('Missing complete observed clipboard admission tree')
        return result
    window = screen['windowId']
    if opt_in is False:
        if traces or any(n in ACTION_STAGES for n in names) or not _panel._clipboard_enabled(screen['nodes']):
            errors.append('Unexpected trace/actions or unproven already-enabled panel')
        result.update(valid=not errors, traceStatus='notInvoked')
        return result
    if opt_in is not True or len(traces) != 1:
        errors.append('Exactly one opt-in trace required')
        return result
    if not _panel._matching(screen['nodes'], ('Turn on clipboard.',)):
        errors.append('Opt-in toggle absent from admission')
    trace_index, trace = traces[0]
    _trace(trace, errors)
    if errors:
        return result
    if trace['expectedWindowId'] != window:
        errors.append('Trace window differs from observed admission window')
    before_trace = [s for i, s in stages if i < trace_index]
    if [s['stage'] for s in before_trace] not in (
            ['open_clipboard_panel', 'clipboard_admission', 'clipboard_focus_enable'],
            ['open_clipboard_panel', 'clipboard_admission', *ACTION_STAGES]):
        errors.append('Trace not emitted immediately after the opt-in action scope')
        return result
    expected_markers = [('scope', 'listener_installed')]
    failed = None
    for stage in before_trace[2:]:
        name = stage['stage']
        sc = stage.get('screen')
        if not _panel._screen(sc, require_accessibility_focus=True) or sc['windowId'] != window:
            errors.append('Action lacks complete same-window tree')
            continue
        action = sc.get('action')
        if not isinstance(action, dict) or type(action.get('accepted')) is not bool:
            errors.append('Incomplete action return; trace cannot establish completed boundaries')
            continue
        # Validate lineage/freshness independently of the actual true/false result.
        checked = copy.deepcopy(sc)
        checked['action']['accepted'] = True
        if not _panel._action(checked, ('Turn on clipboard.',), 64 if name == ACTION_STAGES[0] else 16,
                              require_freshness=True, require_accessibility_focus=name == ACTION_STAGES[1]):
            errors.append('Invalid action lineage/freshness')
        if failed is not None or (stage['status'] == 'observed') != action['accepted']:
            errors.append('Action refusal/status contradiction or action after refusal')
        if not action['accepted']:
            failed = stage
        expected_markers += [(name, boundary) for boundary in BOUNDARIES]
        timing = action.get('timing', {})
        stamps = ('queryCompletedUptimeMs', 'refreshCompletedUptimeMs', 'actionStartedUptimeMs', 'actionFinishedUptimeMs')
        if not isinstance(timing, dict) or any(not _int(timing.get(k)) for k in stamps):
            errors.append('Missing typed action boundary timing')
            continue
        if sc.get('queryCompletedUptimeMs') != timing['queryCompletedUptimeMs'] or type(sc.get('queryCompletedUptimeMs')) is not int:
            errors.append('Query completion timing differs from captured screen')
        mapped = dict(zip(('query_completed', 'refresh_completed', 'action_started', 'action_finished'),
                          (timing[k] for k in stamps)))
        for marker in trace['markers']:
            if marker['stage'] == name and marker['boundary'] in mapped and marker['uptime'] != mapped[marker['boundary']]:
                errors.append('Trace marker differs from original action timing')
    actual_markers = [(m['stage'], m['boundary']) for m in trace['markers']]
    if actual_markers != expected_markers:
        errors.append('Incomplete, duplicated or reordered marker sequence')
    retained = trace['originalFailureRetained']
    if failed is not None:
        if (not retained or outcome != 'failed' or final.get('status') != 'failed'
                or final.get('failurePhase') != failed['stage'] or final.get('failureType') != trace.get('originalFailureType')
                or failed.get('failureType') != trace.get('originalFailureType')
                or trace.get('originalFailureType') != 'IllegalStateException'
                or before_trace[-1] is not failed or final_index != trace_index + 1):
            errors.append('Original action refusal/failure not retained exactly')
    elif retained or len(before_trace) != 4:
        errors.append('Completed opt-in actions contradict retained failure or missing activation')
    result.update(valid=not errors, traceStatus='observed' if not errors else 'unavailable',
                  originalFailureRetained=retained)
    return result

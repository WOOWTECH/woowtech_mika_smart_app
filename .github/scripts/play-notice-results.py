"""Exact-method audit for the synthetic portrait notice/cancel fixture, not typing."""
import importlib.util
from pathlib import Path

_spec = importlib.util.spec_from_file_location('_notice_framing', Path(__file__).with_name('gboard-editing-results.py'))
_framing = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_framing)
_framing.KEY = 'play_notice_result'
_framing.MAX_RECEIPT_BYTES = 32 * 1024
METHOD = 'playLoginNoticeScrollAndCancelPreservesDraft'
CLASS = 'com.wangzan101.mika.woowbot.BotWebExistingTalkBackDeviceTest'
STATES = ('initial', 'seeded', 'imeShown', 'helpTail', 'browserReady', 'dialog', 'cancelled')


def audit(raw, scenario='viewport'):
    errors = []
    result = {'valid': False, 'errors': errors}
    if not isinstance(raw, str) or len(raw.encode('utf-8')) > _framing.MAX_RAW_BYTES:
        errors.append('Invalid or oversized instrumentation output')
        return result
    if scenario not in ('viewport', 'viewport-fit'):
        errors.append('Unknown notice scenario')
        return result
    method = METHOD if scenario == 'viewport' else 'playLoginNoticeCancelPreservesDraft'
    receipt = _framing._read_receipt(raw, CLASS + '#' + method, errors)
    if receipt is None:
        return result

    def expect(obj, key, expected, path):
        if type(obj.get(key)) is not type(expected) or obj.get(key) != expected:
            errors.append(path + '.' + key + ' mismatch/missing')

    def integer(value, minimum=0):
        return type(value) is int and minimum <= value <= 2**53 - 1

    for key, value in dict(schema=2, scenario=scenario, requiresScroll=scenario == 'viewport', fieldId='composer', fieldKind='textarea',
                           orientation='portrait', status='passed', phase='complete',
                           draftSeedMethod='synthetic_document_seed', webTextInjection=True,
                           keyboardTypingVerified=False, manualConnections=0, browserActions=1,
                           cancelActions=1, confirmActions=0, browserAccepted=True, cancelAccepted=True,
                           noticeHelpObserved=True, browserActionObserved=True, dialogObserved=True,
                           helpTailReached=True, sameWebView=True, sameDocument=True, draftPreserved=True,
                           noExternalLaunch=True, activityLaunchAttempts=0,
                           activityMonitorScope='instrumented_app_startActivity').items():
        expect(receipt, key, value, 'receipt')
    scale = receipt.get('fontScale')
    if type(scale) not in (int, float) or scale != (2.0 if scenario == 'viewport' else 1.0):
        errors.append('Font scale mismatch/missing')
    if scenario == 'viewport-fit':
        expect(receipt, 'fitWithoutScrolling', True, 'receipt')
    if any(k in receipt for k in ('errorType', 'truncated')):
        errors.append('Receipt contains failure marker')
    cleanup = receipt.get('cleanup')
    if not isinstance(cleanup, dict) or set(cleanup) != {'monitorRemoved'} or cleanup.get('monitorRemoved') is not True:
        errors.append('Monitor cleanup unverified')
    states = receipt.get('states')
    if not isinstance(states, list) or len(states) != len(STATES) or any(not isinstance(s, dict) for s in states):
        errors.append('Exactly seven state observations required')
        return result
    initial = states[0]
    origin = initial.get('dom', {}).get('timeOrigin') if isinstance(initial.get('dom'), dict) else None
    host = initial.get('native', {}).get('windowId') if isinstance(initial.get('native'), dict) else None
    if type(origin) not in (int, float) or not 0 < origin < 2**53 or not integer(host):
        errors.append('Initial document/window identity missing')
    last_time = -1
    for name, state in zip(STATES, states):
        expect(state, 'name', name, 'state')
        expect(state, 'sameWebView', True, name)
        stamp = state.get('elapsedRealtime')
        if not integer(stamp) or stamp < last_time:
            errors.append(name + '.timestamp invalid')
        else:
            last_time = stamp
        dom, native = state.get('dom'), state.get('native')
        if not isinstance(dom, dict) or not isinstance(native, dict):
            errors.append(name + '.DOM/native missing')
            continue
        expect(dom, 'synthetic', True, name)
        if dom.get('timeOrigin') != origin or type(dom.get('timeOrigin')) not in (int, float):
            errors.append(name + '.document changed')
        for key in ('eventCount', 'submitCount', 'buttonCount'):
            expect(dom, key, 0, name)
        if name == 'initial':
            expect(dom, 'emptyFields', True, name)
        else:
            for key in ('nonceMatches', 'draftMatches', 'otherFieldEmpty'):
                expect(dom, key, True, name)
        for key in ('attached', 'shown'):
            expect(native, key, True, name)
        if not integer(native.get('windowId')) or native['windowId'] != host:
            errors.append(name + '.window changed')
        if not all(integer(native.get(k), 1) for k in ('width', 'height')):
            errors.append(name + '.viewport has no area')
        if name in ('imeShown', 'helpTail', 'browserReady'):
            for key in ('imeKnown', 'imeVisible', 'windowFocused'):
                expect(native, key, True, name)
            for key in ('activeField', 'documentFocused'):
                expect(dom, key, True, name)
    dialog = receipt.get('dialogWindowId')
    if not integer(dialog) or dialog == host:
        errors.append('Distinct dialog window required')
    scrolls = receipt.get('scrollActions')
    if scenario == 'viewport-fit':
        if type(scrolls) is not list or scrolls:
            errors.append('Fit case must have zero scroll actions')
        result['valid'] = not errors
        return result
    if not isinstance(scrolls, list) or not 1 <= len(scrolls) <= 12:
        errors.append('Bounded real notice scrolling missing')
    else:
        directions = [scroll.get('action') if isinstance(scroll, dict) else None for scroll in scrolls]
        if directions[0] != 4096 or (8192 in directions and 4096 in directions[directions.index(8192):]):
            errors.append('Notice scrolling must go forward before optional backward actions')
        for scroll in scrolls:
            if not isinstance(scroll, dict):
                errors.append('Scroll object missing')
                continue
            for key, value in dict(attempts=1, accepted=True, scrollEventObserved=True).items():
                expect(scroll, key, value, 'scroll')
            if not integer(scroll.get('action')) or scroll['action'] not in (4096, 8192):
                errors.append('Unknown scroll action')
            if not integer(scroll.get('windowId')) or scroll['windowId'] != host:
                errors.append('Scroll belongs to another window')
            if (not integer(scroll.get('maxScrollY'), 1) or not integer(scroll.get('scrollY'))
                    or scroll['scrollY'] > scroll['maxScrollY']):
                errors.append('Invalid scroll range')
    result['valid'] = not errors
    return result

"""Exact synthetic picker-cancel/Home-return receipt; not real login or typing."""
import importlib.util
from pathlib import Path

_spec = importlib.util.spec_from_file_location('_interruption_framing', Path(__file__).with_name('gboard-editing-results.py'))
_framing = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_framing)
_framing.KEY = 'play_notice_interruption_result'
_framing.MAX_RECEIPT_BYTES = 32 * 1024
CLASS = _framing.CLASS
METHOD = 'playLoginNoticePickerCancelAndHomeReturnPreserveDraft'
STATES = ('initial', 'seeded', 'imeShown', 'pickerOpen', 'pickerCancelled', 'homeAway', 'homeReturned')
AWAY = ('pickerOpen', 'homeAway')


def audit(raw):
    errors = []
    result = {'valid': False, 'errors': errors}
    if not isinstance(raw, str):
        errors.append('Expected raw instrumentation')
        return result
    try:
        if len(raw.encode('utf-8')) > _framing.MAX_RAW_BYTES:
            raise ValueError()
    except (UnicodeError, ValueError):
        errors.append('Invalid or oversized instrumentation')
        return result
    p = _framing._read_receipt(raw, CLASS + '#' + METHOD, errors)
    if p is None:
        return result

    def expect(obj, key, value, path):
        if type(obj.get(key)) is not type(value) or obj[key] != value:
            errors.append(path + '.' + key + ' missing/mismatch')

    def integer(value, low=0):
        return type(value) is int and low <= value <= 2**53 - 1

    for key, value in dict(schema=2, scenario='notice-interruption', fieldId='composer', fieldKind='textarea',
                           pickerControl='custom-upload-button', nativeFileInputLabelVerified=False,
                           orientation='portrait', status='passed', phase='complete',
                           draftSeedMethod='synthetic_document_seed', webTextInjection=True,
                           keyboardTypingVerified=False, manualConnections=0, selectedFiles=0,
                           mediaGrantActions=0, captureGrantedPathTested=False,
                           sameWebView=True, sameDocument=True, draftPreserved=True,
                           pickerCancellationVerified=True, homeReturnVerified=True,
                           pickerLaunches=1, returnLaunches=1, unexpectedLaunches=0,
                           activityMonitorScope='instrumented_app_startActivity').items():
        expect(p, key, value, 'receipt')
    if type(p.get('fontScale')) not in (int, float) or p['fontScale'] != 1:
        errors.append('Native font scale missing/mismatch')
    if any(k in p for k in ('errorType', 'monitorErrorType', 'truncated')):
        errors.append('Receipt has failure marker')
    cleanup = p.get('cleanup')
    if not isinstance(cleanup, dict):
        errors.append('Cleanup missing')
    else:
        for key in ('monitorRemoved', 'fixtureRemoved', 'pickerAbsentAtExit', 'hostResumedAtExit'):
            expect(cleanup, key, True, 'cleanup')
        expect(cleanup, 'errors', [], 'cleanup')
    states = p.get('states')
    if not isinstance(states, list) or len(states) != 7 or any(not isinstance(s, dict) for s in states):
        errors.append('Exactly seven state observations required')
        return result
    initial = states[0]
    native0, dom0 = initial.get('native'), initial.get('dom')
    host = native0.get('windowId') if isinstance(native0, dict) else None
    origin = dom0.get('timeOrigin') if isinstance(dom0, dict) else None
    if not integer(host) or type(origin) not in (int, float) or not 0 < origin < 2**53:
        errors.append('Initial native/document identity missing')
    last = -1
    for name, state in zip(STATES, states):
        expect(state, 'name', name, 'state')
        stamp = state.get('elapsedRealtime')
        if not integer(stamp) or stamp < last:
            errors.append(name + '.time invalid')
        else:
            last = stamp
        away = name in AWAY
        expect(state, 'domObserved', not away, name)
        native, active = state.get('native'), state.get('activeWindow')
        if not isinstance(native, dict) or not isinstance(active, dict):
            errors.append(name + '.native/window missing')
            continue
        for key, value in dict(sameWebView=True, hostDestroyed=False, cameraGranted=False,
                               microphoneGranted=False, portrait=True, resumed=not away).items():
            expect(native, key, value, name)
        if type(native.get('fontScale')) not in (int, float) or native['fontScale'] != 1:
            errors.append(name + '.fontScale mismatch')
        expect(active, 'present', True, name)
        expect(active, 'pickerPackage', name == 'pickerOpen', name)
        expect(active, 'hostPackage', not away, name)
        if not integer(active.get('windowId')) or (active['windowId'] == host) == away:
            errors.append(name + '.active window wrong')
        if away:
            if 'dom' in state:
                errors.append(name + '.paused DOM must not be queried')
            continue
        for key in ('attached', 'shown', 'windowFocused'):
            expect(native, key, True, name)
        if not integer(native.get('windowId')) or native['windowId'] != host:
            errors.append(name + '.native window changed')
        if not all(integer(native.get(k), 1) for k in ('width', 'height')):
            errors.append(name + '.viewport lost')
        dom = state.get('dom')
        if not isinstance(dom, dict):
            errors.append(name + '.DOM missing')
            continue
        expect(dom, 'synthetic', True, name)
        if type(dom.get('timeOrigin')) not in (int, float) or dom['timeOrigin'] != origin:
            errors.append(name + '.document changed')
        for key in ('eventCount', 'submitCount', 'buttonCount'):
            expect(dom, key, 0, name)
        for key in ('fileCount', 'fileChangeCount'):
            expect(dom, key, 0, name)
        expect(dom, 'fileCancelCount', 1 if name in ('pickerCancelled', 'homeReturned') else 0, name)
        after_picker = name in ('pickerCancelled', 'homeReturned')
        expect(dom, 'uploadClicks', 1 if after_picker else 0, name)
        expect(dom, 'trustedUploadClick', after_picker, name)
        expect(dom, 'activeUploadGesture', after_picker, name)
        if name == 'initial':
            expect(dom, 'emptyFields', True, name)
            expect(dom, 'fixturePresent', False, name)
        else:
            for key in ('fixturePresent', 'nonceMatches', 'draftMatches', 'otherFieldEmpty'):
                expect(dom, key, True, name)
        if name == 'imeShown':
            for key in ('imeKnown', 'imeVisible', 'viewFocused'):
                expect(native, key, True, name)
            for key in ('activeField', 'documentFocused'):
                expect(dom, key, True, name)
    notices = p.get('noticeObservations')
    if not isinstance(notices, list) or len(notices) != 2 or any(not isinstance(n, dict) for n in notices):
        errors.append('Two independent notice observations required')
    else:
        for name, n in zip(('initial', 'imeShown'), notices):
            for key, value in dict(phase=name, complete=True, atomic=False, helpCount=1, tailCount=1,
                                   browserCount=1, labelsVisible=True).items():
                expect(n, key, value, 'notice')
            if not integer(n.get('nodeCount'), 1) or n['nodeCount'] > 256 or not integer(n.get('elapsedRealtime')):
                errors.append('Notice bounds/time missing')
            if not integer(n.get('windowId')) or n['windowId'] != host:
                errors.append('Notice window mismatch')
            native = n.get('native')
            if not isinstance(native, dict):
                errors.append('Notice native observation missing')
                continue
            for key in ('sameWebView', 'resumed'):
                expect(native, key, True, 'notice')
            if not integer(native.get('windowId')) or native['windowId'] != host:
                errors.append('Notice native window mismatch')
            if name == 'imeShown':
                for key in ('imeKnown', 'imeVisible', 'viewFocused', 'windowFocused'):
                    expect(native, key, True, 'notice')
    boundary = p.get('cancelBoundary')
    if not isinstance(boundary, dict):
        errors.append('Actual HTML cancel-event observation missing')
    else:
        expect(boundary, 'waitBudgetMs', 12000, 'cancelBoundary')
        if not integer(boundary.get('polls'), 1) or not integer(boundary.get('elapsedMs')):
            errors.append('Cancel observation timing missing')
        last = boundary.get('last')
        if not isinstance(last, dict):
            errors.append('Cancel boundary missing last result')
        else:
            expect(last, 'valid', True, 'cancelBoundary.last')
            expect(last, 'count', 1, 'cancelBoundary.last')
    target = p.get('uploadButtonTarget')
    if not isinstance(target, dict):
        errors.append('Exact upload button target missing')
    else:
        for key, value in dict(windowId=host, packageMatches=True, visible=True, enabled=True,
                               actionSupported=True, ownLabelMatches=True).items():
            expect(target, key, value, 'target')
        expect(target, 'class', 'android.widget.Button', 'target')
        index, count = target.get('actionIndex'), target.get('nodeCount')
        if not integer(index) or not integer(count, 1) or not index < count <= 256:
            errors.append('Upload target indices invalid')
        expect(target, 'sourceIndices', [index], 'target')
        indices = target.get('sourceIndices')
        if not isinstance(indices, list) or len(indices) != 1 or not integer(indices[0]):
            errors.append('Upload source index must be one integer')
    actions = p.get('actions')
    if not isinstance(actions, list) or len(actions) != 4 or any(not isinstance(a, dict) for a in actions):
        errors.append('Exactly one file click, Back, Home and return required')
    else:
        for i, (name, action_id) in enumerate((('uploadButtonClick', 16), ('pickerBack', 1), ('home', 2), ('returnToHost', None))):
            a = actions[i]
            expect(a, 'name', name, 'action')
            expect(a, 'attempts', 1, name)
            expect(a, 'returned' if action_id is None else 'accepted', True, name)
            if action_id is not None:
                expect(a, 'actionId', action_id, name)
            if not integer(a.get('elapsedRealtime')):
                errors.append(name + '.time missing')
            else:
                before, after = ((2, 3), (3, 4), (4, 5), (5, 6))[i]
                t0, t1 = states[before].get('elapsedRealtime'), states[after].get('elapsedRealtime')
                if not integer(t0) or not integer(t1) or not t0 <= a['elapsedRealtime'] <= t1:
                    errors.append(name + '.action outside state boundaries')
    result['valid'] = not errors
    return result

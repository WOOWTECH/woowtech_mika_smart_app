"""Audit the bounded failure-only probe separately from the original failed target."""
import json
import math
import re

KEY = 'failed_editable_native_focus_probe'


def read_records(output, expected, key):
    records, errors, block = [], [], {}
    active = False
    for line in output.splitlines():
        field = re.fullmatch(r'INSTRUMENTATION_STATUS: ([^=]+)=(.*)', line)
        if field:
            if field[1] == key and key in block:
                errors.append('Duplicate probe in status block')
            block[field[1]] = field[2]
        code = re.fullmatch(r'INSTRUMENTATION_STATUS_CODE: (-?\d+)', line)
        if not code:
            continue
        if code[1] == '1':
            active = block.get('class', '') + '#' + block.get('test', '') == expected
        if key in block:
            if not active or code[1] != '2':
                errors.append('Probe outside selected active method')
            try:
                if len(block[key].encode()) > 192 * 1024:
                    raise ValueError('Probe cap')
                value = json.loads(block[key])
                if not isinstance(value, dict):
                    raise ValueError('Probe object required')
                records.append(value)
            except (ValueError, TypeError):
                errors.append('Invalid probe payload')
        if code[1] not in ('1', '2'):
            active = False
        block = {}
    if key in block:
        errors.append('Unterminated probe status')
    return records, errors


def audit(output, expected, mode, lifecycle):
    if mode not in ('sham', 'request_focus'):
        raise ValueError('Unknown focus probe mode')
    records, errors = read_records(output, expected, KEY)
    summary = lifecycle.get('summary', {}).get('nativeFocusProbe', {})
    if not isinstance(summary, dict):
        summary = {}
    common = (type(summary.get('schema')) is int and summary['schema'] == 1 and summary.get('arm') == mode
              and summary.get('inFlight') is False and summary.get('uncertainWork') is False)
    if not common:
        errors.append('Probe summary identity or quiescence mismatch')
    if summary.get('status') == 'notInvoked':
        if records or summary.get('eligible') is not False or summary.get('originalFailureRetained') is not False or summary.get('nativeFocusAttempts') != 0:
            errors.append('Uninvoked probe contract mismatch')
        return {'records': records, 'errors': errors, 'probeContrastEligible': False,
                'reason': 'no_original_readiness_failure', 'productFixProven': False}
    if len(records) != 1:
        errors.append('Exactly one invoked probe receipt required')
        return {'records': records, 'errors': errors, 'probeContrastEligible': False, 'productFixProven': False}
    p = records[0]
    if {k: v for k, v in p.items() if k not in ('before', 'after')} != summary:
        errors.append('Probe summary differs from raw diagnostic')
    if p.get('originalFailureRetained') is not True or lifecycle.get('targetStatus') != 'failed':
        errors.append('Original target failure not retained')

    def native(n, unfocused=False):
        if not isinstance(n, dict):
            return False
        return (all(n.get(k) is True for k in ('attached', 'shown', 'windowFocus', 'imeKnown'))
                and type(n.get('imeVisible')) is bool
                and type(n.get('nativeWindowId')) is int and n['nativeWindowId'] >= 0
                and type(n.get('webViewIdentity')) is int
                and type(n.get('viewFocus')) is bool and type(n.get('isFocused')) is bool
                and (not unfocused or (not n['viewFocus'] and not n['isFocused'] and not n['imeVisible'])))

    def empty_body(s):
        return (isinstance(s, dict) and s.get('status') == 'observed' and s.get('active') == 'BODY'
                and s.get('hasFocus') is False and s.get('readyState') == 'complete' and s.get('visibility') == 'visible'
                and s.get('composerEmpty') is True and s.get('editorEmpty') is True
                and all(type(s.get(k)) is int and s[k] == 0 for k in ('eventCount', 'focusTraceCount', 'submitCount', 'buttonCount')))

    def state_valid(s):
        return (isinstance(s, dict) and s.get('status') == 'observed'
                and type(s.get('timeOrigin')) in (int, float) and math.isfinite(s['timeOrigin']) and s['timeOrigin'] > 0
                and s.get('readyState') == 'complete' and s.get('visibility') == 'visible'
                and s.get('active') in ('BODY', 'composer', 'editor', 'other')
                and all(type(s.get(k)) is bool for k in ('hasFocus', 'composerEmpty', 'editorEmpty'))
                and all(type(s.get(k)) is int and 0 <= s[k] <= 1000
                        for k in ('eventCount', 'focusTraceCount', 'focusin', 'focusout', 'submitCount', 'buttonCount'))
                and isinstance(s.get('composition'), dict)
                and all(isinstance(s['composition'].get(field), dict) and
                        all(type(s['composition'][field].get(k)) is int and 0 <= s['composition'][field][k] <= s['eventCount']
                            for k in ('starts', 'updates', 'ends', 'inputs')) for field in ('composer', 'editor')))

    def sample(s, before=False):
        if not isinstance(s, dict):
            return False
        d, u, r = (s.get(k, {}) for k in ('dom', 'automation', 'reader'))
        if not all(isinstance(v, dict) for v in (d, u, r)):
            return False
        state = d.get('state', {})
        window = d.get('nativeWindowId')
        nodes = u.get('nodes', [])
        if not (native(d, before) and s.get('sameWindow') is True and u.get('complete') is True
                and u.get('truncated') is False and u.get('documentRoots') == 1
                and u.get('windowId') == r.get('windowId') == window
                and r.get('status') == 'observed' and r.get('truncated') is False
                and r.get('sameNativeWindowBeforeAfter') is True
                and isinstance(nodes, list) and 0 < len(nodes) <= 256 and u.get('nodeCount') == len(nodes)
                and all(type(r.get(k)) is int and 0 <= r[k] <= 100 for k in ('nodes', 'webNodes', 'webEditables', 'webButtons'))
                and state_valid(state)):
            return False
        for i,n in enumerate(nodes):
            if not (isinstance(n, dict) and n.get('index') == i and n.get('windowId') == window
                    and type(n.get('depth')) is int and 0 <= n['depth'] <= 32
                    and type(n.get('parent')) is int and -1 <= n['parent'] < i
                    and type(n.get('children')) is int and 0 <= n['children'] <= 256
                    and all(type(n.get(k)) is bool for k in ('visible', 'enabled', 'editable', 'inputFocused'))
                    and n.get('kind') in ('webview', 'button', 'editable', 'other')):
                return False
            if (n['parent'] == -1) != (i == 0) or n['depth'] != (0 if i == 0 else nodes[n['parent']]['depth'] + 1):
                return False
            if n['children'] != sum(child.get('parent') == i for child in nodes if isinstance(child, dict)):
                return False
        roots = [n for n in nodes if n['kind'] == 'webview' and n['parent'] >= 0 and nodes[n['parent']]['kind'] == 'webview']
        if len(roots) != 1 or u.get('rootChildren') != roots[0]['children'] or not roots[0]['visible']:
            return False
        for kind, key in [('editable', 'visibleWebEditables'), ('button', 'visibleWebButtons')]:
            if sum(n.get('kind') == kind and n.get('visible') is True for n in nodes) != u.get(key):
                return False
        if sum(n.get('kind') == 'webview' for n in nodes) != u.get('webNodes'):
            return False
        return (not before or (empty_body(state) and u.get('rootTitle') == 'original' and u.get('rootChildren') == 0
                and u.get('webNodes') == r.get('webNodes') == 2 and r.get('nodes') == len(nodes)
                and u.get('visibleWebEditables') == u.get('visibleWebButtons') == r.get('webEditables') == r.get('webButtons') == 0))

    before, after, operation = (p.get(k, {}) for k in ('before', 'after', 'operation'))
    before, after, operation = (v if isinstance(v, dict) else {} for v in (before, after, operation))
    valid = sample(before, True) and sample(after)
    if valid:
        b, a = before['dom'], after['dom']
        valid = (native(operation, True) and state_valid(operation.get('state')) and empty_body(operation.get('state'))
                 and b['nativeWindowId'] == a['nativeWindowId'] == operation.get('nativeWindowId')
                 and b['webViewIdentity'] == a['webViewIdentity'] == operation.get('webViewIdentity')
                 and b['state']['timeOrigin'] == a['state']['timeOrigin'] == operation.get('state', {}).get('timeOrigin')
                 and native(operation.get('immediateAfterNative', {}))
                 and operation['immediateAfterNative']['nativeWindowId'] == b['nativeWindowId']
                 and operation['immediateAfterNative']['webViewIdentity'] == b['webViewIdentity'])
    operation_ok = (operation.get('operation') == mode and type(p.get('nativeFocusAttempts')) is int
                    and p['nativeFocusAttempts'] == (1 if mode == 'request_focus' else 0)
                    and (type(operation.get('requestFocusReturned')) is bool if mode == 'request_focus'
                         else 'requestFocusReturned' not in operation))
    after_ui, after_reader = after.get('automation', {}), after.get('reader', {})
    after_ui, after_reader = (v if isinstance(v, dict) else {} for v in (after_ui, after_reader))
    visible_after = (after_ui.get('visibleWebEditables') == after_ui.get('visibleWebButtons') ==
                     after_reader.get('webEditables') == after_reader.get('webButtons') == 2)
    eligible = (not errors and lifecycle.get('methodContrastEligible') is True and valid and operation_ok
                and p.get('status') == 'observed' and p.get('eligible') is True
                and p.get('sameDocument') is True and p.get('sameWindowAcrossSamples') is True
                and p.get('requestedDelayMs') == 500 and type(p.get('actualDelayMs')) is int
                and 500 <= p['actualDelayMs'] <= 20000 and p.get('controlsVisibleAfter') is visible_after
                and all(p.get(k) is False for k in ('rendererModeKnown', 'nativeLeafCacheHitProven', 'readerRootChildrenKnown')))
    return {'records': records, 'errors': errors, 'probeContrastEligible': eligible,
            'nativeFocusObserved': after.get('dom', {}).get('viewFocus') if eligible else None,
            'controlsVisibleAfter': visible_after if eligible else None, 'productFixProven': False}

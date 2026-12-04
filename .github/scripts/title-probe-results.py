"""Fail closed on incomplete title-only receipts; never convert a target failure to pass."""
import importlib.util
import math
from pathlib import Path

spec = importlib.util.spec_from_file_location('title_record_reader', Path(__file__).with_name('native-focus-probe-results.py'))
reader = importlib.util.module_from_spec(spec)
spec.loader.exec_module(reader)
KEY = 'failed_editable_title_probe'


def audit(output, expected, mode, lifecycle):
    if mode not in ('sham', 'title_only'):
        raise ValueError('Unknown title probe mode')
    records, errors = reader.read_records(output, expected, KEY)
    s = lifecycle.get('summary', {}).get('titleProbe', {})
    if not isinstance(s, dict):
        s = {}
    if not (type(s.get('schema')) is int and s['schema'] == 1 and s.get('arm') == mode
            and type(s.get('pair')) is int and s['pair'] == 0
            and type(s.get('position')) is int and s['position'] == 0
            and s.get('inFlight') is False and s.get('uncertainWork') is False):
        errors.append('Title summary identity/quiescence mismatch')
    result = dict(records=records, errors=errors, probeContrastEligible=False,
                  productFixProven=False, nativeLeafCacheHitProven=False)
    if s.get('status') == 'notInvoked':
        if records or s.get('eligible') is not False or s.get('originalFailureRetained') is not False:
            errors.append('Uninvoked title probe mismatch')
        result['reason'] = 'no_original_readiness_failure'
        return result
    if len(records) != 1:
        errors.append('Exactly one invoked title receipt required')
        return result
    p = records[0]
    if {k: v for k, v in p.items() if k not in ('before', 'after')} != s:
        errors.append('Title summary differs from raw receipt')
    if lifecycle.get('targetStatus') != 'failed' or p.get('originalFailureRetained') is not True:
        errors.append('Original title target failure not retained')

    def document(d):
        if not isinstance(d, dict):
            return False
        state = d.get('state')
        return (all(d.get(k) is True for k in ('attached', 'shown', 'windowFocus', 'imeKnown'))
                and d.get('viewFocus') is False and d.get('isFocused') is False and d.get('imeVisible') is False
                and type(d.get('nativeWindowId')) is int and d['nativeWindowId'] >= 0
                and type(d.get('webViewIdentity')) is int
                and isinstance(state, dict) and state.get('status') == 'observed'
                and type(state.get('timeOrigin')) in (int, float) and math.isfinite(state['timeOrigin']) and state['timeOrigin'] > 0
                and state.get('title') in ('original', 'marker') and state.get('active') == 'BODY'
                and state.get('readyState') == 'complete' and state.get('visibility') == 'visible'
                and state.get('hasFocus') is False and state.get('composerEmpty') is True and state.get('editorEmpty') is True
                and all(type(state.get(k)) is int and state[k] == 0 for k in ('eventCount', 'focusTraceCount', 'focusin', 'focusout', 'submitCount', 'buttonCount'))
                and type(state.get('bodyElementCount')) is int and state['bodyElementCount'] > 0
                and state.get('sameBodyDuringEval') is True and state.get('sameTitleNode') is True
                and type(state.get('titleWrite')) is bool and isinstance(state.get('composition'), dict)
                and all(isinstance(state['composition'].get(f), dict) and
                        all(type(state['composition'][f].get(k)) is int and state['composition'][f][k] == 0
                            for k in ('starts', 'updates', 'ends', 'inputs')) for f in ('composer', 'editor')))

    def sample(v, before=False):
        if not isinstance(v, dict):
            return False
        d, a, r = (v.get(k) for k in ('dom', 'automation', 'reader'))
        if not (document(d) and isinstance(a, dict) and isinstance(r, dict)):
            return False
        nodes = a.get('nodes')
        if not (v.get('sameWindow') is True and a.get('complete') is True and a.get('truncated') is False
                and a.get('windowId') == r.get('windowId') == d['nativeWindowId']
                and isinstance(nodes, list) and 0 < len(nodes) <= 256 and a.get('nodeCount') == len(nodes)
                and a.get('documentRoots') == 1 and a.get('rootTitle') in ('original', 'marker')
                and r.get('status') == 'observed' and r.get('truncated') is False
                and r.get('sameNativeWindowBeforeAfter') is True
                and all(type(r.get(k)) is int and 0 <= r[k] <= 100 for k in ('nodes', 'webNodes', 'webEditables', 'webButtons'))):
            return False
        for i, n in enumerate(nodes):
            if not (isinstance(n, dict) and type(n.get('index')) is int and n['index'] == i
                    and n.get('windowId') == d['nativeWindowId']
                    and type(n.get('parent')) is int and -1 <= n['parent'] < i
                    and type(n.get('children')) is int and n['children'] >= 0
                    and type(n.get('depth')) is int and 0 <= n['depth'] <= 32
                    and type(n.get('visible')) is bool and n.get('kind') in ('other', 'webview', 'editable', 'button')):
                return False
            if (n['parent'] == -1) != (i == 0) or n['depth'] != (0 if i == 0 else nodes[n['parent']]['depth'] + 1):
                return False
            if n['children'] != sum(c.get('parent') == i for c in nodes if isinstance(c, dict)):
                return False
        roots = [n for n in nodes if n['kind'] == 'webview' and n['parent'] >= 0 and nodes[n['parent']]['kind'] == 'webview']
        if a.get('webNodes') != sum(n['kind'] == 'webview' for n in nodes):
            return False
        if len(roots) != 1 or not roots[0]['visible'] or a.get('rootChildren') != roots[0]['children']:
            return False
        for kind, field in [('editable', 'visibleWebEditables'), ('button', 'visibleWebButtons')]:
            if sum(n['kind'] == kind and n['visible'] for n in nodes) != a.get(field):
                return False
        return (not before or (a['rootChildren'] == 0 and a['rootTitle'] == d['state']['title'] == 'original'
                and a['visibleWebEditables'] == a['visibleWebButtons'] == r['webEditables'] == r['webButtons'] == 0
                and r['webNodes'] == sum(n['kind'] == 'webview' for n in nodes) == 2 and r['nodes'] == len(nodes)))

    b, a, op = (p.get(k) for k in ('before', 'after', 'operation'))
    if not (sample(b, True) and sample(a) and document(op)):
        return result
    before, after = b['dom'], a['dom']
    bs, os, ass = before['state'], op['state'], after['state']
    title = 'marker' if mode == 'title_only' else 'original'
    same = (before['nativeWindowId'] == op['nativeWindowId'] == after['nativeWindowId']
            and before['webViewIdentity'] == op['webViewIdentity'] == after['webViewIdentity']
            and bs['timeOrigin'] == os['timeOrigin'] == ass['timeOrigin']
            and bs['bodyElementCount'] == os['bodyElementCount'] == ass['bodyElementCount'])
    visible = a['automation']['visibleWebEditables'] == a['automation']['visibleWebButtons'] == a['reader']['webEditables'] == a['reader']['webButtons'] == 2
    marker = a['automation']['rootTitle'] == 'marker'
    eligible = (not errors and lifecycle.get('methodContrastEligible') is True and same
                and p.get('eligible') is True and p.get('eligibility') == 'eligible' and p.get('status') == 'observed'
                and all(p.get(k) is True for k in ('sameDocument', 'sameVirtualRoot', 'sameWindowAcrossSamples'))
                and p.get('nativeLeafCacheHitProven') is False and p.get('requestedDelayMs') == 500
                and type(p.get('actualDelayMs')) is int and 500 <= p['actualDelayMs'] <= 20000
                and bs['titleWrite'] is False and ass['titleWrite'] is False and os['titleWrite'] is (mode == 'title_only')
                and os['title'] == ass['title'] == title and p.get('newTitleOnSameVirtualRoot') is marker
                and (mode == 'title_only' or not marker)
                and p.get('controlsVisibleAfter') is visible)
    result.update(probeContrastEligible=eligible, controlsVisibleAfter=visible if eligible else None,
                  newTitleOnSameVirtualRoot=marker if eligible else None)
    return result

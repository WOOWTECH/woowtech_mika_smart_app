"""Audit actual Gboard panel actions; OS/service identity stays a runner gate.

The pinned capture() enforces Gboard package/IME-window identity on device. Its
receipt exposes the window id and complete tree, but not each node's package;
this parser does not pretend to independently recheck omitted identity fields.
Clipboard history verification covers the owned synthetic tile only.
"""
import importlib.util
import json
from pathlib import Path
import re

# Load an isolated module: do not change the editing parser used by other cohorts.
_spec = importlib.util.spec_from_file_location('_panel_framing', Path(__file__).with_name('gboard-editing-results.py'))
_framing = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_framing)
_framing.KEY = 'gboard_panel_result'
_framing.MAX_RECEIPT_BYTES = 32 * 1024
STAGE_KEY = 'gboard_panel_stage'
PACKAGE = 'com.google.android.inputmethod.latin'
FIELDS = {'editor': ('editor', 'contenteditable'), 'textarea': ('composer', 'textarea')}
METHODS = {
    ('editor', 'clipboard'): 'actualGboardEditorClipboardPanel',
    ('textarea', 'clipboard'): 'actualGboardTextareaClipboardPanel',
    ('editor', 'clipboard-draft'): 'actualGboardEditorClipboardDraft',
    ('textarea', 'clipboard-draft'): 'actualGboardTextareaClipboardDraft',
    ('editor', 'emoji'): 'actualGboardEditorEmojiPanel',
    ('textarea', 'emoji'): 'actualGboardTextareaEmojiPanel',
}
ONBOARDING_METHOD = 'actualGboardTextareaClipboardDraftViaOnboardingButton'
TEXT = {'emoji': '😀', 'clipboard': '面板測試🙂', 'clipboard-draft': '面板測試🙂'}
STATES = ('before', 'panelReady', 'delivered', 'hidden', 'reopened')
COUNTERS = ('starts', 'updates', 'ends', 'inputs', 'focusout', 'documentFocusout',
            'otherFieldEvents', 'submitCount', 'buttonCount')
ACTIONS = {
    'open_emoji_panel': (('Emoji button',), 16),
    'insert_emoji': (('grinning face', '😀'), 16),
    'open_clipboard_panel': (('Clipboard',), 16),
    'clipboard_focus_enable': (('Turn on clipboard.',), 64),
    'clipboard_enable': (('Turn on clipboard.',), 16),
    'clipboard_reopen_after_enable': (('Clipboard',), 16),
    'paste_clipboard_tile': ((TEXT['clipboard'],), 16),
    'reopen_features_menu': (('Open features menu',), 16),
    'reopen_clipboard_panel': (('Clipboard',), 16),
    'select_owned_clip': ((TEXT['clipboard'],), 32),
    'delete_owned_clip': (('Delete',), 16),
}


def _integer(value, low=0, high=2**53 - 1):
    return type(value) is int and low <= value <= high


def _stages(raw, expected, errors):
    block, records = {}, []
    active = False
    result_seen = False
    for line in raw.splitlines():
        field = re.fullmatch(r'INSTRUMENTATION_STATUS: ([^=]+)=(.*)', line)
        if field:
            block[field[1]] = field[2]  # Duplicate fields are rejected by _read_receipt.
        elif line.startswith('INSTRUMENTATION_STATUS_CODE:'):
            code = line.removeprefix('INSTRUMENTATION_STATUS_CODE: ')
            if STAGE_KEY in block:
                if not active or code != '2' or result_seen or _framing.KEY in block:
                    errors.append('Panel stage outside active method or after result')
                try:
                    data = block[STAGE_KEY]
                    if len(data.encode('utf-8')) > 192 * 1024:
                        raise ValueError('Stage cap')
                    stage = json.loads(data, object_pairs_hook=_framing._unique_object,
                                       parse_constant=_framing._no_constant)
                    if not isinstance(stage, dict):
                        raise ValueError('Stage object')
                    records.append(stage)
                except (ValueError, RecursionError):
                    errors.append('Malformed, duplicate-key or oversized panel stage')
            if _framing.KEY in block:
                result_seen = True
            if code == '1':
                active = block.get('class', '') + '#' + block.get('test', '') == expected
            elif code != '2':
                active = False
            block = {}
        elif line.startswith('INSTRUMENTATION_CODE:'):
            active = False
    if STAGE_KEY in block:
        errors.append('Unfinished panel stage')
    return records


def _labels(node):
    return [v for key in ('text', 'description') if isinstance(v := node.get(key), str)]


def _matching(nodes, labels):
    allowed = {label.lower() for label in labels}
    return [i for i, node in enumerate(nodes) if node['visible'] and
            any(label.lower() in allowed for label in _labels(node))]


def _clipboard_header(nodes):
    return any(node['visible'] and node.get('text') == 'Clipboard' for node in nodes)


def _clipboard_enabled(nodes):
    # 445f's enabled panel exposes the off-label without a trailing period.
    # A toolbar suggestion alone is never panel evidence.
    return (_clipboard_header(nodes) and bool(_matching(nodes, ('Turn off clipboard',)))
            and not _matching(nodes, ('Turn on clipboard.',)))


def _screen(screen, require_accessibility_focus=False):
    """Verify complete bounded topology before following any action lineage."""
    if not isinstance(screen, dict) or screen.get('complete') is not True:
        return False
    nodes = screen.get('nodes')
    if not (screen.get('truncated', False) is False and isinstance(nodes, list) and 0 < len(nodes) <= 256
            and _integer(screen.get('windowId')) and _integer(screen.get('nodeCount'), 1, 256)
            and screen['nodeCount'] == len(nodes) and _integer(screen.get('treeBytes'), 2, 128 * 1024)
            and _integer(screen.get('queryElapsedMs'), 0, 12000)
            and _integer(screen.get('polls'), 1) and _integer(screen.get('incompletePolls'), 0, 128)):
        return False
    child_counts = [0] * len(nodes)
    for i, node in enumerate(nodes):
        if not isinstance(node, dict):
            return False
        if not (_integer(node.get('index')) and node['index'] == i and _integer(node.get('parent'), -1, i - 1)
                and _integer(node.get('depth'), 0, 32) and _integer(node.get('childCount'), 0, 255)
                and all(type(node.get(key)) is bool for key in
                        ('visible', 'enabled', 'checked', 'selected', 'checkable', 'editable', 'scrollable'))):
            return False
        if (require_accessibility_focus or 'accessibilityFocused' in node) and type(node.get('accessibilityFocused')) is not bool:
            return False
        parent = node['parent']
        if (parent == -1) != (i == 0) or node['depth'] != (0 if i == 0 else nodes[parent]['depth'] + 1):
            return False
        if parent >= 0:
            child_counts[parent] += 1
        for key in ('text', 'description', 'resource', 'class'):
            if key not in node:
                return False
            value = node[key]
            if value is not None:
                if not isinstance(value, str):
                    return False
                try:
                    if len(value.encode('utf-16-le')) // 2 > 256:
                        return False
                except UnicodeError:
                    return False
        actions = node.get('actions')
        if not (isinstance(actions, list) and len(actions) <= 32 and
                all(_integer(action, 1, 2**31 - 1) for action in actions) and len(set(actions)) == len(actions)):
            return False
        # If future receipts add identities, reject contradictory values.
        if 'windowId' in node and (not _integer(node['windowId']) or node['windowId'] != screen['windowId']):
            return False
        if 'package' in node and node['package'] != PACKAGE:
            return False
    if child_counts != [node['childCount'] for node in nodes]:
        return False
    try:
        serialized_bytes = len(json.dumps(nodes, ensure_ascii=False, separators=(',', ':')).encode('utf-8'))
    except (ValueError, UnicodeError, RecursionError):
        return False
    if serialized_bytes > 128 * 1024:
        return False
    observations = screen.get('navigationObservations')
    if not isinstance(observations, list) or len(observations) != screen['incompletePolls']:
        return False
    previous_poll, previous_time = 0, -1
    for observation in observations:
        if not (isinstance(observation, dict) and observation.get('complete') is False
                and _integer(observation.get('poll'), previous_poll + 1, screen['polls'] - 1)
                and _integer(observation.get('elapsedMs'), max(previous_time, 0), screen['queryElapsedMs'])
                and _integer(observation.get('visitedNodes'), 1, 256)):
            return False
        previous_poll, previous_time = observation['poll'], observation['elapsedMs']
    return True


def _action(screen, labels, action_id, require_freshness=False, require_accessibility_focus=False):
    action = screen.get('action')
    if not isinstance(action, dict):
        return False
    supplied = action.get('labels')
    if not (isinstance(supplied, list) and all(isinstance(v, str) for v in supplied)
            and len(supplied) == len(labels) and set(supplied) == set(labels)
            and _integer(action.get('actionId')) and action['actionId'] == action_id
            and _integer(action.get('attempts')) and action['attempts'] == 1 and action.get('accepted') is True):
        return False
    nodes = screen['nodes']
    matches = _matching(nodes, labels)
    reported = action.get('labelIndices')
    if not (matches and isinstance(reported, list) and all(_integer(v) for v in reported) and reported == matches):
        return False
    targets = set()
    for index in matches:
        while index >= 0 and action_id not in nodes[index]['actions']:
            index = nodes[index]['parent']
        if index < 0:
            return False
        targets.add(index)
    if not (_integer(action.get('actionIndex'), 0, len(nodes) - 1) and targets == {action['actionIndex']}):
        return False
    if require_accessibility_focus and any(nodes[i].get('accessibilityFocused') is not True
                                           for i in set(matches + [action['actionIndex']])):
        return False
    if require_freshness:
        freshness = action.get('freshness')
        if (not isinstance(freshness, dict) or set(freshness) != {'refreshedIndices', 'matched'}
                or freshness.get('matched') is not True):
            return False
        refreshed = freshness.get('refreshedIndices')
        # Source/target first, then every visible panel guard in tree index order.
        guards = sorted(set(_matching(nodes, ('Turn on clipboard.', 'Turn off clipboard'))) |
                        {i for i, node in enumerate(nodes) if node['visible'] and node.get('text') == 'Clipboard'})
        expected = list(dict.fromkeys(matches + [action['actionIndex']] + guards))
        if not (isinstance(refreshed, list) and all(_integer(i, 0, len(nodes) - 1) for i in refreshed)
                and refreshed == expected):
            return False
    target = nodes[action['actionIndex']]
    return target['visible'] and target['enabled']


PASTE_KEY = 'gboard_panel_paste_observation'


def _paste_records(raw, expected, errors):
    block, records = {}, []
    active = result_seen = terminal = False
    for line in raw.splitlines():
        match = re.fullmatch(r'INSTRUMENTATION_STATUS: ([^=]+)=(.*)', line)
        if match:
            if match[1] in block or terminal:
                errors.append('Duplicate/post-terminal paste observation field')
            block[match[1]] = match[2]
        elif line.startswith('INSTRUMENTATION_STATUS_CODE:'):
            code = line.removeprefix('INSTRUMENTATION_STATUS_CODE: ')
            if PASTE_KEY in block:
                if not active or code != '2' or result_seen or terminal or len(block) != 1:
                    errors.append('Paste observation outside exact active method/status2')
                try:
                    payload = block[PASTE_KEY]
                    if len(payload.encode('utf-8')) > 160 * 1024:
                        raise ValueError('Paste observation cap')
                    obj = json.loads(payload, object_pairs_hook=_framing._unique_object,
                                     parse_constant=_framing._no_constant)
                    if not isinstance(obj, dict):
                        raise ValueError('Paste observation object')
                    records.append(obj)
                except (ValueError, RecursionError):
                    errors.append('Malformed/oversized paste observation')
            if _framing.KEY in block:
                result_seen = True
            if code == '1':
                active = block.get('class', '') + '#' + block.get('test', '') == expected
            elif code != '2':
                active = False
            block = {}
        elif line.startswith('INSTRUMENTATION_CODE:'):
            active = False
            terminal = True
    if PASTE_KEY in block:
        errors.append('Unfinished paste observation')
    return records


def _timing(value):
    if not isinstance(value, dict) or type(value.get('schema')) is not int or value['schema'] != 1:
        return False
    keys = ('startedElapsedRealtimeMs', 'endedElapsedRealtimeMs', 'startedUptimeMs',
            'endedUptimeMs', 'elapsedMs', 'uptimeMs')
    if not all(_integer(value.get(k)) for k in keys) or value.get('timeoutCauseEstablished') is not False:
        return False
    return (value['endedElapsedRealtimeMs'] - value['startedElapsedRealtimeMs'] == value['elapsedMs']
            and value['endedUptimeMs'] - value['startedUptimeMs'] == value['uptimeMs'])


def _paste_observation(raw, expected, receipt, stages, errors):
    """Diagnostic only: never replace action refusal/JUnit failure with a pass."""
    observations = _paste_records(raw, expected, errors)
    enabled = 'pasteObservationSchema' in receipt
    metadata = {'status': 'legacy_unavailable' if not enabled else 'notInvoked'}
    if not enabled:
        if observations:
            errors.append('Paste observation without explicit source schema')
        return metadata
    if (type(receipt['pasteObservationSchema']) is not int or receipt['pasteObservationSchema'] != 1
            or expected not in (_framing.CLASS + '#' + METHODS['textarea', 'clipboard-draft'],
                                _framing.CLASS + '#' + ONBOARDING_METHOD)):
        errors.append('Paste observation schema/field/method mismatch')
    attempts = [s for s in stages if s.get('stage') == 'paste_clipboard_tile']
    if len(attempts) > 1:
        errors.append('Duplicate paste stage')
    stage = attempts[0] if attempts else {}
    screen = stage.get('screen', {})
    screen = screen if isinstance(screen, dict) else {}
    action = screen.get('action', {})
    action = action if isinstance(action, dict) else {}
    attempted = type(action.get('attempts')) is int and action['attempts'] == 1
    if attempted and not _timing(action.get('timing')):
        errors.append('Single paste action timing missing/malformed')
    refused = attempted and action.get('accepted') is False
    if not refused:
        if observations:
            errors.append('Post-refusal observation without a refused paste')
        return dict(metadata, status='action_observed' if attempted else 'notInvoked')
    if (stage.get('status') != 'failed' or not _screen(screen, require_accessibility_focus=True)
            or not _action(dict(screen, action=dict(action, accepted=True)), *ACTIONS['paste_clipboard_tile'],
                           require_freshness=True) or not _clipboard_enabled(screen.get('nodes', []))):
        errors.append('Refused paste source stage/lineage malformed')
    if len(observations) != 1:
        errors.append('Refused paste requires exactly one independent observation')
        return dict(metadata, status='missing')
    d = observations[0]
    late = 'lateDeliveryRevision' in d
    if late and (type(d.get('lateDeliveryRevision')) is not int or d['lateDeliveryRevision'] != 1
                 or receipt.get('focusedPasteRevision') != 1 or receipt.get('lateDeliveryRevision') != 1
                 or not expected.endswith(('\u0023productFocusedClipboardPaste', '\u0023platformFocusedClipboardPaste'))):
        errors.append('Late DOM observation requires the exact focused scope/revision')
    fixed = dict(schema=1, stage='paste_clipboard_tile', sequence=stage.get('sequence'),
                 fieldId='composer', fieldKind='textarea', panel='clipboard-draft',
                 expectedWindowId=screen.get('windowId'), actionIndex=action.get('actionIndex'),
                 actionId=16, accepted=False, originalFailureRetained=True, additionalActions=0,
                 readMode='accessibility_snapshot_no_cache_clear', delay='fixed_late_sample' if late else 'none', atomic=False,
                 mayUseCachedNodes=True, waitBudgetMs=2000)
    if any(type(d.get(k)) is not type(v) or d.get(k) != v for k, v in fixed.items()):
        errors.append('Paste observation identity/scope mismatch')
    if (not _integer(d.get('startedElapsedRealtimeMs')) or not _integer(d.get('elapsedMs'))
            or type(d.get('inFlight')) is not bool
            or d.get('status') not in ('collected', 'timeout', 'unavailable', 'capped')):
        errors.append('Paste observation completion/timing malformed')
    timing = action.get('timing', {})
    if _timing(timing) and _integer(d.get('startedElapsedRealtimeMs')):
        if d['startedElapsedRealtimeMs'] < timing['endedElapsedRealtimeMs']:
            errors.append('Paste observation precedes original action completion')
    if d.get('status') == 'capped':
        if d.get('truncated') is not True or 'dom' in d or 'panelObservation' in d or 'lateDom' in d:
            errors.append('Capped paste observation must explicitly omit both snapshots')
        return dict(metadata, status='capped')
    if d.get('truncated', False) is not False:
        errors.append('Unmarked paste observation truncation')
    observed = []
    for key in (('dom', 'lateDom', 'panelObservation') if late else ('dom', 'panelObservation')):
        part = d.get(key)
        if not isinstance(part, dict) or part.get('status') not in ('observed', 'unavailable'):
            errors.append(key + ' observation status missing')
            continue
        if part['status'] == 'unavailable':
            continue
        stamp = part.get('capturedElapsedRealtimeMs')
        if (not _integer(stamp) or not _integer(d.get('startedElapsedRealtimeMs'))
                or not d['startedElapsedRealtimeMs'] <= stamp < d['startedElapsedRealtimeMs'] + 2000):
            errors.append(key + ' observation outside active deadline')
        observed.append(key)
        if key == 'panelObservation':
            tree = part.get('snapshot', {})
            if (not _screen(tree, require_accessibility_focus=True)
                    or tree.get('windowId') != d.get('expectedWindowId')
                    or type(tree.get('windowType')) is not int or tree['windowType'] != 2
                    or tree.get('sameWindow') is not True or tree.get('packageMatchesGboard') is not True):
                errors.append('Post-refusal panel tree incomplete/wrong window')
        else:
            if (part.get('fieldId') != 'composer' or part.get('fieldKind') != 'textarea'
                    or part.get('sameDocument') is not True):
                errors.append('Post-refusal DOM identity mismatch')
            for key in ('activeField', 'documentFocused', 'otherFieldEmpty', 'valueTruncated'):
                if type(part.get(key)) is not bool:
                    errors.append('Post-refusal DOM boolean missing')
            try:
                if (not isinstance(part.get('value'), str) or len(part['value'].encode('utf-16-le')) // 2 > 32
                        or not _integer(part.get('valueLength'))):
                    raise ValueError('DOM value bound')
            except (UnicodeError, ValueError):
                errors.append('Post-refusal DOM value bound malformed')
            for key in COUNTERS + ('selectionStart', 'selectionEnd'):
                if not _integer(part.get(key)):
                    errors.append('Post-refusal DOM counter/selection malformed')
    if d.get('status') == 'collected' and d.get('inFlight') is not False:
        errors.append('Collected paste observation still in flight')
    return dict(metadata, status='observed' if len(observed) == (3 if late else 2) else 'partial_or_unavailable',
                originalFailureRetained=True)


def audit(raw, field, panel):
    return _audit(raw, field, panel)


def _audit(raw, field, panel, *, action_contract=None, focused_paste=False):
    """Return {valid, errors}; never convert failed/missing JUnit results to pass."""
    errors = []
    result = {'valid': False, 'errors': errors}
    onboarding = panel == 'clipboard-onboarding'
    if onboarding:
        if field != 'textarea':
            errors.append('Play body-onboarding control is textarea-only')
            return result
        panel = 'clipboard-draft'
    if not isinstance(field, str) or field not in FIELDS or not isinstance(panel, str) or panel not in TEXT:
        errors.append('Unknown field or panel')
        return result
    if not isinstance(raw, str):
        errors.append('Instrumentation output must be text')
        return result
    try:
        if len(raw.encode('utf-8')) > _framing.MAX_RAW_BYTES:
            raise ValueError('Raw cap')
    except (UnicodeError, ValueError):
        errors.append('Invalid or oversized instrumentation output')
        return result
    expected = _framing.CLASS + '#' + (ONBOARDING_METHOD if onboarding else METHODS[field, panel])
    receipt = _framing._read_receipt(raw, expected, errors)
    stages = _stages(raw, expected, errors)
    if receipt is None:
        return result

    observation = _paste_observation(raw, expected, receipt, stages, errors)
    if "pasteObservationSchema" in receipt or PASTE_KEY in raw:
        result["pasteObservation"] = observation

    def expect(obj, key, value, path):
        if type(obj.get(key)) is not type(value) or obj[key] != value:
            errors.append(path + '.' + key + ' mismatch/missing')

    def clean(obj, path):
        if any(key in obj for key in ('failureType', 'failurePhase', 'cleanupFailureType', 'restoreFailureType')):
            errors.append(path + ' contains failure marker')
        if obj.get('truncated', False) is not False:
            errors.append(path + ' truncated')

    clipboard = panel in ('clipboard', 'clipboard-draft')
    history = panel == 'clipboard'
    identity = dict(zip(('fieldId', 'fieldKind'), FIELDS[field]))
    for key, value in dict(identity, schema=1, panel=panel, status='passed', phase='complete',
                           manualConnections=0, webTextInjection=False, axPasteUsed=False,
                           disposableAvdRequired=True, privatePreferencesRestored=False,
                           sameDocument=True, singlePanelDeliveryVerified=True, draftReopenVerified=True,
                           reopenActions=1, clipboardWritten=clipboard).items():
        expect(receipt, key, value, 'result')
    clean(receipt, 'result')
    if onboarding:
        expect(receipt, 'clipboardEnableControl', 'onboarding-button', 'result')
        expect(receipt, 'clipboardOptInRequired', True, 'result')
    elif 'clipboardEnableControl' in receipt:
        errors.append('Onboarding receipt cannot replace the toolbar case')
    if focused_paste:
        if not onboarding or action_contract is None:
            errors.append('Focused paste requires its independent contract')
        expect(receipt, 'focusedPasteRevision', 1, 'result')
        expect(receipt, 'focusedPasteCopyReleased', True, 'result')
    elif 'focusedPasteRevision' in receipt:
        errors.append('Focused paste cannot impersonate the original method')
    focus_stage = 'clipboard_focus_onboarding' if onboarding else 'clipboard_focus_enable'
    enable_stage = 'clipboard_enable_onboarding' if onboarding else 'clipboard_enable'
    actions = dict(ACTIONS)
    if onboarding:
        del actions['clipboard_focus_enable'], actions['clipboard_enable']
        actions[focus_stage] = (('Turn on Clipboard',), 64)
        actions[enable_stage] = (('Turn on Clipboard',), 16)
    if focused_paste:
        actions['clipboard_focus_paste'] = ((TEXT['clipboard'],), 64)
    restore = receipt.get('automationRestore')
    if not isinstance(restore, dict) or restore.get('verified') is not True:
        errors.append('UiAutomation restoration not verified')
    elif any(key.endswith('ErrorType') or key in ('failureType', 'errorType') for key in restore):
        errors.append('UiAutomation restoration contains an error')

    if clipboard:
        for key in ('clipboardInitiallyEmpty', 'clipboardCleared', 'clipboardEmptyAfter'):
            expect(receipt, key, True, 'result')
        if history:
            expect(receipt, 'ownedHistoryTileRemoved', True, 'result')
            if 'historyCleanupRequested' in receipt:
                expect(receipt, 'historyCleanupRequested', True, 'result')
            if type(receipt.get('cleanupReopenRequired')) is not bool:
                errors.append('cleanupReopenRequired boolean missing')
        else:
            expect(receipt, 'historyCleanupRequested', False, 'result')
            if any(key in receipt for key in ('ownedHistoryTileRemoved', 'cleanupReopenRequired',
                                              'cleanupDiagnosticOnly', 'cleanupCompleted', 'cleanupDomStates',
                                              'cleanupSelectionActions', 'cleanupDeleteActions', 'clipboardEditInventory')):
                errors.append('Draft-only method claims unrelated history cleanup')
        if type(receipt.get('clipboardOptInRequired')) is not bool:
            errors.append('clipboardOptInRequired boolean missing')
        names = ['open_clipboard_panel', 'clipboard_admission']
        if receipt.get('clipboardOptInRequired') is True:
            if type(receipt.get('optInReopenRequired')) is not bool:
                errors.append('optInReopenRequired boolean missing')
            names += [focus_stage, enable_stage, 'clipboard_post_enable_location']
            if receipt.get('optInReopenRequired') is True:
                names.append('clipboard_reopen_after_enable')
        elif 'optInReopenRequired' in receipt:
            errors.append('optInReopenRequired requires actual opt-in')
        names += ['clipboard_enabled'] + (['clipboard_focus_paste'] if focused_paste else []) + ['paste_clipboard_tile']
        if history:
            names += ['clipboard_cleanup_location']
            if receipt.get('cleanupReopenRequired') is True:
                names += ['reopen_features_menu', 'reopen_clipboard_panel']
            names += ['clipboard_reopened', 'select_owned_clip', 'delete_owned_clip', 'owned_clip_absent']
    else:
        names = ['open_emoji_panel', 'emoji_panel_ready', 'insert_emoji']
        if any(key in receipt for key in ('clipboardInitiallyEmpty', 'clipboardCleared', 'clipboardEmptyAfter',
                                          'ownedHistoryTileRemoved', 'clipboardOptInRequired', 'cleanupReopenRequired',
                                          'optInReopenRequired', 'historyCleanupRequested')):
            errors.append('Emoji receipt claims unrelated clipboard operations')
    expect(receipt, 'panelStageCount', len(names), 'result')
    if len(stages) != len(names):
        errors.append('Missing or duplicate panel stages')
    for i, stage in enumerate(stages):
        if i >= len(names):
            break
        name = names[i]
        expect(stage, 'stage', name, 'stage')
        expect(stage, 'sequence', i, name)
        expect(stage, 'status', 'observed', name)
        clean(stage, name)
        screen = stage.get('screen')
        if not _screen(screen, require_accessibility_focus=clipboard):
            errors.append(name + ' requires a complete bounded tree')
            continue
        clean(screen, name + '.screen')
        if name in actions:
            valid_action = (_action(screen, *actions[name], require_freshness=clipboard,
                                    require_accessibility_focus=(name == enable_stage)) if action_contract is None else
                            action_contract(name, screen, *actions[name], clipboard, name == enable_stage))
            if not valid_action:
                errors.append(name + ' action/label lineage, focus or required freshness invalid')
            if onboarding and name in (focus_stage, enable_stage):
                candidates = [n['index'] for n in screen['nodes'] if n['visible'] and n['enabled'] and
                    n.get('class') == 'android.widget.Button' and n.get('text') == 'Turn on Clipboard' and
                    n.get('description') == 'Turn on Clipboard']
                action = screen.get('action', {})
                if (not _clipboard_header(screen['nodes']) or len(candidates) != 1 or
                    action.get('labelIndices') != candidates or action.get('actionIndex') != candidates[0]):
                    errors.append(name + ' requires exact unique body button and header, no ancestor fallback')
            if name == 'clipboard_reopen_after_enable' and _clipboard_header(screen['nodes']):
                errors.append('Post-enable reopen must start outside the clipboard panel')
            if name in ('paste_clipboard_tile', 'select_owned_clip', 'delete_owned_clip') and not _clipboard_enabled(screen['nodes']):
                errors.append(name + ' requires the enabled clipboard panel in the same pre-action tree')
        else:
            if 'action' in screen:
                errors.append(name + ' must be observation only')
            nodes = screen['nodes']
            if name == 'emoji_panel_ready':
                if not _matching(nodes, ('grinning face', '😀')):
                    errors.append('Visible exact emoji tile readiness not observed')
            elif name == 'clipboard_admission':
                enable = bool(_matching(nodes, ('Turn on clipboard.',)))
                if not _clipboard_header(nodes) or enable != receipt.get('clipboardOptInRequired'):
                    errors.append('Clipboard opt-in evidence mismatch')
            elif name == 'clipboard_enabled':
                if not _clipboard_enabled(nodes):
                    errors.append('Enabled clipboard panel not observed')
            elif name == 'clipboard_post_enable_location':
                in_panel = _clipboard_enabled(nodes)
                outside_panel = not _clipboard_header(nodes) and any(
                    node['visible'] and node.get('description') == 'Clipboard' for node in nodes)
                if in_panel == outside_panel or type(receipt.get('optInReopenRequired')) is not bool or receipt['optInReopenRequired'] != outside_panel:
                    errors.append('Post-enable branch not proved by location tree')
            elif name == 'clipboard_cleanup_location':
                in_panel = _clipboard_enabled(nodes) and bool(_matching(nodes, (TEXT['clipboard'],)))
                outside_panel = not _clipboard_header(nodes) and bool(_matching(nodes, ('Open features menu',)))
                if in_panel == outside_panel or type(receipt.get('cleanupReopenRequired')) is not bool or receipt['cleanupReopenRequired'] != outside_panel:
                    errors.append('Clipboard cleanup branch not proved by location tree')
            elif name == 'clipboard_reopened':
                if not _clipboard_enabled(nodes) or not _matching(nodes, (TEXT['clipboard'],)):
                    errors.append('Reopened enabled clipboard panel and owned tile not observed')
            elif name == 'owned_clip_absent':
                if not _clipboard_enabled(nodes) or _matching(nodes, (TEXT['clipboard'],)):
                    errors.append('Owned clipboard history tile absence not observed')
            else:
                errors.append('Unknown observation stage')

    states = receipt.get('states')
    if not isinstance(states, list) or len(states) != len(STATES):
        errors.append('Exactly five DOM states required')
        return result
    doms = []
    for i, state in enumerate(states):
        name = STATES[i]
        if not isinstance(state, dict) or not isinstance(state.get('dom'), dict):
            errors.append(name + ' state/dom must be objects')
            continue
        expect(state, 'name', name, 'states')
        dom = state['dom']
        doms.append(dom)
        value = '' if i < 2 else TEXT[panel]
        length = len(value.encode('utf-16-le')) // 2
        for key, expected_value in dict(identity, value=value, valueLength=length,
                                       selectionStart=length, selectionEnd=length, activeField=True,
                                       documentFocused=True, otherFieldEmpty=True, valueTruncated=False,
                                       otherFieldEvents=0, focusout=0, documentFocusout=0,
                                       submitCount=0, buttonCount=0).items():
            expect(dom, key, expected_value, name)
        for key in COUNTERS:
            if not _integer(dom.get(key)):
                errors.append(name + '.' + key + ' invalid counter')
        for key in ('activeEditor', 'textareaEmpty'):
            if key in dom:
                if field == 'textarea':
                    errors.append(name + ' contains editor-only alias')
                else:
                    expect(dom, key, True, name)
    if errors:
        return result
    for i, dom in enumerate(doms):
        if dom['starts'] != dom['ends']:
            errors.append(STATES[i] + ' has open composition')
        if i < 2 and any(dom[key] for key in COUNTERS):
            errors.append(STATES[i] + ' must precede all input/composition events')
        if focused_paste and i >= 2 and dom['inputs'] != 1:
            errors.append(STATES[i] + ' must have exactly one input')
        if i >= 2 and dom['inputs'] < 1:
            errors.append(STATES[i] + ' has no delivered input event')
    for i in (3, 4):
        if any(doms[i][key] != doms[2][key] for key in COUNTERS + ('value', 'valueLength', 'selectionStart', 'selectionEnd')):
            errors.append(STATES[i] + ' changed delivered value/counters/selection')
    result['valid'] = not errors
    return result

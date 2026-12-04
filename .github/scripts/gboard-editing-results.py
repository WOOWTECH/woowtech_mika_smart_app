"""Strict receipts for synthetic AX selection/paste and real Gboard replacement.

audit(raw, field) accepts runner fields editor|textarea. This gate checks the
selected JUnit result and editing receipt; the runner still owns OS/IME/service
identity, setting restoration and the preceding Chinese keyboard UI evidence.
It does not establish TalkBack gesture/speech or an IME emoji-picker result.
"""
import json
import re

KEY = 'gboard_traditional_chinese'
CLASS = 'com.wangzan101.mika.woowbot.BotWebExistingTalkBackDeviceTest'
FIELDS = {
    'editor': ('editor', 'contenteditable', 'actualGboardTraditionalChineseEditorEditing'),
    'textarea': ('composer', 'textarea', 'actualGboardTraditionalChineseTextareaEditing'),
}
STATES = ('beforePaste', 'pasted', 'selectedForReplacement', 'replaced', 'hidden', 'reopened')
VALUES = ('你', '您好🙂', '您好🙂', '你好🙂', '你好🙂', '你好🙂')
SELECTIONS = ((0, 1), (4, 4), (0, 1), (1, 1), (1, 1), (1, 1))
COUNTERS = ('starts', 'updates', 'ends', 'inputs', 'focusout', 'documentFocusout',
            'otherFieldEvents', 'submitCount', 'buttonCount')
MAX_RECEIPT_BYTES = 440 * 1024  # Same bound as the emitting fixture.
MAX_RAW_BYTES = 8 * 1024 * 1024


def _unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError('Duplicate JSON member')
        result[key] = value
    return result


def _no_constant(_):
    raise ValueError('Non-finite JSON number')


def _read_receipt(raw, expected, errors):
    """Bind one status-2 payload between the exact method's start and success."""
    block, records = {}, []
    starts = completions = terminals = 0
    active = False
    for line in raw.splitlines():
        if line.startswith('INSTRUMENTATION_STATUS: '):
            match = re.fullmatch(r'INSTRUMENTATION_STATUS: ([^=]+)=(.*)', line)
            if match is None:
                errors.append('Malformed instrumentation status field')
                continue
            key, value = match.groups()
            if terminals or key in block:
                errors.append('Duplicate or post-terminal status field')
            block[key] = value
        elif line.startswith('INSTRUMENTATION_STATUS_CODE:'):
            code = line.removeprefix('INSTRUMENTATION_STATUS_CODE: ')
            if terminals:
                errors.append('Status code after instrumentation terminal')
            identity = block.get('class', '') + '#' + block.get('test', '')
            if ('class' in block or 'test' in block) and identity != expected:
                errors.append('Status belongs to another or incomplete method')
            if 'numtests' in block and block['numtests'] != '1':
                errors.append('Expected one selected JUnit method')
            if KEY in block:
                if code != '2' or not active:
                    errors.append('Editing receipt outside selected active method')
                try:
                    payload = block[KEY]
                    if len(payload.encode('utf-8')) > MAX_RECEIPT_BYTES:
                        raise ValueError('Receipt cap')
                    value = json.loads(payload, object_pairs_hook=_unique_object, parse_constant=_no_constant)
                    if not isinstance(value, dict):
                        raise ValueError('Receipt must be an object')
                    records.append(value)
                except (ValueError, RecursionError):
                    errors.append('Malformed, duplicate-key or oversized editing JSON')
            if code in ('1', '0', '-1', '-2', '-3', '-4'):
                if identity != expected or block.get('numtests') != '1':
                    errors.append('Incomplete exact method framing')
                if code == '1':
                    if starts or completions:
                        errors.append('Duplicate or late method start')
                    starts += 1
                    active = identity == expected
                else:
                    if starts != 1 or completions or not active:
                        errors.append('Method completion without one active start')
                    completions += 1
                    active = False
                    if code != '0':
                        errors.append('Selected JUnit method did not pass')
            elif code != '2':
                errors.append('Unknown or malformed instrumentation status code')
            block = {}
        elif line.startswith('INSTRUMENTATION_CODE:'):
            if (line != 'INSTRUMENTATION_CODE: -1' or terminals or block or active
                    or starts != 1 or completions != 1):
                errors.append('Invalid instrumentation terminal/order')
            terminals += 1
        elif (line.startswith(('INSTRUMENTATION_FAILED:', 'INSTRUMENTATION_ABORTED:',
                               'INSTRUMENTATION_RESULT: shortMsg=')) or 'FAILURES!!!' in line):
            errors.append('JUnit or instrumentation reported failure')
    if block or active or (starts, completions, terminals) != (1, 1, 1):
        errors.append('Incomplete or duplicate instrumentation lifecycle')
    if len(records) != 1:
        errors.append('Exactly one editing receipt required')
        return None
    return records[0]


def audit(raw, field):
    """Return {valid, errors}; errors contain fixed schema paths, never raw data."""
    errors = []
    result = {'valid': False, 'errors': errors}
    if not isinstance(field, str) or field not in FIELDS:
        errors.append('Unknown runner field; expected editor or textarea')
        return result
    if not isinstance(raw, str):
        errors.append('Instrumentation output must be text')
        return result
    try:
        if len(raw.encode('utf-8')) > MAX_RAW_BYTES:
            raise ValueError('Raw cap')
    except (UnicodeError, ValueError):
        errors.append('Invalid or oversized instrumentation output')
        return result
    field_id, kind, method = FIELDS[field]
    receipt = _read_receipt(raw, CLASS + '#' + method, errors)
    if receipt is None:
        return result

    def expect(obj, key, value, path):
        if type(obj.get(key)) is not type(value) or obj[key] != value:
            errors.append(path + '.' + key + ' mismatch/missing')

    def identity(obj, path):
        expect(obj, 'fieldId', field_id, path)
        expect(obj, 'fieldKind', kind, path)

    def count(obj, key, path):
        value = obj.get(key)
        if type(value) is not int or not 0 <= value <= 2**53 - 1:
            errors.append(path + '.' + key + ' must be a nonnegative safe integer')

    identity(receipt, 'receipt')
    for key, value in {'schema': 1, 'status': 'observed', 'manualConnections': 0,
                       'webTextInjection': False, 'committedChineseVerified': True,
                       'languageSelectionVerified': True, 'committedDraftReopenVerified': True}.items():
        expect(receipt, key, value, 'receipt')
    edit = receipt.get('editing')
    if not isinstance(edit, dict):
        errors.append('editing object required')
        return result
    identity(edit, 'editing')
    for key, value in {'schema': 1, 'status': 'passed', 'clipboardInitiallyEmpty': True,
                       'clipboardWritten': True, 'clipboardCleared': True, 'clipboardEmptyAfter': True,
                       'sameDocument': True, 'pasteActions': 1, 'pasteAccepted': True,
                       'replacementPhoneticActions': 3, 'replacementCandidateActions': 1}.items():
        expect(edit, key, value, 'editing')
    for path, obj in (('receipt', receipt), ('editing', edit)):
        if any(key in obj for key in ('failureType', 'failurePhase', 'cleanupFailureType', 'returnFailureType')):
            errors.append(path + ' contains a failure marker')
        if obj.get('screensOmitted', False) is not False or obj.get('truncated', False) is not False:
            errors.append(path + ' is truncated')

    selections = edit.get('selectionActions')
    if not isinstance(selections, list) or len(selections) != 2:
        errors.append('Exactly two selection actions required')
    else:
        for i, selection in enumerate(selections):
            if not isinstance(selection, dict):
                errors.append('Selection action must be an object')
                continue
            for key, value in {'start': 0, 'end': 1, 'attempts': 1, 'accepted': True,
                               'domStart': 0, 'domEnd': 1}.items():
                expect(selection, key, value, 'selectionActions[' + str(i) + ']')

    states = edit.get('states')
    if not isinstance(states, list) or len(states) != len(STATES):
        errors.append('Exactly six ordered editing states required')
        return result
    doms = []
    for i, state in enumerate(states):
        path = STATES[i]
        if not isinstance(state, dict) or not isinstance(state.get('dom'), dict):
            errors.append(path + ' state/dom must be objects')
            continue
        expect(state, 'name', path, 'states[' + str(i) + ']')
        dom = state['dom']
        doms.append(dom)
        identity(dom, path)
        for key, value in {'value': VALUES[i], 'valueLength': len(VALUES[i].encode('utf-16-le')) // 2,
                           'selectionStart': SELECTIONS[i][0], 'selectionEnd': SELECTIONS[i][1],
                           'activeField': True, 'documentFocused': True, 'otherFieldEmpty': True,
                           'valueTruncated': False, 'otherFieldEvents': 0, 'submitCount': 0,
                           'buttonCount': 0}.items():
            expect(dom, key, value, path)
        for key in COUNTERS:
            count(dom, key, path)
        # Existing editor aliases must not falsely describe the textarea as empty.
        for key in ('activeEditor', 'textareaEmpty'):
            if key in dom:
                if field == 'textarea':
                    errors.append(path + ' contains editor-only legacy alias')
                else:
                    expect(dom, key, True, path)
    # Type/shape failures stop relational comparisons, never turn into exceptions.
    if errors:
        return result

    for i, dom in enumerate(doms):
        if dom['starts'] != dom['ends'] or dom['inputs'] < 1:
            errors.append(STATES[i] + ' is not a committed, delivered value')
        if dom['documentFocusout'] < dom['focusout']:
            errors.append(STATES[i] + ' document focusout count is inconsistent')
        if any(dom[key] != doms[0][key] for key in ('focusout', 'documentFocusout')):
            errors.append(STATES[i] + ' changed focusout counters')
        if i and any(dom[key] < doms[i - 1][key] for key in COUNTERS):
            errors.append(STATES[i] + ' decreased cumulative event counters')
    for before, after in ((0, 1), (2, 3)):
        if doms[after]['inputs'] <= doms[before]['inputs']:
            errors.append(STATES[after] + ' did not deliver a new input event')
    for before, after in ((1, 2), (3, 4), (3, 5)):
        keys = ('value', 'valueLength') + COUNTERS
        if after != 2:
            keys += ('selectionStart', 'selectionEnd')
        if any(doms[before][key] != doms[after][key] for key in keys):
            errors.append(STATES[after] + ' changed preserved value/counters/selection')
    result['valid'] = not errors
    return result

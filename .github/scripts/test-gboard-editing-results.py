"""Offline framing/schema mutations only; no device or product pass evidence."""
import copy
import importlib.util
import json
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location('editing', Path(__file__).with_name('gboard-editing-results.py'))
editing = importlib.util.module_from_spec(spec)
spec.loader.exec_module(editing)


def payload(field='editor', composed=False):
    field_id, kind, _ = editing.FIELDS[field]
    states = []
    for i, name in enumerate(editing.STATES):
        compositions = int(composed) * (2 if i >= 3 else 1)
        dom = dict(fieldId=field_id, fieldKind=kind, value=editing.VALUES[i],
                   valueLength=1 if i == 0 else 4, selectionStart=editing.SELECTIONS[i][0],
                   selectionEnd=editing.SELECTIONS[i][1], activeField=True, documentFocused=True,
                   otherFieldEmpty=True, valueTruncated=False, otherFieldEvents=0,
                   starts=compositions, updates=compositions * 3, ends=compositions,
                   inputs=1 if i == 0 else 2 if i < 3 else 3,
                   focusout=2, documentFocusout=5, submitCount=0, buttonCount=0,
                   lastInputIsComposing=False, lastCompositionBoundary='compositionend' if composed else None,
                   elapsedRealtimeMs=1000 + i * 100)
        if field == 'editor':
            dom.update(activeEditor=True, textareaEmpty=True)
        states.append(dict(name=name, dom=dom))
    selection = dict(start=0, end=1, attempts=1, accepted=True, domStart=0, domEnd=1)
    return dict(schema=1, status='observed', fieldId=field_id, fieldKind=kind, manualConnections=0,
                webTextInjection=False, committedChineseVerified=True, languageSelectionVerified=True,
                committedDraftReopenVerified=True,
                editing=dict(schema=1, status='passed', fieldId=field_id, fieldKind=kind,
                             clipboardInitiallyEmpty=True, clipboardWritten=True, clipboardCleared=True,
                             clipboardEmptyAfter=True, sameDocument=True, pasteActions=1, pasteAccepted=True,
                             replacementPhoneticActions=3, replacementCandidateActions=1,
                             selectionActions=[dict(selection), dict(selection)], states=states))


def status(field, code):
    return (f'INSTRUMENTATION_STATUS: class={editing.CLASS}\n'
            f'INSTRUMENTATION_STATUS: test={editing.FIELDS[field][2]}\n'
            f'INSTRUMENTATION_STATUS: numtests=1\nINSTRUMENTATION_STATUS_CODE: {code}\n')


def diagnostic(p):
    return f'INSTRUMENTATION_STATUS: {editing.KEY}={json.dumps(p, ensure_ascii=False)}\nINSTRUMENTATION_STATUS_CODE: 2\n'


def raw(p, field='editor'):
    return status(field, 1) + diagnostic(p) + status(field, 0) + 'INSTRUMENTATION_CODE: -1\n'


class EditingAuditTests(unittest.TestCase):
    def valid(self, p, field='editor'):
        return editing.audit(raw(p, field), field)

    def rejects(self, p, field='editor'):
        result = self.valid(p, field)
        self.assertFalse(result['valid'], result)
        self.assertTrue(result['errors'])

    def test_both_fields_with_and_without_dom_composition(self):
        for field in editing.FIELDS:
            for composed in (False, True):
                with self.subTest(field=field, composed=composed):
                    self.assertEqual(self.valid(payload(field, composed), field), {'valid': True, 'errors': []})

    def test_every_required_contract_member_missing_or_wrong_type(self):
        original = payload()
        paths = [(), ('editing',)]
        paths += [('editing', 'selectionActions', i) for i in range(2)]
        paths += [('editing', 'states', i) for i in range(6)]
        paths += [('editing', 'states', i, 'dom') for i in range(6)]
        optional = {'activeEditor', 'textareaEmpty', 'lastInputIsComposing', 'lastCompositionBoundary', 'elapsedRealtimeMs'}
        for path in paths:
            obj = original
            for key in path:
                obj = obj[key]
            for key, value in obj.items():
                if key in optional:
                    continue
                for replacement in ('missing', None, [], 'wrong', True if type(value) is int else 1):
                    with self.subTest(path=path, key=key, replacement=replacement):
                        p = copy.deepcopy(original)
                        target = p
                        for part in path:
                            target = target[part]
                        if replacement == 'missing':
                            del target[key]
                        else:
                            target[key] = replacement
                        self.rejects(p)

    def test_cleanup_and_identity_flags_must_be_true(self):
        for key in ('clipboardInitiallyEmpty', 'clipboardWritten', 'clipboardCleared', 'clipboardEmptyAfter', 'sameDocument', 'pasteAccepted'):
            p = payload(); p['editing'][key] = False
            with self.subTest(key=key):
                self.rejects(p)
        for key in ('committedChineseVerified', 'languageSelectionVerified', 'committedDraftReopenVerified'):
            p = payload(); p[key] = False
            self.rejects(p)

    def test_field_mismatch_and_textarea_legacy_alias_rejected(self):
        for field in editing.FIELDS:
            p = payload(field)
            other = 'textarea' if field == 'editor' else 'editor'
            self.rejects(p, other)
            for i in range(6):
                p = payload(field); p['editing']['states'][i]['dom']['fieldId'] = editing.FIELDS[other][0]
                self.rejects(p, field)
        for key in ('activeEditor', 'textareaEmpty'):
            p = payload('textarea'); p['editing']['states'][0]['dom'][key] = True
            self.rejects(p, 'textarea')

    def test_utf16_emoji_and_selection_boundaries(self):
        for i in range(6):
            for key, value in [('valueLength', 3), ('selectionStart', 2), ('selectionEnd', 2),
                               ('value', '你好\ud83d'), ('value', '你好\ufffd'), ('valueTruncated', True)]:
                p = payload(); p['editing']['states'][i]['dom'][key] = value
                # JSON's escaped surrogate stays parseable; audit must still reject it.
                output = raw(p).encode('utf-8', 'backslashreplace').decode('utf-8')
                with self.subTest(state=i, key=key):
                    self.assertFalse(editing.audit(output, 'editor')['valid'])

    def test_strict_action_counts_and_selection_records(self):
        for key in ('pasteActions', 'replacementPhoneticActions', 'replacementCandidateActions'):
            for value in (0, 2, 4, True, 1.0, -1):
                if type(value) is int and value == payload()['editing'][key]:
                    continue
                p = payload(); p['editing'][key] = value
                self.rejects(p)
        for i in range(2):
            for key, value in [('attempts', 2), ('accepted', False), ('start', 1), ('end', 2), ('domStart', 1), ('domEnd', 2)]:
                p = payload(); p['editing']['selectionActions'][i][key] = value
                self.rejects(p)
        for value in ([], [dict(payload()['editing']['selectionActions'][0])], payload()['editing']['selectionActions'] * 2):
            p = payload(); p['editing']['selectionActions'] = value
            self.rejects(p)

    def test_input_must_grow_at_both_deliveries(self):
        for i, count in ((1, 1), (3, 2)):
            p = payload(); p['editing']['states'][i]['dom']['inputs'] = count
            self.rejects(p)

    def test_selected_hidden_reopened_preserve_every_counter(self):
        for i in (2, 4, 5):
            for key in editing.COUNTERS:
                p = payload(); p['editing']['states'][i]['dom'][key] += 1
                with self.subTest(state=i, key=key):
                    self.rejects(p)

    def test_invalid_open_decreasing_or_boolean_counters(self):
        for i in range(6):
            p = payload(composed=True)
            p['editing']['states'][i]['dom']['ends'] += 1
            self.rejects(p)
            for key in editing.COUNTERS:
                for value in (-1, True, 1.0):
                    p = payload(); p['editing']['states'][i]['dom'][key] = value
                    self.rejects(p)
        p = payload(composed=True)
        for i in range(3, 6):
            p['editing']['states'][i]['dom']['updates'] = 0
        self.rejects(p)

    def test_state_sequence_missing_duplicate_extra_and_swapped(self):
        original = payload()['editing']['states']
        for states in (original[:-1], original + [original[-1]], [original[0]] * 6,
                       [original[1], original[0]] + original[2:]):
            p = payload(); p['editing']['states'] = states
            self.rejects(p)

    def test_failure_markers_and_truncation_cannot_claim_pass(self):
        for section in (None, 'editing'):
            for key, value in [('failureType', 'AssertionError'), ('cleanupFailureType', 'Error'),
                               ('failurePhase', 'cleanup'), ('returnFailureType', 'Error'),
                               ('screensOmitted', True), ('truncated', True)]:
                p = payload(); (p if section is None else p[section])[key] = value
                self.rejects(p)

    def test_exact_method_and_junit_success_required(self):
        p = payload(); original = raw(p)
        for code in ('-1', '-2', '-3', '-4', '99'):
            output = original.replace(status('editor', 0), status('editor', code))
            self.assertFalse(editing.audit(output, 'editor')['valid'])
        for output in (original.replace(editing.CLASS, 'different.Class'),
                       original.replace(editing.FIELDS['editor'][2], editing.FIELDS['textarea'][2]),
                       original.replace('numtests=1', 'numtests=2'),
                       original.replace('INSTRUMENTATION_STATUS: numtests=1\n', ''),
                       original + 'FAILURES!!!\n', original + 'INSTRUMENTATION_FAILED: failed\n',
                       original + 'INSTRUMENTATION_RESULT: shortMsg=failed\n'):
            self.assertFalse(editing.audit(output, 'editor')['valid'])

    def test_receipt_must_be_unique_and_inside_live_method(self):
        p = payload(); start, end, diag = status('editor', 1), status('editor', 0), diagnostic(p)
        terminal = 'INSTRUMENTATION_CODE: -1\n'
        for output in (start + end + terminal, diag + start + end + terminal,
                       start + end + diag + terminal, start + end + terminal + diag,
                       start + diag * 2 + end + terminal, start * 2 + diag + end + terminal,
                       start + diag + end * 2 + terminal, start + diag + end + terminal * 2,
                       start + diag + end, start + diag + terminal + end,
                       raw(p).replace('INSTRUMENTATION_CODE: -1', 'INSTRUMENTATION_CODE: 0'),
                       raw(p) + f'INSTRUMENTATION_STATUS: {editing.KEY}={{}}\n'):
            self.assertFalse(editing.audit(output, 'editor')['valid'])
        # Contradictory class/test fields on status 2 cannot borrow the active identity.
        output = raw(p).replace(diag, 'INSTRUMENTATION_STATUS: class=wrong.Class\n' + diag)
        self.assertFalse(editing.audit(output, 'editor')['valid'])

    def test_malformed_duplicate_json_and_framing(self):
        p = payload(); body = json.dumps(p)
        for malformed in ('{', '[]', 'null', body.replace('"schema": 1', '"schema": 1, "schema": 1', 1),
                          body.replace('"pasteActions": 1', '"pasteActions": 0, "pasteActions": 1'),
                          body[:-1] + ', "unknown": NaN}', '[' * 1100 + ']' * 1100):
            output = status('editor', 1) + f'INSTRUMENTATION_STATUS: {editing.KEY}={malformed}\nINSTRUMENTATION_STATUS_CODE: 2\n' + status('editor', 0) + 'INSTRUMENTATION_CODE: -1\n'
            self.assertFalse(editing.audit(output, 'editor')['valid'])
        for output in (raw(p).replace(diagnostic(p), diagnostic(p).replace('INSTRUMENTATION_STATUS_CODE: 2', 'INSTRUMENTATION_STATUS_CODE: bad')),
                       raw(p).replace(diagnostic(p), diagnostic(p).split('INSTRUMENTATION_STATUS_CODE')[0] + diagnostic(p)),
                       raw(p).replace('INSTRUMENTATION_STATUS: numtests=1', 'INSTRUMENTATION_STATUS: numtests=1\nINSTRUMENTATION_STATUS: numtests=1')):
            self.assertFalse(editing.audit(output, 'editor')['valid'])

    def test_other_status2_service_receipts_allowed(self):
        p = payload()
        other = 'INSTRUMENTATION_STATUS: existing_talkback={"phase":"ready"}\nINSTRUMENTATION_STATUS_CODE: 2\n'
        output = other + raw(p).replace(diagnostic(p), other + diagnostic(p) + other)
        self.assertTrue(editing.audit(output, 'editor')['valid'])

    def test_bad_arguments_and_caps_fail_closed(self):
        for field in ('composer', 'unknown', None, [], True):
            self.assertFalse(editing.audit(raw(payload()), field)['valid'])
        for output in (None, [], 1, '\ud800', 'x' * (editing.MAX_RAW_BYTES + 1)):
            self.assertFalse(editing.audit(output, 'editor')['valid'])
        p = payload(); p['unused'] = 'x' * editing.MAX_RECEIPT_BYTES
        self.rejects(p)


if __name__ == '__main__':
    unittest.main()

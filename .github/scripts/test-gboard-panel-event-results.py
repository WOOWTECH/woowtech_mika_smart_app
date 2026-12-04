"""Offline synthetic trace mutations. Never invokes adb or a keyboard action."""
import copy
import importlib.util
import json
from pathlib import Path
import unittest


def load(name, file):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name(file))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


audit = load('event_results', 'gboard-panel-event-results.py')
samples = load('panel_samples', 'test-gboard-panel-results.py')
runner = load('event_runner', 'webview-talkback-emulator.py')


def fixture(refused='clipboard_enable'):
    final, stages = samples.fixtures(panel='clipboard-draft', opt_in=True)
    markers = [dict(stage='scope', boundary='listener_installed', uptime=1000)]
    for index, name in enumerate(audit.ACTION_STAGES):
        stage = next(s for s in stages if s['stage'] == name)
        sc, start = stage['screen'], 1010 + 100 * index
        stamps = [start, start + 1, start + 2, start + 2, start + 65]
        markers.extend(dict(stage=name, boundary=b, uptime=t) for b, t in zip(audit.BOUNDARIES, stamps))
        sc['queryCompletedUptimeMs'] = stamps[0]
        sc['action']['timing'] = dict(zip(
            ('queryCompletedUptimeMs', 'refreshCompletedUptimeMs', 'actionStartedUptimeMs', 'actionFinishedUptimeMs'),
            (stamps[0], stamps[2], stamps[3], stamps[4])))
        if name == refused:
            stage.update(status='failed', failureType='IllegalStateException')
            sc['action']['accepted'] = False
            stages = stages[:stage['sequence'] + 1]
            final.update(status='failed', phase=name, failurePhase=name, failureType='IllegalStateException',
                         panelStageCount=len(stages), clipboardWritten=False)
            break
    trace = dict(schema=1, diagnosticOnly=True, method=audit.METHOD, panel='clipboard-draft', fieldId='editor',
                 expectedWindowId=71, packageFilter=audit._panel.PACKAGE, status='observed',
                 truncated=False, droppedEvents=0, eventLimit=64, markerLimit=16, receiptByteLimit=32768,
                 listenerInstalled=True, listenerRemovalAttempted=True, listenerRemovalReturned=True,
                 leasePoisoned=False, listenerOwnership='exclusive_fresh_single_method_attested',
                 previousListenerVerified=False, previousListenerGetterAvailable=False,
                 stoppedAtUptime=2000, lateCallbacksExcluded=True, callbacksDrained=False,
                 eventTimesMayBeOutOfOrder=True, deliveryMayBeDelayedOrCoalesced=True,
                 eventAbsenceProvesNoTransition=False, additionalActions=0, sourceQueries=0,
                 serviceInfoChanged=False, originalFailureRetained=refused is not None,
                 markers=markers, events=[dict(type=2048, eventTime=1020, receivedUptime=1030,
                                               contentChangeFlags=1, windowId=71)])
    if refused is not None:
        trace['originalFailureType'] = 'IllegalStateException'
    return final, stages, trace


def record(key, value):
    return samples.record(key, value)


def raw(final, stages, trace, code=None):
    code = (0 if final['status'] == 'passed' else -2) if code is None else code
    body = ''
    for s in stages:
        body += record(audit.STAGE, s)
        if trace is not None and s['stage'] == ('clipboard_enable' if any(
                x['stage'] == 'clipboard_enable' for x in stages) else 'clipboard_focus_enable'):
            body += record(audit.KEY, trace)
    return (samples.status('editor', 'clipboard-draft', 1) + body + record(audit.RESULT, final)
            + samples.status('editor', 'clipboard-draft', code) + 'INSTRUMENTATION_CODE: -1\n')


class EventTraceTests(unittest.TestCase):
    def reject(self, data):
        result = audit.audit(raw(*data) if isinstance(data, tuple) else data)
        self.assertFalse(result['valid'], result)
        self.assertTrue(result['errors'])
        self.assertFalse(result['functionalPassEstablished'])

    def test_both_single_refusals_stay_failed_with_valid_trace(self):
        for failed in audit.ACTION_STAGES:
            data = fixture(failed)
            result = audit.audit(raw(*data))
            self.assertTrue(result['valid'], result)
            self.assertEqual(result['methodOutcome'], 'failed')
            self.assertTrue(result['originalFailureRetained'])
            self.assertFalse(result['functionalPassEstablished'])
            parsed = runner.parse_output(raw(*data), 'editor', 'clipboard-draft')
            self.assertTrue(parsed['problems'])
            self.assertFalse(parsed['panelAudit']['valid'])
            self.assertTrue(parsed['panelEventTraceAudit']['valid'])

    def test_successful_opt_in_is_only_diagnostic_validity(self):
        result = audit.audit(raw(*fixture(None)))
        self.assertTrue(result['valid'], result)
        self.assertEqual(result['methodOutcome'], 'passed')
        self.assertFalse(result['functionalPassEstablished'])

    def test_later_failure_does_not_forge_scope_failure(self):
        final, stages, trace = fixture(None)
        final.update(status='failed', failurePhase='panel_reopen', failureType='AssertionError')
        result = audit.audit(raw(final, stages, trace))
        self.assertTrue(result['valid'], result)
        self.assertEqual(result['methodOutcome'], 'failed')
        self.assertFalse(result['originalFailureRetained'])

    def test_already_enabled_requires_observed_state_no_trace(self):
        final, stages = samples.fixtures(panel='clipboard-draft', opt_in=False)
        result = audit.audit(raw(final, stages, None))
        self.assertTrue(result['valid'], result)
        self.assertEqual(result['traceStatus'], 'notInvoked')
        stages[1]['screen']['nodes'][2]['text'] = 'Turn on clipboard.'
        self.reject((final, stages, None))

    def test_required_fields_missing_or_wrong_types(self):
        original = fixture()
        for key, value in original[2].items():
            for bad in ('missing', None, [], {}, 'wrong', 1 if isinstance(value, bool) else True):
                if key == 'events' and bad == []:
                    continue  # No matching events is valid, never proof of no transition.
                changed = copy.deepcopy(original)
                if bad == 'missing':
                    del changed[2][key]
                else:
                    changed[2][key] = bad
                with self.subTest(key=key, bad=bad):
                    self.reject(changed)

    def test_cleanup_unknown_and_caps_cannot_look_observed(self):
        for key, value in [('listenerRemovalReturned', False), ('leasePoisoned', True),
                           ('status', 'unknown'), ('status', 'capped'), ('truncated', True),
                           ('droppedEvents', 1), ('cleanupErrorType', 'IllegalStateException'),
                           ('callbackErrorType', 'RuntimeException'), ('payloadOmitted', True)]:
            changed = fixture(); changed[2][key] = value
            self.reject(changed)
        for key, count in [('events', 65), ('markers', 17)]:
            changed = fixture(); changed[2][key] = changed[2][key][:1] * count
            self.reject(changed)

    def test_event_window_and_numeric_type_validation(self):
        for key, value in [('windowId', -1), ('windowId', 72), ('windowId', True),
                           ('type', 3), ('type', True), ('eventTime', 1031), ('eventTime', -1),
                           ('receivedUptime', 2001), ('contentChangeFlags', False), ('text', 'forbidden')]:
            changed = fixture(); changed[2]['events'][0][key] = value
            self.reject(changed)
        changed = fixture(); changed[2]['expectedWindowId'] = 72
        self.reject(changed)
        changed = fixture(); changed[1][2]['screen']['windowId'] = 72
        self.reject(changed)

    def test_delayed_out_of_order_and_absent_events_are_not_causal_proof(self):
        for events in ([], [dict(type=2048, eventTime=999, receivedUptime=1040, contentChangeFlags=1, windowId=71),
                            dict(type=2048, eventTime=980, receivedUptime=1050, contentChangeFlags=0, windowId=71)]):
            changed = fixture(); changed[2]['events'] = events
            self.assertTrue(audit.audit(raw(*changed))['valid'])

    def test_marker_order_duplicates_missing_and_time_binding(self):
        for mutation in ('order', 'duplicate', 'missing', 'stage', 'boundary', 'clock', 'stop', 'timing'):
            changed = fixture(); markers = changed[2]['markers']
            if mutation == 'order': markers[2], markers[3] = markers[3], markers[2]
            if mutation == 'duplicate': markers.insert(2, copy.deepcopy(markers[2]))
            if mutation == 'missing': markers.pop()
            if mutation == 'stage': markers[2]['stage'] = 'open_clipboard_panel'
            if mutation == 'boundary': markers[2]['boundary'] = 'action_finished'
            if mutation == 'clock': markers[2]['uptime'] = 999
            if mutation == 'stop': changed[2]['stoppedAtUptime'] = 1100
            if mutation == 'timing': changed[1][3]['screen']['action']['timing']['actionFinishedUptimeMs'] += 1
            self.reject(changed)

    def test_original_false_cannot_be_relabelled_pass_or_lost(self):
        for mutation in ('junit', 'panel', 'retained', 'type', 'phase', 'accepted', 'status', 'retry'):
            changed = fixture()
            if mutation == 'junit':
                self.reject(raw(*changed, code=0)); continue
            if mutation == 'panel': changed[0]['status'] = 'passed'
            if mutation == 'retained': changed[2]['originalFailureRetained'] = False
            if mutation == 'type': changed[0]['failureType'] = 'AssertionError'
            if mutation == 'phase': changed[0]['failurePhase'] = 'panel_reopen'
            if mutation == 'accepted': changed[1][-1]['screen']['action']['accepted'] = True
            if mutation == 'status': changed[1][-1]['status'] = 'observed'
            if mutation == 'retry': changed[1][-1]['screen']['action']['attempts'] = 2
            self.reject(changed)

    def test_exact_method_and_status2_framing(self):
        original = raw(*fixture())
        payload = record(audit.KEY, fixture()[2])
        for mutation in ('missing', 'duplicate', 'before', 'after', 'result', 'code', 'wrongmethod',
                         'wrongclass', 'unfinished', 'skip', 'crash', 'terminal', 'fieldduplicate'):
            data = original
            if mutation == 'missing': data = data.replace(payload, '')
            if mutation == 'duplicate': data = data.replace(payload, payload * 2)
            if mutation == 'before': data = payload + data.replace(payload, '')
            if mutation == 'after': data = data.replace(payload, '') + payload
            if mutation == 'result':
                data = data.replace(payload, '').replace(samples.status('editor', 'clipboard-draft', -2),
                                                        payload + samples.status('editor', 'clipboard-draft', -2))
            if mutation == 'code': data = data.replace(payload, payload.replace('CODE: 2', 'CODE: 0'))
            if mutation == 'wrongmethod': data = data.replace('actualGboardEditorClipboardDraft', 'actualGboardTextareaClipboardDraft')
            if mutation == 'wrongclass': data = data.replace(audit.CLASS, 'wrong.Class')
            if mutation == 'unfinished': data = data.replace('INSTRUMENTATION_CODE: -1\n', '')
            if mutation == 'skip': data = data.replace('INSTRUMENTATION_STATUS_CODE: -2', 'INSTRUMENTATION_STATUS_CODE: -3')
            if mutation == 'crash': data += 'INSTRUMENTATION_FAILED: aborted\n'
            if mutation == 'terminal': data += 'INSTRUMENTATION_CODE: -1\n'
            if mutation == 'fieldduplicate': data = data.replace(payload, payload.split('INSTRUMENTATION_STATUS_CODE:')[0] + payload)
            with self.subTest(mutation=mutation): self.reject(data)

    def test_json_duplicates_nonfinite_and_payload_caps(self):
        original = raw(*fixture())
        payload = record(audit.KEY, fixture()[2])
        for json_text in ('{', '[]', '{"schema":1,"schema":1}', '{"schema":NaN}', '{"x":"' + 'a' * 32768 + '"}'):
            data = original.replace(payload, 'INSTRUMENTATION_STATUS: ' + audit.KEY + '=' + json_text + '\nINSTRUMENTATION_STATUS_CODE: 2\n')
            self.reject(data)
        self.reject(None)
        self.reject('x' * (8 * 1024 * 1024 + 1))

    def test_partial_boundaries_are_unavailable_not_completed_observation(self):
        final, stages, trace = fixture()
        stages[-1]['screen']['action'].pop('accepted')
        trace['markers'].pop()
        self.reject((final, stages, trace))


if __name__ == '__main__':
    unittest.main()

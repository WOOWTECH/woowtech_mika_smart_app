"""Synthetic receipt mutations only; no device, focus operation or product result."""
import importlib.util
import json
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location('probe', Path(__file__).with_name('native-focus-probe-results.py'))
probe = importlib.util.module_from_spec(spec)
spec.loader.exec_module(probe)
METHOD = 'fixture.Class#selected'


def state():
    return dict(status='observed', timeOrigin=1234.5, readyState='complete', visibility='visible',
                active='BODY', hasFocus=False, composerEmpty=True, editorEmpty=True,
                eventCount=0, focusTraceCount=0, focusin=0, focusout=0, submitCount=0, buttonCount=0,
                composition={field: dict(starts=0, updates=0, ends=0, inputs=0) for field in ('composer', 'editor')})


def native(focused=False):
    return dict(attached=True, shown=True, windowFocus=True, imeKnown=True, imeVisible=False,
                nativeWindowId=57, webViewIdentity=99, viewFocus=focused, isFocused=focused)


def sample(visible=False, focused=False):
    kinds = ['other', 'webview', 'webview'] + (['editable', 'editable', 'button', 'button'] if visible else [])
    nodes = [dict(index=i, parent=(-1 if i == 0 else i - 1 if i < 3 else 2), depth=min(i, 3),
                  windowId=57, children=(1 if i < 2 else 4 if i == 2 and visible else 0),
                  visible=True, enabled=True, editable=kind == 'editable', inputFocused=False, kind=kind)
             for i, kind in enumerate(kinds)]
    return dict(dom=dict(native(focused), state=state()), sameWindow=True,
                automation=dict(complete=True, truncated=False, documentRoots=1, windowId=57,
                                nodes=nodes, nodeCount=len(nodes), webNodes=2, rootTitle='original',
                                rootChildren=4 if visible else 0, visibleWebEditables=2 if visible else 0,
                                visibleWebButtons=2 if visible else 0),
                reader=dict(status='observed', windowId=57, sameNativeWindowBeforeAfter=True,
                            truncated=False, nodes=len(nodes), webNodes=2,
                            webEditables=2 if visible else 0, webButtons=2 if visible else 0))


def payload(mode='request_focus', visible=True):
    operation = dict(native(), state=state(), operation=mode, immediateAfterNative=native(mode == 'request_focus'))
    if mode == 'request_focus':
        operation['requestFocusReturned'] = True
    return dict(schema=1, arm=mode, inFlight=False, uncertainWork=False, eligible=True,
                status='observed', originalFailureRetained=True, nativeFocusAttempts=int(mode == 'request_focus'),
                requestedDelayMs=500, actualDelayMs=501, before=sample(), after=sample(visible, mode == 'request_focus'),
                operation=operation, sameDocument=True, sameWindowAcrossSamples=True, sameVirtualRoot=True,
                controlsVisibleAfter=visible, rendererModeKnown=False, readerRootChildrenKnown=False,
                nativeLeafCacheHitProven=False)


def diagnostic(p):
    return f'INSTRUMENTATION_STATUS: {probe.KEY}={json.dumps(p)}\nINSTRUMENTATION_STATUS_CODE: 2\n'


def output(p):
    return ('INSTRUMENTATION_STATUS: class=fixture.Class\nINSTRUMENTATION_STATUS: test=selected\n'
            'INSTRUMENTATION_STATUS_CODE: 1\n' + diagnostic(p) +
            'INSTRUMENTATION_STATUS: class=fixture.Class\nINSTRUMENTATION_STATUS: test=selected\n'
            'INSTRUMENTATION_STATUS_CODE: -2\nINSTRUMENTATION_CODE: -1\n')


def lifecycle(p):
    return dict(targetStatus='failed', methodContrastEligible=True,
                summary={'nativeFocusProbe': {k: v for k, v in p.items() if k not in ('before', 'after')}})


class NativeFocusProbeTests(unittest.TestCase):
    def audit(self, p, raw=None, life=None):
        return probe.audit(output(p) if raw is None else raw, METHOD, p['arm'], lifecycle(p) if life is None else life)

    def test_both_arms_accept_complete_observations_without_reclassifying_failure(self):
        for mode in ('sham', 'request_focus'):
            for visible in (False, True):
                with self.subTest(mode=mode, visible=visible):
                    result = self.audit(payload(mode, visible))
                    self.assertTrue(result['probeContrastEligible'])
                    self.assertEqual(result['controlsVisibleAfter'], visible)
                    self.assertFalse(result['productFixProven'])

    def test_wrong_focus_count_or_operation_rejected(self):
        for mode in ('sham', 'request_focus'):
            for key, value in [('nativeFocusAttempts', 2), ('nativeFocusAttempts', True)]:
                p = payload(mode); p[key] = value
                self.assertFalse(self.audit(p)['probeContrastEligible'])
            p = payload(mode); p['operation']['operation'] = 'other'
            self.assertFalse(self.audit(p)['probeContrastEligible'])

    def test_preexisting_focus_ime_or_dom_input_rejected(self):
        for section in ('before', 'operation'):
            for key in ('viewFocus', 'isFocused', 'imeVisible'):
                p = payload(); n = p['before']['dom'] if section == 'before' else p['operation']; n[key] = True
                self.assertFalse(self.audit(p)['probeContrastEligible'])
            for key, value in [('hasFocus', True), ('eventCount', 1), ('focusTraceCount', 1), ('active', 'composer')]:
                p = payload(); n = p['before']['dom'] if section == 'before' else p['operation']; n['state'][key] = value
                self.assertFalse(self.audit(p)['probeContrastEligible'])

    def test_different_document_window_or_webview_rejected(self):
        for key in ('nativeWindowId', 'webViewIdentity'):
            p = payload(); p['after']['dom'][key] += 1
            self.assertFalse(self.audit(p)['probeContrastEligible'])
        p = payload(); p['after']['dom']['state']['timeOrigin'] += 1
        self.assertFalse(self.audit(p)['probeContrastEligible'])

    def test_summary_cannot_replace_raw_receipt(self):
        p = payload(); life = lifecycle(p); life['summary']['nativeFocusProbe']['actualDelayMs'] += 1
        self.assertTrue(self.audit(p, life=life)['errors'])

    def test_truncated_or_miscounted_tree_rejected(self):
        for sample_key in ('before', 'after'):
            for key, value in [('complete', False), ('truncated', True), ('webNodes', 1), ('rootChildren', 99), ('nodeCount', 1)]:
                p = payload(); p[sample_key]['automation'][key] = value
                self.assertFalse(self.audit(p)['probeContrastEligible'])
        p = payload(); p['after']['automation']['nodes'][-1]['parent'] = -1
        self.assertFalse(self.audit(p)['probeContrastEligible'])

    def test_missing_or_malformed_nested_data_rejected(self):
        for section in ('before', 'after', 'operation'):
            for value in (None, [], 'bad'):
                p = payload(); p[section] = value
                self.assertFalse(self.audit(p)['probeContrastEligible'])
        for section in ('dom', 'automation', 'reader'):
            p = payload(); p['after'][section] = None
            self.assertFalse(self.audit(p)['probeContrastEligible'])

    def test_reader_or_reported_result_must_agree(self):
        p = payload(); p['after']['reader']['windowId'] = 58
        self.assertFalse(self.audit(p)['probeContrastEligible'])
        p = payload(); p['controlsVisibleAfter'] = False
        self.assertFalse(self.audit(p)['probeContrastEligible'])

    def test_late_duplicate_unterminated_and_absent_receipts_rejected(self):
        p = payload(); raw = output(p)
        for value in (raw + diagnostic(p), raw.replace(diagnostic(p), diagnostic(p) * 2),
                      raw.replace(diagnostic(p), ''), raw + f'INSTRUMENTATION_STATUS: {probe.KEY}={{}}\n'):
            self.assertTrue(self.audit(p, raw=value)['errors'])

    def test_missing_original_failure_or_bad_lifecycle_rejected(self):
        p = payload(); life = lifecycle(p); life['targetStatus'] = 'passed'
        self.assertFalse(self.audit(p, life=life)['probeContrastEligible'])
        life = lifecycle(p); life['methodContrastEligible'] = False
        self.assertFalse(self.audit(p, life=life)['probeContrastEligible'])

    def test_open_work_expired_delay_and_unsupported_claim_rejected(self):
        for key, value in [('inFlight', True), ('uncertainWork', True), ('actualDelayMs', 499),
                           ('actualDelayMs', 20001), ('rendererModeKnown', True), ('nativeLeafCacheHitProven', True),
                           ('readerRootChildrenKnown', True), ('schema', True)]:
            p = payload(); p[key] = value
            self.assertFalse(self.audit(p)['probeContrastEligible'])

    def test_uninvoked_is_valid_but_ineligible(self):
        p = payload(); p.update(status='notInvoked', eligible=False, originalFailureRetained=False, nativeFocusAttempts=0)
        result = self.audit(p, raw='')
        self.assertEqual(result['errors'], [])
        self.assertFalse(result['probeContrastEligible'])
        self.assertTrue(self.audit(p)['errors'])

    def test_exact_probe_selectors_are_admitted_by_borrowed_fixture(self):
        # Guard the cross-file admission which otherwise stops at predecessor0.
        root = Path(__file__).resolve().parents[2]
        source = (root / 'app/src/androidTest/java/com/wangzan101/mika/woowbot/BotWebImeAccessibilityDeviceTest.kt').read_text()
        source = source.split('val borrowed = borrowedSyntheticServiceIdForLifecycle', 1)[1].split('checkNotNull(registry.find(id))', 1)[0]
        for method in ('textareaAfterTwelveHostsWithNativeFocusSham', 'textareaAfterTwelveHostsWithNativeFocusRequest'):
            self.assertIn('BotWebHostLifecycleDeviceTest::class.java.name + "#' + method + '"', source)


if __name__ == '__main__':
    unittest.main()

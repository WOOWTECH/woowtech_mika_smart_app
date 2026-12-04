"""Offline title receipt validation, not Android or provider-cache evidence."""
import importlib.util
from pathlib import Path
import unittest


def module(name, file):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name(file))
    m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    return m


probe = module('title', 'title-probe-results.py')
fixtures = module('receipt_fixtures', 'test-native-focus-probe-results.py')


def document(marker=False, write=False):
    return dict(fixtures.native(), state=dict(fixtures.state(), title='marker' if marker else 'original',
        titleWrite=write, sameBodyDuringEval=True, sameTitleNode=True, bodyElementCount=7))


def payload(mode='title_only', visible=False, root_marker=False):
    before, after = fixtures.sample(), fixtures.sample(visible)
    before['dom'] = document(); after['dom'] = document(mode == 'title_only')
    after['automation']['rootTitle'] = 'marker' if root_marker else 'original'
    return dict(schema=1, pair=0, position=0, arm=mode, eligible=True, eligibility='eligible',
                status='observed', originalFailureRetained=True, inFlight=False, uncertainWork=False,
                nativeLeafCacheHitProven=False, requestedDelayMs=500, actualDelayMs=501,
                before=before, after=after, operation=document(mode == 'title_only', mode == 'title_only'),
                sameDocument=True, sameVirtualRoot=True, sameWindowAcrossSamples=True,
                controlsVisibleAfter=visible, newTitleOnSameVirtualRoot=root_marker)


def output(p):
    return fixtures.output(p).replace(fixtures.probe.KEY, probe.KEY)


def lifecycle(p):
    return dict(targetStatus='failed', methodContrastEligible=True,
                summary={'titleProbe': {k: v for k, v in p.items() if k not in ('before', 'after')}})


class TitleProbeTests(unittest.TestCase):
    def audit(self, p, raw=None, life=None):
        return probe.audit(output(p) if raw is None else raw, fixtures.METHOD, p['arm'], lifecycle(p) if life is None else life)

    def test_title_delivery_and_control_recovery_are_independent(self):
        for mode in ('sham', 'title_only'):
            for visible in (False, True):
                for marker in ((False, True) if mode == 'title_only' else (False,)):
                    p = payload(mode, visible, marker); result = self.audit(p)
                    self.assertTrue(result['probeContrastEligible'])
                    self.assertEqual(result['controlsVisibleAfter'], visible)
                    self.assertEqual(result['newTitleOnSameVirtualRoot'], marker)
                    self.assertFalse(result['productFixProven']); self.assertFalse(result['nativeLeafCacheHitProven'])

    def test_wrong_operation_or_title_rejected(self):
        self.assertFalse(self.audit(payload('sham', root_marker=True))['probeContrastEligible'])
        for mode in ('sham', 'title_only'):
            for section in ('operation', 'after'):
                p = payload(mode); p[section if section == 'operation' else 'after'].get('dom', p[section])['state']['title'] = 'bad'
                self.assertFalse(self.audit(p)['probeContrastEligible'])
            p = payload(mode); p['operation']['state']['titleWrite'] = mode != 'title_only'
            self.assertFalse(self.audit(p)['probeContrastEligible'])

    def test_original_failure_and_raw_summary_binding(self):
        p = payload(); life = lifecycle(p); life['targetStatus'] = 'passed'
        self.assertTrue(self.audit(p, life=life)['errors'])
        life = lifecycle(p); life['summary']['titleProbe']['actualDelayMs'] += 1
        self.assertTrue(self.audit(p, life=life)['errors'])

    def test_focus_input_ime_and_body_changes_rejected(self):
        for section in ('before', 'after', 'operation'):
            for key, value in [('viewFocus', True), ('isFocused', True), ('imeVisible', True), ('imeKnown', False)]:
                p = payload(); doc = p[section] if section == 'operation' else p[section]['dom']; doc[key] = value
                self.assertFalse(self.audit(p)['probeContrastEligible'])
            for key, value in [('hasFocus', True), ('focusin', 1), ('sameBodyDuringEval', False), ('bodyElementCount', 8),
                               ('eventCount', 1), ('focusTraceCount', 1), ('readyState', 'loading'), ('visibility', 'hidden')]:
                p = payload(); doc = p[section] if section == 'operation' else p[section]['dom']; doc['state'][key] = value
                self.assertFalse(self.audit(p)['probeContrastEligible'])

    def test_document_or_window_replacement_rejected(self):
        for key in ('nativeWindowId', 'webViewIdentity'):
            p = payload(); p['after']['dom'][key] += 1
            self.assertFalse(self.audit(p)['probeContrastEligible'])
        p = payload(); p['after']['dom']['state']['timeOrigin'] += 1
        self.assertFalse(self.audit(p)['probeContrastEligible'])

    def test_incomplete_or_fabricated_tree_counts_rejected(self):
        for key, value in [('complete', False), ('rootChildren', 1), ('nodeCount', 99), ('visibleWebEditables', 2), ('webNodes', 1)]:
            p = payload(); p['before']['automation'][key] = value
            self.assertFalse(self.audit(p)['probeContrastEligible'])
        p = payload(); p['after']['automation']['nodes'][-1]['children'] = 1
        self.assertFalse(self.audit(p)['probeContrastEligible'])

    def test_nested_invalid_types_rejected_without_crash(self):
        for key in ('before', 'after', 'operation'):
            p = payload(); p[key] = None
            self.assertFalse(self.audit(p)['probeContrastEligible'])
        for key in ('dom', 'automation', 'reader'):
            p = payload(); p['after'][key] = []
            self.assertFalse(self.audit(p)['probeContrastEligible'])

    def test_late_duplicate_missing_receipt_rejected(self):
        p = payload(); raw = output(p)
        diagnostic = fixtures.diagnostic(p).replace(fixtures.probe.KEY, probe.KEY)
        for variant in (raw + diagnostic, raw.replace(diagnostic, diagnostic * 2), raw.replace(diagnostic, '')):
            self.assertTrue(self.audit(p, raw=variant)['errors'])

    def test_open_work_wrong_pair_and_inadequate_interval_rejected(self):
        for key, value in [('inFlight', True), ('uncertainWork', True), ('pair', 1), ('position', True),
                           ('actualDelayMs', 499), ('nativeLeafCacheHitProven', True), ('sameVirtualRoot', False)]:
            p = payload(); p[key] = value
            self.assertFalse(self.audit(p)['probeContrastEligible'])

    def test_uninvoked_is_ineligible(self):
        p = payload(); p.update(status='notInvoked', eligible=False, originalFailureRetained=False)
        result = self.audit(p, raw=''); self.assertEqual(result['errors'], []); self.assertFalse(result['probeContrastEligible'])

    def test_exact_title_selectors_borrowed_fixture_admission(self):
        root = Path(__file__).resolve().parents[2]
        s = (root / 'app/src/androidTest/java/com/wangzan101/mika/woowbot/BotWebImeAccessibilityDeviceTest.kt').read_text()
        s = s.split('val borrowed = borrowedSyntheticServiceIdForLifecycle', 1)[1].split('checkNotNull(registry.find(id))', 1)[0]
        for method in ('textareaAfterTwelveHostsWithTitleSham', 'textareaAfterTwelveHostsWithTitleUpdate'):
            self.assertIn('BotWebHostLifecycleDeviceTest::class.java.name + "#' + method + '"', s)

    def test_host_before_class_title_admission_source_contract(self):
        root = Path(__file__).resolve().parents[2]
        s = (root / 'app/src/androidTest/java/com/wangzan101/mika/woowbot/BotWebHostLifecycleDeviceTest.kt').read_text()
        s = s.split('@BeforeClass @JvmStatic fun bind()', 1)[1].split('binding.setUp()', 1)[0]
        self.assertIn('check(args.getString("enableFailedEditableDomChildProbe") != "true")', s)
        self.assertIn('check((args.getString("enableFailedEditableTitleProbe") == "true") == titleSelector)', s)
        self.assertIn('if (titleSelector) check(args.getString("enableFailedEditableNativeFocusProbe") != "true")', s)
        selectors = s.split('val titleSelector = args.getString("class") in setOf(', 1)[1].split(')', 1)[0]
        for method in ('textareaAfterTwelveHostsWithTitleSham', 'textareaAfterTwelveHostsWithTitleUpdate'):
            self.assertIn('BotWebHostLifecycleDeviceTest::class.java.name + "#' + method + '"', selectors)
        self.assertEqual(selectors.count('BotWebHostLifecycleDeviceTest::class.java.name +'), 2)


if __name__ == '__main__':
    unittest.main()

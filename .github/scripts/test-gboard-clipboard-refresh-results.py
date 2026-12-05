"""Offline independent refresh protocol mutations. Never invokes adb or a device."""
import copy
import importlib.util
import json
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch

HERE=Path(__file__).resolve().parent
ROOT=HERE.parents[1]
def load(name,path):
    s=importlib.util.spec_from_file_location(name,HERE/path);m=importlib.util.module_from_spec(s);s.loader.exec_module(m);return m
A=load('refresh_audit','gboard-clipboard-refresh-results.py')
F=load('refresh_fixtures','test-gboard-clipboard-host-results.py')
R=load('refresh_runner','play-clipboard-host-comparison.py')


def fixtures(arm,accepted=True,reopen=True):
    f=F.fixtures('platform',accepted,reopen)
    for i in (0,3):f[i]['refreshComparison']=A.contract(arm)
    f[3]['method']=A.METHODS[arm]
    a=f[1][3]['screen']['action'];a['refreshArm']=arm
    if arm=='snapshot_only':a['freshness']=dict(mode='snapshot_only',refreshedIndices=[])
    f[2]['action']=copy.deepcopy(a)
    return f

def raw(arm,f=None,code=None):
    # Only synthetic construction changes identities. The actual audit never rewrites raw.
    return F.raw('platform',fixtures(arm) if f is None else f,code).replace(
        F.A.METHODS['platform'],A.METHODS[arm]).replace(F.A.RESULT,A.RESULT)


class RefreshTests(unittest.TestCase):
    def test_both_arms_positive_and_complete_negative(self):
        for arm in A.METHODS:
            for accepted in (False,True):
                for reopen in (False,True):
                    result=R.parse(raw(arm,fixtures(arm,accepted,reopen)),'platform',arm)
                    d=result['enableDiagnostic']
                    self.assertTrue(d['valid'],result);self.assertTrue(d['observationEligible'])
                    self.assertEqual(d['methodPassed'],accepted);self.assertEqual(bool(result['problems']),not accepted)
                    self.assertFalse(d['productAcceptance']);self.assertTrue(d['diagnosticOnly'])

    def test_legacy_raw_cannot_be_new_diagnostic(self):
        for arm in A.METHODS:
            self.assertFalse(A.audit(F.raw('platform'),arm)['valid'])
            self.assertFalse(F.A.audit(raw(arm),'platform')['valid'])

    def test_old_public_audit_rejects_snapshot_only_even_with_old_method(self):
        f=F.fixtures('platform');f[1][3]['screen']['action']['freshness']=dict(mode='snapshot_only',refreshedIndices=[])
        f[2]['action']=copy.deepcopy(f[1][3]['screen']['action'])
        self.assertFalse(F.A.audit(F.raw('platform',f),'platform')['valid'])
        # The public standalone panel validator also keeps all original refresh requirements.
        F.A.P._framing.CLASS=F.A.CLASS;F.A.P.ONBOARDING_METHOD=F.A.METHODS['platform']
        self.assertFalse(F.A.P.audit(F.raw('platform',f),'textarea','clipboard-onboarding')['valid'])

    def test_wrong_arm_method_key_and_class_rejected(self):
        for arm in A.METHODS:
            s=raw(arm);other='refresh' if arm=='snapshot_only' else 'snapshot_only'
            for bad in (s.replace(A.METHODS[arm],A.METHODS[other]),s.replace(A.CLASS,'wrong.Class'),
                        s.replace(A.RESULT,F.A.RESULT),s):
                self.assertFalse(A.audit(bad,other)['valid'])
            for idx in (0,3):
                f=fixtures(arm);f[idx]['refreshComparison']['arm']=other
                self.assertFalse(A.audit(raw(arm,f),arm)['valid'])

    def test_contract_missing_unknown_and_typed_fields(self):
        for arm in A.METHODS:
            for idx in (0,3):
                for key,value in [('schema',True),('actionId',True),('stage','paste_clipboard_tile'),('scope','extra')]:
                    f=fixtures(arm);f[idx]['refreshComparison'][key]=value
                    self.assertFalse(A.audit(raw(arm,f),arm)['valid'])
                f=fixtures(arm);del f[idx]['refreshComparison']
                self.assertFalse(A.audit(raw(arm,f),arm)['valid'])
            for key,value in [('host','product'),('schema',1),('productAcceptance',True)]:
                f=fixtures(arm);f[3][key]=value
                self.assertFalse(A.audit(raw(arm,f),arm)['valid'])

    def test_snapshot_only_cannot_claim_matched_or_refreshed(self):
        for bad in [dict(refreshedIndices=[],matched=True),dict(mode='snapshot_only',refreshedIndices=[2]),
                    dict(mode='fresh',refreshedIndices=[]),dict(mode='snapshot_only',refreshedIndices=[],matched=False),
                    None,[],True]:
            f=fixtures('snapshot_only');f[1][3]['screen']['action']['freshness']=bad
            f[2]['action']=copy.deepcopy(f[1][3]['screen']['action'])
            self.assertFalse(A.audit(raw('snapshot_only',f),'snapshot_only')['valid'])

    def test_refresh_arm_cannot_skip_or_invent_freshness(self):
        for bad in [dict(mode='snapshot_only',refreshedIndices=[]),dict(matched=False,refreshedIndices=[]),
                    dict(matched=True,refreshedIndices=[]),None]:
            f=fixtures('refresh');f[1][3]['screen']['action']['freshness']=bad
            f[2]['action']=copy.deepcopy(f[1][3]['screen']['action'])
            self.assertFalse(A.audit(raw('refresh',f),'refresh')['valid'])

    def test_non_enable_action_exemption_rejected(self):
        for arm in A.METHODS:
            for i in (0,2,5,7):
                for mode in ('snapshot','extra-arm'):
                    f=fixtures(arm);action=f[1][i]['screen']['action']
                    if mode=='snapshot':action['freshness']=dict(mode='snapshot_only',refreshedIndices=[])
                    else:action['refreshArm']=arm
                    self.assertFalse(A.audit(raw(arm,f),arm)['valid'],(arm,i,mode))
            f=fixtures(arm);del f[1][3]['screen']['action']['refreshArm'];f[2]['action']=copy.deepcopy(f[1][3]['screen']['action'])
            self.assertFalse(A.audit(raw(arm,f),arm)['valid'])

    def test_same_exact_button_focus_window_and_topology_required(self):
        for arm in A.METHODS:
            for change in ('focus','class','target','window','complete','child','false-bool'):
                f=fixtures(arm);s=f[1][3]['screen'];a=s['action'];n=s['nodes'][a['actionIndex']]
                if change=='focus':n['accessibilityFocused']=False
                elif change=='class':n['class']='android.widget.FrameLayout'
                elif change=='target':a['actionIndex']=0
                elif change=='window':s['windowId']+=1
                elif change=='complete':s['complete']=False
                elif change=='child':n['childCount']+=1
                else:a['attempts']=True
                f[2]['action']=copy.deepcopy(a)
                self.assertFalse(A.audit(raw(arm,f),arm)['valid'],change)

    def test_false_cannot_paste_write_or_pass(self):
        for arm in A.METHODS:
            self.assertFalse(A.audit(raw(arm,fixtures(arm,False),0),arm)['valid'])
            for change in ('write','states','paste'):
                f=fixtures(arm,False)
                if change=='write':f[0]['clipboardWritten']=True
                elif change=='states':f[0]['states']+=fixtures(arm)[0]['states'][1:]
                else:f[1].append(fixtures(arm)[1][-1])
                self.assertFalse(A.audit(raw(arm,f),arm)['valid'])

    def test_observer_timeout_poison_and_cleanup_stay_ineligible(self):
        for arm in A.METHODS:
            for change in ('timeout','poison','cleanup','restore','missing-tree'):
                f=fixtures(arm)
                if change=='timeout':f[2]['status']='timeout'
                elif change=='poison':f[2]['inFlight']=True
                elif change=='cleanup':f[3]['cleanup']['observationQuiescent']=False
                elif change=='restore':f[0]['automationRestore']['verified']=False
                else:f[2]['panelState']={'status':'unavailable'}
                o=A.audit(raw(arm,f),arm);self.assertFalse(o['valid']);self.assertFalse(o['observationEligible'])

    def test_delivery_selection_and_other_field_not_weakened(self):
        for arm in A.METHODS:
            for i,key,value in [(2,'inputs',0),(2,'value',''),(3,'selectionEnd',0),(4,'focusout',1),(4,'otherFieldEvents',1)]:
                f=fixtures(arm);f[0]['states'][i]['dom'][key]=value
                self.assertFalse(A.audit(raw(arm,f),arm)['valid'])

    def test_strict_framing_no_duplicate_late_or_legacy_payload(self):
        for arm in A.METHODS:
            f=fixtures(arm);s=raw(arm,f);p=F.payload(A.RESULT,f[3])
            for bad in [s.replace(p,''),s.replace(p,p+p),p+s,s+p,
                        s.replace(p,p.replace('CODE: 2','CODE: 0')),s.replace('INSTRUMENTATION_CODE: -1',''),
                        s.replace(p,F.payload(F.A.RESULT,f[3])+p),s.replace('"schema": 2','"schema": 2, "schema": 2',1)]:
                self.assertFalse(A.audit(bad,arm)['valid'])

    def test_wrong_parameters_rejected_before_adb(self):
        with patch.object(R.base,'adb') as adb,patch.object(R.base,'main') as main:
            for host,arm in [('product','refresh'),('native','snapshot_only'),('platform',''),('platform',False),
                             ('platform',[]),('platform','both'),('unknown','refresh')]:
                with self.assertRaises(ValueError):R.main('unused',host,arm)
            adb.assert_not_called();main.assert_not_called()

    def test_new_instrumentation_selector_args_and_existing_commands(self):
        for arm in A.METHODS:
            cmd=R.base.ADB+['shell','am','instrument','-e','class',A.CLASS+'#'+A.METHODS[arm],
                           '-e','expectedProductWebView','preserving','fixed.runner']
            actual=R.instrumentation_command(cmd,'platform',arm)
            self.assertEqual(actual.count('instrument'),1)
            for key,value in [('clipboardHost','platform'),('expectedProductWebView','platform'),
                              ('observeClipboardRefresh','true'),('clipboardEnableRefreshArm',arm)]:
                self.assertEqual(actual.count(key),1);self.assertEqual(actual[actual.index(key)+1],value)
            for bad in [cmd+['-e','clipboardEnableRefreshArm',arm],
                        [x.replace(A.METHODS[arm],F.A.METHODS['platform']) for x in cmd]]:
                with self.assertRaises(ValueError):R.instrumentation_command(bad,'platform',arm)
        for host in F.A.METHODS:
            cmd=R.base.ADB+['shell','am','instrument','-e','expectedProductWebView','preserving','fixed.runner']
            actual=R.instrumentation_command(cmd,host)
            self.assertNotIn('clipboardEnableRefreshArm',actual);self.assertNotIn('observeClipboardRefresh',actual)

    def test_existing_fixture_bytes_restored_exactly_to_df32(self):
        path='app/src/androidTest/java/com/wangzan101/mika/woowbot/BotWebImeAccessibilityDeviceTest.kt'
        current=(ROOT/path).read_text()
        current=load("focused_source_guard", "test-gboard-clipboard-focused-paste-results.py").normalize_fixture(current)
        identity_increment='                val identity = enableRefreshArm == GboardPanelControls.EnableRefreshArm.IDENTITY_REFRESH\n                check(args.getString("observeClipboardFocusIdentity") == if (identity) "true" else null)\n                if (identity) evidence.put("focusIdentityRevision", 1)\n'
        self.assertEqual(current.count(identity_increment),1)
        current=current.replace(identity_increment,'',1)
        old=subprocess.check_output(['git','show','df32e8525520ba7a50f5928b574151527fae1e9e:'+path],cwd=ROOT,text=True)
        changes=[
            ('internal fun gboardTextareaClipboardOnboardingDraft(enableObservation: GboardEnableObservation? = null,\n'
             '        enableRefreshArm: GboardPanelControls.EnableRefreshArm? = null) {',
             'internal fun gboardTextareaClipboardOnboardingDraft(enableObservation: GboardEnableObservation? = null) {'),
            ('''            val selected = if (enableRefreshArm != null) {
                check(enableObservation?.host == "platform" && usePlatformWebViewForFixture)
                check(args.getString("observeClipboardRefresh") == "true")
                check(args.getString("clipboardEnableRefreshArm") == enableRefreshArm.wire)
                evidence.put("refreshComparison", enableRefreshArm.receipt())
                "com.wangzan101.mika.woowbot.GboardClipboardHostComparisonDeviceTest#" + enableRefreshArm.method
            } else if (enableObservation == null)''', '            val selected = if (enableObservation == null)'),
            ('GboardPanelControls(auto, evidence, view, document, enableObservation, enableRefreshArm)',
             'GboardPanelControls(auto, evidence, view, document, enableObservation)'),
        ]
        def normalize(text):
            for before,after in changes:
                if text.count(before)!=1:raise ValueError('Exact new protocol increment absent/ambiguous')
                text=text.replace(before,after,1)
            if text!=old:raise ValueError('Existing fixture changed outside the narrow protocol')
        normalize(current)
        for before,after in [('35_000','70_000'),('node(switchLabel)?.isVisibleToUser == true && webReady()',
            'webReady() && node(switchLabel)?.isVisibleToUser == true'),('controls.enableClipboard(onboardingButton = true)',
            'controls.enableClipboard(onboardingButton = false)'),('manager.clearPrimaryClip()','manager.hasPrimaryClip()')]:
            self.assertIn(before,current)
            with self.assertRaises(ValueError):normalize(current.replace(before,after,1))
        wrapper=(ROOT/'app/src/androidTest/java/com/wangzan101/mika/woowbot/GboardClipboardHostComparisonDeviceTest.kt').read_text()
        for line in ['@Test fun productTextareaBodyOnboarding() = runHost("product")',
                     '@Test fun nativeEditTextBodyOnboarding() = runHost("native")',
                     '@Test fun platformTextareaBodyOnboarding() = runHost("platform")']:
            self.assertEqual(wrapper.count(line),1)
        self.assertIn('refreshArm: GboardPanelControls.EnableRefreshArm? = null',wrapper)

    def test_only_same_workflow_changes_two_platform_arms(self):
        w=(ROOT/'.github/workflows/play-clipboard-host-comparison.yml').read_text()
        self.assertIn('host: [product, platform]',w)
        self.assertNotIn('refresh_arm: [refresh, snapshot_only]',w)
        self.assertNotIn('diagnostic: [focus_identity]',w)
        self.assertEqual(w.count('script: python3 .github/scripts/play-clipboard-host-comparison.py device-apks ${{ matrix.host }} --focused-paste'),1)
        self.assertEqual(w.count('api-level: 35'),1)
        self.assertIn('test-gboard-clipboard-refresh-results.py',w)

if __name__=='__main__':unittest.main()

"""Offline strict identity observation and sole selector/source guard regressions."""
import copy
import importlib.util
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch

HERE=Path(__file__).resolve().parent
ROOT=HERE.parents[1]
def load(name,file):
    s=importlib.util.spec_from_file_location(name,HERE/file);m=importlib.util.module_from_spec(s);s.loader.exec_module(m);return m
A=load('identity_auditor','gboard-clipboard-identity-results.py')
F=load('identity_fixtures','test-gboard-clipboard-refresh-results.py')
R=load('identity_runner','play-clipboard-host-comparison.py')

def fixtures(accepted=True,same=True):
    f=F.fixtures('refresh',accepted)
    for i in (0,3):f[i]['focusIdentityRevision']=1
    f[0]['focusIdentityCleanup']=True
    f[3]['method']=A.METHOD
    f[1][3]['screen']['action']['focusIdentity']=dict(schema=1,captured=True,focusAccepted=True,compared=True,same=same)
    f[2]['action']=copy.deepcopy(f[1][3]['screen']['action'])
    return f

def raw(f=None,code=None):
    return F.raw('refresh',fixtures() if f is None else f,code).replace(F.A.METHODS['refresh'],A.METHOD).replace(F.A.RESULT,A.RESULT)

def identity(f):return f[1][3]['screen']['action']['focusIdentity']
def changed(f):
    enable=next(s for s in f[1] if s['stage']=='clipboard_enable_onboarding')
    f[2]['action']=copy.deepcopy(enable['screen']['action'])
    return raw(f)

class IdentityTests(unittest.TestCase):
    def test_actual_equality_is_observation_not_freshness_or_success(self):
        for same in (False,True):
            for accepted in (False,True):
                parsed=R.parse(raw(fixtures(accepted,same)),'platform',focus_identity=True)
                a=parsed['enableDiagnostic']
                self.assertTrue(a['valid'],a);self.assertTrue(a['observationEligible'])
                self.assertIs(a['sameReportedNode'],same);self.assertTrue(a['identityObserved'])
                self.assertIs(a['methodPassed'],accepted);self.assertEqual(bool(parsed['problems']),not accepted)
                self.assertFalse(a['equalityIsFreshnessProof']);self.assertFalse(a['productAcceptance'])

    def test_missing_false_nonbool_extra_and_duplicate_identity_rejected(self):
        for key in ('captured','focusAccepted','compared'):
            for value in (False,1,'true',None):
                f=fixtures();identity(f)[key]=value
                self.assertFalse(A.audit(changed(f))['valid'],(key,value))
        for value in (1,'false',None,[],{}):
            f=fixtures();identity(f)['same']=value
            self.assertFalse(A.audit(changed(f))['valid'])
        for key,value in [('schema',True),('sourceNodeId',123),('fresh',True)]:
            f=fixtures();identity(f)[key]=value
            self.assertFalse(A.audit(changed(f))['valid'])
        f=fixtures();del f[1][3]['screen']['action']['focusIdentity']
        self.assertFalse(A.audit(changed(f))['valid'])
        s=raw();self.assertFalse(A.audit(s.replace('"same": true','"same": true, "same": true',1))['valid'])

    def test_unfocused_refused_or_unrelated_focus_cannot_satisfy_identity(self):
        for change in ('refused','missing','target-unfocused','wrong-action','wrong-target'):
            f=fixtures()
            if change=='refused':f[1][2]['screen']['action']['accepted']=False
            elif change=='missing':del f[1][2]
            elif change=='target-unfocused':f[1][3]['screen']['nodes'][f[1][3]['screen']['action']['actionIndex']]['accessibilityFocused']=False
            elif change=='wrong-action':f[1][2]['screen']['action']['actionId']=16
            else:f[1][2]['screen']['action']['actionIndex']=0
            self.assertFalse(A.audit(changed(f))['valid'],change)

    def test_identity_only_on_enable_and_once(self):
        for i in (0,2,5,7):
            f=fixtures();f[1][i]['screen']['action']['focusIdentity']=copy.deepcopy(identity(f))
            self.assertFalse(A.audit(changed(f))['valid'])
        f=fixtures();f[1].insert(4,copy.deepcopy(f[1][3]))
        self.assertFalse(A.audit(changed(f))['valid'])

    def test_cleanup_and_revision_are_mandatory(self):
        for key,value in [('focusIdentityCleanup',False),('focusIdentityCleanup',1),('focusIdentityCleanup',None)]:
            f=fixtures();f[0][key]=value
            self.assertFalse(A.audit(raw(f))['valid'])
        f=fixtures();del f[0]['focusIdentityCleanup'];self.assertFalse(A.audit(raw(f))['valid'])
        for i in (0,3):
            for value in (None,0,2,True,'1'):
                f=fixtures();f[i]['focusIdentityRevision']=value
                self.assertFalse(A.audit(raw(f))['valid'])

    def test_old_methods_and_keys_cannot_impersonate_new_revision(self):
        for arm in F.A.METHODS:
            self.assertFalse(A.audit(F.raw(arm))['valid'])
            self.assertFalse(F.A.audit(raw(),arm)['valid'])
        for bad in (raw().replace(A.METHOD,'platformTextareaBodyOnboarding'),raw().replace(A.RESULT,F.A.RESULT),
                    raw().replace(A.CLASS,'wrong.Class')):
            self.assertFalse(A.audit(bad)['valid'])

    def test_framing_cleanup_fulltree_and_false_gate_unchanged(self):
        f=fixtures();s=raw(f);p=F.F.payload(A.RESULT,f[3])
        for bad in (p+s,s+p,s.replace(p,p+p),s.replace(p,''),s.replace(p,p.replace('CODE: 2','CODE: 0')),
                    s.replace('INSTRUMENTATION_CODE: -1',''),s.replace(p,F.F.payload(F.A.RESULT,f[3])+p)):
            self.assertFalse(A.audit(bad)['valid'])
        for change in ('timeout','poison','cleanup','write-after-false','false-terminal-pass','snapshot-only'):
            f=fixtures(False)
            if change=='timeout':f[2]['status']='timeout'
            elif change=='poison':f[2]['inFlight']=True
            elif change=='cleanup':f[3]['cleanup']['observationQuiescent']=False
            elif change=='write-after-false':f[0]['clipboardWritten']=True
            elif change=='false-terminal-pass':f[3]['status']='passed'
            else:f[1][3]['screen']['action']['freshness']=dict(mode='snapshot_only',refreshedIndices=[])
            self.assertFalse(A.audit(changed(f))['valid'],change)

    def test_arguments_reject_before_adb_and_single_exact_method(self):
        with patch.object(R.base,'adb') as adb,patch.object(R.base,'main') as main:
            for host,arm,opt in [('product',None,True),('native',None,True),('platform','refresh',True),
                                 ('platform','snapshot_only',True),('platform',None,1),('platform',None,'true')]:
                with self.assertRaises(ValueError):R.main('unused',host,arm,opt)
            adb.assert_not_called();main.assert_not_called()
        cmd=R.base.ADB+['shell','am','instrument','-e','class',A.CLASS+'#'+A.METHOD,'-e','expectedProductWebView','preserving','fixed.runner']
        result=R.instrumentation_command(cmd,'platform',focus_identity=True)
        for key,value in [('observeClipboardFocusIdentity','true'),('observeClipboardRefresh','true'),
                          ('clipboardEnableRefreshArm','refresh'),('clipboardHost','platform'),('expectedProductWebView','platform')]:
            self.assertEqual(result.count(key),1);self.assertEqual(result[result.index(key)+1],value)
        for bad in (cmd+['-e','observeClipboardFocusIdentity','true'],[x.replace(A.METHOD,F.A.METHODS['refresh']) for x in cmd]):
            with self.assertRaises(ValueError):R.instrumentation_command(bad,'platform',focus_identity=True)
        for host in R.audit.METHODS:
            self.assertEqual(R.selection(host),R.audit.METHODS[host])
        for arm in F.A.METHODS:self.assertEqual(R.selection('platform',arm),F.A.METHODS[arm])

    def test_original_fixture_remains_exact_after_narrow_identity_increment(self):
        path='app/src/androidTest/java/com/wangzan101/mika/woowbot/BotWebImeAccessibilityDeviceTest.kt'
        old=subprocess.check_output(['git','show','66a883728370711900e42f4c949719dd09b7f949:'+path],cwd=ROOT,text=True)
        now=load("focused_identity_guard","test-gboard-clipboard-focused-paste-results.py").normalize_fixture((ROOT/path).read_text())
        added='''                val identity = enableRefreshArm == GboardPanelControls.EnableRefreshArm.IDENTITY_REFRESH
                check(args.getString("observeClipboardFocusIdentity") == if (identity) "true" else null)
                if (identity) evidence.put("focusIdentityRevision", 1)
'''
        self.assertEqual(now.count(added),1);self.assertEqual(now.replace(added,'',1),old)
        w=(ROOT/'.github/workflows/play-clipboard-host-comparison.yml').read_text()
        self.assertIn('host: [product, platform]',w);self.assertNotIn('refresh_arm:',w)
        self.assertEqual(w.count('script: python3 .github/scripts/play-clipboard-host-comparison.py device-apks ${{ matrix.host }} --focused-paste'),1)
        self.assertEqual(w.count('api-level: 35'),1)
        self.assertIn('test-gboard-clipboard-identity-results.py',w)

if __name__=='__main__':unittest.main()

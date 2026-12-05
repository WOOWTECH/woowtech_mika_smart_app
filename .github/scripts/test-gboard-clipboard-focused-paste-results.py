"""Offline focused-ancestor protocol mutations; no Android runtime or actions."""
import copy
import contextlib
import io
import json
import os
import tempfile
import importlib.util
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch
HERE=Path(__file__).resolve().parent
ROOT=HERE.parents[1]
def load(name,file):
    s=importlib.util.spec_from_file_location(name,HERE/file);m=importlib.util.module_from_spec(s);s.loader.exec_module(m);return m
A=load('focused_audit','gboard-clipboard-focused-paste-results.py')
F=load('focused_fixtures','test-gboard-clipboard-host-results.py')
R=load('focused_runner','play-clipboard-host-comparison.py')

# Exact reversible fixture increments, never skip an existing method body.
CHANGES=[
('        enableRefreshArm: GboardPanelControls.EnableRefreshArm? = null, focusedPaste: Boolean = false) {',
 '        enableRefreshArm: GboardPanelControls.EnableRefreshArm? = null) {'),
('''            check(args.getString("focusedClipboardPaste") == if (focusedPaste) "true" else null)
            val selected = if (focusedPaste) {
                check(enableRefreshArm == null && enableObservation?.host in setOf("product", "platform"))
                evidence.put("focusedPasteRevision", 1)
                "com.wangzan101.mika.woowbot.GboardClipboardHostComparisonDeviceTest#" +
                    requireNotNull(enableObservation).host + "FocusedClipboardPaste"
            } else if (enableRefreshArm != null) {''',
 '            val selected = if (enableRefreshArm != null) {'),
('                if (focusedPaste) controls.focusedPaste(setOf(expected))\n                else controls.action("paste_clipboard_tile", setOf(expected), inClipboard = true)',
 '                controls.action("paste_clipboard_tile", setOf(expected), inClipboard = true)'),
('                if (focusedPaste) assertEquals("focused paste must deliver exactly one input", 1, delivered.getInt("inputs"))\n','')]
def normalize_fixture(text):
    text=load('setup_witness_guard','test-play-clipboard-onboarding.py').strip_failure_witness(text.encode()).decode()
    for new,old in CHANGES:
        if text.count(new)!=1:raise ValueError('Exact focused fixture addition missing/modified')
        text=text.replace(new,old,1)
    return text

def fixtures(host='product',enable=True,reopen=True):
    r,stages,obs,summary=F.fixtures(host,enable,reopen)
    r['focusedPasteRevision']=summary['focusedPasteRevision']=1
    summary['method']=A.METHODS[host]
    if enable:
        paste=stages[-1];screen=paste['screen'];screen['nodes'][1]['actions']=[16,64]
        # Text child supports focus too: the parent must still be selected for 64.
        screen['nodes'][2]['actions']=[64]
        focus=copy.deepcopy(paste);focus['stage']=A.FOCUS
        focus['screen']['action']['actionId']=64
        focus['screen']['focusedPaste']=dict(schema=1,role='focus_click_target')
        screen['nodes'][1]['accessibilityFocused']=True
        screen['focusedPaste']=dict(schema=1,role='click_focused_target',sameWindow=True,targetFocused=True,
          identity=dict(schema=1,captured=True,focusAccepted=True,compared=True,same=True))
        screen['action']['timing']=copy.deepcopy(stages[3]['screen']['action']['timing'])
        stages.insert(len(stages)-1,focus)
        for i,s in enumerate(stages):s['sequence']=i
        r.update(panelStageCount=len(stages),focusedPasteCopyReleased=True)
    return r,stages,obs,summary

def raw(host='product',f=None,code=None):
    return F.raw(host,fixtures(host) if f is None else f,code).replace(F.A.METHODS[host],A.METHODS[host]).replace(F.A.RESULT,A.RESULT)

def refuse_focus(f):
    r,s,o,h=f;s.pop();s[-1]['status']='failed';s[-1]['screen']['action']['accepted']=False
    r.update(status='failed',phase=A.FOCUS,panelStageCount=len(s),states=r['states'][:2]);h.update(status='failed',failureType='IllegalStateException')

def late_fixture(host='product'):
    f=fixtures(host);r,stages,obs,summary=f
    _,old,d=F.F.timed_refusal()
    stages[-1].update(status='failed',failureType='IllegalStateException')
    stages[-1]['screen']['action'].update(accepted=False,timing=old[-1]['screen']['action']['timing'])
    r.update(status='failed',phase=A.PASTE,states=r['states'][:2],lateDeliveryRevision=1)
    summary.update(status='failed',failureType='IllegalStateException',lateDeliveryRevision=1,
        lateDelivery=dict(schema=1,status='collected',invoked=True,inFlight=False,uncertainWork=False,emissionFailed=False),
        lateDeliveryQuiescent=True)
    d.update(sequence=stages[-1]['sequence'],lateDeliveryRevision=1,delay='fixed_late_sample',initialSampleDelay='none',
             lateSampleOffsetMs=1500,expectedDocumentTimeOriginMs=900000.5,elapsedMs=1600,uncertainWork=False)
    d['dom'].update(requestElapsedRealtimeMs=165,requestUptimeMs=150,callbackElapsedRealtimeMs=170,callbackUptimeMs=155,
                    jsSamplePerformanceNowMs=40.5,jsTimeOriginMs=900000.5)
    d['lateDom']=copy.deepcopy(d['dom'])
    d['lateDom'].update(requestElapsedRealtimeMs=1664,requestUptimeMs=1649,callbackElapsedRealtimeMs=1680,
        capturedElapsedRealtimeMs=1680,callbackUptimeMs=1665,jsSamplePerformanceNowMs=1550.5)
    return f,d

def late_raw(f,d,host='product'):
    stage=F.payload('gboard_panel_stage',f[1][-1])
    return raw(host,f).replace(stage,F.payload(A.H.P.PASTE_KEY,d)+stage)

POLICY='omit_after_accepted'

def select_omission(f):
    r,stages,obs,summary=f
    summary['enableObservationPolicy']=POLICY
    if obs['action']['accepted'] is True:
        kept={k:obs[k] for k in ('schema','host','stage','sequence','windowId','action','originalFailureRetained','additionalActions','inFlight')}
        kept.update(status='omitted_by_design',dataReadAttempted=False,enableObservationPolicy=POLICY,
                    recordedElapsedRealtimeMs=obs['startedElapsedRealtimeMs'])
        obs.clear();obs.update(kept);summary['observation']['status']='omitted_by_design'
    else:obs.update(enableObservationPolicy=POLICY,dataReadAttempted=True)
    return f

class FocusedTests(unittest.TestCase):
    def test_preselected_omission_preserves_full_functional_checks_and_false(self):
        for host in A.METHODS:
            for accepted in (False,True):
                f=select_omission(fixtures(host,accepted))
                o=A.audit(raw(host,f),host,enable_observation_policy=POLICY)
                self.assertTrue(o['valid'],o);self.assertIs(o['methodPassed'],accepted)
                self.assertFalse(o['productAcceptance'])
                self.assertFalse(A.audit(raw(host,f),host)['valid'])
                self.assertFalse(A.audit(raw(host),host,enable_observation_policy=POLICY)['valid'])
                self.assertFalse(F.A.audit(raw(host,f),host)['valid'])
        for field,value in [('clipboardCleared',False),('clipboardEmptyAfter',False),('focusedPasteCopyReleased',False)]:
            f=select_omission(fixtures());f[0][field]=value
            self.assertFalse(A.audit(raw(f=f),'product',enable_observation_policy=POLICY)['valid'])
        f=select_omission(fixtures());f[0]['states'][2]['dom']['inputs']=2
        self.assertFalse(A.audit(raw(f=f),'product',enable_observation_policy=POLICY)['valid'])

    def test_omission_strict_shape_poison_emission_and_no_fake_snapshot(self):
        for key,value in [('dataReadAttempted',True),('dataReadAttempted',0),('inFlight',True),('inFlight',0),
                          ('status','collected'),('enableObservationPolicy','full'),('originalFailureRetained',True),
                          ('schema',True),('recordedElapsedRealtimeMs',True),('recordedElapsedRealtimeMs',0),
                          ('hostState',{}),('panelState',{}),('panelProgress',{}),('complete',True),
                          ('errorType','Synthetic'),('truncated',False),('elapsedMs',0)]:
            f=select_omission(fixtures());f[2][key]=value
            self.assertFalse(A.audit(raw(f=f),'product',enable_observation_policy=POLICY)['valid'],(key,value))
        for key in ('dataReadAttempted','enableObservationPolicy','recordedElapsedRealtimeMs','action'):
            f=select_omission(fixtures());f[2].pop(key)
            self.assertFalse(A.audit(raw(f=f),'product',enable_observation_policy=POLICY)['valid'],key)
        f=select_omission(fixtures());f[3]['observation']['status']='collected'
        self.assertFalse(A.audit(raw(f=f),'product',enable_observation_policy=POLICY)['valid'])
        f=select_omission(fixtures());f[1][3]['screen']['action']['observationErrorType']='Synthetic'
        self.assertFalse(A.audit(raw(f=f),'product',enable_observation_policy=POLICY)['valid'])
        f=select_omission(fixtures());f[3]['cleanup']['observationQuiescent']=False
        self.assertFalse(A.audit(raw(f=f),'product',enable_observation_policy=POLICY)['valid'])

    def test_omission_framing_false_and_late_failure_cannot_turn_pass(self):
        f=select_omission(fixtures());text=raw(f=f);payload=F.payload(A.H.KEY,f[2])
        for altered in (text.replace(payload,''),text.replace(payload,payload*2),payload+text,text+payload,
                        text.replace(payload,payload.replace('CODE: 2','CODE: 0')),text.replace(A.METHODS['product'],A.METHODS['platform'])):
            self.assertFalse(A.audit(altered,'product',enable_observation_policy=POLICY)['valid'])
        f=select_omission(fixtures(enable=False));f[2]['status']='omitted_by_design';f[2]['dataReadAttempted']=False
        f[3]['observation']['status']='omitted_by_design'
        self.assertFalse(A.audit(raw(f=f),'product',enable_observation_policy=POLICY)['valid'])
        f,d=late_fixture();select_omission(f)
        o=A.audit(late_raw(f,d),'product',enable_observation_policy=POLICY)
        self.assertTrue(o['valid'],o);self.assertFalse(o['methodPassed']);self.assertFalse(o['pasteAccepted'])
        f[1][-1]['screen']['action']['freshness']['matched']=False
        self.assertFalse(A.audit(late_raw(f,d),'product',enable_observation_policy=POLICY)['valid'])
        # Private shared entry also forbids applying the exemption to legacy/non-focused methods.
        self.assertFalse(A.H._audit(F.raw('product'),'product',enable_observation_policy=POLICY)['valid'])

    def test_omission_runner_scope_and_argument_collision_before_adb(self):
        with patch.object(R.base,'adb') as adb,patch.object(R.base,'main') as main:
            for host,focused,policy in [('product',False,POLICY),('native',True,POLICY),('platform',True,None),
                                       ('platform',True,True),('platform',True,'other')]:
                with self.assertRaises(ValueError):R.main('unused',host,focused_paste=focused,enable_observation_policy=policy)
            adb.assert_not_called();main.assert_not_called()
        for host,method in A.METHODS.items():
            cmd=R.base.ADB+['shell','am','instrument','-e','class',A.CLASS+'#'+method,'-e','expectedProductWebView','preserving','fixed.runner']
            c=R.instrumentation_command(cmd,host,focused_paste=True,enable_observation_policy=POLICY)
            self.assertEqual(c.count('enableObservationPolicy'),1);self.assertEqual(c[c.index('enableObservationPolicy')+1],POLICY)
            with self.assertRaises(ValueError):R.instrumentation_command(c,host,focused_paste=True,enable_observation_policy=POLICY)
            self.assertNotIn('enableObservationPolicy',R.instrumentation_command(cmd,host,focused_paste=True))
            parsed=R.parse(raw(host,select_omission(fixtures(host,False))),host,focused_paste=True,enable_observation_policy=POLICY)
            self.assertTrue(parsed['problems']);self.assertTrue(parsed['enableDiagnostic']['valid'])
            self.assertFalse(parsed['enableDiagnostic']['methodPassed'])

    def test_late_delivery_observation_never_repairs_false(self):
        for host in A.METHODS:
            for delivered in (False,True):
                f,d=late_fixture(host)
                if delivered:d['lateDom'].update(value='面板測試🙂',valueLength=6,inputs=1,selectionStart=6,selectionEnd=6)
                o=A.audit(late_raw(f,d,host),host)
                self.assertTrue(o['valid'],o);self.assertFalse(o['methodPassed']);self.assertFalse(o['pasteAccepted'])
                self.assertTrue(o['originalFailureRetained'])
    def test_late_clock_shape_deadline_document_and_delay_mutations(self):
        for key,value in [('lateDeliveryRevision',True),('lateSampleOffsetMs',True),('lateSampleOffsetMs',1499),
                          ('initialSampleDelay','fixed'),('delay','none'),('waitBudgetMs',4000),
                          ('expectedDocumentTimeOriginMs',float('inf')),('uncertainWork',0),('elapsedMs',40),('status','timeout')]:
            f,d=late_fixture();d[key]=value
            self.assertFalse(A.audit(late_raw(f,d),'product')['valid'],(key,value))
        for key,value in [('requestElapsedRealtimeMs',1663),('callbackElapsedRealtimeMs',2164),
                          ('requestUptimeMs',True),('jsSamplePerformanceNowMs',True),
                          ('jsSamplePerformanceNowMs',-1),('jsTimeOriginMs',900001),('capturedElapsedRealtimeMs',1679)]:
            f,d=late_fixture();d['lateDom'][key]=value
            self.assertFalse(A.audit(late_raw(f,d),'product')['valid'],(key,value))
        for key in ('lateDom','initialSampleDelay','lateDeliveryRevision'):
            f,d=late_fixture();d.pop(key)
            self.assertFalse(A.audit(late_raw(f,d),'product')['valid'],key)
    def test_late_unavailable_not_fabricated_and_pending_work_not_quiescent(self):
        f,d=late_fixture();d['lateDom']={'status':'unavailable'}
        self.assertTrue(A.audit(late_raw(f,d),'product')['valid'])
        f,d=late_fixture();d.update(status='timeout',inFlight=True,uncertainWork=True)
        d['panelObservation']={'status':'unavailable'}
        f[3]['lateDelivery'].update(status='timeout',inFlight=True,uncertainWork=True)
        f[3]['lateDeliveryQuiescent']=False
        o=A.audit(late_raw(f,d),'product');self.assertFalse(o['valid']);self.assertFalse(o['methodPassed'])
        self.assertFalse(o['pasteAccepted']);self.assertIn('Late observation unresolved',str(o['errors']))
        f[3]['lateDeliveryQuiescent']=True
        self.assertFalse(A.audit(late_raw(f,d),'product')['valid'])
    def test_late_revision_binding_duplicate_and_outside_method(self):
        f,d=late_fixture();text=late_raw(f,d);p=F.payload(A.H.P.PASTE_KEY,d)
        for altered in (text.replace(p,''),text.replace(p,p+p),p+text,text+p,
                        text.replace(p,p.replace('CODE: 2','CODE: 0'))):
            self.assertFalse(A.audit(altered,'product')['valid'])
        for target in (f[0],f[3]):
            target.pop('lateDeliveryRevision')
            self.assertFalse(A.audit(late_raw(f,d),'product')['valid'])
    def test_new_revision_no_paste_is_explicitly_not_invoked(self):
        for accepted in (False,True):
            f=fixtures(enable=accepted)
            f[3].update(lateDeliveryRevision=1,lateDeliveryQuiescent=True,
                lateDelivery=dict(schema=1,invoked=False,status='notInvoked',inFlight=False,uncertainWork=False,emissionFailed=False))
            self.assertTrue(A.audit(raw(f=f),'product')['valid'])
            for key,value in [('invoked',True),('status','collected'),('inFlight',True),('emissionFailed',True)]:
                g=copy.deepcopy(f);g[3]['lateDelivery'][key]=value
                self.assertFalse(A.audit(raw(f=g),'product')['valid'])
    def test_original_action_and_legacy_refusal_bytes_unchanged(self):
        path='app/src/androidTest/java/com/wangzan101/mika/woowbot/GboardPanelControls.kt'
        old=subprocess.check_output(['git','show','df4105b0db5edae8bfb2f74d4dab7ccdcc64347b:'+path],cwd=ROOT,text=True)
        current=(ROOT/path).read_text()
        extract=load('late_exact_source','test-gboard-enable-continuation.py').method
        for signature in ('private fun performRecordedAction(', 'fun focusedPaste(', 'private fun onboardingAction('):
            self.assertEqual(extract(old,signature),extract(current,signature))
        branch='''        if (evidence.optInt("focusedPasteRevision") == 1) {
            recordLatePasteRefusal(screen, action, original)
            return
        }
'''
        legacy=extract(current,'private fun recordPasteRefusal(')
        self.assertEqual(legacy.count(branch),1)
        self.assertEqual(legacy.replace(branch,''),extract(old,'private fun recordPasteRefusal('))
    def test_setup_witness_quiescence_is_separate_and_fail_closed(self):
        f=fixtures();f[3]['setupWitness']=dict(schema=1,status='notInvoked',invoked=False,inFlight=False,uncertainWork=False)
        f[3]['setupWitnessQuiescent']=True
        self.assertTrue(A.audit(raw(f=f),'product')['valid'])
        for key,value in [('schema',True),('status','timeout'),('invoked',True),('inFlight',True),('uncertainWork',True),('inFlight',0)]:
            g=copy.deepcopy(f);g[3]['setupWitness'][key]=value
            self.assertFalse(A.audit(raw(f=g),'product')['valid'])
        for value in (False,None,1,'true'):
            g=copy.deepcopy(f);g[3]['setupWitnessQuiescent']=value
            self.assertFalse(A.audit(raw(f=g),'product')['valid'])

    def test_setup_witness_separate_cap_framing_and_no_functional_repair(self):
        text=raw();key='gboard_clipboard_setup_failure'
        boundary=F.payload(A.RESULT,fixtures()[3])
        self.assertIn(boundary,text)
        payload=F.payload(key,dict(schema=1,status='incomplete',complete=False))
        altered=text.replace(boundary,payload+boundary)
        rows,code=A.H.records(altered,'product',method=A.METHODS['product'],result_key=A.RESULT)
        self.assertEqual(code,0);self.assertEqual(sum(k==key for k,_ in rows),1)
        self.assertFalse(A.audit(altered,'product')['valid'])
        phase=F.phase(A.H.PHASES['product'][1])
        failed=altered.replace(phase,'').replace('INSTRUMENTATION_STATUS_CODE: 0','INSTRUMENTATION_STATUS_CODE: -2')
        parsed=R.parse(failed,'product',focused_paste=True)
        self.assertTrue(parsed['problems']);self.assertFalse(parsed['enableDiagnostic']['valid'])
        cap=A.H.CAPS[key]
        at_cap='{"pad":"'+'x'*(cap-10)+'"}'
        self.assertEqual(len(at_cap.encode()),cap)
        def framed(value):return 'INSTRUMENTATION_STATUS: '+key+'='+value+'\nINSTRUMENTATION_STATUS_CODE: 2\n'
        A.H.records(text.replace(boundary,framed(at_cap)+boundary),'product',method=A.METHODS['product'],result_key=A.RESULT)
        for malformed in [at_cap+' ', '{"schema":1,"schema":1}']:
            with self.assertRaises(ValueError):A.H.records(text.replace(boundary,framed(malformed)+boundary),'product',method=A.METHODS['product'],result_key=A.RESULT)
        for invalid in [payload+text,text+payload,text.replace(boundary,payload.replace('CODE: 2','CODE: 1')+boundary)]:
            with self.assertRaises(ValueError):A.H.records(invalid,'product',method=A.METHODS['product'],result_key=A.RESULT)

    def test_two_hosts_both_preselected_onboarding_branches(self):
        for h in A.METHODS:
            for reopen in (False,True):
                o=A.audit(raw(h,fixtures(h,reopen=reopen)),h)
                self.assertTrue(o['valid'],o);self.assertTrue(o['methodPassed']);self.assertTrue(o['pasteAccepted'])
                self.assertFalse(o['productAcceptance'])
    def test_enable_false_keeps_failure_no_focus_or_write(self):
        for h in A.METHODS:
            f=fixtures(h,False);o=R.parse(raw(h,f),h,focused_paste=True)
            self.assertTrue(o['enableDiagnostic']['valid'],o);self.assertFalse(o['enableDiagnostic']['methodPassed'])
            self.assertFalse(o['enableDiagnostic']['focusAttempted']);self.assertTrue(o['problems'])
    def test_focus_false_stops_no_click_and_clears_primary_clip(self):
        f=fixtures();refuse_focus(f);o=A.audit(raw(f=f),'product')
        self.assertTrue(o['valid'],o);self.assertFalse(o['pasteAttempted']);self.assertFalse(o['methodPassed'])
        for change in ('later-click','passed','clipboard','copy'):
            g=copy.deepcopy(f)
            if change=='later-click':g[1].append(fixtures()[1][-1]);g[0]['panelStageCount']+=1
            elif change=='passed':g[3]['status']='passed'
            elif change=='clipboard':g[0]['clipboardCleared']=False
            else:g[0]['focusedPasteCopyReleased']=False
            self.assertFalse(A.audit(raw(f=g),'product')['valid'],change)
    def test_refused_paste_and_even_delivered_post_dom_never_pass(self):
        f=fixtures();r,stages,obs,summary=f
        old,old_stages,diagnostic=F.F.timed_refusal()
        stages[-1].update(status='failed',failureType='IllegalStateException')
        stages[-1]['screen']['action'].update(accepted=False,timing=old_stages[-1]['screen']['action']['timing'])
        r.update(status='failed',phase=A.PASTE,states=r['states'][:2])
        summary.update(status='failed',failureType='IllegalStateException')
        diagnostic['sequence']=stages[-1]['sequence']
        for delivered in (False,True):
            if delivered:diagnostic['dom'].update(value='面板測試🙂',valueLength=6,inputs=1,selectionStart=6,selectionEnd=6)
            status=F.payload('gboard_panel_stage',stages[-1])
            text=raw(f=f).replace(status,F.payload(A.H.P.PASTE_KEY,diagnostic)+status)
            out=A.audit(text,'product')
            self.assertTrue(out['valid'],out);self.assertFalse(out['methodPassed']);self.assertFalse(out['pasteAccepted'])
            self.assertTrue(out['originalFailureRetained'])
            for bad in (raw(f=f),text.replace(F.payload(A.H.P.PASTE_KEY,diagnostic),F.payload(A.H.P.PASTE_KEY,diagnostic)*2),
                        text.replace('INSTRUMENTATION_STATUS_CODE: -2','INSTRUMENTATION_STATUS_CODE: 0')):
                self.assertFalse(A.audit(bad,'product')['valid'])

    def test_target_parent_focus_not_label_child(self):
        f=fixtures();self.assertFalse(f[1][-1]['screen']['nodes'][2]['accessibilityFocused'])
        self.assertTrue(A.audit(raw(f=f),'product')['valid'])
        for stage in (-2,-1):
            g=copy.deepcopy(f);g[1][stage]['screen']['action']['actionIndex']=2
            self.assertFalse(A.audit(raw(f=g),'product')['valid'])
    def test_focus_target_and_identity_typed_strict(self):
        for key,value in [('sameWindow',False),('targetFocused',False),('targetFocused',1),('schema',True),('role','focus_click_target')]:
            f=fixtures();f[1][-1]['screen']['focusedPaste'][key]=value
            self.assertFalse(A.audit(raw(f=f),'product')['valid'],(key,value))
        for key in ('captured','focusAccepted','compared','same'):
            for value in (False,1,'true',None):
                f=fixtures();f[1][-1]['screen']['focusedPaste']['identity'][key]=value
                self.assertFalse(A.audit(raw(f=f),'product')['valid'],(key,value))
        for value in (None,False,1,'true'):
            f=fixtures();f[1][-1]['screen']['nodes'][1]['accessibilityFocused']=value
            self.assertFalse(A.audit(raw(f=f),'product')['valid'])
    def test_missing_duplicate_wrong_action_and_unfocused_never_click_pass(self):
        for kind in ('missing','duplicate','wrong64','wrong16','no-proof','no-refresh','snapshot-only','wrong-guard'):
            f=fixtures()
            if kind=='missing':f[1].pop(-2)
            elif kind=='duplicate':f[1].insert(-1,copy.deepcopy(f[1][-2]))
            elif kind=='wrong64':f[1][-2]['screen']['action']['actionId']=16
            elif kind=='wrong16':f[1][-1]['screen']['action']['actionId']=64
            elif kind=='no-proof':del f[1][-1]['screen']['focusedPaste']
            elif kind=='no-refresh':del f[1][-1]['screen']['action']['freshness']
            elif kind=='snapshot-only':f[1][-1]['screen']['action']['freshness']=dict(mode='snapshot_only',refreshedIndices=[])
            else:f[1][-1]['screen']['action']['freshness']['refreshedIndices']=[2,1]
            self.assertFalse(A.audit(raw(f=f),'product')['valid'],kind)
    def test_only_single_input_exact_value_selection_and_draft(self):
        for i,k,v in [(2,'inputs',0),(2,'inputs',2),(2,'value','面板測試'),(2,'selectionStart',0),(3,'inputs',2),(4,'selectionEnd',0),(4,'otherFieldEvents',1),(3,'focusout',1)]:
            f=fixtures();f[0]['states'][i]['dom'][k]=v
            self.assertFalse(A.audit(raw(f=f),'product')['valid'],(i,k,v))
    def test_all_cleanup_and_service_phases_mandatory(self):
        f=fixtures();s=raw(f=f)
        for key in f[3]['cleanup']:
            g=copy.deepcopy(f);g[3]['cleanup'][key]=False;self.assertFalse(A.audit(raw(f=g),'product')['valid'])
        for phase in F.A.PHASES['product']:
            p=F.phase(phase)
            for bad in (s.replace(p,''),s.replace(p,p+p),s.replace(p,p.replace('automation_flags=1','automation_flags=0'))):
                self.assertFalse(A.audit(bad,'product')['valid'])
        for key in ('clipboardCleared','clipboardEmptyAfter','focusedPasteCopyReleased'):
            g=copy.deepcopy(f);g[0].pop(key);self.assertFalse(A.audit(raw(f=g),'product')['valid'])
    def test_exact_new_method_key_revision_and_active_status2(self):
        f=fixtures();s=raw(f=f);p=F.payload(A.RESULT,f[3])
        for bad in (s.replace(p,''),s.replace(p,p+p),p+s,s+p,s.replace(p,p.replace('CODE: 2','CODE: 0')),
                    s.replace(A.RESULT,F.A.RESULT),s.replace(A.METHODS['product'],F.A.METHODS['product']),
                    s.replace('INSTRUMENTATION_CODE: -1',''),s.replace('"same": true','"same": true, "same": true',1)):
            self.assertFalse(A.audit(bad,'product')['valid'])
        self.assertFalse(A.audit(s,'platform')['valid']);self.assertFalse(F.A.audit(s,'product')['valid'])
        self.assertFalse(A.audit(F.raw('product'),'product')['valid'])
        for i in (0,3):
            for v in (None,True,2,'1'):
                g=copy.deepcopy(f);g[i]['focusedPasteRevision']=v;self.assertFalse(A.audit(raw(f=g),'product')['valid'])
    def test_old_methods_and_non_enable_refresh_unchanged(self):
        for host in F.A.METHODS:
            self.assertEqual(R.selection(host),F.A.METHODS[host]);self.assertTrue(F.A.audit(F.raw(host),host)['valid'])
        f=fixtures();f[1][0]['screen']['focusedPaste']=dict(schema=1,role='focus_click_target')
        self.assertFalse(A.audit(raw(f=f),'product')['valid'])
    def test_invalid_args_reject_before_adb(self):
        with patch.object(R.base,'adb') as adb,patch.object(R.base,'main') as main:
            for h,arm,ident,opt in [('native',None,False,True),('unknown',None,False,True),('platform','refresh',False,True),
                                   ('platform',None,True,True),('product',None,False,1),('product',None,False,'true')]:
                with self.assertRaises(ValueError):R.main('unused',h,arm,ident,opt)
            adb.assert_not_called();main.assert_not_called()
        for host,method in A.METHODS.items():
            cmd=R.base.ADB+['shell','am','instrument','-e','class',A.CLASS+'#'+method,'-e','expectedProductWebView','preserving','fixed.runner']
            c=R.instrumentation_command(cmd,host,focused_paste=True)
            for key,value in [('focusedClipboardPaste','true'),('clipboardHost',host),('expectedProductWebView','platform' if host=='platform' else 'preserving')]:
                self.assertEqual(c.count(key),1);self.assertEqual(c[c.index(key)+1],value)
            for bad in (cmd+['-e','focusedClipboardPaste','true'],[x.replace(method,'wrong') for x in cmd]):
                with self.assertRaises(ValueError):R.instrumentation_command(bad,host,focused_paste=True)
    def test_real_runner_base_join_reaches_checkout_gate_without_adb(self):
        # Execute both real main functions. Deliberate source mismatch stops before
        # emulator admission; no fake APK, source bypass, or Android command.
        for host in A.METHODS:
            runner=load('focused_join_'+host,'play-clipboard-host-comparison.py')
            with tempfile.TemporaryDirectory(prefix='focused-runner-join-') as temp:
                previous=Path.cwd()
                try:
                    os.chdir(temp)
                    with patch.dict(os.environ,{'GITHUB_ACTIONS':'true','GITHUB_SHA':'a'*40}), \
                         patch.object(runner.base.subprocess,'check_output',return_value='b'*40+'\n') as source, \
                         patch.object(runner.base.subprocess,'run') as command, \
                         patch.object(runner.base,'adb') as adb, contextlib.redirect_stdout(io.StringIO()):
                        self.assertEqual(runner.main('unused',host,focused_paste=True,enable_observation_policy=POLICY),1)
                        source.assert_called_once_with(['git','rev-parse','HEAD'],text=True)
                        adb.assert_not_called();command.assert_not_called()
                    receipt=json.loads(Path('talkback-receipt.json').read_text())
                    self.assertEqual(receipt['error'],'Checkout differs from workflow source')
                    self.assertEqual(receipt['selectedMethod'],A.CLASS+'#'+A.METHODS[host])
                    self.assertEqual(receipt['host'],host);self.assertEqual(receipt['focusedPasteRevision'],1)
                    self.assertEqual(receipt['enableObservationPolicy'],POLICY)
                    self.assertIn('Preselected '+host+' host',receipt['scope'])
                    for key in ('testsStarted','setupComplete','settingsWritten','observationEligible'):
                        self.assertIs(receipt[key],False)
                finally:os.chdir(previous)

    def test_real_base_still_rejects_reserved_identity_before_source_or_adb(self):
        for host in A.METHODS:
            for reserved in ('scope','workflowHead','apkSourceHead','selectedMethod','qaPackage','productSourceBaseline'):
                runner=load('focused_reserved_join','play-clipboard-host-comparison.py')
                real_main=runner.base.main
                def inject(*args,**kwargs):
                    self.assertNotIn('scope',kwargs['receipt_identity'])
                    kwargs['receipt_identity']=dict(kwargs['receipt_identity'],**{reserved:'forbidden'})
                    return real_main(*args,**kwargs)
                with patch.dict(os.environ,{'GITHUB_ACTIONS':'true','GITHUB_SHA':'a'*40}), \
                     patch.object(runner.base,'main',side_effect=inject) as joined, \
                     patch.object(runner.base.subprocess,'check_output') as source, \
                     patch.object(runner.base.subprocess,'run') as command, \
                     patch.object(runner.base,'adb') as adb:
                    with self.assertRaisesRegex(ValueError,'Diagnostic identity cannot replace source/selection gates'):
                        runner.main('unused',host,focused_paste=True)
                    joined.assert_called_once();source.assert_not_called();adb.assert_not_called();command.assert_not_called()

    def test_narrow_source_guard_and_only_new_two_arm_workflow(self):
        path='app/src/androidTest/java/com/wangzan101/mika/woowbot/BotWebImeAccessibilityDeviceTest.kt'
        now=(ROOT/path).read_text();old=subprocess.check_output(['git','show','b1169b06f50238ff30e782b17cea4751c11a08da:'+path],cwd=ROOT,text=True)
        self.assertEqual(normalize_fixture(now),old)
        for before,after in [('35_000','70_000'),('controls.enableClipboard(onboardingButton = true)','controls.enableClipboard(onboardingButton = false)'),('manager.clearPrimaryClip()','manager.hasPrimaryClip()')]:
            self.assertNotEqual(normalize_fixture(now.replace(before,after,1)),old)
        for before,after in [(CHANGES[2][0],CHANGES[2][0].replace('else controls.action','controls.action')),(CHANGES[3][0],CHANGES[3][0].replace(', 1,',', 2,'))]:
            with self.assertRaises(ValueError):normalize_fixture(now.replace(before,after,1))
        w=(ROOT/'.github/workflows/play-clipboard-host-comparison.yml').read_text()
        self.assertIn('host: [product, platform]',w);self.assertIn('name: play-clipboard-focused-paste (${{ matrix.host }})',w)
        self.assertEqual(w.count('script: python3 .github/scripts/play-clipboard-host-comparison.py device-apks ${{ matrix.host }} --focused-paste'),1)
        self.assertNotIn('--focus-identity',w);self.assertNotIn('--refresh-arm',w)
        self.assertEqual(w.count('--enable-observation-policy omit_after_accepted'),1)

if __name__=='__main__':unittest.main()

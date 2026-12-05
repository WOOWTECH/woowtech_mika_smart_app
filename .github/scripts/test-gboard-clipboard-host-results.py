"""Synthetic parser mutations only; no device or native build."""
import copy
import importlib.util
import json
from pathlib import Path
import unittest
from unittest.mock import patch
HERE=Path(__file__).resolve().parent

def load(name,p):
 s=importlib.util.spec_from_file_location(name,HERE/p);m=importlib.util.module_from_spec(s);s.loader.exec_module(m);return m
A=load('host_audit','gboard-clipboard-host-results.py')
F=load('panel_fixture','test-gboard-panel-results.py')
R=load('host_runner','play-clipboard-host-comparison.py')

def fixtures(host,accepted=True,reopen=True):
 r,stages=F.onboarding_fixtures(reopen)
 action=stages[3]['screen']['action'];action['accepted']=accepted
 action['timing']=dict(schema=1,startedElapsedRealtimeMs=1000,endedElapsedRealtimeMs=1010,
  startedUptimeMs=900,endedUptimeMs=910,elapsedMs=10,uptimeMs=10,timeoutCauseEstablished=False)
 tree=copy.deepcopy(F.screen('clipboard_enabled'))
 tree.update(windowId=stages[3]['screen']['windowId'],windowType=2,packageMatchesGboard=True,sameWindow=True,polls=1,incompletePolls=0)
 hs=dict(status='observed',viewFocus=True,attached=True,shown=True,windowFocus=True,imeKnown=True,imeVisible=True,
  valueEmpty=True,valueLength=0,inputs=0,focusout=0,sameDocument=True,windowId=5)
 obs=dict(schema=1,host=host,stage='clipboard_enable_onboarding',sequence=3,windowId=tree['windowId'],action=copy.deepcopy(action),
  originalFailureRetained=not accepted,additionalActions=0,atomic=False,mayUseCachedNodes=True,delay='none',readMode='accessibility_snapshot_no_cache_clear',
  waitBudgetMs=2000,startedElapsedRealtimeMs=1011,status='collected',inFlight=False,elapsedMs=30,hostState=hs,panelState=dict(status='observed',snapshot=tree))
 summary=dict(schema=2 if host in A.WEB_CLASSES else 1,host=host,method=A.METHODS[host],productAcceptance=False,diagnosticOnly=True,manualConnections=0,actionRetries=0,
  cleanup=dict(readerAfter=True,observationQuiescent=True,hostClosed=True,readerAfterCleanup=True,settingsUnchanged=True),
  observation=dict(invoked=True,inFlight=False,status='collected'),status='passed' if accepted else 'failed')
 if host in A.WEB_CLASSES:
  summary['webViewIdentity']=dict(activityClass='com.wangzan101.mika.woowbot.BotServiceActivity',
   webViewClass=A.WEB_CLASSES[host],platformOverride=host=='platform')
 if host=='native':
  summary.update(nativeIdentity=dict(differentProcess=True,differentUid=True,savedStateNull=True,pid=123,instance='a'*36,testPackage='io.woowtech.assistant.dev.test'),
   nativeCleanup=dict(destroyed=True,detached=True,cleared=True,superDone=True))
  r=dict(r);r.pop('pasteObservationSchema',None);r.update(host='native',automationRestoreVerified=True,fieldActivationAttempts=1,reopenActions=1,clipboardAccessProcess='native_foreground_host')
  r['states']=[dict(name=n,native=dict(status='observed',windowId=5,value='' if i<2 else '面板測試🙂',valueLength=0 if i<2 else 6,
   unexpectedText=False,viewFocus=True,windowFocus=True,attached=True,shown=True,focusout=0,inputs=0 if i<2 else 1,
   selectionStart=0 if i<2 else 6,selectionEnd=0 if i<2 else 6,imeKnown=True,imeVisible=i!=3))
   for i,n in enumerate(['before','panelReady','delivered','hidden','reopened'])]
 if not accepted:
  summary['failureType']='IllegalStateException'
  stages=stages[:4];stages[3].update(status='failed',failureType='IllegalStateException')
  r.update(status='failed',phase='clipboard_enable_onboarding',clipboardWritten=False,panelStageCount=4,states=r['states'][:1])
  r.pop('clipboardCleared',None);r.pop('clipboardEmptyAfter',None)
 return r,stages,obs,summary

def status(host,code):
 return f'INSTRUMENTATION_STATUS: class={A.CLASS}\nINSTRUMENTATION_STATUS: test={A.METHODS[host]}\nINSTRUMENTATION_STATUS: numtests=1\nINSTRUMENTATION_STATUS_CODE: {code}\n'
def payload(key,value): return f'INSTRUMENTATION_STATUS: {key}={json.dumps(value,ensure_ascii=False)}\nINSTRUMENTATION_STATUS_CODE: 2\n'
def phase(name):return f'INSTRUMENTATION_STATUS: existing_talkback_phase={name}\nINSTRUMENTATION_STATUS: talkback_ready=true\nINSTRUMENTATION_STATUS: talkback_visible_to_app=true\nINSTRUMENTATION_STATUS: touch_exploration_enabled=true\nINSTRUMENTATION_STATUS: automation_flags=1\nINSTRUMENTATION_STATUS_CODE: 2\n'
def raw(host,f=None,code=None):
 if f is None:f=fixtures(host)
 r,stages,obs,summary=f
 if code is None:code=0 if summary['status']=='passed' else -2
 phases=A.PHASES[host]
 s=status(host,1)+phase(phases[0])+phase(phases[1])
 for i,stage in enumerate(stages):
  if i==3:s+=payload(A.KEY,obs)
  s+=payload('gboard_panel_stage',stage)
 s+=payload('gboard_panel_result' if host in A.WEB_CLASSES else 'gboard_native_clipboard_result',r)
 s+=phase(phases[2])+phase(phases[3])+payload(A.RESULT,summary)+status(host,code)+'INSTRUMENTATION_CODE: -1\n'
 return s

def progress_fixture():
 return dict(schema=1,frozen=True,clock='elapsedRealtime',capturedMs=30,workerStartedMs=0,
  workerReturnedMs=29,phase='serialize',phaseStartedMs=25,phaseReturnedMs=28,visitedNodes=3,
  depth=-1,childIndex=-1,readsStarted=4,readsReturned=4,totalReadMs=15,maxReadMs=10)

class HostTests(unittest.TestCase):
 def test_progress_complete_is_metadata_not_new_functional_outcome(self):
  for h in A.METHODS:
   for accepted in (False,True):
    f=fixtures(h,accepted);f[2]['panelProgress']=progress_fixture()
    out=A.audit(raw(h,f),h)
    self.assertTrue(out['valid'],out);self.assertEqual(out['methodPassed'],accepted)
    self.assertEqual(out['panelProgress'],progress_fixture())
 def test_progress_absent_is_historical_not_fabricated(self):
  for h in A.METHODS:
   out=A.audit(raw(h,fixtures(h,False)),h)
   self.assertTrue(out['valid']);self.assertNotIn('panelProgress',out)
 def test_progress_shape_types_cap_and_unknown_fields_reject(self):
  for k,v in [('schema',True),('frozen',1),('frozen',False),('clock','uptimeMillis'),('phase','guessed'),
              ('capturedMs',True),('phaseStartedMs',-2),('phaseReturnedMs',2000),('visitedNodes',257),
              ('readsStarted',True),('readsReturned',259),('depth',33),('childIndex',257),('text','forbidden'),
              ('phase','x'*2049)]:
   f=fixtures('product',False);f[2]['panelProgress']=dict(progress_fixture(),**{k:v})
   self.assertFalse(A.audit(raw('product',f),'product')['valid'],(k,v))
  for bad in (None,[],True):
   f=fixtures('product',False);f[2]['panelProgress']=bad
   self.assertFalse(A.audit(raw('product',f),'product')['valid'])
  f=fixtures('product',False);f[2]['panelProgress']=progress_fixture();del f[2]['panelProgress']['visitedNodes']
  self.assertFalse(A.audit(raw('product',f),'product')['valid'])
 def test_progress_clock_counter_and_phase_inconsistency_reject(self):
  for patch in [dict(phaseReturnedMs=24),dict(workerReturnedMs=26),dict(maxReadMs=16),dict(capturedMs=20),
                dict(readsReturned=2),dict(phase='child'),dict(phase='not_started'),dict(depth=0),
                dict(phase='root',phaseReturnedMs=-1),dict(totalReadMs=31)]:
   f=fixtures('platform',False);f[2]['panelProgress']=dict(progress_fixture(),**patch)
   self.assertFalse(A.audit(raw('platform',f),'platform')['valid'],patch)
 def test_timeout_progress_does_not_supply_missing_tree_or_quiescence(self):
  for h in A.WEB_CLASSES:
   f=fixtures(h,False);f[1][3]['screen']['action']['accepted']=True
   f[2]['action']=copy.deepcopy(f[1][3]['screen']['action'])
   f[2].update(status='timeout',inFlight=True,originalFailureRetained=False,panelState={'status':'unavailable'},
     panelProgress=dict(progress_fixture(),capturedMs=2000,workerReturnedMs=-1,phase='child',
       phaseStartedMs=1800,phaseReturnedMs=-1,depth=2,childIndex=0,readsStarted=81,readsReturned=80,
       visitedNodes=80,totalReadMs=1700,maxReadMs=50))
   f[3]['cleanup'].update(observationQuiescent=False,observationQuiescentErrorType='IllegalStateException')
   f[3]['observation'].update(inFlight=True,status='timeout')
   out=A.audit(raw(h,f),h)
   self.assertEqual(out['panelProgress']['phase'],'child')
   self.assertFalse(out['valid']);self.assertFalse(out['observationEligible']);self.assertFalse(out['methodPassed'])
   self.assertEqual(f[0]['states'][0]['name'],'before');self.assertFalse(f[0]['clipboardWritten'])
 def test_unstarted_and_early_failed_read_are_explicit_partial_metadata(self):
  for p in [dict(progress_fixture(),phase='not_started',workerStartedMs=-1,workerReturnedMs=-1,
    phaseStartedMs=-1,phaseReturnedMs=-1,visitedNodes=0,readsStarted=0,readsReturned=0,totalReadMs=0,maxReadMs=0),
    dict(progress_fixture(),phase='windows',phaseStartedMs=1,phaseReturnedMs=-1,workerReturnedMs=2,
    visitedNodes=0,readsStarted=1,readsReturned=0,totalReadMs=0,maxReadMs=0)]:
   self.assertEqual(A.panel_progress({'panelProgress':p}),p)
 def test_progress_cannot_replace_complete_snapshot_or_action_false(self):
  for change in ('incomplete','missing','truncated'):
   f=fixtures('product',False);f[2]['panelProgress']=progress_fixture()
   if change=='missing':f[2]['panelState']={'status':'unavailable'}
   else:f[2]['panelState']['snapshot']['complete' if change=='incomplete' else 'truncated']=change!='incomplete'
   self.assertFalse(A.audit(raw('product',f),'product')['valid'])
  f=fixtures('product',False);f[2]['panelProgress']=progress_fixture()
  self.assertFalse(A.audit(raw('product',f,0),'product')['valid'])
 def test_positive_hosts_and_location_branches(self):
  for h in A.METHODS:
   for branch in (False,True):
    o=A.audit(raw(h,fixtures(h,True,branch)),h);self.assertTrue(o['valid'],o);self.assertTrue(o['methodPassed']);self.assertFalse(o['productAcceptance'])
 def test_complete_negative_remains_failure(self):
  for h in A.METHODS:
   o=R.parse(raw(h,fixtures(h,False)),h)
   self.assertTrue(o['enableDiagnostic']['observationEligible'],o);self.assertFalse(o['enableDiagnostic']['methodPassed']);self.assertTrue(o['problems'])
 def test_wrong_host_method_or_class(self):
  for h in A.METHODS:
   s=raw(h)
   for bad in (s.replace(A.METHODS[h],'wrong'),s.replace(A.CLASS,'wrong'),s):
    other='native' if h=='product' else 'product'
    self.assertFalse(A.audit(bad,other)['valid'])
 def test_missing_duplicate_wrongcode_late_observation(self):
  for h in A.METHODS:
   f=fixtures(h,False);s=raw(h,f);p=payload(A.KEY,f[2])
   for bad in [s.replace(p,''),s.replace(p,p+p),p+s,s+p,s.replace(p,p.replace('CODE: 2','CODE: 0')),s.replace('INSTRUMENTATION_CODE: -1','')]:
    self.assertFalse(A.audit(bad,h)['valid'])
 def test_missing_duplicate_wrong_service_phase(self):
  for h in A.METHODS:
   s=raw(h);p=phase('after-assertions')
   for bad in [s.replace(p,''),s.replace(p,p+p),s+p,s.replace('automation_flags=1','automation_flags=0'),s.replace('talkback_ready=true','talkback_ready=1')]:
    self.assertFalse(A.audit(bad,h)['valid'])
 def test_boolean_integer_timing_and_window_types(self):
  for key,value in [('additionalActions',True),('sequence',True),('windowId',True),('elapsedMs',-1),('inFlight',0),('atomic',0),('originalFailureRetained',0),('waitBudgetMs',2001)]:
   f=fixtures('product',False);f[2][key]=value;self.assertFalse(A.audit(raw('product',f),'product')['valid'],key)
  for key,value in [('elapsedMs',11),('startedUptimeMs',920),('schema',True),('timeoutCauseEstablished',True)]:
   f=fixtures('product',False);f[1][3]['screen']['action']['timing'][key]=value;f[2]['action']=copy.deepcopy(f[1][3]['screen']['action']);self.assertFalse(A.audit(raw('product',f),'product')['valid'],key)
 def test_partial_or_unresolved_post_read_rejected(self):
  for key,value in [('status','timeout'),('inFlight',True),('truncated',True),('hostState',{'status':'unavailable'}),('panelState',{'status':'unavailable'})]:
   f=fixtures('native',False);f[2][key]=value;self.assertFalse(A.audit(raw('native',f),'native')['valid'])
 def test_nonatomic_post_changed_does_not_rescue_false(self):
  f=fixtures('product',False);f[2]['hostState'].update(valueEmpty=False,valueLength=6,inputs=1)
  o=A.audit(raw('product',f),'product');self.assertTrue(o['valid'],o);self.assertFalse(o['methodPassed'])
 def test_accepted_enable_stopped_on_incomplete_observer_is_not_functional_pass(self):
  for h in A.METHODS:
   for reason in ('timeout','unavailable','capped'):
    f=fixtures(h,False)
    f[1][3]['screen']['action']['accepted']=True
    f[2]['action']=copy.deepcopy(f[1][3]['screen']['action'])
    f[2].update(status=reason,originalFailureRetained=False,inFlight=reason=='timeout')
    f[3]['observation'].update(status=reason,inFlight=reason=='timeout')
    parsed=R.parse(raw(h,f),h)
    self.assertFalse(parsed['enableDiagnostic']['methodPassed'])
    self.assertFalse(parsed['enableDiagnostic']['observationEligible'])
    self.assertTrue(parsed['problems'])
    self.assertEqual([s['name'] for s in f[0]['states']],['before'])
    self.assertFalse(f[0]['clipboardWritten'])
 def test_later_success_or_missing_emission_cannot_rescue_incomplete_observer(self):
  for h in A.METHODS:
   f=fixtures(h);f[2].update(status='timeout',inFlight=True)
   self.assertFalse(A.audit(raw(h,f),h)['valid'])
   f=fixtures(h);s=raw(h,f).replace(payload(A.KEY,f[2]),'')
   self.assertFalse(A.audit(s,h)['valid'])
 def test_false_cannot_paste_or_pass(self):
  for h in A.METHODS:
   f=fixtures(h,False)
   self.assertFalse(A.audit(raw(h,f,0),h)['valid'])
   f[0]['clipboardWritten']=True;self.assertFalse(A.audit(raw(h,f),h)['valid'])
   f=fixtures(h,False);f[1].append(F.fixtures('textarea','clipboard-draft')[1][-1]);self.assertFalse(A.audit(raw(h,f),h)['valid'])
 def test_skips_and_missing_original_failure_rejected(self):
  for h in A.METHODS:
   for code in (-3,-4):
    f=fixtures(h);f[3].update(status='failed',failureType='AssumptionViolatedException');f[0]['status']='failed'
    self.assertFalse(A.audit(raw(h,f,code),h)['valid'])
   f=fixtures(h,False);f[3].pop('failureType')
   self.assertFalse(A.audit(raw(h,f),h)['valid'])
 def test_exact_body_and_refresh_guards(self):
  for mutation in ['wrongclass','wronglabel','ancestor','missingfocus','norefresh']:
   f=fixtures('product',False);s=f[1][3]['screen']
   if mutation=='wrongclass':s['nodes'][1]['class']='android.widget.FrameLayout'
   if mutation=='wronglabel':s['nodes'][1]['description']='Turn on clipboard.'
   if mutation=='ancestor':s['action']['actionIndex']=0
   if mutation=='missingfocus':s['nodes'][1]['accessibilityFocused']=False
   if mutation=='norefresh':del s['action']['freshness']
   f[2]['action']=copy.deepcopy(s['action'])
   self.assertFalse(A.audit(raw('product',f),'product')['valid'],mutation)
 def test_native_lifetime_and_close_required(self):
  for key in ['differentProcess','differentUid','savedStateNull']:
   f=fixtures('native',False);f[3]['nativeIdentity'][key]=False;self.assertFalse(A.audit(raw('native',f),'native')['valid'])
  for key in ['destroyed','detached','cleared','superDone']:
   f=fixtures('native',False);f[3]['nativeCleanup'][key]=False;self.assertFalse(A.audit(raw('native',f),'native')['valid'])
 def test_cleanup_errors_never_complete(self):
  for h in A.METHODS:
   for key in fixtures(h)[3]['cleanup']:
    f=fixtures(h);f[3]['cleanup'][key]=False;self.assertFalse(A.audit(raw(h,f),h)['valid'])
 def test_native_draft_and_ime_invariants(self):
  for index,key,value in [(2,'value','wrong'),(3,'inputs',2),(4,'selectionStart',0),(3,'imeVisible',True),(4,'viewFocus',False)]:
   f=fixtures('native');f[0]['states'][index]['native'][key]=value;self.assertFalse(A.audit(raw('native',f),'native')['valid'])
 def test_initial_foreground_clipboard_and_host_admission(self):
  for h in A.METHODS:
   for key,value in [('clipboardInitiallyEmpty',False),('clipboardInitiallyEmpty',1)]:
    f=fixtures(h,False);f[0][key]=value;self.assertFalse(A.audit(raw(h,f),h)['valid'])
   f=fixtures(h,False);f[0]['states'][0]['dom' if h in A.WEB_CLASSES else 'native']['inputs']=1
   self.assertFalse(A.audit(raw(h,f),h)['valid'])
  f=fixtures('native',False);f[0]['clipboardAccessProcess']='background_instrumentation'
  self.assertFalse(A.audit(raw('native',f),'native')['valid'])
  f=fixtures('native',False);f[2]['hostState']['windowId']=6
  self.assertFalse(A.audit(raw('native',f),'native')['valid'])
 def test_readonly_observation_stages_cannot_hide_actions(self):
  for index in (1,4,6):
   f=fixtures('native');f[1][index]['screen']['action']=copy.deepcopy(f[1][0]['screen']['action'])
   self.assertFalse(A.audit(raw('native',f),'native')['valid'])
 def test_product_assertions_still_required(self):
  f=fixtures('product');f[0]['states'][-1]['dom']['value']='wrong';self.assertFalse(A.audit(raw('product',f),'product')['valid'])
 def test_post_tree_must_match_inputmethod_window(self):
  for key,value in [('windowId',999),('windowType',1),('packageMatchesGboard',False),('sameWindow',False),('polls',2),('complete',False)]:
   f=fixtures('native',False);f[2]['panelState']['snapshot'][key]=value;self.assertFalse(A.audit(raw('native',f),'native')['valid'])
 def test_malformed_duplicate_json_and_truncation(self):
  s=raw('product',fixtures('product',False))
  for bad in [s.replace('"schema": 1','"schema": 1, "schema": 1',1),s.replace('"schema": 1','"schema": NaN',1),s[:s.index('INSTRUMENTATION_CODE:')],s+'INSTRUMENTATION_CODE: -1\n']:
   self.assertFalse(A.audit(bad,'product')['valid'])
 def test_runner_wrong_host_before_adb(self):
  with patch.object(R.base,'adb') as adb:
   for host in ['both','editor','unknown','']:
    with self.assertRaises(ValueError):R.main('unused',host)
   adb.assert_not_called()
 def test_host_commands_keep_clipboard_in_foreground_uid(self):
  source=(HERE.parents[1]/'app/src/androidTest/java/com/wangzan101/mika/woowbot/NativeClipboardControlActivity.java').read_text()
  kotlin=(HERE.parents[1]/'app/src/androidTest/java/com/wangzan101/mika/woowbot/GboardClipboardHostComparisonDeviceTest.kt').read_text()
  self.assertIn('if (code >= 4 && code <= 6)',source)
  self.assertIn('!field.hasWindowFocus()',source)
  self.assertIn('"WOOW synthetic panel", "面板測試🙂"',source)
  self.assertNotIn('ClipboardManager',kotlin)
  for action in ('requestFocus(', 'onCreateInputConnection(', 'setComposingText(', 'commitText('):
   self.assertNotIn(action,source+kotlin)
 def test_all_receiver_hops_use_framework_base_and_typed_preflight(self):
  directory=HERE.parents[1]/'app/src/androidTest/java/com/wangzan101/mika/woowbot'
  java=(directory/'NativeClipboardControlActivity.java').read_text()
  kotlin=(directory/'GboardClipboardHostComparisonDeviceTest.kt').read_text()
  self.assertIn('out.putParcelable("commands", frameworkReceiver(commands))',java)
  self.assertIn('putExtra("created", NativeClipboardControlActivity.frameworkReceiver(reply))',kotlin)
  self.assertIn('putParcelable("reply", NativeClipboardControlActivity.frameworkReceiver(reply))',kotlin)
  for raw in ('putExtra("created", reply)', 'putParcelable("commands", commands)', 'putParcelable("reply", reply)'):
   self.assertNotIn(raw,java+kotlin)
  self.assertIn('ResultReceiver.CREATOR.createFromParcel(binderParcel)',java)
  self.assertIn('typedParcel.readParcelable(null, ResultReceiver.class)',java)
  self.assertIn('checked.getClass() != ResultReceiver.class',java)
  self.assertIn('check(commands!!.javaClass == ResultReceiver::class.java)',kotlin)
  self.assertNotIn('setClassLoader',java+kotlin)
 def test_dispatch_matrix_exact_hosts_and_pinned_product(self):
  workflow=(HERE.parents[1]/'.github/workflows/play-clipboard-host-comparison.yml').read_text()
  self.assertIn('on:\n  push:\n    branches: [codex/play-clipboard-integration-1205]\n  workflow_dispatch:\npermissions:',workflow)
  self.assertIn('fail-fast: false\n      matrix:\n        refresh_arm: [refresh, snapshot_only]',workflow)
  self.assertEqual(workflow.count('api-level: 35'),1)
  self.assertEqual(workflow.count('target: google_apis_playstore'),1)
  self.assertEqual(workflow.count('script: python3 .github/scripts/play-clipboard-host-comparison.py device-apks platform --refresh-arm ${{ matrix.refresh_arm }}'),1)
  self.assertEqual(R.base.PRODUCT_BASELINE,'9f7b1e4de3d1d328d0ca9861e87b2d559e00a448')
  self.assertFalse(R.base.USE_TEST_IME)
 def test_exact_activity_webview_class_and_override(self):
  for h in A.WEB_CLASSES:
   for key,value in [('activityClass','android.app.Activity'),('webViewClass','android.webkit.WebView' if h=='product' else A.WEB_CLASSES['product']),
       ('platformOverride',1 if h=='platform' else 0),('platformOverride',h!='platform')]:
    f=fixtures(h);f[3]['webViewIdentity'][key]=value
    self.assertFalse(A.audit(raw(h,f),h)['valid'],(h,key,value))
   f=fixtures(h);del f[3]['webViewIdentity']
   self.assertFalse(A.audit(raw(h,f),h)['valid'])
   f=fixtures(h);f[3]['nativeIdentity']=fixtures('native')[3]['nativeIdentity']
   self.assertFalse(A.audit(raw(h,f),h)['valid'])
 def test_new_runner_rejects_historical_web_schema_but_history_replays(self):
  f=fixtures('product',False);f[3]['schema']=1;del f[3]['webViewIdentity']
  historical=A.audit(raw('product',f),'product')
  self.assertTrue(historical['valid'],historical);self.assertFalse(historical['methodPassed'])
  self.assertFalse(R.parse(raw('product',f),'product')['enableDiagnostic']['valid'])
  for h in A.WEB_CLASSES:
   f=fixtures(h);f[3]['schema']=True
   self.assertFalse(A.audit(raw(h,f),h)['valid'])
  f=fixtures('platform');f[3]['schema']=1;del f[3]['webViewIdentity']
  self.assertFalse(A.audit(raw('platform',f),'platform')['valid'])
 def test_platform_host_method_observer_and_phases_cannot_claim_product(self):
  s=raw('platform');f=fixtures('platform')
  for bad in [s.replace(A.METHODS['platform'],A.METHODS['product']),
      s.replace('before-platform-WebView','before-WebView'),s.replace('platform-ready','product-ready'),
      s.replace('after-platform-WebView-cleanup','after-WebView-cleanup')]:
   self.assertFalse(A.audit(bad,'platform')['valid'])
  for index in (2,3):
   f=fixtures('platform');f[index]['host']='product'
   self.assertFalse(A.audit(raw('platform',f),'platform')['valid'])
  f=fixtures('platform');f[3]['productAcceptance']=True
  self.assertFalse(A.audit(raw('platform',f),'platform')['valid'])
 def test_web_controls_keep_delivery_selection_draft_and_cleanup(self):
  for h in A.WEB_CLASSES:
   for state,key,value in [(2,'value',''),(2,'inputs',0),(3,'selectionEnd',0),(4,'inputs',2),(4,'focusout',1),(4,'otherFieldEmpty',False)]:
    f=fixtures(h);f[0]['states'][state]['dom'][key]=value
    self.assertFalse(A.audit(raw(h,f),h)['valid'],(h,state,key))
   for key in ('clipboardCleared','clipboardEmptyAfter'):
    f=fixtures(h);f[0][key]=False
    self.assertFalse(A.audit(raw(h,f),h)['valid'])
 def test_runner_adds_one_exact_host_and_expected_class(self):
  original=R.base.ADB+['shell','am','instrument','-w','-e','expectedProductWebView','preserving','fixed.runner']
  for h in A.METHODS:
   command=R.instrumentation_command(original,h)
   self.assertEqual(command.count('instrument'),1)
   self.assertEqual(command.count('clipboardHost'),1)
   i=command.index('clipboardHost');self.assertEqual(command[i+1],h)
   i=command.index('expectedProductWebView');self.assertEqual(command[i+1],'platform' if h=='platform' else 'preserving')
   self.assertEqual(command[-1],'fixed.runner')
  self.assertEqual(original[-2:],["preserving","fixed.runner"])
  for bad in [R.base.ADB+['shell','am','instrument','fixed.runner'],
      original[:-1]+['-e','expectedProductWebView','preserving','fixed.runner'],
      [x if x!='preserving' else 'platform' for x in original]]:
   with self.assertRaises(ValueError):R.instrumentation_command(bad,'platform')
 def test_same_host_source_uses_existing_override_and_actual_class_proof(self):
  directory=HERE.parents[1]/'app/src/androidTest/java/com/wangzan101/mika/woowbot'
  kotlin=(directory/'GboardClipboardHostComparisonDeviceTest.kt').read_text()
  fixture=(directory/'BotWebImeAccessibilityDeviceTest.kt').read_text()
  self.assertIn('@Test fun platformTextareaBodyOnboarding() = runHost("platform")',kotlin)
  self.assertIn('usePlatformWebViewForFixture = platform',kotlin)
  self.assertIn('expectedWebViewClass = if (platform) WebView::class.java else BotInputPreservingWebView::class.java',kotlin)
  self.assertIn('result.put("webViewIdentity", product.clipboardWebViewIdentity())',kotlin)
  self.assertIn('check(activity.javaClass == BotServiceActivity::class.java)',fixture)
  self.assertIn('check((view.javaClass == WebView::class.java) == usePlatformWebViewForFixture)',fixture)
  self.assertIn('attempt { BotServiceActivity.debugUsePlatformWebViewForFixture = false }',fixture)
 def test_cleanup_test_process_prefix_unknown_dump_rejected(self):
  good={'stopped':True,'errors':[]};header='ACTIVITY MANAGER RUNNING PROCESSES (dumpsys activity processes)'
  with patch.object(R,'original_stop',return_value=good),patch.object(R.base,'adb',side_effect=['','NAME',header]):self.assertTrue(R.stop_both()['stopped'])
  for ps,dump in [('NAME\nio.woowtech.assistant.dev.test:clipboard_native',header),('NAME','Unknown command'),('','')]:
   with patch.object(R,'original_stop',return_value=good),patch.object(R.base,'adb',side_effect=['']+[x for _ in range(5) for x in [ps,dump]]),patch.object(R.time,'sleep'):
    self.assertFalse(R.stop_both()['stopped'])

if __name__=='__main__':unittest.main()

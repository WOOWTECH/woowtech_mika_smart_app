"""Bounded comparison receipts. Complete negative observation never becomes JUnit pass."""
import copy
import importlib.util
import json
from pathlib import Path
import re

CLASS='com.wangzan101.mika.woowbot.GboardClipboardHostComparisonDeviceTest'
METHODS={'product':'productTextareaBodyOnboarding','native':'nativeEditTextBodyOnboarding','platform':'platformTextareaBodyOnboarding'}
WEB_CLASSES={'product':'com.wangzan101.mika.woowbot.BotInputPreservingWebView','platform':'android.webkit.WebView'}
PHASES={
 'product':['before-WebView','product-ready','after-assertions','after-WebView-cleanup'],
 'platform':['before-platform-WebView','platform-ready','after-assertions','after-platform-WebView-cleanup'],
 'native':['before-native','native-ready','after-assertions','after-native-cleanup'],
}
KEY='gboard_clipboard_enable_observation'
RESULT='gboard_clipboard_host_result'
CAPS={KEY:160*1024,RESULT:16*1024,'gboard_panel_stage':192*1024,'gboard_panel_result':32*1024,
      'gboard_native_clipboard_result':32*1024,'gboard_panel_paste_observation':160*1024,
      'gboard_clipboard_setup_failure':48*1024}

def load_panel():
    spec=importlib.util.spec_from_file_location('_host_panel',Path(__file__).with_name('gboard-panel-results.py'))
    m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m);return m
P=load_panel()
def integer(v,lo=0,hi=2**53-1): return type(v) is int and lo<=v<=hi

def panel_progress(obs):
    """Metadata only; partial progress never supplies a missing tree or quiescence.
    Historical receipts have no such field. Do not fabricate progress for them.
    """
    p=obs['panelProgress']
    keys={'schema','frozen','clock','capturedMs','workerStartedMs','workerReturnedMs','phase',
          'phaseStartedMs','phaseReturnedMs','visitedNodes','depth','childIndex',
          'readsStarted','readsReturned','totalReadMs','maxReadMs'}
    def require(v,message):
        if not v:raise ValueError('Panel progress '+message)
    require(type(p) is dict and set(p)==keys and len(json.dumps(p).encode())<=2048,'shape/cap')
    require(type(p['schema']) is int and p['schema']==1 and p['frozen'] is True and p['clock']=='elapsedRealtime','schema/clock/frozen')
    require(p['phase'] in ('not_started','worker','windows','root','child','serialize'),'phase')
    require(integer(p['capturedMs']),'capture time')
    for k in ('workerStartedMs','workerReturnedMs','phaseStartedMs','phaseReturnedMs'):
        require(integer(p[k],-1,1999) and p[k]<=p['capturedMs'],'time '+k)
    for k,hi in [('visitedNodes',256),('readsStarted',258),('readsReturned',258),('totalReadMs',1999),('maxReadMs',1999)]:
        require(integer(p[k],0,hi),'counter '+k)
    require(integer(p['depth'],-1,32) and integer(p['childIndex'],-1,256),'child boundary')
    require(p['maxReadMs']<=p['totalReadMs']<=p['capturedMs'],'duration order')
    require(0<=p['readsStarted']-p['readsReturned']<=1,'read balance')
    if p['phase']=='not_started':
        require(all(p[k]==-1 for k in ('workerStartedMs','workerReturnedMs','phaseStartedMs','phaseReturnedMs','depth','childIndex')) and
                all(p[k]==0 for k in ('visitedNodes','readsStarted','readsReturned','totalReadMs','maxReadMs')),'unstarted state')
    else:
        require(0<=p['workerStartedMs']<=p['phaseStartedMs'],'worker/phase order')
        require(p['phaseReturnedMs']==-1 or p['phaseReturnedMs']>=p['phaseStartedMs'],'return order')
        require(p['workerReturnedMs']==-1 or p['workerReturnedMs']>=max(p['phaseStartedMs'],p['phaseReturnedMs']),'worker return')
        require((p['depth']>=0 and p['childIndex']>=0) if p['phase']=='child' else p['depth']==p['childIndex']==-1,'phase indices')
        if p['phase'] in ('windows','root','child'):
            require(p['readsStarted']>=1 and p['readsStarted']-p['readsReturned']==int(p['phaseReturnedMs']==-1),'pending read')
        else:require(p['readsStarted']==p['readsReturned'],'non-read balance')
    return p

def records(raw,host,*,method=None,result_key=RESULT):
    caps=dict(CAPS);caps[result_key]=16*1024
    expected=CLASS+'#'+(METHODS[host] if method is None else method); active=False;terminal=False;starts=ends=0;code=None
    block={};out=[];phases=[]
    def require(v,msg):
        if not v:raise ValueError(msg)
    require(isinstance(raw,str) and len(raw.encode())<=8*1024*1024,'Raw size/type')
    for line in raw.splitlines():
        m=re.fullmatch(r'INSTRUMENTATION_STATUS: ([^=]+)=(.*)',line)
        if m:
            require(not terminal and m[1] not in block,'Duplicate/postterminal field');block[m[1]]=m[2]
        elif line.startswith('INSTRUMENTATION_STATUS_CODE:'):
            c=line.removeprefix('INSTRUMENTATION_STATUS_CODE: ')
            require(not terminal and c in ('1','2','0','-1','-2','-3','-4'),'Status code')
            ident=block.get('class','')+'#'+block.get('test','')
            if 'class' in block or 'test' in block: require(ident==expected,'Wrong method')
            if c=='1':
                require(not active and starts==ends==0 and ident==expected and block.get('numtests')=='1','Start framing');active=True;starts+=1
            for k in caps:
                if k in block:
                    require(active and c=='2' and len(block)==1,'Observation framing')
                    require(len(block[k].encode())<=caps[k],'Receipt cap')
                    obj=json.loads(block[k],object_pairs_hook=P._framing._unique_object,parse_constant=P._framing._no_constant)
                    require(isinstance(obj,dict),'Object expected');out.append((k,obj))
            if 'existing_talkback_phase' in block:
                require(active and c=='2','Service framing')
                require(all(block.get(k)=='true' for k in ('talkback_ready','talkback_visible_to_app','touch_exploration_enabled')) and block.get('automation_flags')=='1','Service state')
                phases.append(block['existing_talkback_phase'])
            if c not in ('1','2'):
                require(active and starts==1 and ends==0 and ident==expected and block.get('numtests')=='1','Method terminal')
                active=False;ends+=1;code=int(c)
            block={}
        elif line.startswith('INSTRUMENTATION_CODE:'):
            require(line=='INSTRUMENTATION_CODE: -1' and not terminal and not active and not block and starts==ends==1,'Final terminal');terminal=True
        elif line.startswith(('INSTRUMENTATION_FAILED:','INSTRUMENTATION_ABORTED:','INSTRUMENTATION_RESULT: shortMsg=')):
            raise ValueError('Instrumentation abort')
    require(terminal and not active and not block,'Incomplete stream')
    require(phases==PHASES[host],'Four service phases')
    return out,code

def audit(raw,host,expected_schema=None):
    return _audit(raw,host,expected_schema)


def _audit(raw,host,expected_schema=None,*,method=None,result_key=RESULT,action_contract=None,functional_contract=None,enable_observation_policy="full"):
    result={'valid':False,'observationEligible':False,'methodPassed':False,'errors':[],'host':host,'productAcceptance':False}
    def require(value,message):
        if not value:raise ValueError(message)
    def eq(obj,key,value): require(type(obj.get(key)) is type(value) and obj[key]==value,'Invalid '+key)
    try:
        require(host in METHODS,'Unknown host')
        require(type(enable_observation_policy) is str and enable_observation_policy in ('full','omit_after_accepted'),'Invalid observation policy')
        if enable_observation_policy!='full':
            require(host in WEB_CLASSES and method==host+'FocusedClipboardPaste' and result_key=='gboard_clipboard_focused_paste_result',
                    'Omission requires the exact focused method/key')
        selected=METHODS[host] if method is None else method
        out,code=records(raw,host,method=selected,result_key=result_key);result['methodPassed']=code==0
        require(code in (0,-1,-2),'Skipped/assumption terminal is not a comparison')
        def single(key):
            values=[o for k,o in out if k==key];require(len(values)==1,'Exactly one '+key);return values[0]
        summary=single(result_key);obs=single(KEY)
        if 'panelProgress' in obs:result['panelProgress']=panel_progress(obs)
        require(out[-1][0]==result_key,'Summary must be last payload')
        schema=summary.get('schema')
        require(type(schema) is int and schema in ((1,2) if host=='product' else (2,) if host=='platform' else (1,)), 'Host summary schema')
        if expected_schema is not None:require(type(expected_schema) is int and schema==expected_schema,'Current runner requires exact host schema')
        if schema==2:
            ident=summary['webViewIdentity']
            require(set(ident)=={'activityClass','webViewClass','platformOverride'},'Exact WebView identity fields')
            eq(ident,'activityClass','com.wangzan101.mika.woowbot.BotServiceActivity')
            eq(ident,'webViewClass',WEB_CLASSES[host]);eq(ident,'platformOverride',host=='platform')
        else:require('webViewIdentity' not in summary,'Legacy/native receipt cannot claim new WebView proof')
        if host in WEB_CLASSES:require('nativeIdentity' not in summary and 'nativeCleanup' not in summary,'WebView host claims native identity')
        for key,value in dict(host=host,method=selected,productAcceptance=False,diagnosticOnly=True,
                              manualConnections=0,actionRetries=0,status='passed' if code==0 else 'failed').items():eq(summary,key,value)
        if code!=0:require(isinstance(summary.get('failureType'),str) and re.fullmatch(r'[A-Za-z_$][A-Za-z0-9_$]{0,95}',summary['failureType']),'Missing original failure type')
        cleanup=summary['cleanup']
        require(set(cleanup)=={'readerAfter','observationQuiescent','hostClosed','readerAfterCleanup','settingsUnchanged'} and all(v is True for v in cleanup.values()),'Cleanup unknown/failed')
        if enable_observation_policy=='full':
            require('enableObservationPolicy' not in summary and 'enableObservationPolicy' not in obs and 'dataReadAttempted' not in obs,
                    'Unexpected non-default observation contract')
        else:eq(summary,'enableObservationPolicy',enable_observation_policy)
        if host=='native':
            ident=summary['nativeIdentity'];eq(ident,'differentProcess',True);eq(ident,'differentUid',True);eq(ident,'savedStateNull',True)
            eq(ident,'testPackage','io.woowtech.assistant.dev.test');require(integer(ident.get('pid'),1),'Native PID')
            require(isinstance(ident.get('instance'),str) and re.fullmatch(r'[0-9a-f-]{36}',ident['instance']),'Native instance')
            require(summary['nativeCleanup']==dict(destroyed=True,detached=True,cleared=True,superDone=True),'Native destroy ACK')
        stages=[o for k,o in out if k=='gboard_panel_stage'];require(len(stages)>=4,'Missing initial stages')
        names=['open_clipboard_panel','clipboard_admission','clipboard_focus_onboarding','clipboard_enable_onboarding']
        for i in range(4):
            s=stages[i];eq(s,'sequence',i);eq(s,'stage',names[i]);require(P._screen(s.get('screen'),True),'Incomplete action tree')
            if i!=3:eq(s,'status','observed')
        screen=stages[3]['screen'];action=screen['action'];accepted=action.get('accepted')
        require(type(accepted) is bool,'Accepted bool');result['enableAccepted']=accepted
        omitted=enable_observation_policy=='omit_after_accepted' and accepted
        status='omitted_by_design' if omitted else 'collected'
        require(summary['observation']=={'invoked':True,'inFlight':False,'status':status},'Incomplete observer summary')
        for key,value in dict(schema=1,host=host,stage='clipboard_enable_onboarding',sequence=3,
                              additionalActions=0,status=status,inFlight=False).items():eq(obs,key,value)
        require(integer(obs.get('windowId')),'Observation window')
        require('errorType' not in obs and obs.get('truncated',False) is False,'Observation error/cap')
        if enable_observation_policy!='full':
            eq(obs,'enableObservationPolicy',enable_observation_policy);eq(obs,'dataReadAttempted',not omitted)
        if omitted:
            require(set(obs)=={'schema','host','stage','sequence','windowId','action','originalFailureRetained',
                'additionalActions','recordedElapsedRealtimeMs','enableObservationPolicy','dataReadAttempted','status','inFlight'},
                'Omission must not claim a snapshot, read timing or completeness')
            require(integer(obs.get('recordedElapsedRealtimeMs')),'Omission record clock')
            result.update(enableObservationPolicy=enable_observation_policy,enableSnapshotRead=False)
        else:
            for key,value in dict(atomic=False,mayUseCachedNodes=True,delay='none',
                readMode='accessibility_snapshot_no_cache_clear',waitBudgetMs=2000).items():eq(obs,key,value)
            require(integer(obs.get('elapsedMs')) and integer(obs.get('startedElapsedRealtimeMs')),'Observation clock')
        eq(obs,'originalFailureRetained',not accepted);require(obs['action']==action and obs['windowId']==screen['windowId'],'Action/observation lineage')
        stage_index=[i for i,(k,o) in enumerate(out) if k=='gboard_panel_stage' and o.get('sequence')==3][0]
        oi=[i for i,(k,_) in enumerate(out) if k==KEY][0]
        require(oi==stage_index-1 and out[oi-1][0]=='gboard_panel_stage' and out[oi-1][1]['sequence']==2,'Post enable observation ordering')
        for i,labels,aid in [(0,('Clipboard',),16),(2,('Turn on Clipboard',),64),(3,('Turn on Clipboard',),16)]:
            s=copy.deepcopy(stages[i]['screen'])
            # Structural lineage check only. Original false is independently required to stay failed below.
            if i==3:s['action']['accepted']=True
            require(P._action(s,labels,aid,True,i==3) if action_contract is None else
                    action_contract(names[i],s,labels,aid,True,i==3),'Invalid action lineage/refresh')
            if i in (2,3):
                candidates=[n['index'] for n in s['nodes'] if n['visible'] and n['enabled'] and n['class']=='android.widget.Button' and n['text']==n['description']=='Turn on Clipboard']
                require(P._clipboard_header(s['nodes']) and len(candidates)==1 and s['action']['labelIndices']==candidates and s['action']['actionIndex']==candidates[0],'Wrong body button')
        require(P._clipboard_header(stages[1]['screen']['nodes']),'Admission header')
        require('action' not in stages[1]['screen'],'Admission must be read only')
        require(not any(k.endswith('ErrorType') for k in action),'Action or observer exception')
        timing=action['timing'];eq(timing,'schema',1);eq(timing,'timeoutCauseEstablished',False)
        for suffix,duration in [('ElapsedRealtimeMs','elapsedMs'),('UptimeMs','uptimeMs')]:
            start=timing.get('started'+suffix);end=timing.get('ended'+suffix)
            require(integer(start) and integer(end,start) and integer(timing.get(duration)) and end-start==timing[duration],'Action timing')
        if omitted:
            require(obs['recordedElapsedRealtimeMs']>=timing['endedElapsedRealtimeMs'],'Omission before action end')
        else:
            require(obs['startedElapsedRealtimeMs']>=timing['endedElapsedRealtimeMs'],'Post read before action end')
            hs=obs['hostState'];eq(hs,'status','observed')
            for key in ('viewFocus','attached','shown','windowFocus','imeKnown','imeVisible','valueEmpty'):
                require(type(hs.get(key)) is bool,'Host observation boolean '+key)
            for key in ('valueLength','inputs','focusout'): require(integer(hs.get(key)),'Host numeric '+key)
            if host in WEB_CLASSES:eq(hs,'sameDocument',True)
            else: require(integer(hs.get('windowId')),'Native host window')
            ps=obs['panelState'];eq(ps,'status','observed');tree=ps['snapshot']
            require(P._screen(tree,True),'Post tree incomplete')
            for key,value in dict(windowId=obs['windowId'],windowType=2,packageMatchesGboard=True,sameWindow=True,polls=1,incompletePolls=0).items():eq(tree,key,value)
        functional_key='gboard_panel_result' if host in WEB_CLASSES else 'gboard_native_clipboard_result'
        functional=single(functional_key)
        require(not any(k in functional for k in ('ownedHistoryTileRemoved','cleanupReopenRequired')),'History scope')
        eq(functional,'historyCleanupRequested',False);eq(functional,'clipboardEnableControl','onboarding-button');eq(functional,'clipboardOptInRequired',True)
        eq(functional,'clipboardInitiallyEmpty',True)
        eq(functional,'panelStageCount',len(stages));require(type(functional.get('clipboardWritten')) is bool,'Clipboard write bool')
        require(functional['states'][0]['name']=='before','Initial host state absent')
        before=functional['states'][0]['dom' if host in WEB_CLASSES else 'native']
        for k,v in dict(value='',valueLength=0,inputs=0,focusout=0).items():eq(before,k,v)
        if host=='native':
            eq(functional,'clipboardAccessProcess','native_foreground_host')
            require(integer(before.get('windowId')),'Initial native window')
            eq(hs,'windowId',before['windowId'])
            for k,v in dict(status='observed',unexpectedText=False,viewFocus=True,windowFocus=True,
                attached=True,shown=True,imeKnown=True,imeVisible=True).items():eq(before,k,v)
        else:
            for k,v in dict(fieldId='composer',fieldKind='textarea',activeField=True,documentFocused=True,
                otherFieldEmpty=True,otherFieldEvents=0,valueTruncated=False,starts=0,updates=0,ends=0,
                documentFocusout=0,submitCount=0,buttonCount=0).items():eq(before,k,v)
        if not accepted:
            require(code in (-1,-2) and len(stages)==4,'False enable advanced or passed')
            eq(stages[3],'status','failed');eq(functional,'status','failed');eq(functional,'phase','clipboard_enable_onboarding');eq(functional,'clipboardWritten',False)
            require([s['name'] for s in functional['states']]==['before'],'False enable reached panel/paste')
            require('clipboardCleared' not in functional and 'clipboardEmptyAfter' not in functional,'Unwritten cleanup claim')
            result['originalFailureRetained']=True
        elif code==0:
            if host in WEB_CLASSES:
                panel=load_panel();panel._framing.CLASS=CLASS;panel.ONBOARDING_METHOD=METHODS[host]
                checked=(panel.audit(raw,'textarea','clipboard-onboarding') if functional_contract is None else functional_contract(raw,selected))
                require(checked['valid'],'Product assertions/audit: '+','.join(checked['errors']))
            else:
                native_pass(functional,stages,eq,require)
        else:
            require(functional.get('status')=='failed' or 'failureType' in summary,'Missing later failure')
        if host=='native':
            eq(functional,'automationRestoreVerified',True);eq(functional,'fieldActivationAttempts',1)
        else:eq(functional['automationRestore'],'verified',True)
        require(not any(k.endswith('ErrorType') for k in functional if 'Restore' in k or 'Verify' in k or 'Cleanup' in k),'Restoration error')
        result.update(valid=True,observationEligible=True)
    except (ValueError,TypeError,KeyError,IndexError,AttributeError,RecursionError) as failure:
        result['errors'].append(str(failure))
    return result

def native_pass(o,stages,eq,require):
    for k,v in dict(status='passed',phase='complete',clipboardWritten=True,clipboardInitiallyEmpty=True,clipboardCleared=True,clipboardEmptyAfter=True).items():eq(o,k,v)
    eq(o,'reopenActions',1)
    require(type(o.get('optInReopenRequired')) is bool,'Native location branch')
    names=['open_clipboard_panel','clipboard_admission','clipboard_focus_onboarding','clipboard_enable_onboarding','clipboard_post_enable_location']
    if o['optInReopenRequired']:names+=['clipboard_reopen_after_enable']
    names+=['clipboard_enabled','paste_clipboard_tile']
    require([s['stage'] for s in stages]==names,'Native complete stage sequence')
    for i,s in enumerate(stages):
        eq(s,'sequence',i);eq(s,'status','observed');screen=s['screen'];require(P._screen(screen,True),'Native stage tree')
        if s['stage'] in ('clipboard_admission','clipboard_post_enable_location','clipboard_enabled'):
            require('action' not in screen,'Observation stage has action')
        if s['stage']=='clipboard_post_enable_location':
            inside=P._clipboard_enabled(screen['nodes']);outside=not P._clipboard_header(screen['nodes']) and any(n['visible'] and n['description']=='Clipboard' for n in screen['nodes'])
            require((inside and not o['optInReopenRequired']) or (outside and o['optInReopenRequired']),'Native location proof')
        if s['stage']=='clipboard_reopen_after_enable':require(not P._clipboard_header(screen['nodes']) and P._action(screen,('Clipboard',),16,True),'Native reopen action')
        if s['stage'] in ('clipboard_enabled','paste_clipboard_tile'):require(P._clipboard_enabled(screen['nodes']),'Actual panel proof')
        if s['stage']=='paste_clipboard_tile':require(P._action(screen,('面板測試🙂',),16,True),'Native paste action')
    require([s['name'] for s in o['states']]==['before','panelReady','delivered','hidden','reopened'],'Native states')
    states=[s['native'] for s in o['states']];window=states[0]['windowId']
    for i,s in enumerate(states):
        for k,v in dict(status='observed',windowId=window,value='' if i<2 else '面板測試🙂',valueLength=0 if i<2 else 6,
            unexpectedText=False,viewFocus=True,windowFocus=True,attached=True,shown=True,focusout=0).items():eq(s,k,v)
        eq(s,'imeKnown',True);eq(s,'imeVisible',i!=3)
        require(integer(s.get('inputs')),'Native inputs')
        if i<2:eq(s,'inputs',0)
        else:require(s['inputs']>0,'No native input');eq(s,'selectionStart',6);eq(s,'selectionEnd',6)
    for s in states[3:]:
        for k in ('value','valueLength','inputs','focusout','selectionStart','selectionEnd'):eq(s,k,states[2][k])

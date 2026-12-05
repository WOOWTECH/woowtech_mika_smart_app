"""Independent explicit AX-focus -> one CLICK clipboard path; no gesture/API-prerequisite claim.
Complete negative evidence remains a failed method. Old host/panel audits retain strict defaults.
"""
import copy
import importlib.util
import math
from pathlib import Path

spec=importlib.util.spec_from_file_location('_focused_host',Path(__file__).with_name('gboard-clipboard-host-results.py'))
H=importlib.util.module_from_spec(spec);spec.loader.exec_module(H)
CLASS=H.CLASS
METHODS={'product':'productFocusedClipboardPaste','platform':'platformFocusedClipboardPaste'}
RESULT='gboard_clipboard_focused_paste_result'
FOCUS='clipboard_focus_paste'
PASTE='paste_clipboard_tile'
REVISION=1
LABEL=('面板測試🙂',)

def late_delivery_contract(panel, raw, method, summary, functional, stages, require):
    """Revision 1 adds one fixed +1500ms DOM read within the original shared 2s.
    Native callback receipt time is NOT renderer sample time. Values never turn a
    refused action into success. Old raw without the additive revision remains legacy.
    """
    errors=[]
    records=panel._paste_records(raw, CLASS+'#'+method, errors)
    require(not errors, '; '.join(errors))
    present='lateDeliveryRevision' in summary
    if not present:
        require('lateDeliveryRevision' not in functional and not any('lateDeliveryRevision' in r for r in records),
                'Late delivery revision missing from host result')
        require('lateDelivery' not in summary and 'lateDeliveryQuiescent' not in summary,'Unversioned late summary')
        return
    require(type(summary['lateDeliveryRevision']) is int and summary['lateDeliveryRevision']==1,'Late revision')
    s=summary.get('lateDelivery')
    require(type(s) is dict and set(s)=={'schema','invoked','status','inFlight','uncertainWork','emissionFailed'},'Late summary shape')
    require(type(s['schema']) is int and s['schema']==1,'Late summary schema')
    require(all(type(s[k]) is bool for k in ('invoked','inFlight','uncertainWork','emissionFailed')),'Late summary boolean')
    require(type(summary.get('lateDeliveryQuiescent')) is bool,'Late quiescence boolean')
    refused=any(x['stage']==PASTE and x.get('screen',{}).get('action',{}).get('accepted') is False for x in stages)
    require(s['invoked'] is refused,'Late observation invocation differs from refused paste')
    if not refused:
        require(s['status']=='notInvoked' and not records and 'lateDeliveryRevision' not in functional and
                not any(s[k] for k in ('inFlight','uncertainWork','emissionFailed')) and summary['lateDeliveryQuiescent'] is True,
                'Uninvoked late observer claimed work')
        return
    require(type(functional.get('lateDeliveryRevision')) is int and functional['lateDeliveryRevision']==1 and len(records)==1,'Late refused receipt missing')
    d=records[0]
    require(type(d.get('lateDeliveryRevision')) is int and d['lateDeliveryRevision']==1,'Late receipt revision')
    require(d.get('delay')=='fixed_late_sample' and d.get('initialSampleDelay')=='none' and
            type(d.get('lateSampleOffsetMs')) is int and d['lateSampleOffsetMs']==1500,'Late schedule')
    require(type(d.get('uncertainWork')) is bool and d['uncertainWork']==d.get('inFlight')==s['inFlight']==s['uncertainWork'],'Late uncertain work mismatch')
    require(s['status']==('timeout' if s['inFlight'] else 'collected'),'Late frozen summary state')
    require(summary['lateDeliveryQuiescent']==(not s['inFlight'] and not s['emissionFailed']),'Late quiescence mismatch')
    require(d.get('status') in ('collected','timeout','capped'),'Late completion state')
    require(d['status']=='capped' or d['status']==s['status'],'Late receipt/summary completion mismatch')
    def number(v):return type(v) in (int,float) and math.isfinite(v) and v>=0
    origin=d.get('expectedDocumentTimeOriginMs')
    require(number(origin) and origin>0,'Late document origin')
    start=d.get('startedElapsedRealtimeMs');require(type(start) is int and start>=0,'Late start clock')
    if d['status']!='capped':
        for key,offset in (('dom',0),('lateDom',1500)):
            part=d.get(key);require(type(part) is dict and part.get('status') in ('observed','unavailable'),'Late sample missing')
            if part['status']=='unavailable':continue
            for clock in ('requestElapsedRealtimeMs','requestUptimeMs','callbackElapsedRealtimeMs','callbackUptimeMs','capturedElapsedRealtimeMs'):
                require(type(part.get(clock)) is int and part[clock]>=0,'Late native clock')
            require(start+offset<=part['requestElapsedRealtimeMs']<=part['callbackElapsedRealtimeMs']<start+2000 and
                    part['callbackElapsedRealtimeMs']<=start+d['elapsedMs'] and
                    part['requestUptimeMs']<=part['callbackUptimeMs'] and
                    part['capturedElapsedRealtimeMs']==part['callbackElapsedRealtimeMs'],'Late sample outside shared deadline')
            require(number(part.get('jsSamplePerformanceNowMs')) and type(part.get('jsTimeOriginMs')) in (int,float) and
                    part['jsTimeOriginMs']==origin,'Late renderer clock/document')
        first,last=d['dom'],d['lateDom']
        if first['status']==last['status']=='observed':
            require(last['jsSamplePerformanceNowMs']>=first['jsSamplePerformanceNowMs'],'Renderer sample order')
    # Functional failure remains failure; unfinished observation cannot certify all work quiescent.
    require(summary['lateDeliveryQuiescent'] is True,'Late observation unresolved or emission failed')

def action_contract(stage,screen,labels,aid,fresh,focused):
    if stage not in (FOCUS,PASTE):
        return 'focusedPaste' not in screen and H.P._action(screen,labels,aid,fresh,focused)
    a=screen.get('action',{})
    if labels!=LABEL or aid!=(64 if stage==FOCUS else 16) or fresh is not True:return False
    if type(a.get('actionId')) is not int or a['actionId']!=aid or a.get('accepted') is not True:return False
    # Resolve the CLICK ancestor for BOTH actions. Label children may support 64;
    # they must not become the focus target while a different parent receives 16.
    structural=copy.deepcopy(screen);structural['action']['actionId']=16
    if not H.P._action(structural,LABEL,16,True,False):return False
    node=screen['nodes'][a['actionIndex']]
    if aid not in node['actions'] or not H.P._clipboard_enabled(screen['nodes']):return False
    proof=screen.get('focusedPaste')
    if type(proof) is not dict or type(proof.get('schema')) is not int or proof['schema']!=1:return False
    if stage==FOCUS:return proof==dict(schema=1,role='focus_click_target')
    identity=proof.get('identity')
    return (set(proof)=={'schema','role','sameWindow','identity','targetFocused'} and
            proof['role']=='click_focused_target' and proof['sameWindow'] is True and proof['targetFocused'] is True and
            node.get('accessibilityFocused') is True and type(identity) is dict and
            set(identity)=={'schema','captured','focusAccepted','compared','same'} and
            type(identity.get('schema')) is int and identity['schema']==1 and
            all(identity[k] is True for k in ('captured','focusAccepted','compared','same')))

def audit(raw,host,enable_observation_policy="full"):
    out=dict(valid=False,observationEligible=False,methodPassed=False,errors=[],host=host,
             productAcceptance=False,diagnosticOnly=True,focusedPasteRevision=REVISION,
             focusAttempted=False,pasteAttempted=False)
    def require(ok,msg):
        if not ok:raise ValueError(msg)
    try:
        require(type(host) is str and host in METHODS,'Exact product/platform host required')
        require(type(enable_observation_policy) is str and enable_observation_policy in ('full','omit_after_accepted'),'Exact observation policy required')
        method=METHODS[host]
        # Unknown legacy payloads must not hide beside the one new result.
        forbidden=(H.RESULT,'gboard_clipboard_identity_result','gboard_clipboard_refresh_result','gboard_native_clipboard_result')
        require(not any(line.startswith(tuple('INSTRUMENTATION_STATUS: '+k+'=' for k in forbidden)) for line in raw.splitlines()),'Legacy result in focused method')
        rows,code=H.records(raw,host,method=method,result_key=RESULT)
        out['methodPassed']=code==0
        def single(key):
            values=[v for k,v in rows if k==key];require(len(values)==1,'Exactly one '+key);return values[0]
        summary=single(RESULT);functional=single('gboard_panel_result')
        # A failure-only witness never supplies readiness or a missing functional phase.
        require(not any(k=='gboard_clipboard_setup_failure' for k,_ in rows),'Setup failure cannot be functional evidence')
        if 'setupWitness' in summary or 'setupWitnessQuiescent' in summary:
            witness=summary.get('setupWitness')
            require(type(witness) is dict and set(witness)=={'schema','status','invoked','inFlight','uncertainWork'} and
                    type(witness.get('schema')) is int and witness['schema']==1 and witness.get('status')=='notInvoked' and
                    all(witness.get(k) is False for k in ('invoked','inFlight','uncertainWork')) and
                    summary.get('setupWitnessQuiescent') is True,'Setup witness incomplete/unknown')
        for obj in (summary,functional):
            require(type(obj.get('focusedPasteRevision')) is int and obj['focusedPasteRevision']==REVISION,'Focused paste revision')
            require(not any(k in obj for k in ('refreshComparison','focusIdentityRevision','focusIdentityCleanup')),'Mixed diagnostic scope')
        stages=[v for k,v in rows if k=='gboard_panel_stage']
        expected=['open_clipboard_panel','clipboard_admission','clipboard_focus_onboarding','clipboard_enable_onboarding','clipboard_post_enable_location']
        if functional.get('optInReopenRequired') is True:expected+=['clipboard_reopen_after_enable']
        expected+=['clipboard_enabled',FOCUS,PASTE]
        require(4<=len(stages)<=len(expected),'Missing/duplicate/extra stage')
        stopped=False
        actions={**H.P.ACTIONS,'clipboard_focus_onboarding':(('Turn on Clipboard',),64),
                 'clipboard_enable_onboarding':(('Turn on Clipboard',),16),FOCUS:(LABEL,64)}
        for i,s in enumerate(stages):
            require(not stopped and type(s.get('sequence')) is int and s['sequence']==i and s.get('stage')==expected[i],'Stage order/after failure')
            require(s.get('status') in ('observed','failed'),'Stage status')
            stopped=s['status']=='failed'
            screen=s.get('screen',{})
            require(H.P._screen(screen,True),'Incomplete stage tree')
            if s['stage'] not in (FOCUS,PASTE):require('focusedPaste' not in screen,'Focused proof on unrelated stage')
            if 'action' in screen:
                a=screen['action'];require(type(a.get('accepted')) is bool,'Actual action boolean')
                structural=copy.deepcopy(screen);structural['action']['accepted']=True
                require(s['stage'] in actions and action_contract(s['stage'],structural,*actions[s['stage']],True,s['stage']=='clipboard_enable_onboarding'),'Action target/focus/refresh lineage')
                if a['accepted'] is False:require(stopped and code in (-1,-2),'False action advanced or passed')
                if s['stage']==FOCUS:out.update(focusAttempted=True,focusAccepted=a['accepted'])
                if s['stage']==PASTE:
                    require(out.get('focusAccepted') is True,'Paste without accepted focus')
                    require(screen['windowId']==stages[i-1]['screen']['windowId'],'Focus/paste window changed')
                    out.update(pasteAttempted=True,pasteAccepted=a['accepted'])
            elif s['stage'] in actions:
                # No target action: failure is retained and evidence is explicitly ineligible.
                require(stopped and code in (-1,-2),'Missing action on successful stage')
                raise ValueError('Target readiness/identity failed before action; no completed focused comparison')
        if functional.get('clipboardWritten') is True:
            require(all(functional.get(k) is True for k in ('clipboardCleared','clipboardEmptyAfter')),'Owned primary clipboard cleanup')
        if any(s['stage']==FOCUS for s in stages):require(functional.get('focusedPasteCopyReleased') is True,'Retained focus copy not released')
        else:require('focusedPasteCopyReleased' not in functional,'Copy release claimed without focus scope')
        panel=H.load_panel();panel._framing.CLASS=CLASS;panel.ONBOARDING_METHOD=method
        errors=[]
        out['pasteObservation']=panel._paste_observation(raw,CLASS+'#'+method,functional,stages,errors)
        require(not errors,'; '.join(errors))
        late_delivery_contract(panel,raw,method,summary,functional,stages,require)
        def full(raw,selected):
            return panel._audit(raw,'textarea','clipboard-onboarding',action_contract=action_contract,focused_paste=True)
        checked=H._audit(raw,host,expected_schema=2,method=method,result_key=RESULT,functional_contract=full,enable_observation_policy=enable_observation_policy)
        out.update(checked)
        if code==0:
            require(len(stages)==len(expected) and out.get('pasteAccepted') is True,'Complete focused action sequence required')
        elif stopped:
            require(functional.get('status')=='failed','Original failed method not retained')
        if out['valid']:out['originalFailureRetained']=code!=0
    except (ValueError,TypeError,KeyError,IndexError,AttributeError,RecursionError) as e:
        out['valid']=out['observationEligible']=False;out['errors'].append(str(e))
    return out

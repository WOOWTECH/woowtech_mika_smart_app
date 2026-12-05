"""Independent explicit AX-focus -> one CLICK clipboard path; no gesture/API-prerequisite claim.
Complete negative evidence remains a failed method. Old host/panel audits retain strict defaults.
"""
import copy
import importlib.util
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

def audit(raw,host):
    out=dict(valid=False,observationEligible=False,methodPassed=False,errors=[],host=host,
             productAcceptance=False,diagnosticOnly=True,focusedPasteRevision=REVISION,
             focusAttempted=False,pasteAttempted=False)
    def require(ok,msg):
        if not ok:raise ValueError(msg)
    try:
        require(type(host) is str and host in METHODS,'Exact product/platform host required')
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
        def full(raw,selected):
            return panel._audit(raw,'textarea','clipboard-onboarding',action_contract=action_contract,focused_paste=True)
        checked=H._audit(raw,host,expected_schema=2,method=method,result_key=RESULT,functional_contract=full)
        out.update(checked)
        if code==0:
            require(len(stages)==len(expected) and out.get('pasteAccepted') is True,'Complete focused action sequence required')
        elif stopped:
            require(functional.get('status')=='failed','Original failed method not retained')
        if out['valid']:out['originalFailureRetained']=code!=0
    except (ValueError,TypeError,KeyError,IndexError,AttributeError,RecursionError) as e:
        out['valid']=out['observationEligible']=False;out['errors'].append(str(e))
    return out

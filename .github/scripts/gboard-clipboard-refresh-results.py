"""Independent platform-only refresh experiment. Snapshot-only is NOT fresh-node proof.

Reuse structural/DOM/cleanup validation without rewriting raw receipts or manufacturing
matched=true. The old public host/panel auditors keep their original strict defaults.
"""
import copy
import importlib.util
from pathlib import Path

HERE=Path(__file__).resolve().parent
spec=importlib.util.spec_from_file_location('_refresh_host_contract',HERE/'gboard-clipboard-host-results.py')
H=importlib.util.module_from_spec(spec);spec.loader.exec_module(H)
CLASS=H.CLASS
METHODS={'refresh':'platformBodyEnableWithRefresh','snapshot_only':'platformBodyEnableSnapshotOnly'}
RESULT='gboard_clipboard_refresh_result'
STAGE='clipboard_enable_onboarding'

def contract(arm):
    if type(arm) is not str or arm not in METHODS:raise ValueError('Unknown preselected refresh arm')
    return dict(schema=1,arm=arm,stage=STAGE,actionId=16)

def action_contract(arm):
    contract(arm)
    def validate(stage,screen,labels,aid,fresh,focused):
        a=screen.get('action',{})
        if stage!=STAGE:
            return 'refreshArm' not in a and H.P._action(screen,labels,aid,fresh,focused)
        if labels!=('Turn on Clipboard',) or aid!=16 or fresh is not True or focused is not True:
            return False
        if a.get('refreshArm')!=arm:return False
        if arm=='refresh':return H.P._action(screen,labels,aid,True,True)
        f=a.get('freshness')
        # No matched/fresh/current claim: only captured source/target lineage and focus.
        if not (type(f) is dict and set(f)=={'mode','refreshedIndices'} and
                f['mode']=='snapshot_only' and type(f['refreshedIndices']) is list and f['refreshedIndices']==[]):
            return False
        return H.P._action(screen,labels,aid,False,True)
    return validate

def audit(raw,arm):
    return _audit(raw,arm)

def _audit(raw,arm,*,method=None,result_key=RESULT):
    result=dict(valid=False,observationEligible=False,methodPassed=False,errors=[],
                host='platform',refreshArm=arm,diagnosticOnly=True,productAcceptance=False)
    try:
        expected=contract(arm)
        selected=METHODS[arm] if method is None else method
        rows,code=H.records(raw,'platform',method=selected,result_key=result_key)
        result['methodPassed']=code==0
        if any(k in (H.RESULT,'gboard_native_clipboard_result') for k,_ in rows):
            raise ValueError('Legacy/native payload is not this independent diagnostic')
        for key in (result_key,'gboard_panel_result'):
            values=[v for k,v in rows if k==key]
            if len(values)!=1:raise ValueError('Exactly one '+key)
            c=values[0].get('refreshComparison')
            if type(c) is not dict or set(c)!=set(expected) or any(type(c.get(k)) is not type(v) or c[k]!=v for k,v in expected.items()):
                raise ValueError('Refresh comparison identity mismatch')
        summary=next(v for k,v in rows if k==result_key)
        if summary.get('schema')!=2 or type(summary.get('schema')) is not int:
            raise ValueError('Exact platform host schema required')
        stages=[v for k,v in rows if k=='gboard_panel_stage']
        enables=[s for s in stages if s.get('stage')==STAGE]
        if len(enables)!=1 or enables[0].get('sequence')!=3:raise ValueError('One fixed enable stage required')
        for s in stages:
            if s.get('stage')!=STAGE and 'refreshArm' in s.get('screen',{}).get('action',{}):
                raise ValueError('Refresh comparison leaked to another action')
        validate=action_contract(arm)
        actions={**H.P.ACTIONS,'clipboard_focus_onboarding':(('Turn on Clipboard',),64),STAGE:(('Turn on Clipboard',),16)}
        # Validate every recorded action even when the functional method failed later.
        for s in stages:
            screen=s.get('screen',{})
            if 'action' not in screen:continue
            if s.get('stage') not in actions or not H.P._screen(screen,True):raise ValueError('Unknown/incomplete action stage')
            structural=copy.deepcopy(screen)
            if type(structural['action'].get('accepted')) is not bool:raise ValueError('Action result must be boolean')
            structural['action']['accepted']=True  # lineage only; H._audit retains the actual terminal/result
            if not validate(s['stage'],structural,*actions[s['stage']],True,s['stage']==STAGE):
                raise ValueError('Diagnostic action contract mismatch')
        def functional(raw,method):
            panel=H.load_panel();panel._framing.CLASS=CLASS;panel.ONBOARDING_METHOD=method
            return panel._audit(raw,'textarea','clipboard-onboarding',action_contract=validate)
        checked=H._audit(raw,'platform',expected_schema=2,method=selected,result_key=result_key,
                         action_contract=validate,functional_contract=functional)
        result.update(checked)
    except (ValueError,TypeError,KeyError,IndexError,AttributeError,RecursionError) as e:
        result['errors'].append(str(e))
    return result

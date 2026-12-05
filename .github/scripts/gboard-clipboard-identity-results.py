"""Platform focus-to-enable node equality: observation only, never freshness or success."""
import importlib.util
from pathlib import Path

spec=importlib.util.spec_from_file_location('_identity_refresh',Path(__file__).with_name('gboard-clipboard-refresh-results.py'))
R=importlib.util.module_from_spec(spec);spec.loader.exec_module(R)
CLASS=R.CLASS
METHOD='platformBodyEnableFocusIdentity'
RESULT='gboard_clipboard_identity_result'
REVISION=1

def audit(raw):
    out=dict(valid=False,observationEligible=False,methodPassed=False,errors=[],host='platform',
             diagnosticOnly=True,productAcceptance=False,identityObserved=False,sameReportedNode=None,
             equalityIsFreshnessProof=False)
    try:
        legacy=tuple('INSTRUMENTATION_STATUS: '+key+'=' for key in (R.RESULT,R.H.RESULT,'gboard_native_clipboard_result'))
        if any(line.startswith(legacy) for line in raw.splitlines()):
            raise ValueError('Legacy payload is not the identity diagnostic')
        rows,code=R.H.records(raw,'platform',method=METHOD,result_key=RESULT)
        out['methodPassed']=code==0
        if any(k in (R.RESULT,R.H.RESULT,'gboard_native_clipboard_result') for k,_ in rows):
            raise ValueError('Legacy payload is not the identity diagnostic')
        for key in (RESULT,'gboard_panel_result'):
            values=[v for k,v in rows if k==key]
            if len(values)!=1:raise ValueError('Exactly one '+key)
            if type(values[0].get('focusIdentityRevision')) is not int or values[0]['focusIdentityRevision']!=REVISION:
                raise ValueError('Exact focus identity revision required')
        functional=next(v for k,v in rows if k=='gboard_panel_result')
        if functional.get('focusIdentityCleanup') is not True:
            raise ValueError('Focus node copy cleanup unverified')
        stages=[v for k,v in rows if k=='gboard_panel_stage']
        observations=[]
        for s in stages:
            action=s.get('screen',{}).get('action',{})
            if 'focusIdentity' not in action:continue
            if s.get('stage')!=R.STAGE or s.get('sequence')!=3:
                raise ValueError('Identity comparison on wrong action')
            observations.append(action['focusIdentity'])
        if len(observations)!=1:raise ValueError('One actual identity comparison required')
        identity=observations[0]
        if type(identity) is not dict or set(identity)!={'schema','captured','focusAccepted','compared','same'}:
            raise ValueError('Exact bounded identity fields required')
        if type(identity['schema']) is not int or identity['schema']!=1 or any(identity[k] is not True for k in ('captured','focusAccepted','compared')):
            raise ValueError('Capture/focus/comparison not established')
        if type(identity['same']) is not bool:raise ValueError('Identity equality must be boolean')
        # False is a useful observation, not a reason to replace the original CLICK or terminal.
        out.update(R._audit(raw,'refresh',method=METHOD,result_key=RESULT))
        out.update(identityObserved=True,sameReportedNode=identity['same'])
    except (ValueError,TypeError,KeyError,IndexError,AttributeError,RecursionError) as e:
        out['errors'].append(str(e))
    return out

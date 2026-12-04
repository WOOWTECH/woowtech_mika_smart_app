"""Synthetic receipt mutations only; no Android runtime claim."""
import copy
import importlib.util
import json
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location('interruption', Path(__file__).with_name('play-notice-interruption-results.py'))
audit = importlib.util.module_from_spec(spec)
spec.loader.exec_module(audit)


def payload():
    states = []
    for i, name in enumerate(audit.STATES):
        away = name in audit.AWAY
        row = dict(name=name, elapsedRealtime=100+i*10, domObserved=not away,
            native=dict(windowId=5, sameWebView=True, hostDestroyed=False, cameraGranted=False,
                        microphoneGranted=False, portrait=True, resumed=not away, fontScale=1.0,
                        attached=True, shown=True, windowFocused=True, width=320, height=150,
                        imeKnown=True, imeVisible=True, viewFocused=True),
            activeWindow=dict(present=True, windowId=6 if away else 5,
                              pickerPackage=name=='pickerOpen', hostPackage=not away))
        if not away:
            row['dom'] = dict(synthetic=True, timeOrigin=1000, eventCount=0, submitCount=0, buttonCount=0,
                emptyFields=i==0, fixturePresent=i!=0, nonceMatches=i!=0, draftMatches=i!=0,
                otherFieldEmpty=True, fileCount=0, fileChangeCount=0,
                uploadClicks=1 if name in ('pickerCancelled','homeReturned') else 0,
                trustedUploadClick=name in ('pickerCancelled','homeReturned'),
                activeUploadGesture=name in ('pickerCancelled','homeReturned'),
                fileCancelCount=1 if name in ('pickerCancelled','homeReturned') else 0,
                activeField=True, documentFocused=True)
        states.append(row)
    return dict(schema=2, scenario='notice-interruption', fieldId='composer', fieldKind='textarea',
        pickerControl='custom-upload-button', nativeFileInputLabelVerified=False,
        uploadButtonTarget=dict(windowId=5,packageMatches=True,visible=True,enabled=True,actionSupported=True,
            ownLabelMatches=True,actionIndex=21,nodeCount=30,sourceIndices=[21],**{'class':'android.widget.Button'}),
        orientation='portrait', status='passed', phase='complete', draftSeedMethod='synthetic_document_seed',
        webTextInjection=True, keyboardTypingVerified=False, manualConnections=0, selectedFiles=0,
        mediaGrantActions=0, captureGrantedPathTested=False,
        sameWebView=True, sameDocument=True, draftPreserved=True, pickerCancellationVerified=True,
        homeReturnVerified=True, pickerLaunches=1, returnLaunches=1, unexpectedLaunches=0,
        activityMonitorScope='instrumented_app_startActivity', fontScale=1.0,
        cleanup=dict(monitorRemoved=True, fixtureRemoved=True, pickerAbsentAtExit=True, hostResumedAtExit=True, errors=[]),
        cancelBoundary=dict(polls=1,elapsedMs=1,waitBudgetMs=12000,last=dict(valid=True,count=1)),
        noticeObservations=[dict(phase=name,elapsedRealtime=101+i*20,nodeCount=22,complete=True,atomic=False,
            windowId=5,helpCount=1,tailCount=1,browserCount=1,labelsVisible=True,
            native=copy.deepcopy(states[i*2]['native'])) for i,name in enumerate(('initial','imeShown'))],
        states=states, actions=[dict(name=name,actionId=kind,attempts=1,accepted=True,elapsedRealtime=125+i*10)
            for i,(name,kind) in enumerate((('uploadButtonClick',16),('pickerBack',1),('home',2)))] +
            [dict(name='returnToHost',attempts=1,returned=True,elapsedRealtime=155)])


def event(code, method=audit.METHOD):
    return (f'INSTRUMENTATION_STATUS: class={audit.CLASS}\nINSTRUMENTATION_STATUS: test={method}\n'
            f'INSTRUMENTATION_STATUS: numtests=1\nINSTRUMENTATION_STATUS_CODE: {code}\n')


def diagnostic(p):
    return 'INSTRUMENTATION_STATUS: play_notice_interruption_result='+json.dumps(p)+'\nINSTRUMENTATION_STATUS_CODE: 2\n'


def raw(p):
    return event(1)+diagnostic(p)+event(0)+'INSTRUMENTATION_CODE: -1\n'


class InterruptionTests(unittest.TestCase):
    def reject(self, p):
        self.assertFalse(audit.audit(raw(p))['valid'])

    def test_complete_bounded_observation(self):
        self.assertEqual(audit.audit(raw(payload())), {'valid':True,'errors':[]})

    def test_button_activation_requires_real_single_gesture_and_exact_target(self):
        for path,value in [(('pickerControl',),'native-file-input'),(('schema',),1),
                (('nativeFileInputLabelVerified',),True),(('uploadButtonTarget','class'),'android.view.View'),
                (('uploadButtonTarget','ownLabelMatches'),False),(('uploadButtonTarget','sourceIndices'),[20,21]),
                (('uploadButtonTarget','sourceIndices'),[21.0]),
                (('uploadButtonTarget','actionIndex'),30), (('uploadButtonTarget','visible'),False),
                (('states',4,'dom','uploadClicks'),2),(('states',4,'dom','uploadClicks'),0),
                (('states',4,'dom','trustedUploadClick'),False),(('states',6,'dom','activeUploadGesture'),False),
                (('states',2,'dom','uploadClicks'),1),(('actions',0,'name'),'fileInputClick')]:
            p=payload();o=p
            for k in path[:-1]:o=o[k]
            o[path[-1]]=value
            with self.subTest(path=path,value=value):self.reject(p)

    def test_return_without_picker_or_callback_not_success(self):
        for path, value in [(('states',3,'activeWindow','pickerPackage'),False),
                            (('states',3,'native','resumed'),True),
                            (('states',4,'dom','fileCancelCount'),0),
                            (('states',4,'dom','fileCancelCount'),2),
                            (('states',6,'dom','fileCancelCount'),0),
                            (('states',5,'activeWindow','hostPackage'),True),
                            (('pickerLaunches',),0), (('returnLaunches',),0),
                            (('cancelBoundary','last','count'),0), (('cancelBoundary','last','count'),True),
                            (('noticeObservations',1,'native','imeVisible'),False),
                            (('noticeObservations',1,'phase'),'initial'),
                            (('noticeObservations',1,'helpCount'),0)]:
            p=payload();o=p
            for k in path[:-1]:o=o[k]
            o[path[-1]]=value
            with self.subTest(path=path,value=value):self.reject(p)

    def test_recreated_page_lost_draft_grants_or_zero_size_refused(self):
        for i in (1,2,4,6):
            for section,key,value in [('dom','timeOrigin',2000),('dom','nonceMatches',False),
                                      ('dom','draftMatches',False),('dom','fileCount',1),
                                      ('dom','eventCount',1),('native','sameWebView',False),
                                      ('native','height',0),('native','cameraGranted',True)]:
                p=payload();p['states'][i][section][key]=value
                with self.subTest(i=i,key=key):self.reject(p)
        p=payload();p['states'][3]['dom']={};self.reject(p)

    def test_missing_reordered_duplicate_states_and_actions_refused(self):
        for field in ('states','actions'):
            p=payload();p[field].pop();self.reject(p)
            p=payload();p[field].reverse();self.reject(p)
            p=payload();p[field].append(copy.deepcopy(p[field][-1]));self.reject(p)
        for i in range(4):
            p=payload();p['actions'][i]['attempts']=2;self.reject(p)
            p=payload();p['actions'][i]['elapsedRealtime']=999;self.reject(p)
            p=payload();p['actions'][i]['returned' if i==3 else 'accepted']=False;self.reject(p)

    def test_cleanup_and_overclaim_and_wrong_numeric_types_refused(self):
        for key in ('monitorRemoved','fixtureRemoved','pickerAbsentAtExit','hostResumedAtExit'):
            for v in (False,1,'true',None):
                p=payload();p['cleanup'][key]=v;self.reject(p)
        for key,value in [('unexpectedLaunches',1),('selectedFiles',True),('fontScale',True),
                          ('keyboardTypingVerified',True),('captureGrantedPathTested',True),('errorType','AssertionError')]:
            p=payload();p[key]=value;self.reject(p)
        p=payload();p['cleanup']['errors']=['failed'];self.reject(p)

    def test_strict_method_framing_and_raw_bounds(self):
        p=payload();good=raw(p)
        for text in ('',None,good.replace(event(0),event(-2)),good.replace(audit.METHOD,'otherMethod'),
                     good.replace(diagnostic(p),diagnostic(p)*2),good+diagnostic(p),
                     good.replace('"schema": 2','"schema": 2, "schema": 2'),
                     good.replace('INSTRUMENTATION_CODE: -1\n',''), '\ud800', 'x'*(8*1024*1024+1)):
            with self.subTest(kind=str(type(text))):self.assertFalse(audit.audit(text)['valid'])


if __name__=='__main__':
    unittest.main()

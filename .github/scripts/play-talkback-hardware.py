#!/usr/bin/env python3
"""Official preinstalled TalkBack + hardware events on one fresh GHA API35 AVD.
No physical-device admission. No accessibility action/input/JS activation fallback.
Reuses the established QA install/service/restore runner, replacing only its sole
instrumentation invocation and result parser. Synthetic native then product HTML.
"""
import argparse
import importlib.util
import json
import os
from pathlib import Path
import re
import selectors
import signal
import subprocess
import time

HERE=Path(__file__).resolve().parent
def load(n,file):
    s=importlib.util.spec_from_file_location(n,HERE/file);m=importlib.util.module_from_spec(s);s.loader.exec_module(m);return m
base=load('hardware_service_runner','play-clipboard-onboarding-emulator.py')
probe=load('hardware_kernel_probe','play-virtual-touch-probe.py')
audit=load('hardware_method_audit','web-share-results.py')
CLASS='com.wangzan101.mika.woowbot.TalkBackHardwareGestureDeviceTest'
METHOD='hardwareExploreAndDoubleTap'
STAGES=('native_ready','native_explored','product_ready','product_explored')
OUT=Path('talkback-hardware')
CAP=1024*1024
ORIGINAL_RUN=subprocess.run

def need(value,code):
    if not value: raise ValueError(code)

def unique(pairs):
    d={}
    for k,v in pairs:
        need(k not in d,'DuplicateJsonKey');d[k]=v
    return d

def loads(s): return json.loads(s,object_pairs_hook=unique,parse_constant=lambda _:(_ for _ in ()).throw(ValueError('Nonfinite')))

def read_command(alias,args):
    r=probe.p.bounded(['adb','-s',probe.p.SERIAL,*args],15,2*1024*1024 if alias=='input' else 256*1024)
    OUT.mkdir(exist_ok=True)
    for key in ('stdout','stderr'): (OUT/(alias+('-stderr' if key=='stderr' else '')+'.txt')).write_bytes(r[key])
    need(r['status']=='observed' and r['exitCode']==0 and not r['stderr'].strip(),'ReadCommand_'+alias)
    return probe.p.text(r['stdout'])

def current_mapping():
    get=read_command('getevent',['shell','getevent','-lp'])
    dump=read_command('input',['shell','dumpsys','input'])
    # Vocabulary is independently read; the fixed sender requires exactly these codes.
    types=probe.p.console_symbols(read_command('event-types',['emu','event','types']),'types')
    axes=probe.p.console_symbols(read_command('event-axes',['emu','event','codes','EV_ABS']),'abs')
    mapping=probe.device_mapping(get,dump,{'event-types':types,'event-codes-abs':axes})
    need(re.search(r'^  InputFilterEnabled: true$',dump,re.M) is not None,'AccessibilityInputFilterNotEnabled')
    need(axes.get('status')=='observed' and 'ABS_MT_PRESSURE' in axes.get('knownSymbols',[]),'PressureConsoleUnknown')
    blocks=re.findall(r'^add device [0-9]+: (/dev/input/event[0-9]+)\n(.*?)(?=^add device |\Z)',get,re.M|re.S)
    selected=[body for path,body in blocks if path==mapping['path'] and
              re.findall(r'^  name:[ \t]+"([^"\n]+)"$',body,re.M)==[mapping['name']]]
    need(len(selected)==1,'PressureDeviceUnknown')
    block=selected[0]
    need(len(re.findall(r'\bABS_MT_PRESSURE\b',block))==1,'PressureAxisUnknown')
    value,low,high=map(int,probe.one(r'\bABS_MT_PRESSURE[ \t]*: value (-?[0-9]{1,10}), min (-?[0-9]{1,10}), max (-?[0-9]{1,10}),',block,'PressureAxisUnknown'))
    readers=re.findall(r'^  Device (-?[0-9]+): ([^\n]+)\n(.*?)(?=^  Device |^  Configuration:|^Input Dispatcher State:|\Z)',dump,re.M|re.S)
    selected=[body for index,name,body in readers if name==mapping['name'] and int(index)==mapping['readerId']]
    need(len(selected)==1,'PressureReaderUnknown')
    raw_axes=probe.one(r'^      Raw Touch Axes:\n(.*?)^      Calibration:',selected[0],'PressureReaderUnknown',re.M|re.S)
    need(len(re.findall(r'^        Pressure:',raw_axes,re.M))==1,'PressureReaderUnknown')
    reader_low,reader_high=map(int,probe.one(r'^        Pressure: min=(-?[0-9]{1,10}), max=(-?[0-9]{1,10}),',raw_axes,'PressureReaderUnknown'))
    need((low,high)==(reader_low,reader_high),'PressureReaderMismatch')
    mapping['axes']['ABS_MT_PRESSURE']={'value':value,'min':low,'max':high}
    contact_pressure(mapping)  # Reject before opening capture or sending any event.
    return mapping

def contact_pressure(mapping):
    axis=mapping.get('axes',{}).get('ABS_MT_PRESSURE',{})
    need(type(axis) is dict and all(type(axis.get(k)) is int for k in ('value','min','max')),'PressureBoundsUnknown')
    need(axis['min']==0 and 0<axis['max']<2**31 and axis['value']==0,'PressureBoundsInvalid')
    # Derive the contact value from this device's admitted range, not a fixed guess.
    return max(1,axis['max']//2)

def point(stage,mapping):
    need(type(stage) is dict and stage.get('stage') in STAGES,'StageName')
    need(stage.get('schema')==1 and type(stage.get('generation')) is int and stage['generation']==(1 if stage['stage'].startswith('native_') else 2),'StageGeneration')
    need(type(stage.get('windowId')) is int and stage['windowId']>=0,'StageWindow')
    need(type(stage.get('displayId')) is int and stage['displayId']==0 and
         type(mapping.get('displayId')) is int and mapping['displayId']==stage['displayId'],'StageDisplayId')
    need(type(stage.get('scaledTouchSlopPx')) is int and 0<stage['scaledTouchSlopPx']<2**30,'StageTouchSlop')
    for k in ('x','y','width','height'):need(type(stage.get(k)) is int,'StageCoordinateType')
    need([stage['width'],stage['height']]==mapping['displaySize'],'StageDisplayMismatch')
    bounds=stage.get('bounds');need(type(bounds) is list and len(bounds)==4 and all(type(x) is int for x in bounds),'StageBounds')
    l,t,r,b=bounds;x,y=stage['x'],stage['y']
    need(0<=l<x<r<=stage['width'] and 0<=t<y<b<=stage['height'],'StagePointNotInside')
    raw=[]
    for pixel,extent,axis in zip((x,y),mapping['displaySize'],('ABS_MT_POSITION_X','ABS_MT_POSITION_Y')):
        a=mapping.get('axes',{}).get(axis)
        need(type(a) is dict and all(type(a.get(k)) is int for k in ('min','max')) and
             0<=a['min']<a['max']<2**31,'CoordinateAxisRange')
        raw.append(a['min']+pixel*(a['max']-a['min'])//extent)
    return raw

def exploration_path(stage,mapping):
    start=point(stage,mapping)
    need(stage['stage'].endswith('_ready'),'ExplorationStage')
    distance=2*stage['scaledTouchSlopPx']
    moved=dict(stage,x=stage['x']+distance)
    end=point(moved,mapping)  # Reject insufficient room; never clamp or switch direction.
    for value in (start,end):
        for raw,extent,axis,low,high in zip(value,mapping['displaySize'],
                ('ABS_MT_POSITION_X','ABS_MT_POSITION_Y'),stage['bounds'][:2],stage['bounds'][2:]):
            a=mapping['axes'][axis];span=a['max']-a['min']
            need(low*span<(raw-a['min'])*extent<high*span,'RoundTripOutsideButton')
    axis=mapping['axes']['ABS_MT_POSITION_X']
    need((end[0]-start[0])*stage['width']>stage['scaledTouchSlopPx']*(axis['max']-axis['min']),
         'RoundTripDisplacementNotAboveSlop')
    return {'movePoint':end,'displacementPixels':distance}

def touch_frames(value,mapping,contacts,stage=None):
    pressure=contact_pressure(mapping)
    need(probe.listener_ready(value,mapping),'CaptureHeader')
    frames=[];cur={};times=[]
    for line in value.replace('\r\n','\n').splitlines():
        if not line.strip() or line.startswith(('add device ','  name:',probe.EXIT_MARKER)):continue
        match=re.fullmatch(r'\[\s*([0-9]{1,10})\.([0-9]{6})\]\s+(EV_ABS|EV_SYN)\s+([A-Z0-9_]+)\s+([0-9a-f]{8})\s*',line)
        need(match is not None,'CaptureLine')
        sec,micro,kind,code,v=match.groups();stamp=int(sec)*1000000+int(micro)
        need(not times or stamp>=times[-1],'CaptureClock');times.append(stamp);need(len(times)<=48,'CaptureEventCap')
        n=int(v,16);n=n if n<2**31 else n-2**32
        if kind=='EV_SYN':
            need(code=='SYN_REPORT' and n==0 and cur,'UnexpectedSync');frames.append(cur);cur={}
        else:
            need(code in ('ABS_MT_SLOT','ABS_MT_TRACKING_ID','ABS_MT_POSITION_X','ABS_MT_POSITION_Y','ABS_MT_PRESSURE') and code not in cur,'CaptureAxis');cur[code]=n
    need(not cur and len(frames)>=2*len(contacts),'CaptureIncomplete')
    active=None;downs=[];ups=0
    for frame in frames:
        if 'ABS_MT_SLOT' in frame:need(frame['ABS_MT_SLOT']==0,'CaptureSlot')
        if 'ABS_MT_TRACKING_ID' in frame:
            n=frame['ABS_MT_TRACKING_ID']
            if n==-1:
                need(active is not None,'UnpairedUp')
                need(frame.get('ABS_MT_PRESSURE')==0,'ReleasePressureMissingOrInvalid')
                active=None;ups+=1
            else:
                need(active is None,'DuplicateDown')
                need(frame.get('ABS_MT_PRESSURE')==pressure,'ContactPressureMissingOrInvalid')
                active=n;downs.append(n)
        else:
            need(active is not None,'FrameOutsideContact')
            if 'ABS_MT_PRESSURE' in frame:need(frame['ABS_MT_PRESSURE']==pressure,'ContactPressureChanged')
    need(active is None and downs==contacts and ups==len(contacts),'ContactSequence')
    need(times and times[-1]-times[0]<=1500000,'GestureDuration')
    result={'capturedContacts':len(contacts),'downIds':downs,'upCount':ups,'eventCount':len(times),'durationUs':times[-1]-times[0],'guestFramesVerified':True,'pressureFramesVerified':True}
    if stage is not None:
        path=exploration_path(stage,mapping);start=point(stage,mapping)
        need(len(frames)==3,'ExplorationFrameCount')
        need([frames[0].get('ABS_MT_POSITION_X'),frames[0].get('ABS_MT_POSITION_Y')]==start,'ExplorationStartCoordinates')
        need(frames[1].get('ABS_MT_POSITION_X')==path['movePoint'][0] and
             frames[1].get('ABS_MT_POSITION_Y',start[1])==start[1],'ExplorationMoveCoordinates')
        need('ABS_MT_TRACKING_ID' not in frames[1] and frames[2].get('ABS_MT_TRACKING_ID')==-1,'ExplorationMoveContact')
        need(frames[2].get('ABS_MT_POSITION_X',path['movePoint'][0])==path['movePoint'][0] and
             frames[2].get('ABS_MT_POSITION_Y',start[1])==start[1],'ExplorationUpCoordinates')
        axis=mapping['axes']['ABS_MT_POSITION_X']
        need((frames[1]['ABS_MT_POSITION_X']-frames[0]['ABS_MT_POSITION_X'])*stage['width']>
             stage['scaledTouchSlopPx']*(axis['max']-axis['min']),'CapturedDisplacementNotAboveSlop')
        result['explorationDisplacementVerified']=True
    return result

def gesture(stage,mapping,index):
    xy=point(stage,mapping);pressure=contact_pressure(mapping);explore=stage['stage'].endswith('_ready')
    ids=[6000+index*10] if explore else [6000+index*10,6001+index*10]
    r={'stage':stage['stage'],'pairAttempts':0,'releaseOnlyCleanupAttempts':0,'guestFramesVerified':False,'pressureFramesVerified':False,'pressure':{'down':pressure,'up':0},'commands':[],'point':xy}
    movement=exploration_path(stage,mapping) if explore else None
    if explore:r.update(movement)
    cap=probe.Capture(mapping['path']);may_down=False;primary=None
    def send(tokens):
        result=probe.p.bounded(['adb','-s',probe.p.SERIAL,'emu','event','send',*tokens],.75,4096)
        alias=stage['stage']+'-'+str(len(r['commands']));r['commands'].append(probe.save_command(alias,result))
        need(probe.console_ok(result),'HardwareSendUncertain')
    try:
        r['listener']=cap.wait_ready(mapping)
        for i,track in enumerate(ids):
            r['pairAttempts']+=1;may_down=True
            send(['EV_ABS:ABS_MT_SLOT:0',f'EV_ABS:ABS_MT_TRACKING_ID:{track}',f'EV_ABS:ABS_MT_POSITION_X:{xy[0]}',f'EV_ABS:ABS_MT_POSITION_Y:{xy[1]}',f'EV_ABS:ABS_MT_PRESSURE:{pressure}','EV_SYN:0:0'])
            time.sleep(.18 if explore else .045)
            if explore:
                send([f'EV_ABS:ABS_MT_POSITION_X:{movement["movePoint"][0]}','EV_SYN:0:0']);time.sleep(1.0)
            send(['EV_ABS:ABS_MT_SLOT:0','EV_ABS:ABS_MT_TRACKING_ID:-1','EV_ABS:ABS_MT_PRESSURE:0','EV_SYN:0:0']);may_down=False
            if i+1<len(ids):time.sleep(.075)
    except BaseException as error:
        primary=error
        raise
    finally:
        if may_down:
            r['releaseOnlyCleanupAttempts']=1
            try:send(['EV_ABS:ABS_MT_SLOT:0','EV_ABS:ABS_MT_TRACKING_ID:-1','EV_ABS:ABS_MT_PRESSURE:0','EV_SYN:0:0'])
            except Exception:r['releaseOnlyCleanupUnknown']=True
        cleanup_errors=[]
        try:
            data=cap.finish();r['capture']=probe.save_command(stage['stage']+'-capture',data)
        except BaseException as error:
            cleanup_errors.append(('capture_cleanup',error))
            r['captureCleanupErrorType']=type(error).__name__
        try:
            (OUT/(stage['stage']+'-receipt.json')).write_text(json.dumps(r,indent=2)+'\n')
        except BaseException as error:
            cleanup_errors.append(('receipt_save',error))
        if cleanup_errors:
            original=primary if primary is not None else cleanup_errors[0][1]
            for operation,error in cleanup_errors:
                if error is not original:
                    # __notes__ is also attachable on Python <3.11 (no add_note).
                    original.__notes__=[*getattr(original,'__notes__',[]),'gesture '+operation+' failed: '+type(error).__name__]
            if primary is None:raise original
    need(data['guestCaptureStoppedVerified'] and not data['stderr'].strip(),'CaptureStopUnknown')
    r.update(touch_frames(probe.p.text(data['stdout']),mapping,ids,stage if explore else None))
    need(r['releaseOnlyCleanupAttempts']==0,'GestureOriginalFailure')
    (OUT/(stage['stage']+'-receipt.json')).write_text(json.dumps(r,indent=2)+'\n');return r

class StageProtocol:
    def __init__(self,mapping,sender=gesture):self.mapping=mapping;self.sender=sender;self.stages=[];self.block={};self.active=False;self.completed=False;self.terminal=False;self.previousStage=None
    def line(self,line):
        m=re.fullmatch(r'INSTRUMENTATION_STATUS: ([^=]+)=(.*)',line)
        if m:
            need(not self.terminal and m[1] not in self.block,'DuplicateStatus');self.block[m[1]]=m[2]
        m=re.fullmatch(r'INSTRUMENTATION_STATUS_CODE: (-?\d+)',line)
        if m:
            need(not self.terminal,'StatusAfterTerminal')
            code=int(m[1]);identity=self.block.get('class','')+'#'+self.block.get('test','')
            if code==1:need(not self.active and not self.completed and identity==CLASS+'#'+METHOD,'ExactMethodStart');self.active=True
            if 'talkback_hardware_stage' in self.block:
                need(self.active and code==2 and len(self.stages)<len(STAGES) and identity in ('#',CLASS+'#'+METHOD),'StageOutsideMethod')
                data=loads(self.block['talkback_hardware_stage']);need(data.get('stage')==STAGES[len(self.stages)],'StageOrder')
                point(data,self.mapping)
                if data['stage'].endswith('_explored'):
                    need(all(data.get(k)==self.previousStage.get(k) for k in ('generation','windowId','bounds','width','height','x','y','displayId','scaledTouchSlopPx')),'StageTargetChanged')
                self.previousStage=data
                self.stages.append(self.sender(data,self.mapping,len(self.stages)))
            if code not in (1,2):
                need(self.active and not self.completed and identity==CLASS+'#'+METHOD,'ExactMethodCompletion')
                self.active=False;self.completed=True
            self.block={}
        if line.startswith('INSTRUMENTATION_CODE:'):need(self.completed and not self.active and not self.block and not self.terminal,'MethodTerminal');self.terminal=True

def instrument(args,**kwargs):
    # Only this exact invocation is interactive. Every other run uses original subprocess.
    if 'instrument' not in args:return ORIGINAL_RUN(args,**kwargs)
    need(CLASS+'#'+METHOD in args and '/'.join(base.instrumentation_targets(base.adb('shell','pm','list','instrumentation'))[0])==args[-1],'ExactInstrumentInvocation')
    args=[*args[:-1],'-e','enableTalkBackHardwareGesture','true','-e','talkBackHardwareFreshEmulator','true',args[-1]]
    mapping=current_mapping();protocol=StageProtocol(mapping);data=[bytearray(),bytearray()];buffer=b''
    process=subprocess.Popen(args,stdout=subprocess.PIPE,stderr=subprocess.PIPE,start_new_session=True);sel=selectors.DefaultSelector();deadline=time.monotonic()+240
    try:
        for i,s in enumerate((process.stdout,process.stderr)):os.set_blocking(s.fileno(),False);sel.register(s,selectors.EVENT_READ,i)
        while sel.get_map():
            need(time.monotonic()<deadline,'InstrumentationDeadline')
            for key,_ in sel.select(.1):
                chunk=os.read(key.fileobj.fileno(),65536)
                if not chunk:sel.unregister(key.fileobj);continue
                data[key.data].extend(chunk);need(sum(map(len,data))<=CAP,'InstrumentationOutputCap')
                if key.data==0:
                    buffer+=chunk
                    while b'\n' in buffer:
                        raw,buffer=buffer.split(b'\n',1);protocol.line(raw.decode('utf-8',errors='strict').rstrip('\r'))
        code=process.wait(timeout=5)
    except Exception as e:
        (OUT/'protocol-error.json').write_text(json.dumps({'errorType':type(e).__name__,'error':str(e)[:160],'completedStages':protocol.stages},indent=2)+'\n')
        raise
    finally:
        if process.poll() is None:
            try:os.killpg(process.pid,signal.SIGKILL)
            except ProcessLookupError:pass
            process.wait(timeout=5)
        sel.close()
        for s in (process.stdout,process.stderr):s.close()
        Path('talkback-hardware-instrumentation.txt').write_bytes(data[0]+data[1])
        (OUT/'hardware-run.json').write_text(json.dumps({'mapping':mapping,'stages':protocol.stages,'localInstrumentationStopped':True,'sourceHead':os.environ.get('GITHUB_SHA')},indent=2)+'\n')
    return subprocess.CompletedProcess(args,code,data[0].decode(),data[1].decode())

def parse_output(output,*unused):
    observed,problems=audit.parse_results(output,{CLASS+'#'+METHOD})
    prefix='INSTRUMENTATION_STATUS: talkback_hardware_result='
    results=[loads(l[len(prefix):]) for l in output.splitlines() if l.startswith(prefix)]
    if len(results)!=1:problems.append('ExpectedOneHardwareResult')
    else:
        result=results[0]
        if result.get('schema')!=1 or result.get('status')!='passed' or result.get('stageCount')!=4:problems.append('HardwareMethodIncomplete')
        for name,generation in (('native',1),('product',2)):
            host=result.get(name,{})
            if host.get('generation')!=generation or type(host.get('clickCount')) is not int or host['clickCount']!=1:problems.append('ExpectedOneClick_'+name)
            for k in ('explorationStart','explorationEnd','focusEventMatched','targetAccessibilityFocused','sameWindow'):
                if host.get(k) is not True:problems.append('Missing_'+name+'_'+k)
        for k in ('sameDocument','sameWebView'):
            if result.get('product',{}).get(k) is not True:problems.append('MissingProduct_'+k)
        for k in ('listenerRemoved','nativeClosed','productClosed','settingsUnchanged','targetReleased','finalServiceReady'):
            if result.get('cleanup',{}).get(k) is not True:problems.append('CleanupUnknown_'+k)
        for k in ('spokenOutputVerified','chineseEditingVerified','pocoVerified'):
            if result.get(k) is not False:problems.append('UnsupportedClaim_'+k)
    phases=[];block={}
    for line in output.splitlines():
        m=re.fullmatch(r'INSTRUMENTATION_STATUS: ([^=]+)=(.*)',line)
        if m:block[m[1]]=m[2]
        if line.startswith('INSTRUMENTATION_STATUS_CODE:'):
            if 'existing_talkback_phase' in block:phases.append(block.copy())
            block={}
    if [p.get('existing_talkback_phase') for p in phases]!=['before-hardware','native-ready','product-ready','after-host-cleanup'] or any(p.get('talkback_ready')!='true' or p.get('touch_exploration_enabled')!='true' or p.get('talkback_visible_to_app')!='true' or p.get('automation_flags')!='1' for p in phases):problems.append('OfficialTalkBackNotReadyThroughout')
    return {'observed':observed,'problems':problems,'hardwareResult':results,'servicePhases':phases}

def main(apks):
    need(os.environ.get('GITHUB_ACTIONS')=='true' and os.environ.get('GITHUB_REF')=='refs/heads/codex/play-virtual-touch-preflight-1205','FreshGhaOnly')
    OUT.mkdir(exist_ok=True);probe.OUT=OUT
    base.CLASS=CLASS;base.METHOD=METHOD;base.parse_output=parse_output
    subprocess.run=instrument
    try:return base.main(apks,receipt_scope='Official preinstalled TalkBack hardware exploration and double-tap on synthetic native/product fixture; no speech, clipboard, typing, POCO or release acceptance')
    finally:subprocess.run=ORIGINAL_RUN

if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__);parser.add_argument('apk_dir');a=parser.parse_args();raise SystemExit(main(a.apk_dir))

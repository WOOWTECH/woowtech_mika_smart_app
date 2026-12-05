#!/usr/bin/env python3
"""One fresh-AVD console -> guest evdev delivery probe, not an App/gesture test.

Android 15 getevent.c: open_device opens the FD before its -v7 path/name
header; stdout is unbuffered. A header establishes FD admission only. Delivery
requires captured MT down/up frames. No InputReader/TalkBack delivery claim.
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

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location('touch_preflight', HERE/'play-virtual-touch-preflight.py')
p = importlib.util.module_from_spec(spec); spec.loader.exec_module(p)
WORKFLOW = '.github/workflows/play-clipboard-host-comparison.yml'
FILES = ('.github/scripts/play-virtual-touch-probe.py',
         '.github/scripts/test-play-virtual-touch-probe.py', WORKFLOW)
ALL_SOURCES = p.FILES + FILES
OUT = Path('virtual-touch-probe')
RECEIPT = Path('virtual-touch-probe.json')
NAME = 'virtio_input_multi_touch_1'
TRACKING_ID = 4242
CAPTURE_CAP = 64 * 1024
JSON_CAP = 128 * 1024
CAPTURE_SECONDS = 8
READY_SECONDS = 2
COMMAND_SECONDS = .75
EXIT_MARKER = 'VIRTUAL_TOUCH_CAPTURE_EXIT='


def need(condition, code):
    if not condition: raise ValueError(code)


def one(pattern, value, code, flags=re.M):
    found = re.findall(pattern, value, flags)
    need(len(found) == 1, code)
    return found[0]


def device_mapping(getevent, dump, inventory):
    """Join static captured device metadata; this does not prove event routing."""
    need(len(getevent.encode()) <= 256*1024 and len(dump.encode()) <= 2*1024*1024, 'InventoryLimit')
    need(p.input_summary(dump)['status'] == 'observed', 'InputSummaryUnknown')
    parsed = p.getevent_inventory(getevent)
    need(parsed['status'] == 'observed', 'DeviceInventoryUnknown')
    for alias, wanted in [('event-types', {'EV_ABS','EV_SYN'}),
                          ('event-codes-abs', {'ABS_MT_SLOT','ABS_MT_TRACKING_ID','ABS_MT_POSITION_X','ABS_MT_POSITION_Y'})]:
        item = inventory.get(alias, {})
        need(item.get('status') == 'observed' and wanted <= set(item.get('knownSymbols', [])), 'ConsoleVocabularyUnknown')
    blocks = re.findall(r'^add device ([0-9]+): (/dev/input/event[0-9]+)\n(.*?)(?=^add device |\Z)', getevent, re.M|re.S)
    candidates = [(index, path, block) for index,path,block in blocks
                  if re.findall(r'^  name:[ \t]+"([^"\n]+)"$', block, re.M) == [NAME]]
    need(len(candidates) == 1, 'UniqueNamedDeviceRequired')
    _, path, block = candidates[0]
    need(re.fullmatch(r'/dev/input/event(?:0|[1-9][0-9]{0,2})',path) is not None, 'DevicePathShape')
    need(sum(x[1] == path for x in blocks) == 1, 'DuplicateDevicePath')
    axes = {}
    for axis in ('ABS_X','ABS_Y','ABS_MT_SLOT','ABS_MT_TRACKING_ID','ABS_MT_POSITION_X','ABS_MT_POSITION_Y'):
        value, low, high = map(int, one(r'\b'+axis+r'[ \t]*: value (-?[0-9]+), min (-?[0-9]+), max (-?[0-9]+),', block, 'AxisUnknown'))
        need(0 <= low <= high < 2**31, 'AxisBounds')
        axes[axis] = dict(value=value, min=low, max=high)
    need(axes['ABS_MT_SLOT']['value'] == 0 and axes['ABS_MT_SLOT']['min'] == 0 and axes['ABS_MT_SLOT']['max'] <= 31, 'SlotNotAdmitted')
    need(axes['ABS_MT_TRACKING_ID']['min'] <= TRACKING_ID <= axes['ABS_MT_TRACKING_ID']['max'], 'TrackingRange')
    for short, mt in [('ABS_X','ABS_MT_POSITION_X'),('ABS_Y','ABS_MT_POSITION_Y')]:
        a, b = axes[short], axes[mt]
        need((a['min'],a['max']) == (b['min'],b['max']) and 0 <= b['min'] < b['max'] <= 65535, 'PositionRangeMismatch')

    hub = one(r'^Event Hub State:\n(.*?)^Input Reader State(?: \(Nums of device: [0-9]{1,3}\))?:',dump,'HubSection',re.M|re.S)
    hubs = re.findall(r'^    (-?[0-9]+): ([^\n]+)\n(.*?)(?=^    -?[0-9]+:|^  Unattached|\Z)',hub,re.M|re.S)
    selected = [(i,b) for i,n,b in hubs if n == NAME]
    need(len(selected) == 1, 'UniqueEventHubRequired')
    hub_id, hub_body = selected[0]
    need(int(hub_id)>0,'HubIdInvalid')
    need(one(r'^      Path: (.+)$',hub_body,'HubPath') == path, 'HubPathMismatch')
    need(one(r'^      Enabled: (.+)$',hub_body,'HubEnabled') == 'true', 'HubDisabled')
    classes = set(one(r'^      Classes: (.+)$',hub_body,'HubClasses').split(' | '))
    need({'TOUCH','TOUCH_MT'} <= classes, 'HubNotMultitouch')
    descriptor = one(r'^      Descriptor: ([0-9a-f]{40})$',hub_body,'HubDescriptor')
    readers = re.findall(r'^  Device (-?[0-9]+): ([^\n]+)\n(.*?)(?=^  Device |^  Configuration:|^Input Dispatcher State:|\Z)',dump,re.M|re.S)
    selected = [(i,b) for i,n,b in readers if n == NAME]
    need(len(selected) == 1, 'UniqueReaderRequired')
    reader_id, reader = selected[0]
    need(one(r'^    EventHub Devices: \[[ \t]*([0-9]+)[ \t]*\][ \t]*$',reader,'ReaderHub') == hub_id, 'ReaderHubMismatch')
    need(one(r'^    Touch Input Mapper \(mode - ([A-Z]+)\):$',reader,'ReaderMode') == 'DIRECT', 'ReaderNotDirect')
    need('TOUCHSCREEN' in one(r'^    Sources: (.+)$',reader,'ReaderSources').split(' | '), 'ReaderSourceMismatch')
    need(len(re.findall(r'^    Touch Input Mapper \(mode - DIRECT\):$',dump,re.M)) == 1, 'AmbiguousDirectMapper')
    for label, axis in [('X','ABS_MT_POSITION_X'),('Y','ABS_MT_POSITION_Y'),('TrackingId','ABS_MT_TRACKING_ID'),('Slot','ABS_MT_SLOT')]:
        low,high = map(int,one(r'^        '+label+r': min=([0-9]+), max=([0-9]+),',reader,'ReaderAxes'))
        need((low,high) == (axes[axis]['min'],axes[axis]['max']), 'ReaderAxisMismatch')
    for kind in ('Raw','Cooked'):
        need(one(r'^      Last '+kind+r' Touch: pointerCount=([0-9]+)$',reader,'PointerState') == '0', 'ExistingTouch')
    viewport = one(r'^      Viewport INTERNAL: displayId=0, uniqueId=[^,\n]{1,128}, port=0, orientation=0, logicalFrame=\[0, 0, ([0-9]+), ([0-9]+)\], physicalFrame=\[0, 0, ([0-9]+), ([0-9]+)\], deviceSize=\[([0-9]+), ([0-9]+)\], isActive=\[1\]$',reader,'ActiveDisplayUnknown')
    w,h,w2,h2,w3,h3 = map(int,viewport)
    need(0 < w <= 16384 and 0 < h <= 16384 and (w,h) == (w2,h2) == (w3,h3), 'ViewportMismatch')
    center = [(axes[a]['min']+axes[a]['max'])//2 for a in ('ABS_MT_POSITION_X','ABS_MT_POSITION_Y')]
    # Kernel elides unchanged ABS values. Require both coordinates to be observable.
    need(all(axes[a]['value'] != v for a,v in zip(('ABS_MT_POSITION_X','ABS_MT_POSITION_Y'),center)), 'CenterAlreadyCurrent')
    return dict(name=NAME,path=path,eventHubId=int(hub_id),readerId=int(reader_id),descriptor=descriptor,
                mapper='DIRECT',displayId=0,displaySize=[w,h],axes=axes,center=center,
                staticMetadataMatched=True,inputReaderDynamicProcessingVerified=False)


def event_tokens(mapping, release_only=False):
    x,y = mapping['center']
    up = ['EV_ABS:ABS_MT_SLOT:0','EV_ABS:ABS_MT_TRACKING_ID:-1','EV_SYN:0:0']
    if release_only: return up
    # One command, no deliberate hold: both SYN frames are sent in the same loop.
    return ['EV_ABS:ABS_MT_SLOT:0',f'EV_ABS:ABS_MT_TRACKING_ID:{TRACKING_ID}',
            f'EV_ABS:ABS_MT_POSITION_X:{x}',f'EV_ABS:ABS_MT_POSITION_Y:{y}','EV_SYN:0:0',*up]


def listener_ready(value, mapping):
    lines = value.replace('\r\n','\n').splitlines()
    paths = re.findall(r'^add device [0-9]+: (.+)$', '\n'.join(lines), re.M)
    names = re.findall(r'^  name:[ \t]+"([^"\n]+)"$', '\n'.join(lines), re.M)
    if paths and paths != [mapping['path']]: raise ValueError('ListenerPathMismatch')
    if names and names != [NAME]: raise ValueError('ListenerNameMismatch')
    need(not p.WARN.search(value), 'ListenerError')
    return paths == [mapping['path']] and names == [NAME]


def captured_frames(value, mapping):
    """Strict two-frame proof. A retained slot=0 may be omitted by the kernel."""
    need(len(value.encode()) <= CAPTURE_CAP, 'CaptureLimit')
    need(listener_ready(value,mapping), 'ListenerNotReady')
    lines = value.replace('\r\n','\n').splitlines()
    frames=[]; current={}; times=[]; ended=False
    for line in lines:
        if not line.strip(): continue
        if re.fullmatch(r'add device [0-9]+: '+re.escape(mapping['path']),line) or re.fullmatch(r'  name:[ \t]+"'+NAME+r'"',line):
            need(not frames and not current and not times,'LateListenerHeader'); continue
        if line.startswith(EXIT_MARKER):
            need(not ended and line in (EXIT_MARKER+'124',EXIT_MARKER+'137') and not current,'CaptureExitShape')
            ended=True; continue
        need(not ended, 'EventsAfterExit')
        match=re.fullmatch(r'\[[ \t]*([0-9]{1,10})\.([0-9]{6})\][ \t]+(EV_ABS|EV_SYN)[ \t]+([A-Z0-9_]+)[ \t]+([0-9a-f]{8})[ \t]*',line)
        need(match is not None,'UnexpectedCaptureLine')
        seconds,micros,kind,code,hexvalue=match.groups()
        stamp=int(seconds)*1000000+int(micros)
        need(not times or stamp >= times[-1], 'EventClockReversed')
        times.append(stamp); need(len(times)<=12, 'TooManyEvents')
        v=int(hexvalue,16); v=v if v<2**31 else v-2**32
        if kind=='EV_SYN':
            need(code=='SYN_REPORT' and v==0 and current,'UnexpectedSync')
            frames.append(current);current={};need(len(frames)<=2,'ExtraFrame')
        else:
            need(code in ('ABS_MT_SLOT','ABS_MT_TRACKING_ID','ABS_MT_POSITION_X','ABS_MT_POSITION_Y') and code not in current,'UnexpectedOrDuplicateAxis')
            current[code]=v
    need(ended and len(frames)==2 and not current, 'IncompleteFrames')
    for frame in frames:
        if 'ABS_MT_SLOT' in frame: need(frame.pop('ABS_MT_SLOT')==0,'WrongSlot')
    x,y=mapping['center']
    need(frames==[{'ABS_MT_TRACKING_ID':TRACKING_ID,'ABS_MT_POSITION_X':x,'ABS_MT_POSITION_Y':y},
                  {'ABS_MT_TRACKING_ID':-1}], 'FrameMismatch')
    need(0 <= times[-1]-times[0] <= 250000,'ContactIntervalTooLong')
    return dict(guestEventDeliveryVerified=True,downFrames=1,upFrames=1,eventCount=len(times),
                contactIntervalUs=times[-1]-times[0],sameDevicePath=True,
                inputReaderDynamicProcessingVerified=False,talkBackGesturesVerified=False)


class Capture:
    """Bounded local pipes plus guest timeout that reaps getevent, never root."""
    def __init__(self, path):
        need(re.fullmatch(r'/dev/input/event(?:0|[1-9][0-9]{0,2})',path) is not None,'DevicePathShape')
        self.started=time.monotonic(); self.data=[bytearray(),bytearray()]; self.reason=None
        # Android15 toybox timeout sends TERM then KILL and xpclose waits/reaps.
        # getopt v:: has an optional argument: it must be attached, not "-v 7".
        command=(f'timeout -k 1 -s TERM 5 getevent -lt -v7 {path}; '
                 'rc=$?; printf "\n'+EXIT_MARKER+'%s\n" "$rc"; exit "$rc"')
        self.argv=['adb','-s',p.SERIAL,'shell',command]
        self.process=subprocess.Popen(self.argv,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,
                                      stderr=subprocess.PIPE,start_new_session=True)
        self.sel=selectors.DefaultSelector()
        try:
            for i,stream in enumerate((self.process.stdout,self.process.stderr)):
                os.set_blocking(stream.fileno(),False);self.sel.register(stream,selectors.EVENT_READ,i)
        except Exception:
            try:os.killpg(self.process.pid,signal.SIGKILL)
            except ProcessLookupError:pass
            try:self.process.wait(timeout=2)
            finally:
                self.sel.close();self.process.stdout.close();self.process.stderr.close()
            raise

    def pump(self, seconds):
        until=min(self.started+CAPTURE_SECONDS,time.monotonic()+max(0,seconds))
        while self.sel.get_map() and time.monotonic()<until and self.reason is None:
            for key,_ in self.sel.select(min(.05,max(0,until-time.monotonic()))):
                chunk=os.read(key.fileobj.fileno(),4096)
                if not chunk:self.sel.unregister(key.fileobj);continue
                room=CAPTURE_CAP-sum(map(len,self.data));self.data[key.data].extend(chunk[:room])
                if len(chunk)>room:self.reason='output_limit';break
        if self.sel.get_map() and time.monotonic()>=self.started+CAPTURE_SECONDS:
            self.reason=self.reason or 'timeout'

    def wait_ready(self, mapping):
        deadline=self.started+READY_SECONDS
        while time.monotonic()<deadline:
            self.pump(min(.05,deadline-time.monotonic()))
            need(self.reason is None and not self.data[1], 'ListenerUnavailable')
            # A pipe read may split a header; only complete lines can admit it.
            value=p.text(bytes(self.data[0])).rsplit('\n',1)[0]+'\n' if b'\n' in self.data[0] else ''
            if listener_ready(value,mapping):
                need(self.process.poll() is None and EXIT_MARKER not in value and '[' not in value,'ListenerAlreadyFinishedOrActive')
                return dict(fdOpenHeaderObserved=True,elapsedMs=round((time.monotonic()-self.started)*1000),
                            readinessMeaning='exact_path_name_header_after_open_not_event_delivery')
            need(self.process.poll() is None, 'ListenerExitedEarly')
        raise ValueError('ListenerReadyUnknown')

    def finish(self):
        code=None
        try:
            self.pump(max(0,self.started+CAPTURE_SECONDS-time.monotonic()))
        finally:
            if self.reason is None and self.process.poll() is None:
                try:self.process.wait(timeout=.25)
                except subprocess.TimeoutExpired:pass
            if self.process.poll() is None:
                self.reason=self.reason or 'local_stop_required'
                try:os.killpg(self.process.pid,signal.SIGKILL)
                except ProcessLookupError:pass
            try:code=self.process.wait(timeout=2)
            finally:
                self.sel.close()
                for stream in (self.process.stdout,self.process.stderr):stream.close()
        data=bytes(self.data[0]);err=bytes(self.data[1])
        markers=re.findall(rb'^'+EXIT_MARKER.encode()+rb'(124|137)\r?$',data,re.M)
        stopped=self.reason is None and len(markers)==1 and code==int(markers[0])
        return dict(stdout=data,stderr=err,exitCode=code,status=self.reason or 'finished',
                    guestCaptureStoppedVerified=stopped,localCaptureStopped=True,capBytes=CAPTURE_CAP,
                    elapsedMs=round((time.monotonic()-self.started)*1000))


def save_command(alias,result):
    meta={k:v for k,v in result.items() if k not in ('stdout','stderr')}
    for stream in ('stdout','stderr'):
        data=result[stream]; file=OUT/(alias+('.stderr' if stream=='stderr' else '')+'.txt')
        file.write_bytes(data);meta[stream]=dict(file=str(file),bytes=len(data),sha256=p.digest(data))
    return meta


def error_code(error):
    return str(error) if isinstance(error,ValueError) and re.fullmatch(r'[A-Za-z_]+',str(error)) else type(error).__name__


def console_ok(result):
    return (result['status']=='observed' and result['exitCode']==0 and not result['stderr'].strip()
            and result['stdout'].replace(b'\r\n',b'\n').strip()==b'OK')


def probe(mapping, execute=p.bounded, capture_factory=Capture):
    r=dict(status='unknown',guestEventDeliveryVerified=False,inputReaderDynamicProcessingVerified=False,
           talkBackGesturesVerified=False,inputEventsInjected=False,injectionAttempted=False,
           pairAttempts=0,releaseOnlyCleanupAttempts=0,listenerReady=False,captureStoppedVerified=False,commands={})
    capture=None; attempted=False; acknowledged=False; failure=None
    def send(alias,release_only):
        result=execute(['adb','-s',p.SERIAL,'emu','event','send',*event_tokens(mapping,release_only)],COMMAND_SECONDS,4096)
        r['commands'][alias]=save_command(alias,result)
        return console_ok(result)
    try:
        capture=capture_factory(mapping['path'])
        r['listener']=capture.wait_ready(mapping);r['listenerReady']=True
        r.update(injectionAttempted=True,inputEventsInjected=None,pairAttempts=1)
        attempted=True
        acknowledged=send('down-up',False)
        r['consolePairAcknowledged']=acknowledged
        if acknowledged:r['inputEventsInjected']=True
        need(acknowledged,'ConsoleSendUnknown')
    except Exception as error:
        failure=error;r['primaryError']=error_code(error)
    finally:
        # This is only a release when the paired command may have stopped mid-
        # stream. Never repeat down, and never convert this path into a pass.
        if attempted and not acknowledged:
            r['releaseOnlyCleanupAttempts']=1
            try:
                r['releaseOnlyCleanupAcknowledged']=send('release-only',True)
                if r['releaseOnlyCleanupAcknowledged']:r['inputEventsInjected']=True
            except Exception as error:r['releaseOnlyCleanupError']=error_code(error)
        if capture is not None:
            try:
                result=capture.finish();r['commands']['capture']=save_command('capture',result)
                r['captureStoppedVerified']=result['guestCaptureStoppedVerified']
                if failure is None:
                    need(r['captureStoppedVerified'] and result['status']=='finished' and not result['stderr'].strip(),'CaptureNotCleanlyStopped')
                    r['frames']=captured_frames(p.text(result['stdout']),mapping)
                    r.update(status='guest_delivery_observed',guestEventDeliveryVerified=True,inputEventsInjected=True)
            except Exception as error:
                r['captureError']=error_code(error)
                if failure is None:r['primaryError']=error_code(error)
    r['inputEventsInjectedMeaning']='console_send_acknowledged_or_guest_frames; null_if_attempted_but_unknown'
    return r


def collect(env=None,execute=p.bounded,*,admission_only=False,capture_factory=Capture):
    env=dict(os.environ if env is None else env);OUT.mkdir(exist_ok=True)
    r=dict(schema=1,scope='guest_kernel_delivery_only',hardwareInventoryOnly=False,
           inputReaderDynamicProcessingVerified=False,talkBackGesturesVerified=False,
           inputEventsInjected=False,settingsChanged=False,apkInstalled=False,status='admission_failed',
           guestEventDeliveryVerified=False,workflowPath=WORKFLOW,admissionOnly=admission_only)
    original=(p.FILES,p.WORKFLOW,p.OUT,p.RECEIPT)
    try:
        # Reuse original strict environment, metadata, source binding and all 14
        # read-only adb commands. Hash every reused/new source, never old receipts.
        p.FILES=ALL_SOURCES;p.WORKFLOW=WORKFLOW;p.OUT=OUT/'preflight';p.RECEIPT=OUT/'preflight.json'
        code=p.collect(env,execute,admission_only=admission_only)
        path=p.OUT/'admission-preboot.json' if admission_only else p.RECEIPT
        raw=path.read_bytes();pre=json.loads(raw)
        r['preflight']=dict(file=str(path),bytes=len(raw),sha256=p.digest(raw),status=pre['status'])
        for key in ('sourceHead','runId','runAttempt','sourceHashes','branch','context','hostEmulator','avd','serial'):
            if key in pre:r[key]=pre[key]
        if 'sourceHashes' in pre:r['scriptSHA256']=pre['sourceHashes'][FILES[0]]
        need(code==0,'PreflightNotComplete')
        if admission_only:
            r['status']='admission_ready'
        else:
            def saved(alias):
                meta=pre['commands'][alias]['stdout'];data=Path(meta['file']).read_bytes()
                need(len(data)==meta['bytes'] and p.digest(data)==meta['sha256'],'InventoryHashMismatch')
                return p.text(data)
            r['mapping']=device_mapping(saved('getevent-lp'),saved('dumpsys-input'),pre['inventory'])
            r['delivery']=probe(r['mapping'],execute,capture_factory)
            r.update(status=r['delivery']['status'],inputEventsInjected=r['delivery']['inputEventsInjected'],
                     guestEventDeliveryVerified=r['delivery']['guestEventDeliveryVerified'])
    except Exception as error:r['primaryError']=error_code(error)
    finally:p.FILES,p.WORKFLOW,p.OUT,p.RECEIPT=original
    data=(json.dumps(r,indent=2)+'\n').encode()
    if len(data)>JSON_CAP:
        r={k:v for k,v in r.items() if k not in ('delivery','mapping','avd','hostEmulator')}
        r.update(status='receipt_limit',guestEventDeliveryVerified=False,truncated=True)
        data=(json.dumps(r,indent=2)+'\n').encode()
    (OUT/'admission-preboot.json' if admission_only else RECEIPT).write_bytes(data)
    return 0 if r['guestEventDeliveryVerified'] or (admission_only and r['status']=='admission_ready') else 1


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--admission-only',action='store_true')
    args=parser.parse_args()
    raise SystemExit(collect(admission_only=args.admission_only))

#!/usr/bin/env python3
"""Offline mocks and bounded local Python pipe checks. Never adb/emulator."""
import ast
import copy
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

HERE=Path(__file__).resolve().parent; REPO=HERE.parent.parent
def load(name,file):
    spec=importlib.util.spec_from_file_location(name,HERE/file)
    module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module);return module
m=load('probe','play-virtual-touch-probe.py')
old=load('old_protocol','test-play-virtual-touch-preflight.py')
GET=old.GETEVENT.replace('event4','event2').replace('    ABS (0003): ',
    '    ABS (0003): ABS_X : value 0, min 0, max 32767, fuzz 0, flat 0, resolution 0\n'
    '                ABS_Y : value 0, min 0, max 32767, fuzz 0, flat 0, resolution 0\n                ')
GET=GET.replace('    INPUT_PROP_DIRECT','    <none>')
DUMP='''INPUT MANAGER (dumpsys input)
Event Hub State:
    3: virtio_input_multi_touch_1
      Classes: KEYBOARD | TOUCH | TOUCH_MT | SWITCH
      Path: /dev/input/event2
      Enabled: true
      Descriptor: 43db9dd6fa61939c1b516cd9522f0fe93926a00b
    -1: Virtual
      Path: <virtual>
  Unattached video devices:
    <none>
Input Reader State (Nums of device: 2):
  Device 12: virtio_input_multi_touch_1
    EventHub Devices: [ 3 ]
    Sources: KEYBOARD | TOUCHSCREEN | STYLUS
    Touch Input Mapper (mode - DIRECT):
        X: min=0, max=32767, flat=0
        Y: min=0, max=32767, flat=0
        TrackingId: min=0, max=65535, flat=0
        Slot: min=0, max=9, flat=0
      Viewport INTERNAL: displayId=0, uniqueId=local:1234, port=0, orientation=0, logicalFrame=[0, 0, 1080, 2400], physicalFrame=[0, 0, 1080, 2400], deviceSize=[1080, 2400], isActive=[1]
      Last Raw Touch: pointerCount=0
      Last Cooked Touch: pointerCount=0
  Device -1: Virtual
    Sources: KEYBOARD
Input Dispatcher State:
  InputFilterEnabled: false
'''
INVENTORY={
    'event-types':{'status':'observed','knownSymbols':['EV_ABS','EV_SYN']},
    'event-codes-abs':{'status':'observed','knownSymbols':['ABS_MT_SLOT','ABS_MT_TRACKING_ID','ABS_MT_POSITION_X','ABS_MT_POSITION_Y']}}
MAP=m.device_mapping(GET,DUMP,INVENTORY)
HEADER='add device 1: /dev/input/event2\n  name:     "virtio_input_multi_touch_1"\n'
FRAMES='''[ 100.000001] EV_ABS ABS_MT_TRACKING_ID 00001092
[ 100.000002] EV_ABS ABS_MT_POSITION_X 00003fff
[ 100.000003] EV_ABS ABS_MT_POSITION_Y 00003fff
[ 100.000004] EV_SYN SYN_REPORT 00000000
[ 100.000005] EV_ABS ABS_MT_TRACKING_ID ffffffff
[ 100.000006] EV_SYN SYN_REPORT 00000000
'''
CAPTURE=HEADER+FRAMES+m.EXIT_MARKER+'124\n'
OK=old.result('OK\r\n')


class Mapping(unittest.TestCase):
    def test_realistic_static_chain_not_dynamic_claim(self):
        value=m.device_mapping(GET,DUMP,INVENTORY)
        self.assertEqual((value['path'],value['eventHubId'],value['readerId'],value['displayId']),('/dev/input/event2',3,12,0))
        self.assertEqual(value['center'],[16383,16383]);self.assertEqual(value['displaySize'],[1080,2400])
        self.assertFalse(value['inputReaderDynamicProcessingVerified'])
        self.assertNotIn('INPUT_PROP_DIRECT',GET)

    def test_device_missing_duplicate_wrongname_or_path(self):
        for value in (GET.replace(m.NAME,m.NAME+'_near'),GET+GET,GET.replace('event2','event2000'),GET.replace('event2','event3'),GET.replace('event2','event2;bad')):
            with self.subTest(value=value[:40]),self.assertRaises(ValueError):m.device_mapping(value,DUMP,INVENTORY)

    def test_axis_and_current_touch_rejections(self):
        for oldtext,new in [('max 32767','max 32768'),('ABS_MT_SLOT : value 0','ABS_MT_SLOT : value 1'),
                            ('ABS_MT_TRACKING_ID','ABS_MT_UNKNOWN'),('min 0, max 65535','min 0, max 100'),
                            ('ABS_MT_POSITION_X : value 0','ABS_MT_POSITION_X : value 16383')]:
            with self.subTest(old=oldtext),self.assertRaises(ValueError):m.device_mapping(GET.replace(oldtext,new),DUMP,INVENTORY)

    def test_hub_reader_display_and_pointer_state_must_match(self):
        for oldtext,new in [('Path: /dev/input/event2','Path: /dev/input/event3'),('Enabled: true','Enabled: false'),
                            ('EventHub Devices: [ 3 ]','EventHub Devices: [ 4 ]'),('mode - DIRECT','mode - DISABLED'),
                            ('displayId=0','displayId=1'),('isActive=[1]','isActive=[0]'),('orientation=0','orientation=1'),
                            ('deviceSize=[1080, 2400]','deviceSize=[1080, 1000]'),('max=32767','max=32766'),
                            ('Last Raw Touch: pointerCount=0','Last Raw Touch: pointerCount=1'),
                            ('Last Cooked Touch: pointerCount=0','Last Cooked Touch: pointerCount=1')]:
            with self.subTest(old=oldtext),self.assertRaises(ValueError):m.device_mapping(GET,DUMP.replace(oldtext,new),INVENTORY)

    def test_duplicate_mapper_or_reader_unknown_console_and_limits(self):
        for dump in (DUMP+'    Touch Input Mapper (mode - DIRECT):\n',DUMP+DUMP,DUMP+'failed: 0\n'):
            with self.assertRaises(ValueError):m.device_mapping(GET,dump,INVENTORY)
        for alias in INVENTORY:
            inv=copy.deepcopy(INVENTORY);inv[alias]['knownSymbols']=[]
            with self.assertRaises(ValueError):m.device_mapping(GET,DUMP,inv)
        with self.assertRaises(ValueError):m.device_mapping('x'*(256*1024+1),DUMP,INVENTORY)

    def test_send_is_only_one_fixed_abs_syn_pair(self):
        tokens=m.event_tokens(MAP)
        self.assertEqual(tokens,['EV_ABS:ABS_MT_SLOT:0','EV_ABS:ABS_MT_TRACKING_ID:4242',
            'EV_ABS:ABS_MT_POSITION_X:16383','EV_ABS:ABS_MT_POSITION_Y:16383','EV_SYN:0:0',
            'EV_ABS:ABS_MT_SLOT:0','EV_ABS:ABS_MT_TRACKING_ID:-1','EV_SYN:0:0'])
        self.assertEqual(m.event_tokens(MAP,True),tokens[-3:])
        self.assertFalse(any('KEY' in s or 'BTN' in s for s in tokens))


class Frames(unittest.TestCase):
    def test_complete_pair_proves_only_guest_delivery(self):
        result=m.captured_frames(CAPTURE,MAP)
        self.assertTrue(result['guestEventDeliveryVerified']);self.assertEqual(result['contactIntervalUs'],5)
        self.assertFalse(result['inputReaderDynamicProcessingVerified']);self.assertFalse(result['talkBackGesturesVerified'])
        slots=CAPTURE.replace(FRAMES,'[ 100.000000] EV_ABS ABS_MT_SLOT 00000000\n'+FRAMES)
        self.assertTrue(m.captured_frames(slots,MAP)['guestEventDeliveryVerified'])

    def test_console_ok_header_only_missing_up_or_syn_not_delivery(self):
        for value in ('OK\n',HEADER+m.EXIT_MARKER+'124\n',CAPTURE.replace('ffffffff','00000000'),
                      CAPTURE.replace('[ 100.000006] EV_SYN SYN_REPORT 00000000\n',''),CAPTURE.replace(m.EXIT_MARKER+'124\n','')):
            with self.assertRaises(ValueError):m.captured_frames(value,MAP)

    def test_wrong_path_tracking_coordinates_frames_and_clock_reject(self):
        for before,after in [('event2','event3'),('00001092','00000002'),('00003fff','00000000'),
                             ('SYN_REPORT','SYN_DROPPED'),('100.000006','100.500006'),('100.000006','99.000006'),
                             ('EV_ABS ABS_MT_POSITION_X','EV_KEY BTN_TOUCH'),('124','0')]:
            with self.subTest(before=before),self.assertRaises(ValueError):m.captured_frames(CAPTURE.replace(before,after),MAP)
        for value in (CAPTURE+FRAMES,CAPTURE.replace(m.EXIT_MARKER,FRAMES+m.EXIT_MARKER),
                      CAPTURE.replace(FRAMES,FRAMES.replace('00001092','00001092\n[ 100.000001] EV_ABS ABS_MT_SLOT 00000001')),
                      CAPTURE.replace(HEADER,HEADER+HEADER),CAPTURE.replace('EV_ABS ABS_MT_POSITION_Y','EV_ABS ABS_MT_POSITION_X')):
            with self.assertRaises(ValueError):m.captured_frames(value,MAP)

    def test_oversize_malformed_near_tokens_unknown_lines_reject(self):
        for value in (CAPTURE+'x'*m.CAPTURE_CAP,CAPTURE.replace('EV_ABS','EV_ABS_NEAR'),CAPTURE+'unknown\n',
                      CAPTURE.replace('100.000001','nan'),CAPTURE.replace('00001092','4294967296')):
            with self.assertRaises(ValueError):m.captured_frames(value,MAP)


class FakeCapture:
    def __init__(self,path):self.path=path;self.finished=False
    def wait_ready(self,mapping):return {'fdOpenHeaderObserved':True,'elapsedMs':1}
    def finish(self):
        self.finished=True
        return dict(stdout=CAPTURE.encode(),stderr=b'',status='finished',exitCode=124,
                    guestCaptureStoppedVerified=True,localCaptureStopped=True,capBytes=m.CAPTURE_CAP)


class Flow(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.addCleanup(self.tmp.cleanup)
        oldpath=Path.cwd();os.chdir(self.tmp.name);self.addCleanup(os.chdir,oldpath);m.OUT.mkdir()
        self.sends=[];self.capture=FakeCapture(MAP['path'])
    def execute(self,argv,seconds,cap):
        self.sends.append(argv);self.assertEqual(seconds,m.COMMAND_SECONDS);self.assertEqual(cap,4096);return dict(OK)
    def run_probe(self):return m.probe(MAP,self.execute,lambda path:self.capture)

    def test_success_one_send_and_stop_no_repeat(self):
        r=self.run_probe();self.assertTrue(r['guestEventDeliveryVerified']);self.assertTrue(self.capture.finished)
        self.assertEqual(len(self.sends),1);self.assertEqual(r['pairAttempts'],1);self.assertEqual(r['releaseOnlyCleanupAttempts'],0)
        self.assertFalse(r['talkBackGesturesVerified']);self.assertFalse(r['inputReaderDynamicProcessingVerified'])
        for command in r['commands'].values():
            for stream in ('stdout','stderr'):
                ref=command[stream];data=Path(ref['file']).read_bytes()
                self.assertEqual((len(data),m.p.digest(data)),(ref['bytes'],ref['sha256']))

    def test_ready_unknown_never_sends_and_still_finishes(self):
        self.capture.wait_ready=lambda mapping:(_ for _ in ()).throw(ValueError('ListenerReadyUnknown'))
        r=self.run_probe();self.assertFalse(r['guestEventDeliveryVerified']);self.assertFalse(r['inputEventsInjected'])
        self.assertEqual(self.sends,[]);self.assertTrue(self.capture.finished)

    def test_command_unknown_only_release_never_second_down_or_pass(self):
        for bad in (old.result('KO: refused\n'),old.result('',status='timeout',code=-9),old.result('OK\n','warning\n')):
            self.sends=[]
            def execute(argv,seconds,cap):
                self.sends.append(argv);return bad if len(self.sends)==1 else dict(OK)
            r=m.probe(MAP,execute,lambda path:self.capture)
            self.assertFalse(r['guestEventDeliveryVerified']);self.assertEqual(r['primaryError'],'ConsoleSendUnknown')
            self.assertEqual(len(self.sends),2);self.assertEqual(self.sends[1][6:],m.event_tokens(MAP,True))
            self.assertEqual(r['pairAttempts'],1);self.assertEqual(r['releaseOnlyCleanupAttempts'],1)

    def test_release_and_finish_errors_preserve_original(self):
        def execute(*args):raise OSError('not emitted')
        self.capture.finish=lambda:(_ for _ in ()).throw(ValueError('CaptureUnknown'))
        r=m.probe(MAP,execute,lambda path:self.capture)
        self.assertEqual(r['primaryError'],'OSError');self.assertEqual(r['captureError'],'CaptureUnknown')
        self.assertEqual(r['releaseOnlyCleanupError'],'OSError');self.assertIsNone(r['inputEventsInjected'])
        self.assertFalse(r['guestEventDeliveryVerified'])

    def test_missing_frame_uncertain_stop_or_output_cap_never_pass(self):
        original=self.capture.finish
        for change in ({'stdout':HEADER.encode()},{'guestCaptureStoppedVerified':False},{'status':'output_limit'}, {'stderr':b'permission denied'}):
            self.capture.finish=lambda change=change:dict(original(),**change)
            r=self.run_probe();self.assertFalse(r['guestEventDeliveryVerified'])
            self.assertEqual(r['releaseOnlyCleanupAttempts'],0)


class Integration(Flow):
    def setUp(self):
        super().setUp()
        self.sources={f:(REPO/f).read_bytes() for f in m.ALL_SOURCES}
        for f,data in self.sources.items():Path(f).parent.mkdir(parents=True,exist_ok=True);Path(f).write_bytes(data)
        self.config=Path('avds')/(m.p.AVD+'.avd/config.ini');self.config.parent.mkdir(parents=True);self.config.write_text(old.CONFIG)
        self.binary=Path('sdk/emulator/emulator').resolve();self.binary.parent.mkdir(parents=True);self.binary.write_bytes(b'\x7fELFmock')
        self.env=dict(GITHUB_ACTIONS='true',RUNNER_OS='Linux',GITHUB_EVENT_NAME='workflow_dispatch',
                      GITHUB_REF='refs/heads/'+m.p.BRANCH,VIRTUAL_TOUCH_FRESH_AVD='true',GITHUB_SHA=old.HEAD,
                      GITHUB_RUN_ID='12345',GITHUB_RUN_ATTEMPT='1',ANDROID_AVD_HOME=str(Path('avds').resolve()),ANDROID_HOME=str(Path('sdk').resolve()))
        self.calls=[];self.responses=dict(old.RESPONSES)
        self.responses.update({'getevent-lp':GET,'dumpsys-input':DUMP})
        self.responses['event-codes-abs']='ABS_MT_SLOT\nABS_MT_TRACKING_ID\nABS_MT_POSITION_X\nABS_MT_POSITION_Y\nOK\n'
    def execute(self,argv,seconds,cap):
        self.calls.append(argv)
        if argv==['git','rev-parse','HEAD']:return old.result(old.HEAD+'\n')
        if argv[:2]==['git','show']:return old.result(self.sources[argv[2][41:]])
        if argv==[str(self.binary),'-no-window','-version']:return old.result('Android emulator version 37.3.10.0 (build_id 16970787)\n')
        if argv[3:6]==['emu','event','send']:return super().execute(argv,seconds,cap)
        alias=[key for key,value in m.p.COMMANDS.items() if argv==['adb','-s',m.p.SERIAL,*value]]
        self.assertEqual(len(alias),1);return old.result(self.responses[alias[0]])
    def collect(self,**kwargs):
        code=m.collect(self.env,self.execute,capture_factory=lambda path:self.capture,**kwargs)
        path=m.OUT/'admission-preboot.json' if kwargs.get('admission_only') else m.RECEIPT
        return code,json.loads(path.read_text())
    def test_full_real_join_all_sources_and_no_unchanged_claim(self):
        code,r=self.collect();self.assertEqual(code,0);self.assertTrue(r['guestEventDeliveryVerified'])
        self.assertEqual(r['sourceHashes'],{f:m.p.digest(data) for f,data in self.sources.items()})
        self.assertEqual(r['workflowPath'],m.WORKFLOW);self.assertEqual(r['sourceHead'],old.HEAD)
        self.assertFalse(r['inputReaderDynamicProcessingVerified']);self.assertFalse(r['talkBackGesturesVerified'])
        readonly=[a for a in self.calls if a[:3]==['adb','-s',m.p.SERIAL] and a[3:6]!=['emu','event','send']]
        self.assertEqual(len(readonly),14)
        self.assertTrue(all(f in r['sourceHashes'] for f in m.FILES))

    def test_preboot_no_adb_and_shared_exact_branch(self):
        workflow=(REPO/m.WORKFLOW).read_text();self.assertIn("if: github.ref == 'refs/heads/"+m.p.BRANCH+"'",workflow)
        code,r=self.collect(admission_only=True);self.assertEqual(code,0);self.assertEqual(r['status'],'admission_ready')
        self.assertFalse(any(a[0]=='adb' for a in self.calls));self.assertFalse(r['inputEventsInjected'])
        self.assertEqual(r['branch'],m.p.BRANCH)

    def test_wrong_environment_rejected_before_any_command(self):
        for key,value in [('GITHUB_ACTIONS','false'),('GITHUB_REF','refs/heads/codex/play-virtual-touch-probe-1205'),('GITHUB_EVENT_NAME','push'),('RUNNER_OS','macOS'),('VIRTUAL_TOUCH_FRESH_AVD','false')]:
            saved=dict(self.env);self.env[key]=value;self.calls=[]
            code,r=self.collect();self.assertEqual(code,1);self.assertEqual(self.calls,[]);self.assertFalse(r['guestEventDeliveryVerified']);self.env=saved

    def test_dirty_source_or_bad_mapping_never_sends(self):
        target=Path(m.FILES[0]);target.write_bytes(target.read_bytes()+b'\n# changed\n')
        code,r=self.collect();self.assertEqual(code,1);self.assertFalse(any(a[0]=='adb' for a in self.calls))
        target.write_bytes(self.sources[m.FILES[0]]);self.responses['dumpsys-input']=DUMP.replace('mode - DIRECT','mode - DISABLED')
        code,r=self.collect();self.assertEqual(code,1);self.assertEqual(self.sends,[]);self.assertFalse(self.capture.finished)

    def test_inventory_permission_error_or_wrong_image_never_capture(self):
        self.responses['getevent-lp']='permission denied\n'
        code,r=self.collect();self.assertEqual(code,1);self.assertEqual(self.sends,[])
        self.config.write_text(old.CONFIG.replace('google_apis_playstore','google_apis'))
        self.calls=[];code,r=self.collect();self.assertEqual(code,1);self.assertFalse(any(a[0]=='adb' for a in self.calls))


class CapturePipes(unittest.TestCase):
    def capture(self,body):
        popen=subprocess.Popen
        def local_only(argv,**kwargs):
            self.assertEqual(argv[:4],['adb','-s',m.p.SERIAL,'shell'])
            self.assertIn('timeout -k 1 -s TERM 5 getevent -lt -v7 /dev/input/event2',argv[4])
            self.assertNotIn('-v 7',argv[4])
            return popen([sys.executable,'-u','-c',body],**kwargs)
        with patch.object(m.subprocess,'Popen',side_effect=local_only):return m.Capture('/dev/input/event2')

    def test_fragmented_header_only_admits_complete_name_and_stop(self):
        body="import sys,time;sys.stdout.write("+repr(HEADER[:-4])+");sys.stdout.flush();time.sleep(.03);sys.stdout.write("+repr(HEADER[-4:])+");sys.stdout.flush();time.sleep(.03);sys.stdout.write("+repr(FRAMES+m.EXIT_MARKER+'124\n')+");sys.stdout.flush();sys.exit(124)"
        c=self.capture(body)
        try:self.assertTrue(c.wait_ready(MAP)['fdOpenHeaderObserved'])
        finally:r=c.finish()
        self.assertTrue(r['guestCaptureStoppedVerified']);self.assertEqual(r['exitCode'],124)

    def test_no_header_timeout_and_oversize_unknown_stopped_locally(self):
        for body in ('import time;time.sleep(10)',"import sys,time;sys.stdout.write('x'*100000);sys.stdout.flush();time.sleep(10)"):
            with patch.object(m,'CAPTURE_SECONDS',.2),patch.object(m,'READY_SECONDS',.1):
                c=self.capture(body)
                try:
                    with self.assertRaises(ValueError):c.wait_ready(MAP)
                finally:r=c.finish()
                self.assertFalse(r['guestCaptureStoppedVerified']);self.assertTrue(r['localCaptureStopped'])
                self.assertLessEqual(len(r['stdout'])+len(r['stderr']),m.CAPTURE_CAP)

    def test_invalid_path_cannot_launch(self):
        for path in ('/dev/input/event2;input','/dev/input/event9999','/dev/input/event2\n','/dev/input/event02'):
            with patch.object(m.subprocess,'Popen') as popen,self.assertRaises(ValueError):m.Capture(path)
            popen.assert_not_called()


class Workflow(unittest.TestCase):
    def test_single_dispatch_job_fixed_artifact_and_cleanup(self):
        w=(REPO/m.WORKFLOW).read_text()
        for exact in ('on:\n  workflow_dispatch:\n','jobs:\n  probe:\n',
                      'play-virtual-touch-probe-${{ github.sha }}-attempt${{ github.run_attempt }}',
                      'virtual-touch-probe.json','virtual-touch-probe/','--admission-only',
                      'python3 -B .github/scripts/test-play-virtual-touch-probe.py',
                      "['adb','-s',p.SERIAL,'emu','kill']"):
            self.assertIn(exact,w)
        for forbidden in ('  push:','matrix:','gradlew','pm install','shell input','adb root','settings put','grpc','android-emulator-runner','event send','keyevent','${{ runner.temp }}'):
            self.assertNotIn(forbidden,w)
        self.assertLess(w.index('--admission-only'),w.index('nohup '))
        for file in m.FILES[:2]:ast.parse((REPO/file).read_text())


if __name__=='__main__':unittest.main()

#!/usr/bin/env python3
"""Offline wire/source boundaries. No adb, App build or native execution."""
import copy
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import Mock, patch

HERE=Path(__file__).resolve().parent
def load(n,file):
    s=importlib.util.spec_from_file_location(n,HERE/file);m=importlib.util.module_from_spec(s);s.loader.exec_module(m);return m
m=load('hw','play-talkback-hardware.py')
old=load('oldhw','test-play-virtual-touch-probe.py')
GET=old.GET.replace('  input props:', '                ABS_MT_PRESSURE : value 0, min 0, max 1024, fuzz 0, flat 0, resolution 0\n  input props:')
DUMP=old.DUMP.replace('        TrackingId:', '        Pressure: min=0, max=1024, flat=0\n        TrackingId:').replace('InputFilterEnabled: false','InputFilterEnabled: true')
DUMP=DUMP.replace('        X:', '      Raw Touch Axes:\n        X:').replace('      Viewport INTERNAL:', '      Calibration:\n      Viewport INTERNAL:')
MAP=copy.deepcopy(old.MAP)
MAP['axes']['ABS_MT_PRESSURE']={'value':0,'min':0,'max':1024}
CAPTURE=old.CAPTURE.replace('[ 100.000004] EV_SYN', '[ 100.000004] EV_ABS ABS_MT_PRESSURE 00000200\n[ 100.000004] EV_SYN')
CAPTURE=CAPTURE.replace('[ 100.000006] EV_SYN', '[ 100.000006] EV_ABS ABS_MT_PRESSURE 00000000\n[ 100.000006] EV_SYN')

def mapped(getevent=GET,dump=DUMP,pressure_known=True):
    vocabulary=copy.deepcopy(old.INVENTORY)
    if pressure_known:vocabulary['event-codes-abs']['knownSymbols'].append('ABS_MT_PRESSURE')
    with patch.object(m,'read_command',side_effect=[getevent,dump,'types','axes']), \
         patch.object(m.probe.p,'console_symbols',side_effect=[vocabulary['event-types'],vocabulary['event-codes-abs']]):
        return m.current_mapping()

def stage(name):return {'schema':1,'stage':name,'generation':1 if name.startswith('native_') else 2,'windowId':5,'x':540,'y':1200,'width':1080,'height':2400,'bounds':[500,1100,580,1300]}

class Coordinates(unittest.TestCase):
    def test_read_only_stage_center_maps_to_verified_axis(self):
        self.assertEqual(m.point(stage('native_ready'),old.MAP),[16383,16383])

    def test_invalid_types_and_display_rejected(self):
        for key,value in [('x',True),('y',-1),('width',1081),('height',0),('stage','unknown'),('bounds',[0,0,0,0]),('x',600)]:
            s=stage('native_ready');s[key]=value
            with self.subTest(key=key),self.assertRaises(ValueError):m.point(s,old.MAP)

class Frames(unittest.TestCase):
    def test_exact_kernel_pair(self):
        result=m.touch_frames(CAPTURE,MAP,[4242])
        self.assertEqual(result['capturedContacts'],1)
        self.assertTrue(result['pressureFramesVerified'])

    def test_ack_header_missing_up_or_duplicate_down_not_gesture(self):
        for raw in ('OK',old.HEADER,CAPTURE.replace('ffffffff','00001092'),CAPTURE.replace('SYN_REPORT','SYN_DROPPED')):
            with self.assertRaises(ValueError):m.touch_frames(raw,MAP,[4242])

    def test_tracking_and_clock_must_match(self):
        with self.assertRaises(ValueError):m.touch_frames(CAPTURE,MAP,[6000])
        with self.assertRaises(ValueError):m.touch_frames(CAPTURE.replace('100.000006','102.000006'),MAP,[4242])

    def test_old_kernel_pair_without_pressure_is_not_touch_proof(self):
        with self.assertRaisesRegex(ValueError,'ContactPressureMissingOrInvalid'):
            m.touch_frames(old.CAPTURE,MAP,[4242])

    def test_missing_zero_negative_out_of_range_or_different_down_pressure(self):
        for replacement in ('00000000','ffffffff','00000401','000001ff'):
            with self.subTest(replacement=replacement),self.assertRaisesRegex(ValueError,'ContactPressureMissingOrInvalid'):
                m.touch_frames(CAPTURE.replace('PRESSURE 00000200','PRESSURE '+replacement),MAP,[4242])

    def test_release_pressure_must_be_explicit_zero_in_the_up_frame(self):
        for value in (CAPTURE.replace('[ 100.000006] EV_ABS ABS_MT_PRESSURE 00000000\n',''),
                      CAPTURE.replace('PRESSURE 00000000','PRESSURE 00000200')):
            with self.assertRaisesRegex(ValueError,'ReleasePressureMissingOrInvalid'):
                m.touch_frames(value,MAP,[4242])

    def test_late_pressure_or_pressure_without_contact_cannot_supply_down_evidence(self):
        down='[ 100.000004] EV_ABS ABS_MT_PRESSURE 00000200\n'
        without=CAPTURE.replace(down,'')
        late=without.replace('[ 100.000005]',down+'[ 100.000004] EV_SYN SYN_REPORT 00000000\n[ 100.000005]',1)
        early=old.HEADER+'[ 100.000000] EV_ABS ABS_MT_PRESSURE 00000200\n[ 100.000000] EV_SYN SYN_REPORT 00000000\n'+CAPTURE[len(old.HEADER):]
        for value in (late,early):
            with self.assertRaises(ValueError):m.touch_frames(value,MAP,[4242])

    def test_duplicate_axis_and_zero_pressure_during_contact_rejected(self):
        duplicate=CAPTURE.replace('PRESSURE 00000200\n','PRESSURE 00000200\n[ 100.000004] EV_ABS ABS_MT_PRESSURE 00000200\n')
        move=CAPTURE.replace('[ 100.000005]', '[ 100.000004] EV_ABS ABS_MT_PRESSURE 00000000\n[ 100.000004] EV_SYN SYN_REPORT 00000000\n[ 100.000005]',1)
        for value in (duplicate,move):
            with self.assertRaises(ValueError):m.touch_frames(value,MAP,[4242])

    def test_each_double_tap_contact_requires_its_own_pressure_pair(self):
        first=CAPTURE.split(m.probe.EXIT_MARKER)[0]
        second=CAPTURE[len(old.HEADER):].replace('100.','101.').replace('00001092','00001093')
        combined=first+second
        self.assertEqual(m.touch_frames(combined,MAP,[4242,4243])['capturedContacts'],2)
        with self.assertRaisesRegex(ValueError,'ContactPressureMissingOrInvalid'):
            m.touch_frames(first+second.replace('[ 101.000004] EV_ABS ABS_MT_PRESSURE 00000200\n',''),MAP,[4242,4243])

class PressureMapping(unittest.TestCase):
    def test_range_is_joined_to_same_device_and_reader(self):
        mapping=mapped()
        self.assertEqual(mapping['axes']['ABS_MT_PRESSURE'],{'value':0,'min':0,'max':1024})
        self.assertEqual(m.contact_pressure(mapping),512)
        self.assertFalse(mapping['inputReaderDynamicProcessingVerified'])

    def test_contact_value_is_derived_from_observed_range_including_one(self):
        for high,want in ((1,1),(3,1),(100,50),(2048,1024)):
            mapping=mapped(GET.replace('max 1024','max '+str(high)),DUMP.replace('max=1024','max='+str(high)))
            self.assertEqual(m.contact_pressure(mapping),want)

    def test_absent_near_duplicate_malformed_or_oversize_axis_is_rejected(self):
        line='                ABS_MT_PRESSURE : value 0, min 0, max 1024, fuzz 0, flat 0, resolution 0\n'
        for getevent in (GET.replace(line,''),GET.replace('ABS_MT_PRESSURE','ABS_MT_PRESSURE_NEAR'),
                         GET.replace(line,line+line),GET.replace('max 1024','max unknown'),GET.replace('max 1024','max 99999999999')):
            with self.subTest(getevent=getevent[-120:]),self.assertRaises(ValueError):mapped(getevent)

    def test_missing_or_different_reader_range_and_console_alias_rejected(self):
        for dump in (DUMP.replace('        Pressure: min=0, max=1024, flat=0\n',''),
                     DUMP.replace('Pressure: min=0, max=1024','Pressure: min=0, max=1023'),
                     DUMP.replace('        Pressure:', '        Pressure: min=bad, max=1024, flat=0\n        Pressure:')):
            with self.assertRaises(ValueError):mapped(dump=dump)
        with self.assertRaisesRegex(ValueError,'PressureConsoleUnknown'):mapped(pressure_known=False)

    def test_other_reader_pressure_metadata_cannot_replace_raw_axis(self):
        extra='      External Stylus State:\n        Pressure: <not set>\n'
        self.assertEqual(m.contact_pressure(mapped(dump=DUMP.replace('  Device -1:',extra+'  Device -1:'))),512)
        without=DUMP.replace('        Pressure: min=0, max=1024, flat=0\n','')
        outside='      External Stylus State:\n        Pressure: min=0, max=1024, flat=0\n'
        with self.assertRaisesRegex(ValueError,'PressureReaderUnknown'):
            mapped(dump=without.replace('  Device -1:',outside+'  Device -1:'))

    def test_nonzero_initial_negative_or_zero_range_rejected(self):
        for value in (GET.replace('PRESSURE : value 0','PRESSURE : value 1'),GET.replace('PRESSURE : value 0','PRESSURE : value -1')):
            with self.assertRaisesRegex(ValueError,'PressureBoundsInvalid'):mapped(value)
        for low,high in ((0,0),(-1,1024),(1,1024),(0,2147483648),(10,1)):
            getevent=GET.replace('PRESSURE : value 0, min 0, max 1024',f'PRESSURE : value 0, min {low}, max {high}')
            dump=DUMP.replace('Pressure: min=0, max=1024',f'Pressure: min={low}, max={high}')
            with self.subTest(low=low,high=high),self.assertRaises(ValueError):mapped(getevent,dump)

    def test_bad_mapping_never_opens_capture_or_sends(self):
        for axis in (None,{}, {'value':False,'min':0,'max':1024},{'value':0,'min':0,'max':'1024'},
                     {'value':0,'min':0,'max':0}):
            mapping=copy.deepcopy(old.MAP)
            if axis is not None:mapping['axes']['ABS_MT_PRESSURE']=axis
            with patch.object(m.probe,'Capture') as capture,patch.object(m.probe.p,'bounded') as send:
                with self.assertRaises(ValueError):m.gesture(stage('native_ready'),mapping,0)
                capture.assert_not_called();send.assert_not_called()

class Protocol(unittest.TestCase):
    def setUp(self):
        self.calls=[]
        def send(s,mapping,i):self.calls.append(s['stage']);return {'stage':s['stage']}
        self.p=m.StageProtocol(old.MAP,send)

    def start(self):
        for line in ('INSTRUMENTATION_STATUS: class='+m.CLASS,'INSTRUMENTATION_STATUS: test='+m.METHOD,'INSTRUMENTATION_STATUS_CODE: 1'):self.p.line(line)

    def emit(self,name):
        self.p.line('INSTRUMENTATION_STATUS: talkback_hardware_stage='+json.dumps(stage(name)))
        self.p.line('INSTRUMENTATION_STATUS_CODE: 2')

    def test_exact_four_stages_once(self):
        self.start()
        for name in m.STAGES:self.emit(name)
        self.assertEqual(self.calls,list(m.STAGES))

    def test_stage_outside_exact_method_never_sends(self):
        with self.assertRaises(ValueError):self.emit('native_ready')
        self.assertEqual(self.calls,[])

    def test_wrong_order_and_duplicate_reject_without_second_send(self):
        self.start()
        with self.assertRaises(ValueError):self.emit('product_ready')
        self.assertEqual(self.calls,[])
        self.p.block={};self.emit('native_ready')
        with self.assertRaises(ValueError):self.emit('native_ready')
        self.assertEqual(self.calls,['native_ready'])

    def test_duplicate_json_or_nonfinite_not_admitted(self):
        for raw in ('{"stage":"native_ready","stage":"native_ready"}','{"x":NaN}'):
            with self.assertRaises(ValueError):m.loads(raw)

    def test_changed_window_never_triggers_double_tap(self):
        self.start();self.emit('native_ready');s=stage('native_explored');s['windowId']=6
        self.p.line('INSTRUMENTATION_STATUS: talkback_hardware_stage='+json.dumps(s))
        with self.assertRaises(ValueError):self.p.line('INSTRUMENTATION_STATUS_CODE: 2')
        self.assertEqual(self.calls,['native_ready'])

    def test_method_cannot_restart_after_completion(self):
        self.start()
        for line in ('INSTRUMENTATION_STATUS: class='+m.CLASS,'INSTRUMENTATION_STATUS: test='+m.METHOD,'INSTRUMENTATION_STATUS_CODE: 0'):self.p.line(line)
        with self.assertRaises(ValueError):self.start()
        self.assertEqual(self.calls,[])

    def test_foreign_method_cannot_issue_hardware_stage(self):
        self.start()
        self.p.line('INSTRUMENTATION_STATUS: class=other.Class')
        self.p.line('INSTRUMENTATION_STATUS: talkback_hardware_stage='+json.dumps(stage('native_ready')))
        with self.assertRaises(ValueError):self.p.line('INSTRUMENTATION_STATUS_CODE: 2')
        self.assertEqual(self.calls,[])

    def test_fixture_selection_remains_exact(self):
        base=m.base;before=(base.CLASS,base.METHOD)
        try:
            base.CLASS=m.CLASS;base.METHOD=m.METHOD
            self.assertEqual(base.selected_method('textarea','clipboard-onboarding'),m.METHOD)
            with self.assertRaises(ValueError):base.selected_method('editor','clipboard-onboarding')
        finally:base.CLASS,base.METHOD=before

    def test_unknown_output_is_not_success(self):
        parsed=m.parse_output('INSTRUMENTATION_CODE: -1')
        self.assertTrue(parsed['problems']);self.assertEqual(parsed['hardwareResult'],[])

class Source(unittest.TestCase):
    def test_fixture_buildconfig_fields_are_declared_by_real_producer(self):
        repo=HERE.parent.parent
        producer=(repo/'app/build.gradle.kts').read_text()+'\n'+(repo/'app/brand.gradle.kts').read_text()
        declared=set(re.findall(r'buildConfigField\("[^"]+",\s*"([A-Z0-9_]+)"',producer))|{'DEBUG'}
        fixture=(repo/'app/src/androidTest/java/com/wangzan101/mika/woowbot/TalkBackHardwareGestureDeviceTest.kt').read_text()
        referenced=set(re.findall(r'BuildConfig\.([A-Z0-9_]+)',fixture))
        self.assertTrue(referenced<=declared,referenced-declared)
        self.assertIn('WOOWTECHBOT_ENABLED',referenced)
        self.assertNotIn('WOOWTECHBOT',declared)

    def test_no_direct_action_or_activation_fallback_in_sender(self):
        s=(HERE/'play-talkback-hardware.py').read_text()
        for value in ('performAction(', 'injectInputEvent(', 'dispatchGesture(', 'evaluateJavascript(', 'adb root', 'hidden_api'):
            self.assertNotIn(value,s)
        self.assertIn("'emu','event','send'",s)
        self.assertIn("'FreshGhaOnly'",s)

    def test_workflow_single_fresh_method_build(self):
        s=(HERE.parent/'workflows/play-clipboard-host-comparison.yml').read_text()
        self.assertNotIn('  push:',s);self.assertNotIn('matrix:',s)
        self.assertIn('    needs: build',s)
        self.assertIn('python3 -B .github/scripts/play-talkback-hardware.py device-apks',s)
        self.assertNotIn('run: python3 -B .github/scripts/play-virtual-touch-probe.py',s)

class PassiveObservation(unittest.TestCase):
    def setUp(self):
        path=HERE.parent.parent/'app/src/androidTest/java/com/wangzan101/mika/woowbot'
        self.native=(path/'NativeTalkBackGestureActivity.java').read_text()
        self.test=(path/'TalkBackHardwareGestureDeviceTest.kt').read_text()

    def test_only_exact_passive_overrides_forward_same_event_once(self):
        for method,generic in (('dispatchTouchEvent','false'),('dispatchGenericMotionEvent','true')):
            body=re.search(r'@Override public boolean '+method+r'\(MotionEvent event\) \{([^}]+)\}',self.native).group(1)
            self.assertEqual(' '.join(body.split()),f'observeMotion(event, {generic}); return super.{method}(event);')
            self.assertEqual(self.native.count(method+'('),2)  # declaration and that exact super call only
        for forbidden in ('performAction(', 'injectInputEvent(', 'dispatchGesture(', 'requestFocus(', 'setAction('):
            self.assertNotIn(forbidden,self.native+self.test)

    def test_original_waits_stage_sequence_and_success_assertions_are_byte_identical(self):
        body=self.test[self.test.index('    private fun runHost('):self.test.index('    private fun stage(')]
        self.assertEqual(hashlib.sha256(body.encode()).hexdigest(),'3917c64c1ae23862732a9986f39d836e51e1f8b97bc690e66ee3f80462002d66')

    def test_independent_bounded_wire_and_no_extra_native_request(self):
        self.assertIn('private static final int MOTION_CAP = 32;',self.native)
        self.assertIn('if (axObservations.size < 32)',self.test)
        self.assertIn('if (axObservationClosed) return@synchronized',self.test)
        receive=self.test[self.test.index('    private fun receive('):self.test.index('    private fun callbackObservation(')]
        self.assertLess(receive.index('axReceived[index]++'),receive.index('if (t == null)'))
        self.assertEqual(receive.count('event.source'),1)
        self.assertNotIn('.text',receive);self.assertNotIn('contentDescription',receive)
        self.assertIn('"talkback_hardware_observation"',self.test)
        self.assertIn('32 * 1024)',self.test);self.assertIn('evidence, 16 * 1024)',self.test)
        self.assertIn('reply.getString("motionObservation")',self.test)
        self.assertNotIn('command(3)',self.test)
        self.assertIn('out.putString("motionObservation", motionSnapshot().toString())',self.native)

    def test_real_native_recorder_caps_errors_and_preserves_super_semantics_on_plain_jvm(self):
        # Execute the exact recorder and overrides, with tiny local API stand-ins.
        # No Android runtime, native build, Gradle, adb or gesture injection.
        code=self.native[self.native.index('    private static final int MOTION_CAP'):self.native.index('    private final ResultReceiver commands')]
        java=r'''
import java.util.*;
class JSONObject {
 final Map<String,Object> fields=new LinkedHashMap<>();
 JSONObject put(String key,Object value) { fields.put(key,value); return this; }
 Object get(String key) { return fields.get(key); }
}
class JSONArray { final List<Object> values=new ArrayList<>(); JSONArray put(Object value) { values.add(value); return this; } }
class SystemClock { static long uptimeMillis() { return 1234; } }
class MotionEvent {
 boolean bad; int action=0, source=4098, pointers=1, tool=1;
 long getEventTime() { return 1200; } int getActionMasked() { return action; }
 int getSource() { if(bad) throw new IllegalStateException("synthetic metadata failure"); return source; }
 int getPointerCount() { return pointers; } int getToolType(int index) { return tool; }
 float getPressure(int index) { return 0.5f; }
}
class BaseActivity {
 int touchCalls, genericCalls; MotionEvent last; RuntimeException primary;
 boolean dispatchTouchEvent(MotionEvent event) { touchCalls++;last=event;if(primary!=null)throw primary;return true; }
 boolean dispatchGenericMotionEvent(MotionEvent event) { genericCalls++;last=event;if(primary!=null)throw primary;return true; }
}
public class PassiveHarness extends BaseActivity {
 String nonce="synthetic"; boolean destroying;
''' + code + r'''
 static void require(boolean value) { if(!value)throw new AssertionError(); }
 public static void main(String[] ignored) throws Exception {
  PassiveHarness h=new PassiveHarness(); MotionEvent e=new MotionEvent();
  require(h.dispatchTouchEvent(e)&&h.touchCalls==1&&h.last==e);
  require(h.dispatchGenericMotionEvent(e)&&h.genericCalls==1&&h.last==e);
  require(h.motionEvents.get(0).json().get("dispatch").equals("touch"));
  require(h.motionEvents.get(1).json().get("dispatch").equals("generic"));
  require(h.motionEvents.get(0).json().get("pressurePositive").equals(true));
  for(int i=0;i<100;i++)h.dispatchTouchEvent(e);
  require(h.motionEvents.size()==32&&h.motionDropped==70&&h.touchDispatchCount==101);
  h.motionDropped=Integer.MAX_VALUE;h.touchDispatchCount=Integer.MAX_VALUE;h.dispatchTouchEvent(e);
  require(h.motionDropped==Integer.MAX_VALUE&&h.touchDispatchCount==Integer.MAX_VALUE);
  for(java.lang.reflect.Field f:MotionObservation.class.getDeclaredFields())
   require(java.lang.reflect.Modifier.isFinal(f.getModifiers())&&f.getType()!=MotionEvent.class);
  JSONObject snapshot=h.motionSnapshot();
  require(snapshot.get("cap").equals(32)&&snapshot.get("truncated").equals(true));
  require(((JSONArray)snapshot.get("events")).values.size()==32);
  PassiveHarness bad=new PassiveHarness();e.bad=true;
  require(bad.dispatchTouchEvent(e)&&bad.touchCalls==1&&bad.motionErrors==1);
  require(bad.motionSnapshot().get("status").equals("partial"));
  RuntimeException original=new RuntimeException("synthetic original super failure");bad.primary=original;
  try { bad.dispatchGenericMotionEvent(e); throw new AssertionError(); }
  catch(RuntimeException caught) { require(caught==original&&bad.genericCalls==1); }
  bad.nonce=null;
  try { bad.dispatchTouchEvent(e); } catch(RuntimeException caught) { require(caught==original); }
  require(bad.motionErrors==2&&bad.touchCalls==2);
  bad.nonce="synthetic";bad.destroying=true;
  try { bad.dispatchGenericMotionEvent(e); } catch(RuntimeException caught) { require(caught==original); }
  require(bad.motionErrors==2&&bad.genericCalls==2);
  System.out.println("passive native recorder semantics OK");
 }
}
'''
        javac=Path(os.environ.get('JAVA_HOME',''))/'bin/javac'
        if not javac.is_file():javac=Path(shutil.which('javac') or '/missing-javac')
        self.assertTrue(javac.is_file(),'Plain JVM source regression needs a JDK')
        with tempfile.TemporaryDirectory() as tmp:
            source=Path(tmp)/'PassiveHarness.java';source.write_text(java)
            built=subprocess.run([str(javac),'--release','17','-d',tmp,str(source)],capture_output=True,text=True,timeout=30)
            self.assertEqual(built.returncode,0,built.stderr)
            ran=subprocess.run([str(javac.with_name('java')),'-cp',tmp,'PassiveHarness'],capture_output=True,text=True,timeout=10)
            self.assertEqual(ran.returncode,0,ran.stderr)
            self.assertIn('passive native recorder semantics OK',ran.stdout)

class GesturePrimaryFailure(unittest.TestCase):
    """Real gesture control flow with only IO mocked; no adb or actual sleep."""
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.addCleanup(self.tmp.cleanup)
        self.out=Path(self.tmp.name)
        self.capture=Mock()
        self.capture.wait_ready.return_value={'fdOpenHeaderObserved':True}
        self.data=old.old.result(CAPTURE)
        self.data.update(guestCaptureStoppedVerified=True,localCaptureStopped=True)
        self.capture.finish.return_value=self.data
        self.sender=patch.object(m.probe.p,'bounded',return_value=old.old.result('OK\r\n')).start()
        self.addCleanup(patch.stopall)
        patch.object(m.probe,'Capture',return_value=self.capture).start()
        patch.object(m,'OUT',self.out).start()
        patch.object(m.time,'sleep').start()
        self.save=patch.object(m.probe,'save_command',return_value={'saved':True}).start()

    def fail_send(self):
        self.primary=OSError('original single send failed')
        self.sender.side_effect=[self.primary,old.old.result('OK\r\n')]

    def assert_single_down_and_release(self):
        self.assertEqual(self.sender.call_count,2)
        first,last=[c.args[0] for c in self.sender.call_args_list]
        self.assertIn('EV_ABS:ABS_MT_TRACKING_ID:6000',first)
        self.assertIn('EV_ABS:ABS_MT_PRESSURE:512',first)
        self.assertEqual(last[6:],['EV_ABS:ABS_MT_SLOT:0','EV_ABS:ABS_MT_TRACKING_ID:-1','EV_ABS:ABS_MT_PRESSURE:0','EV_SYN:0:0'])
        self.capture.finish.assert_called_once_with()
        m.time.sleep.assert_not_called()

    def test_send_and_finish_failure_preserves_exact_primary_and_saves_receipt(self):
        self.fail_send();self.capture.finish.side_effect=RuntimeError('capture finish failed')
        with self.assertRaises(OSError) as caught:m.gesture(stage('native_ready'),MAP,0)
        self.assertIs(caught.exception,self.primary)
        self.assertIn('gesture capture_cleanup failed: RuntimeError',self.primary.__notes__)
        receipt=json.loads((self.out/'native_ready-receipt.json').read_text())
        self.assertEqual(receipt['captureCleanupErrorType'],'RuntimeError')
        self.assertFalse(receipt['guestFramesVerified']);self.assertEqual(receipt['releaseOnlyCleanupAttempts'],1)
        self.assert_single_down_and_release()

    def test_send_and_capture_file_save_failure_preserves_primary(self):
        self.fail_send()
        def save(alias,result):
            if alias.endswith('-capture'):raise PermissionError('capture file not writable')
            return {'saved':True}
        self.save.side_effect=save
        with self.assertRaises(OSError) as caught:m.gesture(stage('native_ready'),MAP,0)
        self.assertIs(caught.exception,self.primary)
        self.assertIn('gesture capture_cleanup failed: PermissionError',self.primary.__notes__)
        self.assert_single_down_and_release()

    def test_send_and_receipt_file_save_failure_preserves_primary(self):
        self.fail_send()
        with patch.object(Path,'write_text',side_effect=PermissionError('receipt not writable')):
            with self.assertRaises(OSError) as caught:m.gesture(stage('native_ready'),MAP,0)
        self.assertIs(caught.exception,self.primary)
        self.assertIn('gesture receipt_save failed: PermissionError',self.primary.__notes__)
        self.assert_single_down_and_release()

    def test_both_cleanup_failures_preserve_primary_and_both_notes(self):
        self.fail_send();self.capture.finish.side_effect=RuntimeError('finish')
        with patch.object(Path,'write_text',side_effect=PermissionError('save')):
            with self.assertRaises(OSError) as caught:m.gesture(stage('native_ready'),MAP,0)
        self.assertIs(caught.exception,self.primary)
        self.assertEqual(self.primary.__notes__,['gesture capture_cleanup failed: RuntimeError','gesture receipt_save failed: PermissionError'])
        self.assert_single_down_and_release()

    def test_cleanup_without_prior_send_failure_still_fails(self):
        finish_error=RuntimeError('finish');self.capture.finish.side_effect=finish_error
        with self.assertRaises(RuntimeError) as caught:m.gesture(stage('native_ready'),MAP,0)
        self.assertIs(caught.exception,finish_error)
        self.assertEqual(self.sender.call_count,3)  # down, one move, up; no extra release
        self.assertEqual([c.args[0] for c in m.time.sleep.call_args_list],[.18,.10])

    def test_receipt_save_without_prior_send_failure_still_fails(self):
        failure=PermissionError('receipt not writable')
        with patch.object(Path,'write_text',side_effect=failure):
            with self.assertRaises(PermissionError) as caught:m.gesture(stage('native_ready'),MAP,0)
        self.assertIs(caught.exception,failure)
        self.capture.finish.assert_called_once_with()
        self.assertEqual(self.sender.call_count,3)

    def test_success_keeps_single_down_move_up_and_original_waits(self):
        self.data['stdout']=self.data['stdout'].replace(b'00001092',b'00001770')  # fixed stage tracking ID 6000
        result=m.gesture(stage('native_ready'),MAP,0)
        self.assertTrue(result['guestFramesVerified'])
        self.assertTrue(result['pressureFramesVerified']);self.assertEqual(result['pressure'],{'down':512,'up':0})
        self.assertEqual((result['pairAttempts'],result['releaseOnlyCleanupAttempts']),(1,0))
        self.assertEqual(self.sender.call_count,3)
        self.assertEqual([c.args[0] for c in m.time.sleep.call_args_list],[.18,.10])
        self.capture.finish.assert_called_once_with()
        self.assertNotIn('captureCleanupErrorType',result)
        first,move,last=[c.args[0] for c in self.sender.call_args_list]
        self.assertIn('EV_ABS:ABS_MT_PRESSURE:512',first)
        self.assertFalse(any('PRESSURE' in token for token in move))
        self.assertIn('EV_ABS:ABS_MT_PRESSURE:0',last)

    def test_sender_uses_observed_range_instead_of_fixed_pressure(self):
        mapping=copy.deepcopy(MAP);mapping['axes']['ABS_MT_PRESSURE']['max']=100
        self.data['stdout']=self.data['stdout'].replace(b'00001092',b'00001770').replace(b'PRESSURE 00000200',b'PRESSURE 00000032')
        result=m.gesture(stage('native_ready'),mapping,0)
        self.assertEqual(result['pressure'],{'down':50,'up':0})
        self.assertTrue(result['pressureFramesVerified'])
        self.assertIn('EV_ABS:ABS_MT_PRESSURE:50',self.sender.call_args_list[0].args[0])
        self.assertEqual(self.sender.call_count,3)

    def test_double_tap_keeps_two_contacts_original_gaps_and_release_pressure(self):
        first=CAPTURE.split(m.probe.EXIT_MARKER)[0].replace('00001092','0000177a')
        second=CAPTURE[len(old.HEADER):].replace('100.','101.').replace('00001092','0000177b')
        self.data['stdout']=(first+second).encode()
        result=m.gesture(stage('native_explored'),MAP,1)
        self.assertEqual((result['pairAttempts'],result['capturedContacts'],result['releaseOnlyCleanupAttempts']),(2,2,0))
        self.assertTrue(result['pressureFramesVerified']);self.assertEqual(self.sender.call_count,4)
        self.assertEqual([c.args[0] for c in m.time.sleep.call_args_list],[.045,.075,.045])
        for i,call in enumerate(self.sender.call_args_list):
            self.assertIn('EV_ABS:ABS_MT_PRESSURE:'+('512' if i%2==0 else '0'),call.args[0])

    def test_console_ok_without_captured_pressure_never_proves_guest_frames(self):
        self.data['stdout']=old.CAPTURE.replace('00001092','00001770').encode()
        with self.assertRaisesRegex(ValueError,'ContactPressureMissingOrInvalid'):
            m.gesture(stage('native_ready'),MAP,0)
        receipt=json.loads((self.out/'native_ready-receipt.json').read_text())
        self.assertFalse(receipt['pressureFramesVerified']);self.assertFalse(receipt['guestFramesVerified'])
        self.assertEqual(self.sender.call_count,3);self.capture.finish.assert_called_once_with()

    def test_console_false_remains_original_value_error_with_cleanup_failure(self):
        self.sender.side_effect=[old.old.result('KO: refused\r\n'),old.old.result('OK\r\n')]
        self.capture.finish.side_effect=RuntimeError('finish')
        with self.assertRaisesRegex(ValueError,'^HardwareSendUncertain$') as caught:
            m.gesture(stage('native_ready'),MAP,0)
        self.assertIn('gesture capture_cleanup failed: RuntimeError',caught.exception.__notes__)
        self.assert_single_down_and_release()

if __name__=='__main__':unittest.main()

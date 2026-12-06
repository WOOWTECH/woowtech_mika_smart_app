#!/usr/bin/env python3
"""Offline wire/source boundaries. No adb, App build or native execution."""
import copy
import importlib.util
import json
from pathlib import Path
import unittest

HERE=Path(__file__).resolve().parent
def load(n,file):
    s=importlib.util.spec_from_file_location(n,HERE/file);m=importlib.util.module_from_spec(s);s.loader.exec_module(m);return m
m=load('hw','play-talkback-hardware.py')
old=load('oldhw','test-play-virtual-touch-probe.py')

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
        self.assertEqual(m.touch_frames(old.CAPTURE,old.MAP,[4242])['capturedContacts'],1)

    def test_ack_header_missing_up_or_duplicate_down_not_gesture(self):
        for raw in ('OK',old.HEADER,old.CAPTURE.replace('ffffffff','00001092'),old.CAPTURE.replace('SYN_REPORT','SYN_DROPPED')):
            with self.assertRaises(ValueError):m.touch_frames(raw,old.MAP,[4242])

    def test_tracking_and_clock_must_match(self):
        with self.assertRaises(ValueError):m.touch_frames(old.CAPTURE,old.MAP,[6000])
        with self.assertRaises(ValueError):m.touch_frames(old.CAPTURE.replace('100.000006','102.000006'),old.MAP,[4242])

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

if __name__=='__main__':unittest.main()
